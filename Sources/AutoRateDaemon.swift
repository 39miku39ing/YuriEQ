import AppKit
import CoreAudio
import Foundation

public final class AutoRateDaemon: @unchecked Sendable {
    public static let shared = AutoRateDaemon()
    
    private let defaults = UserDefaults.standard
    private let kAutoSwitchingKey = "AutoSwitchingEnabled"
    private let kPreferredDeviceKey = "PreferredDeviceName"
    private let stateLock = NSLock()
    
    private var _isAutoSwitchingEnabled: Bool
    public var isAutoSwitchingEnabled: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isAutoSwitchingEnabled
        }
        set {
            stateLock.lock()
            let wasEnabled = _isAutoSwitchingEnabled
            _isAutoSwitchingEnabled = newValue
            defaults.set(newValue, forKey: kAutoSwitchingKey)
            stateLock.unlock()
            if !newValue {
                // Drop any debounced auto switch so it cannot overwrite a manual rate
                RateArbiter.shared.cancelPending()
            } else if !wasEnabled {
                queue.async {
                    guard self.isRunning, self.isAutoSwitchingEnabled else { return }
                    self.submitAudioRequest(nil)
                }
            }
            print("[Daemon] Auto-switching is now \(newValue ? "ENABLED" : "DISABLED")")
        }
    }
    
    private var _preferredDeviceName: String?
    public var preferredDeviceName: String? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _preferredDeviceName
        }
        set {
            stateLock.lock()
            _preferredDeviceName = newValue
            if let name = newValue {
                defaults.set(name, forKey: kPreferredDeviceKey)
            } else {
                defaults.removeObject(forKey: kPreferredDeviceKey)
            }
            stateLock.unlock()
        }
    }
    private var _targetDeviceID: AudioObjectID? = nil
    public private(set) var targetDeviceID: AudioObjectID? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _targetDeviceID
        }
        set {
            stateLock.lock()
            _targetDeviceID = newValue
            stateLock.unlock()
        }
    }
    /// Last authoritative Apple Music format, stashed on pause so resume restores it instead of a 44.1k placeholder
    private var pausedLiveLogRequest: AudioStreamRequest?
    /// Time of the most recent Apple Music new-track notification (used to tell stale vs fresh LiveLogStream)
    private var lastMusicNewTrackTime: Date = .distantPast
    /// Next-track format detected early while Apple Music is pre-buffering mid-song (held until real track change)
    private var pendingNextTrackFormat: (format: DetectedAudioFormat, receivedAt: Date)?
    /// Token already committed for the currently playing Apple Music track
    private var activeCommittedLogToken: String?
    
    private let hardware = CoreAudioHardware.shared
    private let arbiter = RateArbiter.shared
    private let mediaMonitor = MediaNotificationMonitor.shared
    private let logMonitor = LogStreamMonitor.shared
    private let processMonitor = ProcessAudioMonitor.shared
    private let neteaseSniffer = NeteaseSniffer.shared
    
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var isRunning = false
    private var lastMusicPauseTime: Date = .distantPast
    private var cooldownCheck: DispatchWorkItem?
    private let musicCooldown: TimeInterval = 15
    private let queue = DispatchQueue(label: "com.antigravity.yurieq.daemon", qos: .userInitiated)
    
    private init() {
        if defaults.object(forKey: kAutoSwitchingKey) == nil {
            self._isAutoSwitchingEnabled = true
        } else {
            self._isAutoSwitchingEnabled = defaults.bool(forKey: kAutoSwitchingKey)
        }
        self._preferredDeviceName = defaults.string(forKey: kPreferredDeviceKey)
    }
    
    public func start(targetName: String? = nil) {
        queue.sync {
            guard !isRunning else { return }
            isRunning = true
            if let target = targetName {
                self.preferredDeviceName = target
            }
            
            print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
            print("🎵 YuriEQ - macOS 64-bit Master Equalizer & Dynamic Sample Rate Daemon")
            print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
            
            setupListeners()
            setupTargetDevice()
            EQBridgeEngine.shared.configureDevices(targetPhysicalName: preferredDeviceName)
            
            mediaMonitor.start()
            logMonitor.start()
            neteaseSniffer.start()
            
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(self.handleSystemWillSleep),
                name: NSWorkspace.willSleepNotification,
                object: nil
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(self.handleSystemDidWake),
                name: NSWorkspace.didWakeNotification,
                object: nil
            )
            
            print("[Daemon] All monitors activated. Running low-power event loop...")
        }
    }
    
    @objc private func handleSystemWillSleep() {
        print("[Daemon] System will sleep. Stopping audio bridge...")
        EQBridgeEngine.shared.stopBridge()
    }
    
    @objc private func handleSystemDidWake() {
        print("[Daemon] System did wake. Re-configuring audio devices in 1.5s...")
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.setupTargetDevice()
            EQBridgeEngine.shared.configureDevices(targetPhysicalName: self.preferredDeviceName)
        }
    }
    
    public func selectDevice(name: String) {
        queue.async {
            self.preferredDeviceName = name
            self.setupTargetDevice()
        }
    }

    public func switchOutputDevice(id: AudioObjectID, followSystemDefault: Bool = true) {
        queue.async {
            guard self.hardware.isSelectableOutputDevice(id: id),
                  self.hardware.setDefaultOutputDevice(id: id) else {
                print("[Daemon] Failed to select output device \(id)")
                return
            }
            if followSystemDefault {
                self.preferredDeviceName = nil
            }
            self.setupTargetDevice()
            if let resolved = self.targetDeviceID {
                EQBridgeEngine.shared.configureDevices(targetDeviceID: resolved)
            }
        }
    }
    
    public func applyManualSampleRate(_ targetRate: Float64, deviceFilter: String? = nil) {
        queue.async {
            if let filter = deviceFilter, !filter.isEmpty {
                let devs = self.hardware.getAllOutputDevices()
                if let matched = devs.first(where: { $0.name.localizedCaseInsensitiveContains(filter) }),
                   self.targetDeviceID != matched.id {
                    self.preferredDeviceName = matched.name
                    self.setupTargetDevice()
                    EQBridgeEngine.shared.configureDevices(targetPhysicalName: matched.name)
                }
            }
            guard let devID = self.targetDeviceID else { return }
            if self.isAutoSwitchingEnabled { self.isAutoSwitchingEnabled = false }
            self.applyHardwareSampleRate(deviceID: devID, targetRate: targetRate, reason: "Manual")
        }
    }
    
    public func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            cooldownCheck?.cancel()
            cooldownCheck = nil
            
            if EQBridgeEngine.shared.isEnabled {
                EQBridgeEngine.shared.stopBridge()
            }
            
            if let block = defaultDeviceListener {
                hardware.removeDefaultDeviceListener(block: block)
                defaultDeviceListener = nil
            }
            
            if let block = devicesListListener {
                hardware.removeDevicesListListener(block: block)
                devicesListListener = nil
            }
            
            if let devID = targetDeviceID, let block = rateListener {
                hardware.removeRateListener(deviceID: devID, block: block)
                rateListener = nil
            }
            
            processMonitor.stopMonitoring()
            mediaMonitor.stop()
            logMonitor.stop()
            neteaseSniffer.stop()
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            
            print("[Daemon] Stopped.")
        }
    }
    
    // MARK: - Device Management (Always called on self.queue)
    private func resolveDefaultPhysicalDAC() -> AudioObjectID? {
        let all = hardware.getAllOutputDevices()
        
        // Priority 1: Current macOS system default output (if valid selectable output device)
        if let curDef = hardware.getDefaultOutputDeviceID(), hardware.isSelectableOutputDevice(id: curDef) {
            return curDef
        }
        
        // Priority 2: External hardware DAC (USB / Thunderbolt / FireWire)
        if let extDAC = all.first(where: { hardware.isExternalHardwareDAC(id: $0.id) }) {
            return extDAC.id
        }
        
        // Priority 3: Built-in speakers
        if let builtIn = all.first(where: { hardware.getDeviceTransportType(id: $0.id) == kAudioDeviceTransportTypeBuiltIn }) {
            return builtIn.id
        }
        
        // Priority 4: Any physical output device
        if let anyPhysical = all.first(where: { hardware.isPhysicalDACOrBuiltIn(id: $0.id) }) {
            return anyPhysical.id
        }
        
        return all.first?.id
    }
    
    private func setupTargetDevice() {
        // 1. Remove listener from OLD device before overwriting targetDeviceID
        if let oldDevID = self.targetDeviceID, let oldBlock = self.rateListener {
            hardware.removeRateListener(deviceID: oldDevID, block: oldBlock)
            self.rateListener = nil
        }
        
        // 2. Resolve new target device
        var validPreferred: String? = nil
        if let preferred = preferredDeviceName, !preferred.isEmpty {
            let lower = preferred.lowercased()
            if !lower.contains("blackhole") && !lower.contains("eqmac") && !lower.contains("yurieq") {
                validPreferred = preferred
            }
        }
        
        if let preferred = validPreferred {
            let devices = hardware.getAllOutputDevices()
            if let matched = devices.first(where: { $0.name.localizedCaseInsensitiveContains(preferred) }) {
                self.targetDeviceID = matched.id
                print("[Daemon] Locked to target device: \"\(matched.name)\" [ID: \(matched.id)]")
            } else {
                print("[Daemon] Target device \"\(preferred)\" not found. Falling back to default physical DAC.")
                self.targetDeviceID = resolveDefaultPhysicalDAC()
            }
        } else {
            self.targetDeviceID = resolveDefaultPhysicalDAC()
        }
        
        guard let devID = self.targetDeviceID else {
            print("[Daemon] ⚠️ No active physical output device found!")
            return
        }
        
        let name = hardware.getDeviceName(id: devID)
        let rate = hardware.getNominalSampleRate(id: devID) ?? 0
        if hardware.isSelectableOutputDevice(id: devID), rate > 0 {
            _ = hardware.ensureMaximumPhysicalBitDepth(id: devID, targetSampleRate: rate)
        }
        let supported = hardware.getAvailableSampleRates(id: devID)
        let bitDepth = hardware.getDevicePhysicalBitDepth(id: devID)
        print("[Daemon] Active Physical Device: \"\(name)\" [ID: \(devID)]")
        print("[Daemon] Current Rate: \(Int(rate)) Hz (\(bitDepth.map { "\($0)-bit" } ?? "PCM")) | Supported: \(supported.map { "\(Int($0))" }.joined(separator: ", "))")
        
        notifyUI(sampleRate: rate, bitDepth: bitDepth)
        
        processMonitor.startMonitoring(deviceID: devID)
        
        rateListener = hardware.addRateListener(deviceID: devID) { [weak self] newRate in
            guard let self else { return }
            self.queue.async {
                guard self.isRunning, self.targetDeviceID == devID else { return }
                EQBridgeEngine.shared.handleExternalHardwareRateChange(newRate)
                self.notifyUI(sampleRate: newRate, bitDepth: self.hardware.getDevicePhysicalBitDepth(id: devID))
            }
        }
    }
    
    // MARK: - Setup Listeners
    private var devicesListListener: AudioObjectPropertyListenerBlock?
    public var isHeadlessMode: Bool = false

    private func setupListeners() {
        defaultDeviceListener = hardware.addDefaultDeviceListener { [weak self] newDeviceID in
            guard let self = self else { return }
            self.queue.async {
                let name = self.hardware.getDeviceName(id: newDeviceID)
                // Filter out virtual loopback devices (BlackHole, eqMac, YuriEQ) from overriding physical DAC
                guard !name.contains("BlackHole") && !name.contains("eqMac") && !name.contains("YuriEQ") else {
                    return
                }
                if self.preferredDeviceName == nil && newDeviceID != self.targetDeviceID {
                    print("[Daemon] Default physical device changed -> ID: \(newDeviceID) (\(name))")
                    self.setupTargetDevice()
                    if let resolved = self.targetDeviceID {
                        EQBridgeEngine.shared.configureDevices(targetDeviceID: resolved)
                    }
                }
            }
        }

        devicesListListener = hardware.addDevicesListListener { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                let allDevs = self.hardware.getAllOutputDevices()
                // Target device vanished (e.g. USB DAC unplugged): fall back cleanly instead of keeping a dead ID
                if let cur = self.targetDeviceID, !allDevs.contains(where: { $0.id == cur }) {
                    print("[Daemon] Target device [ID: \(cur)] disappeared. Re-resolving output device...")
                    self.setupTargetDevice()
                    if let newID = self.targetDeviceID {
                        EQBridgeEngine.shared.configureDevices(targetDeviceID: newID)
                    }
                    return
                }
                guard let pref = self.preferredDeviceName else { return }
                if let match = allDevs.first(where: { $0.name.localizedCaseInsensitiveContains(pref) }),
                   match.id != self.targetDeviceID {
                    print("[Daemon] Preferred device \"\(pref)\" reconnected -> new ID: \(match.id)")
                    self.setupTargetDevice()
                    EQBridgeEngine.shared.configureDevices(targetDeviceID: match.id)
                }
            }
        }
        
        // Listen to EQBridgeEngine real-time audio energy activity
        EQBridgeEngine.shared.onAudioActiveChanged = { [weak self] isActive in
            guard let self = self else { return }
            self.queue.async {
                self.notifyUI(isPlaying: isActive)
                if !isActive {
                    self.handlePlaybackIdle()
                } else {
                    self.handlePlaybackActive()
                }
            }
        }
        
        processMonitor.onPlaybackStateChanged = { [weak self] _, isRunning in
            guard let self = self else { return }
            self.queue.async {
                if isRunning {
                    EQBridgeEngine.shared.wakeFromIdleIfNeeded()
                }
                // If EQ bridge is actively processing audio, let its direct signal detection govern state
                if EQBridgeEngine.shared.isEnabled && EQBridgeEngine.shared.isBridgeRunning {
                    return
                }
                self.notifyUI(isPlaying: isRunning)
                if !isRunning {
                    self.handlePlaybackIdle()
                } else {
                    self.handlePlaybackActive()
                }
            }
        }
        
        mediaMonitor.onTrackChanged = { [weak self] meta in
            guard let self = self else { return }
            self.queue.async {
                EQBridgeEngine.shared.wakeFromIdleIfNeeded()
                if meta.appName == "Music" {
                    self.logMonitor.notifyMusicActive()
                }
                var hasFreshLiveLog = false
                if let liveReq = self.arbiter.getActiveRequest(for: "LiveLogStream"),
                   Date().timeIntervalSince(liveReq.timestamp) < 2.5,
                   liveReq.timestamp > self.lastMusicNewTrackTime {
                    // Fresh only if it was produced after the previous track change (handles rapid skipping)
                    hasFreshLiveLog = true
                }
                
                if meta.isNewTrack {
                    print("[MediaMonitor] [\(meta.appName)] Track: \"\(meta.trackName ?? "Unknown")\" by \(meta.artist ?? "Unknown") [Kind: \(meta.trackKind ?? "Unknown")]")
                    if meta.appName == "Music" {
                        self.pausedLiveLogRequest = nil
                        self.lastMusicNewTrackTime = Date()
                        self.activeCommittedLogToken = nil
                        if let pending = self.pendingNextTrackFormat,
                           Date().timeIntervalSince(pending.receivedAt) < 45.0 {
                            self.pendingNextTrackFormat = nil
                            self.activeCommittedLogToken = pending.format.itemToken
                            hasFreshLiveLog = true
                            print("[Daemon] ▶️ Promoted pre-buffered format on track change: \(Int(pending.format.sampleRate)) Hz [token: \(pending.format.itemToken ?? "active")]")
                            let req = AudioStreamRequest(
                                sourceName: "LiveLogStream",
                                sampleRate: pending.format.sampleRate,
                                bitDepth: pending.format.bitDepth,
                                priority: .hiResLossless,
                                trackIdentifier: pending.format.itemToken
                            )
                            self.submitAudioRequest(req)
                        } else {
                            self.pendingNextTrackFormat = nil
                            if !hasFreshLiveLog {
                                // Only reset & revoke LiveLogStream if it belonged to an older track (>= 2.5s ago).
                                // Because NSAppleScript IPC takes ~150ms, LogStreamMonitor often commits the NEW track's
                                // format ~100ms BEFORE onTrackChanged arrives!
                                self.logMonitor.resetState()
                                self.revokeAudioRequests(sourceNames: ["LiveLogStream"])
                            }
                        }
                    }
                }
                
                // Source metadata is independent of the actual DAC format.
                self.notifyUI(
                    isPlaying: true,
                    trackName: meta.trackName,
                    artist: meta.artist
                )
                
                if meta.appName == "Music" {
                    // Resume of the same track after pause: restore the authoritative format we stashed (if not stale)
                    if !meta.isNewTrack, let stashed = self.pausedLiveLogRequest,
                       !self.arbiter.hasActiveRequest(for: "LiveLogStream") {
                        self.pausedLiveLogRequest = nil
                        if Date().timeIntervalSince(self.lastMusicPauseTime) < 600.0 {
                            let restored = AudioStreamRequest(
                                sourceName: "LiveLogStream",
                                sampleRate: stashed.sampleRate,
                                bitDepth: stashed.bitDepth,
                                priority: stashed.priority,
                                trackIdentifier: stashed.trackIdentifier
                            )
                            self.submitAudioRequest(restored)
                            return
                        }
                    }
                    // Ignore duplicate notifications if LiveLogStream is already active for this track
                    if (!meta.isNewTrack || hasFreshLiveLog) && self.arbiter.hasActiveRequest(for: "LiveLogStream") {
                        return
                    }
                    
                    if let rate = meta.sampleRate {
                        let priority: AudioSourcePriority = meta.isStreamingPlaceholderRate ? .standardAudio : .losslessMusic
                        let req = AudioStreamRequest(
                            sourceName: "Music",
                            sampleRate: rate,
                            priority: priority,
                            trackIdentifier: meta.persistentID ?? "\(meta.appName)-\(meta.trackName ?? "")"
                        )
                        self.submitAudioRequest(req)
                    }
                } else if let rate = meta.sampleRate {
                    self.pausedLiveLogRequest = nil
                    let req = AudioStreamRequest(
                        sourceName: meta.appName,
                        sampleRate: rate,
                        priority: .losslessMusic,
                        trackIdentifier: "\(meta.appName)-\(meta.trackName ?? "")"
                    )
                    self.submitAudioRequest(req)
                }
            }
        }
        
        mediaMonitor.onPlaybackStopped = { [weak self] appName in
            guard let self = self else { return }
            self.queue.async {
                print("[MediaMonitor] [\(appName)] Playback paused/stopped.")
                self.beginMusicCooldown()
                self.notifyUI(isPlaying: false, trackName: "", artist: "")
                if appName == "Music" {
                    self.logMonitor.notifyMusicInactive(afterDelay: 15.0)
                    // Stash the authoritative format for resume, then release it so paused/quit Apple Music
                    // no longer outranks NetEase / Spotify / system audio. RateArbiter keeps the current
                    // hardware rate when nothing else is playing, so pausing still causes no DAC relock.
                    if let live = self.arbiter.getActiveRequest(for: "LiveLogStream") {
                        self.pausedLiveLogRequest = live
                    }
                    self.revokeAudioRequests(sourceNames: ["Music", "LiveLogStream", "SystemAudio"])
                } else {
                    self.revokeAudioRequests(sourceNames: [appName, "SystemAudio"])
                }
            }
        }
        
        logMonitor.onFormatDetected = { [weak self] detected in
            guard let self = self else { return }
            self.queue.async {
                EQBridgeEngine.shared.wakeFromIdleIfNeeded()
                let sinceNewTrack = Date().timeIntervalSince(self.lastMusicNewTrackTime)
                let isDifferentToken = (detected.itemToken != nil && self.activeCommittedLogToken != nil && detected.itemToken != self.activeCommittedLogToken)
                let hasActiveMusic = self.arbiter.hasActiveRequest(for: "LiveLogStream") || self.arbiter.hasActiveRequest(for: "Music")
                if isDifferentToken && hasActiveMusic && sinceNewTrack > 4.0 {
                    // Mid-song pre-buffer for the next queued track: stash and wait for actual track boundary
                    self.pendingNextTrackFormat = (detected, Date())
                    print("[LogMonitor] ⏳ Stashed pre-buffered next-track format: \(Int(detected.sampleRate)) Hz [token: \(detected.itemToken ?? "next")] (waiting for track boundary)")
                    return
                }
                self.pendingNextTrackFormat = nil
                self.activeCommittedLogToken = detected.itemToken ?? self.activeCommittedLogToken
                self.pausedLiveLogRequest = nil
                print("[LogMonitor] Authoritative playback format: \(Int(detected.sampleRate)) Hz (\(detected.bitDepth.map { "\($0)-bit" } ?? "PCM")) [token: \(detected.itemToken ?? "active")]")
                self.notifyUI(isPlaying: true)
                let req = AudioStreamRequest(
                    sourceName: "LiveLogStream",
                    sampleRate: detected.sampleRate,
                    bitDepth: detected.bitDepth,
                    priority: .hiResLossless,
                    trackIdentifier: detected.itemToken
                )
                self.submitAudioRequest(req)
            }
        }
        
        logMonitor.onMusicTerminated = { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                self.pausedLiveLogRequest = nil
                self.pendingNextTrackFormat = nil
                self.activeCommittedLogToken = nil
                self.revokeAudioRequests(sourceNames: ["Music", "LiveLogStream", "SystemAudio"])
            }
        }
        
        neteaseSniffer.onFormatDetected = { [weak self] detected in
            guard let self = self else { return }
            self.queue.async {
                EQBridgeEngine.shared.wakeFromIdleIfNeeded()
                self.pausedLiveLogRequest = nil
                let priority: AudioSourcePriority = (detected.sampleRate > 48000) ? .hiResLossless : .losslessMusic
                print("[Daemon] 🎵 NetEase format detected: \(Int(detected.sampleRate)) Hz (\(detected.bitDepth.map { "\($0)-bit" } ?? "PCM")) [\"\(detected.trackName ?? "NeteaseMusic")\"]")
                self.notifyUI(
                    isPlaying: true,
                    trackName: detected.trackName,
                    artist: detected.artist
                )
                let req = AudioStreamRequest(
                    sourceName: "NeteaseMusic",
                    sampleRate: detected.sampleRate,
                    bitDepth: detected.bitDepth,
                    priority: priority,
                    trackIdentifier: detected.trackIdentifier
                )
                self.submitAudioRequest(req)
            }
        }
        
        neteaseSniffer.onPlaybackStopped = { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                print("[Daemon] ⏹ NetEase playback stopped.")
                self.beginMusicCooldown()
                self.notifyUI(isPlaying: false, trackName: "", artist: "")
                self.revokeAudioRequests(sourceNames: ["NeteaseMusic", "SystemAudio"])
            }
        }
    }
    
    // MARK: - Arbitration & Execution
    private func deviceStateSnapshot() -> (currentRate: Float64, supported: [Float64]) {
        var devID = targetDeviceID
        // If targetDeviceID is virtual or BlackHole, route to the real physical DAC
        if let id = devID, hardware.getDeviceName(id: id).contains("BlackHole"), let realDAC = EQBridgeEngine.shared.physicalDACDeviceID {
            devID = realDAC
        }
        guard let id = devID else { return (44100.0, []) }
        let currentRate = hardware.getNominalSampleRate(id: id) ?? 44100.0
        let supported = hardware.getAvailableSampleRates(id: id)
        return (currentRate, supported)
    }
    
    private func submitAudioRequest(_ request: AudioStreamRequest?) {
        // Always keep the arbiter's view of active streams up to date; only the hardware switch is gated
        arbiter.submitRequest(
            request,
            supportedRatesProvider: { [weak self] in
                guard let self = self else { return (44100.0, []) }
                return self.deviceStateSnapshot()
            },
            apply: { [weak self] targetRate, winner in
                guard let self = self else { return }
                self.queue.async {
                    guard self.isRunning, self.isAutoSwitchingEnabled, let devID = self.targetDeviceID else { return }
                    self.applyHardwareSampleRate(
                        deviceID: devID,
                        targetRate: targetRate,
                        reason: "\(winner.sourceName) (\(winner.priority))"
                    )
                }
            }
        )
    }
    
    private func revokeAudioRequests(sourceNames: [String]) {
        arbiter.revokeRequest(
            sourceNames: sourceNames,
            supportedRatesProvider: { [weak self] in
                guard let self = self else { return (44100.0, []) }
                return self.deviceStateSnapshot()
            },
            apply: { [weak self] targetRate, reason in
                guard let self = self else { return }
                self.queue.async {
                    guard self.isRunning, self.isAutoSwitchingEnabled, let devID = self.targetDeviceID else { return }
                    self.applyHardwareSampleRate(
                        deviceID: devID,
                        targetRate: targetRate,
                        reason: reason
                    )
                }
            }
        )
    }
    
    private func beginMusicCooldown() {
        lastMusicPauseTime = Date()
        cooldownCheck?.cancel()
        // A browser already playing at pause time may never generate another start event.
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cooldownCheck = nil
            guard self.isRunning, let id = self.targetDeviceID else { return }
            let engine = EQBridgeEngine.shared
            let active = engine.isEnabled && engine.isBridgeRunning
                ? engine.hasActiveAudioSignal : self.hardware.isDeviceRunning(id: id)
            if active { self.handlePlaybackActive() }
        }
        cooldownCheck = check
        queue.asyncAfter(deadline: .now() + musicCooldown, execute: check)
    }

    private func handlePlaybackActive() {
        // If Apple Music, NetEase, Spotify, or LiveLogStream is already handling playback format,
        // or if a music player just paused within the last 15.0s (CoreAudio tail wind-down),
        // do not inject generic 48 kHz SystemAudio request!
        if arbiter.hasActiveRequest(for: "Music") ||
           arbiter.hasActiveRequest(for: "LiveLogStream") ||
           arbiter.hasActiveRequest(for: "NeteaseMusic") ||
           arbiter.hasActiveRequest(for: "Spotify") ||
           cooldownCheck != nil {
            return
        }
        
        // If EQ bridge is enabled and running, only inject SystemAudio if there is actual non-silent signal
        if EQBridgeEngine.shared.isEnabled && EQBridgeEngine.shared.isBridgeRunning && !EQBridgeEngine.shared.hasActiveAudioSignal {
            return
        }
        
        // Another non-Music audio source is taking over; drop any stashed paused Apple Music format
        pausedLiveLogRequest = nil
        let req = AudioStreamRequest(
            sourceName: "SystemAudio",
            sampleRate: 48000.0,
            priority: .browserVideo
        )
        submitAudioRequest(req)
    }
    
    private func handlePlaybackIdle() {
        // ONLY revoke SystemAudio. Never revoke LiveLogStream or Music on hardware clock glitches!
        revokeAudioRequests(sourceNames: ["SystemAudio"])
    }
    
    private func applyHardwareSampleRate(deviceID: AudioObjectID, targetRate: Float64, reason: String) {
        var realDeviceID = deviceID
        if hardware.getDeviceName(id: realDeviceID).contains("BlackHole"),
           let dac = EQBridgeEngine.shared.physicalDACDeviceID ?? resolveDefaultPhysicalDAC() {
            realDeviceID = dac
        }
        
        if EQBridgeEngine.shared.isEnabled {
            EQBridgeEngine.shared.transitionSampleRate(to: targetRate)
            return
        }
        
        let devName = hardware.getDeviceName(id: realDeviceID)
        let currentRate = hardware.getNominalSampleRate(id: realDeviceID) ?? 0
        
        if abs(targetRate - currentRate) >= 1.0 {
            print("⚡️ [Switcher] Switching \"\(devName)\" to \(Int(targetRate)) Hz [Reason: \(reason)]")
            let success = hardware.setNominalSampleRate(id: realDeviceID, sampleRate: targetRate)
            if success {
                print("✅ [Switcher] Successfully switched to \(Int(targetRate)) Hz")
            } else {
                print("❌ [Switcher] Failed to switch sample rate on \"\(devName)\"")
                return
            }
        }
        
        // Also keep loopback bridge device in sync if present
        if let bridgeID = EQBridgeEngine.shared.virtualBridgeDeviceID, bridgeID != realDeviceID {
            _ = hardware.setNominalSampleRate(id: bridgeID, sampleRate: targetRate)
        }
        
        if let actual = hardware.getNominalSampleRate(id: realDeviceID) {
            notifyUI(sampleRate: actual, bitDepth: hardware.getDevicePhysicalBitDepth(id: realDeviceID))
        }
    }
    
    private func notifyUI(
        sampleRate: Float64? = nil,
        bitDepth: Int? = nil,
        isPlaying: Bool? = nil,
        trackName: String? = nil,
        artist: String? = nil
    ) {
        guard !isHeadlessMode else { return }
        DispatchQueue.main.async {
            StatusBarController.shared.update(
                sampleRate: sampleRate ?? 0,
                bitDepth: bitDepth,
                isPlaying: isPlaying,
                trackName: trackName,
                artist: artist
            )
        }
    }
}
