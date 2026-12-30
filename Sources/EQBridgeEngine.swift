import AudioToolbox
import CoreAudio
import Foundation
import AVFoundation
import Accelerate
import os

// MARK: - Native Process Tap IO Callback
private func tapAudioIOProc(
    inDevice: AudioObjectID,
    inNow: UnsafePointer<AudioTimeStamp>,
    inInputData: UnsafePointer<AudioBufferList>,
    inInputTime: UnsafePointer<AudioTimeStamp>,
    outOutputData: UnsafeMutablePointer<AudioBufferList>,
    inOutputTime: UnsafePointer<AudioTimeStamp>,
    inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let clientData = inClientData else { return noErr }
    let engine = Unmanaged<EQBridgeEngine>.fromOpaque(clientData).takeUnretainedValue()
    engine.handleTapAudio(inInput: inInputData, outOutput: outOutputData)
    return noErr
}

// MARK: - Input IO Callback (Reads from BlackHole 2ch fallback)
private func inputRenderProc(
    inRefCon: UnsafeMutableRawPointer,
    ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    inTimeStamp: UnsafePointer<AudioTimeStamp>,
    inBusNumber: UInt32,
    inNumberFrames: UInt32,
    ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    let engine = Unmanaged<EQBridgeEngine>.fromOpaque(inRefCon).takeUnretainedValue()
    return engine.handleInputAudio(
        actionFlags: ioActionFlags,
        timeStamp: inTimeStamp,
        busNumber: inBusNumber,
        numberFrames: inNumberFrames
    )
}

// MARK: - Output Render Callback (Renders to Physical DAC fallback)
private func outputRenderProc(
    inRefCon: UnsafeMutableRawPointer,
    ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    inTimeStamp: UnsafePointer<AudioTimeStamp>,
    inBusNumber: UInt32,
    inNumberFrames: UInt32,
    ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    guard let ioData = ioData else { return noErr }
    let engine = Unmanaged<EQBridgeEngine>.fromOpaque(inRefCon).takeUnretainedValue()
    return engine.handleOutputAudio(
        actionFlags: ioActionFlags,
        timeStamp: inTimeStamp,
        busNumber: inBusNumber,
        numberFrames: inNumberFrames,
        ioData: ioData
    )
}

public final class EQBridgeEngine: @unchecked Sendable {
    public static let shared = EQBridgeEngine()
    
    private let hardware = CoreAudioHardware.shared
    private let ringBuffer = LockFreeAudioRingBuffer(capacityPowerOfTwo: 16) // 65536 frames
    public let dsp = EQDSPProcessor(initialMode: .thirtyOneBand)
    
    // Fallback HAL Units
    private var inputUnit: AudioUnit?
    private var outputUnit: AudioUnit?
    
    // CoreAudio Process Tap (Native Zero-Dot Engine for macOS 14.2+)
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var tapUUID: UUID?
    private var tapAggregateID: AudioObjectID = kAudioObjectUnknown
    private var tapIOProcID: AudioDeviceIOProcID?
    private var _isTapRunning: Bool = false
    public private(set) var isTapRunning: Bool {
        get { runtimeLock.withLock { _isTapRunning } }
        set { runtimeLock.withLock { _isTapRunning = newValue } }
    }
    
    // Low-power idle sleep & shutdown state
    private var isIdleSleeping: Bool = false
    private var _isShuttingDown: Bool = false
    private var isShuttingDown: Bool {
        get { runtimeLock.withLock { _isShuttingDown } }
        set { runtimeLock.withLock { _isShuttingDown = newValue } }
    }
    
    private let maxSliceFrames: UInt32 = 4096
    private let inputScratch: UnsafeMutablePointer<Float>
    private let tapScratch: UnsafeMutablePointer<Float>
    private var rtTelemetryTimer: DispatchSourceTimer?
    private var rtPublishedAudioActive: Bool = false
    
    private let runtimeLock = OSAllocatedUnfairLock<Void>()
    private var _virtualBridgeDeviceID: AudioObjectID?
    public private(set) var virtualBridgeDeviceID: AudioObjectID? {
        get { runtimeLock.withLock { _virtualBridgeDeviceID } }
        set { runtimeLock.withLock { _virtualBridgeDeviceID = newValue } }
    }
    private var _physicalDACDeviceID: AudioObjectID?
    public private(set) var physicalDACDeviceID: AudioObjectID? {
        get { runtimeLock.withLock { _physicalDACDeviceID } }
        set { runtimeLock.withLock { _physicalDACDeviceID = newValue } }
    }
    private var _currentSampleRate: Float64 = 44100.0
    public private(set) var currentSampleRate: Float64 {
        get { runtimeLock.withLock { _currentSampleRate } }
        set { runtimeLock.withLock { _currentSampleRate = newValue } }
    }
    private var _isBridgeRunning: Bool = false
    public private(set) var isBridgeRunning: Bool {
        get { runtimeLock.withLock { _isBridgeRunning } }
        set { runtimeLock.withLock { _isBridgeRunning = newValue } }
    }
    
    // Live Diagnostics (RT-written, telemetry-read)
    public var lastInputStatus: OSStatus = 0
    public var lastInputPeak: Float = 0
    public var lastOutputPeak: Float = 0
    public var totalInputCalls: Int = 0
    public var totalOutputCalls: Int = 0
    
    private let engineQueue = DispatchQueue(label: "com.antigravity.macautorate.eq.engine", qos: .userInteractive)
    private let engineQueueKey = DispatchSpecificKey<Void>()
    private var isTransitioningSampleRate: Bool = false
    private let pendingRateLock = OSAllocatedUnfairLock<Float64?>(initialState: nil)

    private let profileStateLock = NSRecursiveLock()
    private let rtStateLock = OSAllocatedUnfairLock<Bool>(initialState: true)
    private var isEnabledForRT: Bool {
        if let val = rtStateLock.withLockIfAvailable({ $0 }) {
            _rtIsEnabledCached = val
            return val
        }
        return _rtIsEnabledCached
    }
    private var _rtIsEnabledCached: Bool = true
    private var _rtSampleRateCached: Float64 = 44100.0
    private var _rtHasActiveAudioCached: Bool = false
    private var _activeDeviceUID: String? = nil
    public private(set) var activeDeviceUID: String? {
        get { profileStateLock.lock(); defer { profileStateLock.unlock() }; return _activeDeviceUID }
        set { profileStateLock.lock(); _activeDeviceUID = newValue; profileStateLock.unlock() }
    }
    private var _activeDeviceName: String = "System Output"
    public private(set) var activeDeviceName: String {
        get { profileStateLock.lock(); defer { profileStateLock.unlock() }; return _activeDeviceName }
        set { profileStateLock.lock(); _activeDeviceName = newValue; profileStateLock.unlock() }
    }
    private var _activeCustomProfileID: UUID? = nil
    public private(set) var activeCustomProfileID: UUID? {
        get { profileStateLock.lock(); defer { profileStateLock.unlock() }; return _activeCustomProfileID }
        set { profileStateLock.lock(); _activeCustomProfileID = newValue; profileStateLock.unlock() }
    }
    private var bands31Cache: [EQBandConfig] = []
    private var bands10Cache: [EQBandConfig] = []
    private var _onEQStateChanged: (@Sendable () -> Void)?
    public var onEQStateChanged: (@Sendable () -> Void)? {
        get { runtimeLock.withLock { _onEQStateChanged } }
        set { runtimeLock.withLock { _onEQStateChanged = newValue } }
    }

    public var isPerDeviceEQEnabled: Bool {
        EQProfileStore.shared.isPerDeviceEQEnabled
    }

    // Persistent configuration (thread-safe via profileStateLock)
    private let defaults = UserDefaults.standard
    private var _isEnabled: Bool
    public var isEnabled: Bool {
        get {
            profileStateLock.lock()
            defer { profileStateLock.unlock() }
            return _isEnabled
        }
        set {
            profileStateLock.lock()
            _isEnabled = newValue
            profileStateLock.unlock()

            // When turning OFF while tap is active, defer updating rtStateLock until fade-out completes
            // in evaluateTapActivationState() so we don't hard-bypass biquads mid-waveform (click).
            if newValue || !isBridgeRunning {
                rtStateLock.withLock { $0 = newValue }
            }

            defaults.set(newValue, forKey: "EQEnabled")
            persistCurrentScope()
            engineQueue.async { [weak self] in
                guard let self = self else { return }
                if self.isEnabled {
                    self.isIdleSleeping = false
                }
                self.evaluateTapActivationState()
            }
        }
    }

