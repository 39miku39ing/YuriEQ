import CoreAudio
import Foundation

public final class ProcessAudioMonitor: @unchecked Sendable {
    public static let shared = ProcessAudioMonitor()
    
    private var _onPlaybackStateChanged: (@Sendable (AudioObjectID, Bool) -> Void)?
    public var onPlaybackStateChanged: (@Sendable (AudioObjectID, Bool) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onPlaybackStateChanged
        }
        set {
            lock.lock()
            _onPlaybackStateChanged = newValue
            lock.unlock()
        }
    }
    
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var currentMonitoredDeviceID: AudioObjectID?
    private var monitorGeneration: UInt64 = 0
    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.antigravity.macautorate.processaudio.listener", qos: .utility)
    
    private var pendingIdleWorkItem: DispatchWorkItem?
    private let idleDebounceInterval: TimeInterval = 2.5
    
    private init() {}
    
    public func startMonitoring(deviceID: AudioObjectID) {
        let old = detachMonitorState()
        removeListener(old)
        
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        lock.lock()
        monitorGeneration &+= 1
        let gen = monitorGeneration
        currentMonitoredDeviceID = deviceID
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self = self else { return }
            let isRunning = CoreAudioHardware.shared.isDeviceRunning(id: deviceID)
            self.handleDeviceRunningState(deviceID: deviceID, generation: gen, isRunning: isRunning)
        }
        self.listenerBlock = block
        lock.unlock()
        
        // Register CoreAudio listener outside lock to avoid AB-BA deadlock with listenerQueue
        AudioObjectAddPropertyListenerBlock(
            deviceID,
            &address,
            listenerQueue,
            block
        )
        
        let isRunning = CoreAudioHardware.shared.isDeviceRunning(id: deviceID)
        handleDeviceRunningState(deviceID: deviceID, generation: gen, isRunning: isRunning)
    }
    
    private func handleDeviceRunningState(deviceID: AudioObjectID, generation: UInt64, isRunning: Bool) {
        lock.lock()
        guard currentMonitoredDeviceID == deviceID && monitorGeneration == generation else {
            lock.unlock()
            return
        }
        if isRunning {
            pendingIdleWorkItem?.cancel()
            pendingIdleWorkItem = nil
            let callback = _onPlaybackStateChanged
            lock.unlock()
            callback?(deviceID, true)
        } else {
            pendingIdleWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                let stillRunning = CoreAudioHardware.shared.isDeviceRunning(id: deviceID)
                self.lock.lock()
                guard self.currentMonitoredDeviceID == deviceID && self.monitorGeneration == generation else {
                    self.lock.unlock()
                    return
                }
                self.pendingIdleWorkItem = nil
                let callback = self._onPlaybackStateChanged
                self.lock.unlock()
                if !stillRunning {
                    callback?(deviceID, false)
                }
            }
            pendingIdleWorkItem = workItem
            lock.unlock()
            listenerQueue.asyncAfter(deadline: .now() + idleDebounceInterval, execute: workItem)
        }
    }
    
    public func stopMonitoring() {
        let old = detachMonitorState()
        removeListener(old)
    }
    
    private func detachMonitorState() -> (AudioObjectID, AudioObjectPropertyListenerBlock)? {
        lock.lock()
        defer { lock.unlock() }
        monitorGeneration &+= 1
        pendingIdleWorkItem?.cancel()
        pendingIdleWorkItem = nil
        guard let deviceID = currentMonitoredDeviceID, let block = listenerBlock else {
            currentMonitoredDeviceID = nil
            listenerBlock = nil
            return nil
        }
        listenerBlock = nil
        currentMonitoredDeviceID = nil
        return (deviceID, block)
    }

    private func removeListener(_ target: (AudioObjectID, AudioObjectPropertyListenerBlock)?) {
        guard let (deviceID, block) = target else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            deviceID,
            &address,
            listenerQueue,
            block
        )
    }
}