    private var _currentMode: EQMode
    public var currentMode: EQMode {
        get {
            profileStateLock.lock()
            defer { profileStateLock.unlock() }
            return _currentMode
        }
        set {
            profileStateLock.lock()
            _currentMode = newValue
            let cached = (newValue == .thirtyOneBand) ? bands31Cache : bands10Cache
            let targetBands: [EQBandConfig]
            if cached.count == newValue.bandCount {
                targetBands = cached
            } else {
                targetBands = newValue.frequencies.map {
                    EQBandConfig(frequency: $0, gainDB: 0.0, q: newValue.defaultQ, filterType: .peaking)
                }
            }
            _bands = targetBands
            if newValue == .thirtyOneBand {
                bands31Cache = targetBands
            } else {
                bands10Cache = targetBands
            }
            profileStateLock.unlock()

            defaults.set(newValue.rawValue, forKey: "EQMode")
            let key = (newValue == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
            if let data = try? JSONEncoder().encode(targetBands) {
                defaults.set(data, forKey: key)
            }
            SpectrumAnalyzer.shared.updateConfiguration(mode: newValue, sampleRate: currentSampleRate)
            persistCurrentScope()
            finalizeAtomicMutation(resetFilterState: true)
        }
    }

    private var _isAutoPreampEnabled: Bool
    public var isAutoPreampEnabled: Bool {
        get { runtimeLock.withLock { _isAutoPreampEnabled } }
        set {
            runtimeLock.withLock { _isAutoPreampEnabled = newValue }
            defaults.set(newValue, forKey: "EQAutoPreampV3")
            recalculateFilterCoefficients(resetState: false)
            DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
        }
    }

    public var currentPreampDB: Double {
        dsp.currentPreampDB
    }

    private var _currentPresetName: String
    public var currentPresetName: String {
        get {
            profileStateLock.lock()
            defer { profileStateLock.unlock() }
            return _currentPresetName
        }
        set {
            profileStateLock.lock()
            _currentPresetName = newValue
            profileStateLock.unlock()

            defaults.set(newValue, forKey: "EQPresetName")
            persistCurrentScope()
        }
    }

    private var _bands: [EQBandConfig]
    public var bands: [EQBandConfig] {
        get {
            profileStateLock.lock()
            defer { profileStateLock.unlock() }
            return _bands
        }
        set {
            profileStateLock.lock()
            _bands = newValue
            let mode = _currentMode
            if mode == .thirtyOneBand {
                bands31Cache = newValue
            } else {
                bands10Cache = newValue
            }
            profileStateLock.unlock()

            let key = (mode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: key)
            }

            persistCurrentScope()
            recalculateFilterCoefficients(resetState: false)
            engineQueue.async { [weak self] in
                guard let self = self else { return }
                if !self.shouldBypassTapCompletely() {
                    self.isIdleSleeping = false
                }
                self.evaluateTapActivationState()
            }
        }
    }

    private let rtSignalLock = OSAllocatedUnfairLock<(hasActiveAudio: Bool, silenceFramesCount: Int, isIdleSleepPendingCheck: Bool)>(
        initialState: (false, 0, false)
    )
    private var _onAudioActiveChanged: (@Sendable (Bool) -> Void)?
    public var onAudioActiveChanged: (@Sendable (Bool) -> Void)? {
        get { runtimeLock.withLock { _onAudioActiveChanged } }
        set { runtimeLock.withLock { _onAudioActiveChanged = newValue } }
    }
    public var hasActiveAudioSignal: Bool { rtSignalLock.withLock { $0.hasActiveAudio } }
    private var hasActiveAudio: Bool {
        get { rtSignalLock.withLock { $0.hasActiveAudio } }
        set { rtSignalLock.withLock { $0.hasActiveAudio = newValue } }
    }
    private var silenceFramesCount: Int {
        get { rtSignalLock.withLock { $0.silenceFramesCount } }
        set { rtSignalLock.withLock { $0.silenceFramesCount = newValue } }
    }
    private var isIdleSleepPendingCheck: Bool {
        get { rtSignalLock.withLock { $0.isIdleSleepPendingCheck } }
        set { rtSignalLock.withLock { $0.isIdleSleepPendingCheck = newValue } }
    }

    private init() {
        engineQueue.setSpecific(key: engineQueueKey, value: ())
        _ = SpectrumAnalyzer.shared
        let maxSamples = Int(maxSliceFrames * 2)
        inputScratch = .allocate(capacity: maxSamples)
        inputScratch.initialize(repeating: 0.0, count: maxSamples)
        tapScratch = .allocate(capacity: maxSamples)
        tapScratch.initialize(repeating: 0.0, count: maxSamples)

        let b31: [EQBandConfig]
        if let data31 = defaults.data(forKey: "EQBandsConfig31"),
           let saved31 = try? JSONDecoder().decode([EQBandConfig].self, from: data31),
           saved31.count == EQMode.thirtyOneBand.bandCount {
            b31 = saved31
        } else {
            b31 = EQMode.thirtyOneBand.frequencies.map {
                EQBandConfig(frequency: $0, gainDB: 0.0, q: EQMode.thirtyOneBand.defaultQ, filterType: .peaking)
            }
        }
        let b10: [EQBandConfig]
        if let data10 = defaults.data(forKey: "EQBandsConfig10"),
           let saved10 = try? JSONDecoder().decode([EQBandConfig].self, from: data10),
           saved10.count == EQMode.tenBand.bandCount {
            b10 = saved10
        } else {
            b10 = EQMode.tenBand.frequencies.map {
                EQBandConfig(frequency: $0, gainDB: 0.0, q: EQMode.tenBand.defaultQ, filterType: .peaking)
            }
        }
        self.bands31Cache = b31
        self.bands10Cache = b10

        let initEnabled = (defaults.object(forKey: "EQEnabled") == nil) ? true : defaults.bool(forKey: "EQEnabled")
        self._isEnabled = initEnabled
        self.rtStateLock.withLock { $0 = initEnabled }
        self._rtIsEnabledCached = initEnabled
        // Default to OFF: built-in 32-sample stereo-linked lookahead limiter prevents clipping
        // transparently without dropping native loudness (-3..-7 dB) or darkening micro-detail.
        let initAutoPreamp = (defaults.object(forKey: "EQAutoPreampV3") == nil) ? false : defaults.bool(forKey: "EQAutoPreampV3")
        self._isAutoPreampEnabled = initAutoPreamp
        defaults.set(initAutoPreamp, forKey: "EQAutoPreampV3")

        let modeStr = defaults.string(forKey: "EQMode")
        let initialMode = EQMode(rawValue: modeStr ?? "") ?? .thirtyOneBand
        self._currentMode = initialMode
        self._currentPresetName = defaults.string(forKey: "EQPresetName") ?? "Flat (原音直通)"
        self._bands = (initialMode == .thirtyOneBand) ? b31 : b10

        if let g = EQProfileStore.shared.globalState() {
            if let pid = g.activeCustomProfileID, let profile = EQProfileStore.shared.customProfile(id: pid) {
                self._activeCustomProfileID = pid
                self._currentMode = profile.mode
                self._currentPresetName = profile.name
                let rebuilt = Self.bands(for: profile.mode, gains: profile.gains)
                if profile.mode == .thirtyOneBand {
                    self.bands31Cache = rebuilt
                } else {
                    self.bands10Cache = rebuilt
                }
                self._bands = rebuilt
            }
        } else {
            let seededGlobal = DeviceEQState(
                deviceUID: "__global__",
                deviceName: "全局 EQ",
                isEnabled: self._isEnabled,
                mode: self._currentMode,
                bands31: b31,
                bands10: b10,
                presetName: self._currentPresetName,
                activeCustomProfileID: nil,
                updatedAt: Date()
            )
            EQProfileStore.shared.saveGlobalState(seededGlobal)
        }
    }

    private static func bands(for mode: EQMode, gains: [Float64]) -> [EQBandConfig] {
        let freqs = mode.frequencies
        let defaultQ = mode.defaultQ
        return freqs.enumerated().map { idx, freq in
            let g = idx < gains.count ? max(-12.0, min(12.0, gains[idx])) : 0.0
            return EQBandConfig(frequency: freq, gainDB: g, q: defaultQ, filterType: .peaking)
        }
    }

    private func currentSnapshotLocked(uid: String, name: String) -> DeviceEQState {
        return DeviceEQState(
            deviceUID: uid,
            deviceName: name,
            isEnabled: _isEnabled,
            mode: _currentMode,
            bands31: bands31Cache,
            bands10: bands10Cache,
            presetName: _currentPresetName,
            activeCustomProfileID: _activeCustomProfileID,
            updatedAt: Date()
        )
    }

    private func currentSnapshot(uid: String, name: String) -> DeviceEQState {
        profileStateLock.lock()
        defer { profileStateLock.unlock() }
        return currentSnapshotLocked(uid: uid, name: name)
    }

    private func persistCurrentScope() {
        let isPerDevice = EQProfileStore.shared.isPerDeviceEQEnabled
        profileStateLock.lock()
        let uid = _activeDeviceUID
        let name = _activeDeviceName
        let snap: DeviceEQState?
        if isPerDevice {
            if let uid = uid, !uid.isEmpty {
                snap = currentSnapshotLocked(uid: uid, name: name)
            } else {
                snap = nil
            }
        } else {
            snap = currentSnapshotLocked(uid: "__global__", name: "全局 EQ")
        }
        profileStateLock.unlock()

        guard let snap = snap else { return }
        if isPerDevice {
            EQProfileStore.shared.saveDeviceState(snap)
        } else {
            EQProfileStore.shared.saveGlobalState(snap)
        }
    }

    private func finalizeAtomicMutation(resetFilterState: Bool) {
        recalculateFilterCoefficients(resetState: resetFilterState)
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            if self.isEnabled && !self.shouldBypassTapCompletely() {
                self.isIdleSleeping = false
            }
            self.evaluateTapActivationState()
        }
    }

    private func applyStateSnapshot(_ state: DeviceEQState, notifyUI: Bool, evaluateTap: Bool = true) {
        var resolvedMode = state.mode
        var resolvedPreset = state.presetName
        var resolvedPID = state.activeCustomProfileID
        var resolvedB31 = state.bands(for: .thirtyOneBand)
        var resolvedB10 = state.bands(for: .tenBand)

        if let pid = resolvedPID {
            if let profile = EQProfileStore.shared.customProfile(id: pid) {
                resolvedMode = profile.mode
                resolvedPreset = profile.name
                let rebuilt = Self.bands(for: profile.mode, gains: profile.gains)
                if profile.mode == .thirtyOneBand {
                    resolvedB31 = rebuilt
                } else {
                    resolvedB10 = rebuilt
                }
            } else {
                resolvedPID = nil
                resolvedPreset = "自定义 (Custom)"
            }
        }
        let resolvedBands = (resolvedMode == .thirtyOneBand) ? resolvedB31 : resolvedB10

        profileStateLock.lock()
        bands31Cache = resolvedB31
        bands10Cache = resolvedB10
        _activeCustomProfileID = resolvedPID
        _isEnabled = state.isEnabled
        _currentMode = resolvedMode
        _currentPresetName = resolvedPreset
        _bands = resolvedBands
        profileStateLock.unlock()

        if state.isEnabled || !isBridgeRunning {
            rtStateLock.withLock { $0 = state.isEnabled }
        }

        defaults.set(state.isEnabled, forKey: "EQEnabled")
        defaults.set(resolvedMode.rawValue, forKey: "EQMode")
        defaults.set(resolvedPreset, forKey: "EQPresetName")
        if let data31 = try? JSONEncoder().encode(resolvedB31) {
            defaults.set(data31, forKey: "EQBandsConfig31")
        }
        if let data10 = try? JSONEncoder().encode(resolvedB10) {
            defaults.set(data10, forKey: "EQBandsConfig10")
        }

        recalculateFilterCoefficients(resetState: true)
        if evaluateTap {
            engineQueue.async { [weak self] in
                guard let self = self else { return }
                if self.isEnabled && !self.shouldBypassTapCompletely() {
                    self.isIdleSleeping = false
                }
                self.evaluateTapActivationState()
            }
        }

        if notifyUI {
            DispatchQueue.main.async { [weak self] in
                self?.onEQStateChanged?()
            }
        }
    }
    
    deinit {
        stopBridgeLocked()
        inputScratch.deallocate()
        tapScratch.deallocate()
    }
    
    private func runOnEngineQueueSync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: engineQueueKey) != nil {
            return body()
        }
        return engineQueue.sync(execute: body)
    }
    
    public func switchMode(_ mode: EQMode) {
        self.currentMode = mode
    }

    // MARK: - High-Level Profile & Device EQ APIs
    private static func resolveBuiltInOrCustomPresetName(mode: EQMode, bands: [EQBandConfig]) -> String {
        let presets = (mode == .thirtyOneBand) ? EQPreset.builtIn31Presets : EQPreset.builtIn10Presets
        if let matched = presets.first(where: { preset in
            preset.gains.count == bands.count &&
            zip(preset.gains, bands).allSatisfy { abs($0 - $1.gainDB) <= 0.05 }
        }) {
            return matched.name
        }
        let isFlat = bands.allSatisfy { abs($0.gainDB) <= 0.05 }
        return isFlat ? "Flat (原音直通)" : "自定义 (Custom)"
    }

    public func setMode(_ mode: EQMode) {
        profileStateLock.lock()
        _activeCustomProfileID = nil
        let cached = (mode == .thirtyOneBand) ? bands31Cache : bands10Cache
        let targetBands = (cached.count == mode.bandCount)
            ? cached
            : mode.frequencies.map { EQBandConfig(frequency: $0, gainDB: 0.0, q: mode.defaultQ, filterType: .peaking) }
        let resolvedPreset = Self.resolveBuiltInOrCustomPresetName(mode: mode, bands: targetBands)
        _currentMode = mode
        _bands = targetBands
        if mode == .thirtyOneBand {
            bands31Cache = targetBands
        } else {
            bands10Cache = targetBands
        }
        _currentPresetName = resolvedPreset
        profileStateLock.unlock()

        defaults.set(mode.rawValue, forKey: "EQMode")
        defaults.set(resolvedPreset, forKey: "EQPresetName")
        let key = (mode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
        if let data = try? JSONEncoder().encode(targetBands) {
            defaults.set(data, forKey: key)
        }

        persistCurrentScope()
        finalizeAtomicMutation(resetFilterState: true)
    }

    public func updateSingleBand(index: Int, gainDB: Double) {
        profileStateLock.lock()
        guard index >= 0 && index < _bands.count else {
            profileStateLock.unlock()
            return
        }
        let pid = _activeCustomProfileID
        var updated = _bands
        updated[index].gainDB = gainDB
        let mode = _currentMode
        let didEnable = !_isEnabled
        if didEnable {
            _isEnabled = true
        }
        _bands = updated
        if mode == .thirtyOneBand {
            bands31Cache = updated
        } else {
            bands10Cache = updated
        }
        if pid == nil {
            _currentPresetName = "自定义 (Custom)"
        }
        profileStateLock.unlock()

        if didEnable {
            rtStateLock.withLock { $0 = true }
            defaults.set(true, forKey: "EQEnabled")
        }
        let key = (mode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: key)
        }

        if let pid = pid {
            EQProfileStore.shared.updateCustomProfileGains(id: pid, gains: updated.map { $0.gainDB })
        } else {
            defaults.set("自定义 (Custom)", forKey: "EQPresetName")
        }

        persistCurrentScope()
        finalizeAtomicMutation(resetFilterState: false)
    }

    public func updateBatchBands(_ updates: [(Int, Double)]) {
        profileStateLock.lock()
        var updated = _bands
        var didChange = false
        for (idx, gainDB) in updates {
            if idx >= 0 && idx < updated.count && abs(updated[idx].gainDB - gainDB) > 0.001 {
                updated[idx].gainDB = gainDB
                didChange = true
            }
        }
        guard didChange else {
            profileStateLock.unlock()
            return
        }
        let pid = _activeCustomProfileID
        let mode = _currentMode
        let didEnable = !_isEnabled
        if didEnable {
            _isEnabled = true
        }
        _bands = updated
        if mode == .thirtyOneBand {
            bands31Cache = updated
        } else {
            bands10Cache = updated
        }
        if pid == nil {
            _currentPresetName = "自定义 (Custom)"
        }
        profileStateLock.unlock()

        if didEnable {
            rtStateLock.withLock { $0 = true }
            defaults.set(true, forKey: "EQEnabled")
        }
        let key = (mode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: key)
        }

        if let pid = pid {
            EQProfileStore.shared.updateCustomProfileGains(id: pid, gains: updated.map { $0.gainDB })
        } else {
            defaults.set("自定义 (Custom)", forKey: "EQPresetName")
        }

        persistCurrentScope()
        finalizeAtomicMutation(resetFilterState: false)
    }

    public func applyBuiltInPreset(_ preset: EQPreset) {
        let targetMode: EQMode
        if preset.gains.count == EQMode.thirtyOneBand.bandCount {
            targetMode = .thirtyOneBand
        } else if preset.gains.count == EQMode.tenBand.bandCount {
            targetMode = .tenBand
        } else {
            return
        }

        let targetBands = Self.bands(for: targetMode, gains: preset.gains)

        profileStateLock.lock()
        _activeCustomProfileID = nil
        let modeChanged = (_currentMode != targetMode)
        let didEnable = !_isEnabled && !preset.name.contains("Flat")
        if didEnable {
            _isEnabled = true
        }
        _currentMode = targetMode
        _bands = targetBands
        if targetMode == .thirtyOneBand {
            bands31Cache = targetBands
        } else {
            bands10Cache = targetBands
        }
        _currentPresetName = preset.name
        profileStateLock.unlock()

        if didEnable {
            rtStateLock.withLock { $0 = true }
            defaults.set(true, forKey: "EQEnabled")
        }
        defaults.set(targetMode.rawValue, forKey: "EQMode")
        defaults.set(preset.name, forKey: "EQPresetName")
        let key = (targetMode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
        if let data = try? JSONEncoder().encode(targetBands) {
            defaults.set(data, forKey: key)
        }

        persistCurrentScope()
        finalizeAtomicMutation(resetFilterState: modeChanged)
    }

    public func applyCustomProfile(id: UUID) {
        guard let profile = EQProfileStore.shared.customProfile(id: id) else { return }
        let rebuilt = Self.bands(for: profile.mode, gains: profile.gains)
        let shouldAutoEnable = rebuilt.contains(where: { abs($0.gainDB) > 0.01 })

        profileStateLock.lock()
        _activeCustomProfileID = profile.id
        let modeChanged = (_currentMode != profile.mode)
        let didEnable = !_isEnabled && shouldAutoEnable
        if didEnable {
            _isEnabled = true
        }
        _currentMode = profile.mode
        _currentPresetName = profile.name
        _bands = rebuilt
        if profile.mode == .thirtyOneBand {
            bands31Cache = rebuilt
        } else {
            bands10Cache = rebuilt
        }
        profileStateLock.unlock()

        if didEnable {
            rtStateLock.withLock { $0 = true }
            defaults.set(true, forKey: "EQEnabled")
        }
        defaults.set(profile.mode.rawValue, forKey: "EQMode")
        defaults.set(profile.name, forKey: "EQPresetName")
        let key = (profile.mode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
        if let data = try? JSONEncoder().encode(rebuilt) {
            defaults.set(data, forKey: key)
        }

        persistCurrentScope()
        finalizeAtomicMutation(resetFilterState: modeChanged)
    }

    @discardableResult
    public func createAndSelectCustomProfile(name: String, startFlat: Bool) -> UserEQProfile {
        profileStateLock.lock()
        let mode = _currentMode
        let gains: [Float64] = startFlat
            ? [Float64](repeating: 0.0, count: mode.bandCount)
            : _bands.map { $0.gainDB }
        profileStateLock.unlock()
        let profile = EQProfileStore.shared.createCustomProfile(name: name, mode: mode, gains: gains)
        applyCustomProfile(id: profile.id)
        return profile
    }

    @discardableResult
    public func renameActiveCustomProfile(to newName: String) -> UserEQProfile? {
        profileStateLock.lock()
        let pid = _activeCustomProfileID
        profileStateLock.unlock()
        guard let pid = pid, let updated = EQProfileStore.shared.renameCustomProfile(id: pid, newName: newName) else {
            return nil
        }
        profileStateLock.lock()
        _currentPresetName = updated.name
        profileStateLock.unlock()
        defaults.set(updated.name, forKey: "EQPresetName")
        persistCurrentScope()
        return updated
    }

    public func deleteActiveCustomProfile() {
        profileStateLock.lock()
        let pid = _activeCustomProfileID
        profileStateLock.unlock()
        guard let pid = pid else { return }

        EQProfileStore.shared.deleteCustomProfile(id: pid)
        profileStateLock.lock()
        _activeCustomProfileID = nil
        _currentPresetName = "自定义 (Custom)"
        profileStateLock.unlock()
        defaults.set("自定义 (Custom)", forKey: "EQPresetName")
        persistCurrentScope()
    }

    public func resetCurrentToFlat() {
        profileStateLock.lock()
        _activeCustomProfileID = nil
        let mode = _currentMode
        var updated = _bands
        for i in 0..<updated.count {
            updated[i].gainDB = 0.0
        }
        _bands = updated
        if mode == .thirtyOneBand {
            bands31Cache = updated
        } else {
            bands10Cache = updated
        }
        _currentPresetName = "Flat (原音直通)"
        profileStateLock.unlock()

        let key = (mode == .thirtyOneBand) ? "EQBandsConfig31" : "EQBandsConfig10"
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: key)
        }
        defaults.set("Flat (原音直通)", forKey: "EQPresetName")

        persistCurrentScope()
        finalizeAtomicMutation(resetFilterState: true)
    }

    public func setPerDeviceEQEnabled(_ enabled: Bool) {
        guard enabled != EQProfileStore.shared.isPerDeviceEQEnabled else { return }
        persistCurrentScope()
        EQProfileStore.shared.isPerDeviceEQEnabled = enabled

        if enabled {
            profileStateLock.lock()
            let uid = _activeDeviceUID
            let name = _activeDeviceName
            profileStateLock.unlock()
            if let uid = uid, !uid.isEmpty {
                if var saved = EQProfileStore.shared.deviceState(forUID: uid) {
                    saved.deviceName = name
                    EQProfileStore.shared.saveDeviceState(saved)
                    applyStateSnapshot(saved, notifyUI: true)
                } else {
                    let snap = currentSnapshot(uid: uid, name: name)
                    EQProfileStore.shared.saveDeviceState(snap)
                    DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
                }
            }
        } else {
            if let g = EQProfileStore.shared.globalState() {
                applyStateSnapshot(g, notifyUI: true)
            } else {
                let snap = currentSnapshot(uid: "__global__", name: "全局 EQ")
                EQProfileStore.shared.saveGlobalState(snap)
                DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
            }
        }
    }

    public func copyCurrentEQ(toDeviceUID targetUID: String, targetName: String) {
        profileStateLock.lock()
        let currentUID = _activeDeviceUID
        profileStateLock.unlock()
        guard targetUID != currentUID else { return }
        let snap = currentSnapshot(uid: targetUID, name: targetName)
        EQProfileStore.shared.saveDeviceState(snap)
    }

    public func applySavedDeviceEQ(fromUID sourceUID: String) {
        guard let source = EQProfileStore.shared.deviceState(forUID: sourceUID) else { return }
        profileStateLock.lock()
        let curUID = _activeDeviceUID ?? "__global__"
        let curName = _activeDeviceName
        profileStateLock.unlock()
        var adapted = source
        adapted.deviceUID = curUID
        adapted.deviceName = curName
        adapted.updatedAt = Date()
        applyStateSnapshot(adapted, notifyUI: true)
        persistCurrentScope()
    }

    public func resetDeviceProfile(forUID uid: String) {
        profileStateLock.lock()
        let curUID = _activeDeviceUID
        profileStateLock.unlock()
        if uid == curUID {
            resetCurrentToFlat()
        } else {
            EQProfileStore.shared.removeDeviceState(forUID: uid)
        }
    }

    // MARK: - Device Setup
    public func configureDevices(targetPhysicalName: String? = nil, targetDeviceID: AudioObjectID? = nil) {
        engineQueue.async { [weak self] in
            guard let self = self else { return }

            // 1. Locate BlackHole 2ch (for fallback)
            self.virtualBridgeDeviceID = self.hardware.findDeviceID(byName: "BlackHole 2ch")

            // 2. Locate Physical DAC
            var resolvedDACID: AudioObjectID?
            if let explicitID = targetDeviceID, self.hardware.isOutputDevice(id: explicitID) {
                resolvedDACID = explicitID
            }

            if resolvedDACID == nil {
                let savedName = self.defaults.string(forKey: "PreferredDeviceName")
                let candidateName = targetPhysicalName ?? savedName

                if let name = candidateName, let found = self.hardware.findDeviceID(byName: name) {
                    if self.hardware.isSelectableOutputDevice(id: found) {
                        resolvedDACID = found
                    }
                }
            }

            // Priority 1: Current macOS system default output if selectable
            if resolvedDACID == nil {
                if let curDef = self.hardware.getDefaultOutputDeviceID(), self.hardware.isSelectableOutputDevice(id: curDef) {
                    resolvedDACID = curDef
                }
            }

            // Priority 2: External hardware DAC (USB / Thunderbolt / FireWire)
            if resolvedDACID == nil {
                let all = self.hardware.getAllOutputDevices().filter { dev in
                    dev.id != self.virtualBridgeDeviceID
                }
                if let extDAC = all.first(where: { self.hardware.isExternalHardwareDAC(id: $0.id) }) {
                    resolvedDACID = extDAC.id
                } else if let builtIn = all.first(where: { self.hardware.getDeviceTransportType(id: $0.id) == kAudioDeviceTransportTypeBuiltIn }) {
                    // Priority 3: Built-in speakers
                    resolvedDACID = builtIn.id
                } else if let anyPhysical = all.first(where: { self.hardware.isPhysicalDACOrBuiltIn(id: $0.id) }) {
                    resolvedDACID = anyPhysical.id
                }
            }

            let oldDACID = self.physicalDACDeviceID
            self.physicalDACDeviceID = resolvedDACID

            if let dacID = self.physicalDACDeviceID,
               let dacUID = self.hardware.getDeviceUIDOptional(id: dacID),
               !dacUID.isEmpty {
                let dacName = self.hardware.getDeviceName(id: dacID)
                let prevSampleRate = self.currentSampleRate
                let currentRate = self.hardware.getNominalSampleRate(id: dacID) ?? 44100.0
                if self.hardware.isSelectableOutputDevice(id: dacID) {
                    _ = self.hardware.ensureMaximumPhysicalBitDepth(id: dacID, targetSampleRate: currentRate)
                }
                self.currentSampleRate = currentRate

                self.profileStateLock.lock()
                let prevUID = self._activeDeviceUID
                let deviceChanged = (dacUID != prevUID)
                self.profileStateLock.unlock()

                var didApplySnapshot = false
                if deviceChanged {
                    if prevUID != nil && EQProfileStore.shared.isPerDeviceEQEnabled {
                        self.persistCurrentScope()
                    }
                    self.profileStateLock.lock()
                    self._activeDeviceUID = dacUID
                    self._activeDeviceName = dacName
                    self.profileStateLock.unlock()

                    if EQProfileStore.shared.isPerDeviceEQEnabled {
                        if var saved = EQProfileStore.shared.deviceState(forUID: dacUID) {
                            saved.deviceName = dacName
                            EQProfileStore.shared.saveDeviceState(saved)
                            self.applyStateSnapshot(saved, notifyUI: true, evaluateTap: false)
                            didApplySnapshot = true
                            print("🎛 [EQEngine] Loaded per-device EQ for \"\(dacName)\" [\(saved.shortSummary)]")
                        } else if EQProfileStore.shared.allSavedDeviceStates().isEmpty {
                            let initialSnap = self.currentSnapshot(uid: dacUID, name: dacName)
                            EQProfileStore.shared.saveDeviceState(initialSnap)
                            DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
                        } else {
                            let newState = DeviceEQState.defaultFlat(
                                uid: dacUID,
                                name: dacName,
                                mode: self.currentMode,
                                isEnabled: true
                            )
                            EQProfileStore.shared.saveDeviceState(newState)
                            self.applyStateSnapshot(newState, notifyUI: true, evaluateTap: false)
                            didApplySnapshot = true
                            print("🎛 [EQEngine] Initialized Flat per-device EQ for new device \"\(dacName)\"")
                        }
                    } else {
                        DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
                    }
                }

                if !didApplySnapshot && (deviceChanged || oldDACID != resolvedDACID || abs(currentRate - prevSampleRate) >= 1.0) {
                    self.recalculateFilterCoefficients(resetState: true)
                }
                print("🎛 [EQEngine] Bound to Physical DAC [\(dacID)]: \"\(dacName)\" @ \(Int(currentRate)) Hz")
            }

            if self.isEnabled && !self.shouldBypassTapCompletely() {
                self.rtStateLock.withLock { $0 = true }
                if self.isBridgeRunning && oldDACID != self.physicalDACDeviceID {
                    print("🎛 [EQEngine] Physical DAC changed while running -> Hot-restarting bridge")
                    self.stopBridgeLocked(keepTapAlive: false)
                }
                if !self.isBridgeRunning, let dacID = self.physicalDACDeviceID {
                    let hasActivePlayback = self.hardware.isDeviceRunning(id: dacID)
                        || self.hardware.isAnyExternalProcessRunningAudio(excludingPID: getpid())
                        || (SpectrumAnalyzer.shared.isRunning && SpectrumAnalyzer.shared.visualStyle != .off)
                    if !hasActivePlayback {
                        self.isIdleSleeping = true
                        print("🎛 [EQEngine] 💤 Standby mode (No active audio -> 0.0% CPU / DAC hardware idle, auto-wakes on playback)")
                    } else {
                        self.isIdleSleeping = false
                        self.startBridgeLocked()
                    }
                }
            } else if !self.isEnabled || self.shouldBypassTapCompletely() {
                self.suspendBridgeWithFadeOutLocked()
            }
        }
    }
    
    private func shouldBypassTapCompletely() -> Bool {
        return dsp.isFlatPassthrough && !(SpectrumAnalyzer.shared.isRunning && SpectrumAnalyzer.shared.visualStyle != .off)
    }
    
    public func notifyVisualizerStateChanged() {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            if SpectrumAnalyzer.shared.isRunning && SpectrumAnalyzer.shared.visualStyle != .off {
                self.isIdleSleeping = false
            }
            self.evaluateTapActivationState()
        }
    }
    
    public func handleExternalHardwareRateChange(_ newRate: Float64) {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.isShuttingDown, !self.isTransitioningSampleRate else { return }
            guard newRate > 0, abs(self.currentSampleRate - newRate) >= 1.0 else { return }
            self.currentSampleRate = newRate
            self.recalculateFilterCoefficients(resetState: true)
            // In fallback HAL mode (no Process Tap), resync BlackHole + AudioUnits to match DAC rate
            if self.isBridgeRunning && self.tapID == kAudioObjectUnknown {
                self.stopBridgeLocked(keepTapAlive: false)
                self.startBridgeLocked()
            }
        }
    }
    
    public func wakeFromIdleIfNeeded() {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            if self.isIdleSleeping {
                self.isIdleSleeping = false
                self.silenceFramesCount = 0
                self.isIdleSleepPendingCheck = false
                if self.isEnabled && !self.shouldBypassTapCompletely() && !self.isBridgeRunning {
                    print("🎛 [EQEngine] Audio activity detected -> Waking Process Tap from idle sleep")
                    self.hasActiveAudio = true
                    self.startBridgeLocked()
                }
            }
        }
    }
    
    private func checkAndEnterIdleSleepIfNeeded() {
        guard !isTransitioningSampleRate, isBridgeRunning, isEnabled, !shouldBypassTapCompletely() else {
            isIdleSleepPendingCheck = false
            return
        }
        if hardware.isAnyExternalProcessRunningAudio(excludingPID: getpid()) {
            // An app still has an open audio client outputting silence; wait another 15s window
            silenceFramesCount = 0
            isIdleSleepPendingCheck = false
            return
        }
        isIdleSleeping = true
        isIdleSleepPendingCheck = false
        stopBridgeLocked(keepTapAlive: false)
        print("🎛 [EQEngine] 💤 System audio idle for 15s -> Suspended Process Tap (0.0% CPU / DAC hardware idle)")
    }
    
    // MARK: - Bridge Lifecycle
    public func startBridge(preserveFadeState: Bool = false) {
        runOnEngineQueueSync {
            startBridgeLocked(preserveFadeState: preserveFadeState)
        }
    }
    
    private func startBridgeLocked(preserveFadeState: Bool = false) {
        guard !isShuttingDown, !isBridgeRunning else { return }
        guard let dacID = physicalDACDeviceID else {
            print("⚠️ [EQEngine] Cannot start bridge: missing physical DAC.")
            return
        }
        
        let oldRate = currentSampleRate
        let targetRate = hardware.getNominalSampleRate(id: dacID) ?? currentSampleRate
        currentSampleRate = targetRate
        if abs(targetRate - oldRate) >= 1.0 {
            recalculateFilterCoefficients(resetState: true)
        }
        
        // Priority 1: Native CoreAudio Process Tap (Zero-Dot, Zero-Mic, Pure User-Space)
        if #available(macOS 14.2, *), startProcessTap(dacID: dacID, sampleRate: targetRate, preserveFadeState: preserveFadeState) {
            isBridgeRunning = true
            print("🎛 [EQEngine] 31-Band 64-bit CoreAudio Process Tap ACTIVATED @ \(Int(targetRate)) Hz (Zero Mic · Zero Orange Dot · Direct to DAC [\(dacID)] \"\(hardware.getDeviceName(id: dacID))\")")
            return
        }
        
        // Priority 2: BlackHole HAL Loopback Fallback
        guard let bridgeID = virtualBridgeDeviceID else {
            print("⚠️ [EQEngine] Cannot start bridge fallback: missing BlackHole 2ch.")
            return
        }
        
        if #available(macOS 10.14, *) {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                print("⚠️ [EQEngine] Audio input (TCC Microphone) not authorized yet. Deferring fallback bridge.")
                return
            }
        }
        
        _ = hardware.setNominalSampleRate(id: bridgeID, sampleRate: targetRate)
        guard setupAudioUnits(bridgeID: bridgeID, dacID: dacID, sampleRate: targetRate) else {
            print("❌ [EQEngine] Failed to setup HAL AudioUnits fallback.")
            return
        }
        
        guard hardware.setDefaultOutputDevice(id: bridgeID) else {
            stopBridgeLocked()
            return
        }
        ringBuffer.reset()
        if !preserveFadeState {
            dsp.setActive()
        }
        
        var startOK = true
        if let inUnit = inputUnit {
            if AudioOutputUnitStart(inUnit) != noErr { startOK = false }
        }
        if startOK, let outUnit = outputUnit {
            if AudioOutputUnitStart(outUnit) != noErr { startOK = false }
        }
        guard startOK else {
            print("❌ [EQEngine] AudioOutputUnitStart failed; rolling back HAL fallback.")
            if let inUnit = inputUnit {
                AudioOutputUnitStop(inUnit)
                AudioUnitUninitialize(inUnit)
                AudioComponentInstanceDispose(inUnit)
                inputUnit = nil
            }
            if let outUnit = outputUnit {
                AudioOutputUnitStop(outUnit)
                AudioUnitUninitialize(outUnit)
                AudioComponentInstanceDispose(outUnit)
                outputUnit = nil
            }
            if hardware.getDefaultOutputDeviceID() == bridgeID {
                _ = hardware.setDefaultOutputDevice(id: dacID)
            }
            return
        }
        
        isBridgeRunning = true
        startRTTelemetryTimerIfNeeded()
        print("🎛 [EQEngine] Fallback HAL Bridge ACTIVATED @ \(Int(targetRate)) Hz")
    }
    
    public func stopBridge(keepTapAlive: Bool = false) {
        runOnEngineQueueSync {
            stopBridgeLocked(keepTapAlive: keepTapAlive)
        }
    }

    /// Idempotent shutdown called during app termination: blocks any tap/bridge restart and restores physical DAC.
    public func shutdown() {
        isShuttingDown = true
        runOnEngineQueueSync {
            rtTelemetryTimer?.cancel()
            rtTelemetryTimer = nil
            stopBridgeLocked(keepTapAlive: false)
            if let bridgeID = virtualBridgeDeviceID,
               hardware.getDefaultOutputDeviceID() == bridgeID,
               let dacID = physicalDACDeviceID {
                _ = hardware.setDefaultOutputDevice(id: dacID)
                print("🔊 [EQEngine] Shutdown restored physical DAC [\(dacID)] as macOS Default Output.")
            }
        }
    }
    
    private func stopBridgeLocked(keepTapAlive: Bool = false) {
        let hasAudioUnits = (inputUnit != nil || outputUnit != nil)
        guard isBridgeRunning || hasAudioUnits || (!keepTapAlive && tapID != kAudioObjectUnknown) else { return }
        isBridgeRunning = false
        rtTelemetryTimer?.cancel()
        rtTelemetryTimer = nil
        
        if #available(macOS 14.2, *) {
            stopProcessTap(keepTapAlive: keepTapAlive)
        }
        
        if let inUnit = inputUnit {
            AudioOutputUnitStop(inUnit)
            AudioUnitUninitialize(inUnit)
            AudioComponentInstanceDispose(inUnit)
            inputUnit = nil
        }
        if let outUnit = outputUnit {
            AudioOutputUnitStop(outUnit)
            AudioUnitUninitialize(outUnit)
            AudioComponentInstanceDispose(outUnit)
            outputUnit = nil
        }
        
        // Never touch system default output device in Process Tap mode (only restore if BlackHole fallback was active)
        if !keepTapAlive,
           let bridgeID = virtualBridgeDeviceID,
           hardware.getDefaultOutputDeviceID() == bridgeID,
           let dacID = physicalDACDeviceID {
            _ = hardware.setDefaultOutputDevice(id: dacID)
            print("🔊 [EQEngine] Restored physical DAC [\(dacID)] as macOS Default Output.")
        }
    }
    
    // MARK: - Native CoreAudio Process Tap Implementation (Zero-Dot, Zero-Mic)
    @available(macOS 14.2, *)
    private func createSystemProcessTap() -> (tapID: AudioObjectID, uuid: UUID)? {
        var selfProcessObjID: AudioObjectID = kAudioObjectUnknown
        var pid = getpid()
        var propSize = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let pidStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &propSize,
            &selfProcessObjID
        )
        guard pidStatus == noErr, selfProcessObjID != kAudioObjectUnknown else {
            print("⚠️ [EQEngine] Failed to resolve self AudioObjectID for process tap (status=\(pidStatus))")
            return nil
        }
        
        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: [selfProcessObjID])
        tapDesc.name = "YuriEQ 31-Band Tap"
        let newUUID = UUID()
        tapDesc.uuid = newUUID
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .muted
        
        var newTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
        guard tapStatus == noErr else {
            print("⚠️ [EQEngine] AudioHardwareCreateProcessTap failed with status \(tapStatus)")
            return nil
        }
        return (newTapID, newUUID)
    }
    
    @available(macOS 14.2, *)
    private func startProcessTap(dacID: AudioObjectID, sampleRate: Float64, preserveFadeState: Bool) -> Bool {
        // 1. Reuse existing .muted Process Tap if preserved across sample rate transition (prevents unmuted audio leak pops!)
        var reusedExistingTap = false
        if self.tapID != kAudioObjectUnknown, let existingUUID = self.tapUUID {
            reusedExistingTap = true
            _ = existingUUID
        } else {
            guard let created = createSystemProcessTap() else { return false }
            self.tapID = created.tapID
            self.tapUUID = created.uuid
        }
        
        guard let activeTapUUID = self.tapUUID else { return false }
        
        // 2. Get DAC UID (fail cleanly if device vanished instead of using synthetic UID)
        guard let dacUID = hardware.getDeviceUIDOptional(id: dacID), !dacUID.isEmpty else {
            AudioHardwareDestroyProcessTap(self.tapID)
            self.tapID = kAudioObjectUnknown
            self.tapUUID = nil
            return false
        }
        
        // 3. Create Private Aggregate Device
        func createAggregate(tapUUID: UUID) -> AudioObjectID {
            let aggDesc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "YuriEQ 31-Band Aggregate",
                kAudioAggregateDeviceUIDKey: "com.antigravity.yurieq.tap.agg.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: dacUID,
                kAudioAggregateDeviceClockDeviceKey: dacUID,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: dacUID]
                ],
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapUIDKey: tapUUID.uuidString,
                        kAudioSubTapDriftCompensationKey: false
                    ]
                ]
            ]
            var newAggID: AudioObjectID = kAudioObjectUnknown
            let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
            if aggStatus != noErr {
                print("⚠️ [EQEngine] AudioHardwareCreateAggregateDevice failed with status \(aggStatus)")
                return kAudioObjectUnknown
            }
            return newAggID
        }
        
        var newAggID = createAggregate(tapUUID: activeTapUUID)
        if newAggID == kAudioObjectUnknown && reusedExistingTap {
            // Fallback: create a fresh .muted tap BEFORE destroying the old one so mute overlap is unbroken
            let oldTap = self.tapID
            if let fresh = createSystemProcessTap() {
                self.tapID = fresh.tapID
                self.tapUUID = fresh.uuid
                AudioHardwareDestroyProcessTap(oldTap)
                newAggID = createAggregate(tapUUID: fresh.uuid)
            }
        }
        guard newAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(self.tapID)
            self.tapID = kAudioObjectUnknown
            self.tapUUID = nil
            return false
        }
        self.tapAggregateID = newAggID
        
        // 4. Only restore default output if BlackHole fallback was lingering as default
        if let bridgeID = virtualBridgeDeviceID, hardware.getDefaultOutputDeviceID() == bridgeID {
            _ = hardware.setDefaultOutputDevice(id: dacID)
        }
        
        // 5. Setup IOProc (Pure C callback avoids Dispatch block HALB_Mutex inversion)
        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(
            newAggID,
            tapAudioIOProc,
            Unmanaged.passUnretained(self).toOpaque(),
            &newProcID
        )
        guard procStatus == noErr, let validProcID = newProcID else {
            AudioHardwareDestroyAggregateDevice(newAggID)
            self.tapAggregateID = kAudioObjectUnknown
            self.tapIOProcID = nil
            AudioHardwareDestroyProcessTap(self.tapID)
            self.tapID = kAudioObjectUnknown
            self.tapUUID = nil
            return false
        }
        self.tapIOProcID = validProcID

        // Arm pre-roll fade-in BEFORE starting AudioDeviceStart so early IO callbacks never pop at 100% gain
        if !preserveFadeState {
            self.dsp.beginPreRollFadeIn(silentFrames: 0, fadeInFrames: max(128, Int(sampleRate * 0.015)))
        }
        
        var startStatus = AudioDeviceStart(newAggID, validProcID)
        if startStatus != noErr {
            for _ in 0..<5 {
                usleep(50_000)
                startStatus = AudioDeviceStart(newAggID, validProcID)
                if startStatus == noErr { break }
            }
        }
        guard startStatus == noErr else {
            print("⚠️ [EQEngine] AudioDeviceStart failed with status \(startStatus)")
            AudioDeviceDestroyIOProcID(newAggID, validProcID)
            AudioHardwareDestroyAggregateDevice(newAggID)
            self.tapAggregateID = kAudioObjectUnknown
            self.tapIOProcID = nil
            AudioHardwareDestroyProcessTap(self.tapID)
            self.tapID = kAudioObjectUnknown
            self.tapUUID = nil
            return false
        }
        
        self.isTapRunning = true
        startRTTelemetryTimerIfNeeded()
        return true
    }

    private func startRTTelemetryTimerIfNeeded() {
        guard rtTelemetryTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: engineQueue)
        timer.schedule(deadline: .now() + .milliseconds(150), repeating: .milliseconds(150))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let active = self.hasActiveAudio
            if active != self.rtPublishedAudioActive {
                self.rtPublishedAudioActive = active
                self.onAudioActiveChanged?(active)
            }
            if self.isIdleSleepPendingCheck {
                self.checkAndEnterIdleSleepIfNeeded()
            }
        }
        timer.resume()
        rtTelemetryTimer = timer
    }
    
    @inline(__always)
    static func containsAudio(_ stereo: UnsafePointer<Float>, frames: Int) -> Bool {
        guard frames > 0 else { return false }
        var peak: Float = 0
        vDSP_maxmgv(stereo, 1, &peak, vDSP_Length(frames * 2))
        return peak > 1e-5
    }

    // Called by exactly one producer: either the Process Tap or the HAL input unit.
    @discardableResult
    private func observeAudio(_ stereo: UnsafePointer<Float>, frames: Int) -> Bool {
        let audible = Self.containsAudio(stereo, frames: frames)
        if let lockedSR = runtimeLock.withLockIfAvailable({ _currentSampleRate }) {
            _rtSampleRateCached = lockedSR
        }
        let sr = _rtSampleRateCached
        let state = rtSignalLock.withLockIfAvailable { sig -> (Bool, Bool) in
            let previous = sig.hasActiveAudio
            if audible {
                sig.silenceFramesCount = 0
                sig.isIdleSleepPendingCheck = false
                sig.hasActiveAudio = true
            } else {
                sig.silenceFramesCount += frames
                if sig.silenceFramesCount > Int(sr * 2) { sig.hasActiveAudio = false }
                if sig.silenceFramesCount > Int(sr * 15) { sig.isIdleSleepPendingCheck = true }
            }
            return (previous, sig.hasActiveAudio)
        }
        let wasActive = state?.0 ?? _rtHasActiveAudioCached
        _rtHasActiveAudioCached = state?.1 ?? (audible || wasActive)
        return audible || wasActive
    }

    fileprivate func handleTapAudio(inInput: UnsafePointer<AudioBufferList>, outOutput: UnsafeMutablePointer<AudioBufferList>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
        let outList = UnsafeMutableAudioBufferListPointer(outOutput)
        guard inList.count > 0, outList.count > 0 else { return }
        let floatSize = MemoryLayout<Float32>.size

        let inFrames: Int
        if inList.count == 1 {
            let inCh = max(1, Int(inList[0].mNumberChannels))
            guard inList[0].mData != nil else { return }
            inFrames = Int(inList[0].mDataByteSize) / (inCh * floatSize)
        } else {
            guard inList[0].mData != nil else { return }
            var minF = Int(inList[0].mDataByteSize) / (max(1, Int(inList[0].mNumberChannels)) * floatSize)
            for b in 1..<inList.count {
                guard inList[b].mData != nil else { return }
                let bf = Int(inList[b].mDataByteSize) / (max(1, Int(inList[b].mNumberChannels)) * floatSize)
                if bf < minF { minF = bf }
            }
            inFrames = minF
        }

        let outFrames: Int
        if outList.count == 1 {
            let outCh = max(1, Int(outList[0].mNumberChannels))
            guard outList[0].mData != nil else { return }
            outFrames = Int(outList[0].mDataByteSize) / (outCh * floatSize)
        } else {
            guard outList[0].mData != nil else { return }
            var minF = Int(outList[0].mDataByteSize) / (max(1, Int(outList[0].mNumberChannels)) * floatSize)
            for b in 1..<outList.count {
                guard outList[b].mData != nil else { return }
                let bf = Int(outList[b].mDataByteSize) / (max(1, Int(outList[b].mNumberChannels)) * floatSize)
                if bf < minF { minF = bf }
            }
            outFrames = minF
        }

        let totalFrames = min(inFrames, outFrames)
        guard totalFrames > 0 else {
            for b in 0..<outList.count {
                if let ptr = outList[b].mData, outList[b].mDataByteSize > 0 {
                    ptr.initializeMemory(as: UInt8.self, repeating: 0, count: Int(outList[b].mDataByteSize))
                }
            }
            return
        }

        if outList.count == 1, let outData = outList[0].mData {
            let outCh = max(1, Int(outList[0].mNumberChannels))
            let usedBytes = totalFrames * outCh * floatSize
            let outBytes = Int(outList[0].mDataByteSize)
            if outBytes > usedBytes {
                outData.advanced(by: usedBytes).initializeMemory(as: UInt8.self, repeating: 0, count: outBytes - usedBytes)
            }
        } else {
            for b in 0..<outList.count {
                if let ptr = outList[b].mData {
                    let outCh = max(1, Int(outList[b].mNumberChannels))
                    let usedBytes = totalFrames * outCh * floatSize
                    let outBytes = Int(outList[b].mDataByteSize)
                    if outBytes > usedBytes {
                        ptr.advanced(by: usedBytes).initializeMemory(as: UInt8.self, repeating: 0, count: outBytes - usedBytes)
                    }
                }
            }
        }

        var processedOffset = 0
        var lastPeak: Float = 0

        while processedOffset < totalFrames {
            let chunk = min(totalFrames - processedOffset, Int(maxSliceFrames))

            if inList.count == 1, let inData = inList[0].mData {
                let inCh = max(1, Int(inList[0].mNumberChannels))
                let inPtr = inData.assumingMemoryBound(to: Float32.self)
                if inCh == 2 {
                    tapScratch.update(from: inPtr.advanced(by: processedOffset * 2), count: chunk * 2)
                } else if inCh == 1 {
                    for f in 0..<chunk {
                        let s = inPtr[processedOffset + f]
                        tapScratch[f * 2] = s
                        tapScratch[f * 2 + 1] = s
                    }
                } else {
                    for f in 0..<chunk {
                        let base = (processedOffset + f) * inCh
                        tapScratch[f * 2] = inPtr[base]
                        tapScratch[f * 2 + 1] = inPtr[base + 1]
                    }
                }
            } else {
                let inLPtr = inList[0].mData!.assumingMemoryBound(to: Float32.self)
                let inRPtr = (inList.count >= 2 ? inList[1].mData! : inList[0].mData!).assumingMemoryBound(to: Float32.self)
                for f in 0..<chunk {
                    let srcIdx = processedOffset + f
                    tapScratch[f * 2] = inLPtr[srcIdx]
                    tapScratch[f * 2 + 1] = inRPtr[srcIdx]
                }
            }

            if observeAudio(tapScratch, frames: chunk) || dsp.isFadingOrMuted {
                dsp.process(interleavedInOut: tapScratch, frames: chunk, isBypassed: !isEnabledForRT)
                SpectrumAnalyzer.shared.pushAudio(interleavedBuffer: tapScratch, frames: chunk, channels: 2)
            }

            if outList.count == 1, let outData = outList[0].mData {
                let outCh = max(1, Int(outList[0].mNumberChannels))
                let outPtr = outData.assumingMemoryBound(to: Float32.self)
                if outCh == 2 {
                    outPtr.advanced(by: processedOffset * 2).update(from: tapScratch, count: chunk * 2)
                } else if outCh == 1 {
                    for f in 0..<chunk {
                        outPtr[processedOffset + f] = (tapScratch[f * 2] + tapScratch[f * 2 + 1]) * 0.5
                    }
                } else {
                    for f in 0..<chunk {
                        let base = (processedOffset + f) * outCh
                        outPtr[base] = tapScratch[f * 2]
                        outPtr[base + 1] = tapScratch[f * 2 + 1]
                        for c in 2..<outCh {
                            outPtr[base + c] = 0.0
                        }
                    }
                }
            } else {
                let outLPtr = outList[0].mData!.assumingMemoryBound(to: Float32.self)
                for f in 0..<chunk {
                    outLPtr[processedOffset + f] = tapScratch[f * 2]
                }
                if outList.count >= 2, let rData = outList[1].mData {
                    let outRPtr = rData.assumingMemoryBound(to: Float32.self)
                    for f in 0..<chunk {
                        outRPtr[processedOffset + f] = tapScratch[f * 2 + 1]
                    }
                }
                for b in 2..<outList.count {
                    if let extraData = outList[b].mData {
                        let extraPtr = extraData.assumingMemoryBound(to: Float32.self)
                        extraPtr.advanced(by: processedOffset).initialize(repeating: 0.0, count: chunk)
                    }
                }
            }

            if chunk > 0 {
                lastPeak = max(lastPeak, abs(tapScratch[0]), abs(tapScratch[1]))
            }
            processedOffset += chunk
        }

        totalOutputCalls += 1
        lastOutputPeak = lastPeak
        lastInputPeak = lastPeak
    }
    
    @available(macOS 14.2, *)
    private func stopProcessTap(keepTapAlive: Bool = false) {
        if isTapRunning {
            isTapRunning = false
            if tapAggregateID != kAudioObjectUnknown, let procID = tapIOProcID {
                AudioDeviceStop(tapAggregateID, procID)
                AudioDeviceDestroyIOProcID(tapAggregateID, procID)
                tapIOProcID = nil
            }
            if tapAggregateID != kAudioObjectUnknown {
                AudioHardwareDestroyAggregateDevice(tapAggregateID)
                tapAggregateID = kAudioObjectUnknown
            }
        }
        if !keepTapAlive && tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
            tapUUID = nil
        }
    }
    
    private func suspendBridgeWithFadeOutLocked() {
        if isBridgeRunning {
            dsp.beginFadeOut(frames: max(256, Int(currentSampleRate * 0.020)))
            let deadline = Date().addingTimeInterval(0.06)
            while !dsp.isMutedOrFadeOutComplete && Date() < deadline {
                usleep(4_000)
            }
            dsp.setMuted()
            stopBridgeLocked(keepTapAlive: false)
            rtStateLock.withLock { $0 = self.isEnabled }
            print("🎛 [EQEngine] Tap suspended (Bypass/Flat & Visualizer closed -> 0.0% CPU passthrough)")
        } else {
            rtStateLock.withLock { $0 = self.isEnabled }
        }
    }

    private func evaluateTapActivationState() {
        guard !isShuttingDown else { return }
        if !isEnabled || shouldBypassTapCompletely() {
            suspendBridgeWithFadeOutLocked()
        } else if !isIdleSleeping {
            rtStateLock.withLock { $0 = true }
            if !isBridgeRunning {
                hasActiveAudio = true
                silenceFramesCount = 0
                isIdleSleepPendingCheck = false
                startBridgeLocked()
            }
        }
    }
    
    // MARK: - 5-Phase Pop-Free Sample Rate Transition
    public func transitionSampleRate(to requestedRate: Float64) {
        pendingRateLock.withLock { $0 = requestedRate }
        
        engineQueue.async { [weak self] in
            guard let self = self, !self.isShuttingDown else { return }
            let dequeuedRate = self.pendingRateLock.withLock { state -> Float64? in
                let r = state
                state = nil
                return r
            }
            
            guard let targetRate = dequeuedRate else { return }
            guard let dacID = self.physicalDACDeviceID ?? AutoRateDaemon.shared.targetDeviceID else { return }
            
            let curDAC = self.hardware.getNominalSampleRate(id: dacID) ?? 0
            if abs(curDAC - targetRate) < 1.0 {
                if self.hardware.isSelectableOutputDevice(id: dacID) {
                    _ = self.hardware.ensureMaximumPhysicalBitDepth(id: dacID, targetSampleRate: targetRate)
                }
                if abs(self.currentSampleRate - targetRate) >= 1.0 {
                    self.currentSampleRate = targetRate
                    self.recalculateFilterCoefficients(resetState: false)
                    DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
                }
                return
            }
            
            self.isTransitioningSampleRate = true
            defer { self.isTransitioningSampleRate = false }
            self.silenceFramesCount = 0
            self.isIdleSleepPendingCheck = false
            
            if !self.isEnabled || !self.isBridgeRunning {
                guard self.hardware.setNominalSampleRate(id: dacID, sampleRate: targetRate) else { return }
                if let bridgeID = self.virtualBridgeDeviceID {
                    _ = self.hardware.setNominalSampleRate(id: bridgeID, sampleRate: targetRate)
                }
                guard let actualRate = self.hardware.getNominalSampleRate(id: dacID) else { return }
                self.currentSampleRate = actualRate
                self.recalculateFilterCoefficients(resetState: true)
                DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
                return
            }
            
            print("🎛⚡️ [EQEngine] Transitioning pop-free to \(Int(targetRate)) Hz...")
            
            // Phase 1: Synchronized 18ms Raised-Cosine Fade-Out (wait for IO thread to zero DMA buffers)
            let fadeOutFrames = max(512, Int(self.currentSampleRate * 0.018))
            self.dsp.beginFadeOut(frames: fadeOutFrames)
            let fadeDeadline = Date().addingTimeInterval(0.050)
            while !self.dsp.isMutedOrFadeOutComplete && Date() < fadeDeadline {
                usleep(4_000)
            }
            usleep(8_000) // Allow final zeroed audio slice to clock out to USB DAC
            self.dsp.setMuted()
            
            // Phase 2: Cleanly tear down Aggregate/IOProc AND stale-rate Process Tap so no orphaned .muted tap stalls Music.app
            self.stopBridgeLocked(keepTapAlive: false)
            usleep(15_000) // Allow coreaudiod teardown to settle before switching hardware clock
            
            // Phase 3: Switch Physical DAC Hardware Clock & Wait for USB PLL Stabilization
            let accepted = self.hardware.setNominalSampleRate(id: dacID, sampleRate: targetRate)
            
            let clockDeadline = Date().addingTimeInterval(0.45)
            var actualRate = self.hardware.getNominalSampleRate(id: dacID) ?? self.currentSampleRate
            while accepted && Date() < clockDeadline {
                let r = self.hardware.getNominalSampleRate(id: dacID) ?? 0
                if abs(r - targetRate) < 1.0 {
                    actualRate = r
                    break
                }
                usleep(5_000)
            }
            actualRate = self.hardware.getNominalSampleRate(id: dacID) ?? actualRate
            if let bridgeID = self.virtualBridgeDeviceID {
                _ = self.hardware.setNominalSampleRate(id: bridgeID, sampleRate: actualRate)
            }
            usleep(45_000) // 45ms USB DAC XMOS PLL stabilization buffer
            
            // Phase 4: Recalculate 64-bit Biquad coefficients & Arm 20ms Zero Pre-Roll + 25ms Fade-In
            self.currentSampleRate = actualRate
            self.recalculateFilterCoefficients(resetState: true)
            self.dsp.beginPreRollFadeIn(
                silentFrames: Int(actualRate * 0.020),
                fadeInFrames: Int(actualRate * 0.025)
            )
            
            // Phase 5: Re-create Process Tap & Aggregate IOProc at the new sample rate (with 1 retry if DAC still relocking)
            self.startBridgeLocked(preserveFadeState: true)
            if !self.isBridgeRunning {
                usleep(120_000)
                self.startBridgeLocked(preserveFadeState: true)
            }
            DispatchQueue.main.async { [weak self] in self?.onEQStateChanged?() }
            print("🎛⚡️ [EQEngine] Transition complete @ \(Int(actualRate)) Hz.")
        }
    }
    
    public func recalculateFilterCoefficients(resetState: Bool = false) {
        profileStateLock.lock()
        let snapshotBands = _bands
        let snapshotMode = _currentMode
        profileStateLock.unlock()
        let sr = currentSampleRate
        dsp.updateCoefficients(
            bands: snapshotBands,
            sampleRate: sr,
            autoPreamp: isAutoPreampEnabled,
            resetState: resetState
        )
        SpectrumAnalyzer.shared.updateConfiguration(mode: snapshotMode, sampleRate: sr)
    }
    
    // MARK: - AudioUnit Fallback Helpers
    private func setupAudioUnits(bridgeID: AudioObjectID, dacID: AudioObjectID, sampleRate: Float64) -> Bool {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let comp = AudioComponentFindNext(nil, &desc) else { return false }
        
        var inUnit: AudioUnit?
        guard AudioComponentInstanceNew(comp, &inUnit) == noErr, let inputAU = inUnit else { return false }
        
        var enableIO: UInt32 = 1
        var disableIO: UInt32 = 0
        var bridgeDevID = bridgeID
        var streamFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var inCallback = AURenderCallbackStruct(
            inputProc: inputRenderProc,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        var maxFrames: UInt32 = maxSliceFrames
        guard AudioUnitSetProperty(inputAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enableIO, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitSetProperty(inputAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disableIO, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitSetProperty(inputAU, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &bridgeDevID, UInt32(MemoryLayout<AudioObjectID>.size)) == noErr,
              AudioUnitSetProperty(inputAU, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &streamFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr,
              AudioUnitSetProperty(inputAU, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &inCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
              AudioUnitSetProperty(inputAU, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitInitialize(inputAU) == noErr else {
            AudioComponentInstanceDispose(inputAU)
            return false
        }
        self.inputUnit = inputAU
        
        var outUnit: AudioUnit?
        guard AudioComponentInstanceNew(comp, &outUnit) == noErr, let outputAU = outUnit else {
            AudioUnitUninitialize(inputAU)
            AudioComponentInstanceDispose(inputAU)
            self.inputUnit = nil
            return false
        }
        
        var targetDACID = dacID
        var outCallback = AURenderCallbackStruct(
            inputProc: outputRenderProc,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        guard AudioUnitSetProperty(outputAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &enableIO, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitSetProperty(outputAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &disableIO, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitSetProperty(outputAU, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &targetDACID, UInt32(MemoryLayout<AudioObjectID>.size)) == noErr,
              AudioUnitSetProperty(outputAU, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &streamFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr,
              AudioUnitSetProperty(outputAU, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &outCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
              AudioUnitSetProperty(outputAU, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitInitialize(outputAU) == noErr else {
            AudioComponentInstanceDispose(outputAU)
            AudioUnitUninitialize(inputAU)
            AudioComponentInstanceDispose(inputAU)
            self.inputUnit = nil
            return false
        }
        self.outputUnit = outputAU
        
        return true
    }
    
    public func handleInputAudio(
        actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timeStamp: UnsafePointer<AudioTimeStamp>,
        busNumber: UInt32,
        numberFrames: UInt32
    ) -> OSStatus {
        guard let inUnit = inputUnit, numberFrames > 0, numberFrames <= maxSliceFrames else { return noErr }
        
        let buffer = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: numberFrames * 8,
            mData: inputScratch
        )
        var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: buffer
        )
        
        let status = AudioUnitRender(
            inUnit,
            actionFlags,
            timeStamp,
            busNumber,
            numberFrames,
            &bufferList
        )
        lastInputStatus = status
        totalInputCalls += 1
        
        guard status == noErr, let mData = bufferList.mBuffers.mData else {
            return status
        }
        
        let floatPtr = mData.assumingMemoryBound(to: Float32.self)
        if numberFrames > 0 {
            lastInputPeak = abs(floatPtr[0])
        }
        
        observeAudio(floatPtr, frames: Int(numberFrames))
        _ = ringBuffer.write(interleaved: floatPtr, frames: Int(numberFrames))
        return noErr
    }
    
    public func handleOutputAudio(
        actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timeStamp: UnsafePointer<AudioTimeStamp>,
        busNumber: UInt32,
        numberFrames: UInt32,
        ioData: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        let outList = UnsafeMutableAudioBufferListPointer(ioData)
        guard outList.count > 0 else { return noErr }
        let frames = Int(numberFrames)
        guard frames > 0, frames <= Int(maxSliceFrames) else { return noErr }
        let floatSize = MemoryLayout<Float32>.size

        if outList.count == 1,
           outList[0].mNumberChannels == 2,
           Int(outList[0].mDataByteSize) >= frames * 2 * floatSize,
           let outBuf = outList[0].mData {
            let outFloat = outBuf.assumingMemoryBound(to: Float32.self)
            _ = ringBuffer.read(interleavedOut: outFloat, frames: frames)
            dsp.process(interleavedInOut: outFloat, frames: frames, isBypassed: !isEnabledForRT)
            SpectrumAnalyzer.shared.pushAudio(interleavedBuffer: outFloat, frames: frames, channels: 2)
            totalOutputCalls += 1
            lastOutputPeak = abs(outFloat[0])
            return noErr
        } else if outList.count >= 2,
                  let lBuf = outList[0].mData, Int(outList[0].mDataByteSize) >= frames * floatSize,
                  let rBuf = outList[1].mData, Int(outList[1].mDataByteSize) >= frames * floatSize {
            _ = ringBuffer.read(interleavedOut: tapScratch, frames: frames)
            dsp.process(interleavedInOut: tapScratch, frames: frames, isBypassed: !isEnabledForRT)
            SpectrumAnalyzer.shared.pushAudio(interleavedBuffer: tapScratch, frames: frames, channels: 2)
            let lPtr = lBuf.assumingMemoryBound(to: Float32.self)
            let rPtr = rBuf.assumingMemoryBound(to: Float32.self)
            for f in 0..<frames {
                lPtr[f] = tapScratch[f * 2]
                rPtr[f] = tapScratch[f * 2 + 1]
            }
            totalOutputCalls += 1
            lastOutputPeak = abs(tapScratch[0])
            return noErr
        }
        return noErr
    }
}
