import CoreAudio
import AudioToolbox
import Foundation

public struct AudioDeviceInfo: Sendable, Identifiable {
    public let id: AudioObjectID
    public let name: String
    public let uid: String
    public let isOutput: Bool
    public let isDefaultOutput: Bool
    public let currentSampleRate: Float64
    public let supportedSampleRates: [Float64]
}

public final class CoreAudioHardware: @unchecked Sendable {
    public static let shared = CoreAudioHardware()
    
    private static let standardSampleRates: [Float64] = [
        44100.0, 48000.0, 88200.0, 96000.0,
        176400.0, 192000.0, 352800.0, 384000.0,
        705600.0, 768000.0
    ]
    
    // Dedicated serial queue guarantees queue identity for Add/RemoveListenerBlock
    private let listenerQueue = DispatchQueue(label: "com.antigravity.macautorate.coreaudio.listener", qos: .utility)
    
    private init() {}
    
    // MARK: - Default Output Device
    public func getDefaultOutputDeviceID() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }
    
    public func setDefaultOutputDevice(id: AudioObjectID) -> Bool {
        if getDefaultOutputDeviceID() == id {
            return true
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var targetID = id
        let size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &targetID
        )
        return status == noErr
    }
    
    public func findDeviceID(byName keyword: String) -> AudioObjectID? {
        let devs = getAllOutputDevices()
        return devs.first(where: { $0.name.localizedCaseInsensitiveContains(keyword) })?.id
    }

    public func findDeviceID(byUID uid: String) -> AudioObjectID? {
        let devs = getAllOutputDevices()
        return devs.first(where: { $0.uid == uid })?.id
    }

    public func isSelectableOutputDevice(id: AudioObjectID) -> Bool {
        let transport = getDeviceTransportType(id: id)
        if transport == kAudioDeviceTransportTypeVirtual ||
           transport == kAudioDeviceTransportTypeAggregate {
            return false
        }
        let name = getDeviceName(id: id)
        if name.contains("BlackHole") || name.contains("eqMac") || name.contains("MacAutoRate") || name.contains("YuriEQ") {
            return false
        }
        return isOutputDevice(id: id)
    }

    public func getSelectableOutputDevices() -> [AudioDeviceInfo] {
        return getAllOutputDevices().filter { isSelectableOutputDevice(id: $0.id) }
    }
    
    // MARK: - Device Info
    public func getDeviceName(id: AudioObjectID) -> String {
        return getCFStringProperty(id: id, selector: kAudioObjectPropertyName) ?? "Unknown Device (\(id))"
    }
    
    public func getDeviceUIDOptional(id: AudioObjectID) -> String? {
        return getCFStringProperty(id: id, selector: kAudioDevicePropertyDeviceUID)
    }

    public func getDeviceUID(id: AudioObjectID) -> String {
        return getDeviceUIDOptional(id: id) ?? "UID-\(id)"
    }
    
    private func getCFStringProperty(id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, ptr)
        }
        if status == noErr, let unwrapped = cfStr?.takeRetainedValue() {
            return unwrapped as String
        }
        return nil
    }
    
    public func isOutputDevice(id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        return status == noErr && size > 0
    }
    
    public func getDeviceTransportType(id: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportType: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transportType)
        return (status == noErr) ? transportType : 0
    }
    
    public func isPhysicalDACOrBuiltIn(id: AudioObjectID) -> Bool {
        let transport = getDeviceTransportType(id: id)
        // Exclude virtual audio, aggregate devices, HDMI / DisplayPort display audio
        if transport == kAudioDeviceTransportTypeVirtual ||
           transport == kAudioDeviceTransportTypeAggregate ||
           transport == kAudioDeviceTransportTypeHDMI ||
           transport == kAudioDeviceTransportTypeDisplayPort {
            return false
        }
        let name = getDeviceName(id: id)
        if name.contains("BlackHole") || name.contains("eqMac") || name.contains("MacAutoRate") || name.contains("YuriEQ") {
            return false
        }
        return isOutputDevice(id: id)
    }
    
    public func isExternalHardwareDAC(id: AudioObjectID) -> Bool {
        let transport = getDeviceTransportType(id: id)
        return (transport == kAudioDeviceTransportTypeUSB ||
                transport == kAudioDeviceTransportTypeThunderbolt ||
                transport == kAudioDeviceTransportTypeFireWire) && isOutputDevice(id: id)
    }
    
    public func getNominalSampleRate(id: AudioObjectID) -> Float64? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate)
        guard status == noErr else { return nil }
        return rate
    }
    
    public func getDevicePhysicalBitDepth(id: AudioObjectID) -> Int? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioStreamID>.stride
        var streamIDs = [AudioStreamID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &streamIDs) == noErr, let firstStream = streamIDs.first else { return nil }
        
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(firstStream, &formatAddress, 0, nil, &asbdSize, &asbd) == noErr, asbd.mBitsPerChannel > 0 {
            return Int(asbd.mBitsPerChannel)
        }
        return nil
    }
    
    public func getAvailableSampleRates(id: AudioObjectID) -> [Float64] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioValueRange>.stride
        guard count > 0 else { return [] }
        
        var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
        let status = ranges.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, baseAddress)
        }
        guard status == noErr else { return [] }
        
        let validCount = Int(size) / MemoryLayout<AudioValueRange>.stride
        var rates = Set<Float64>()
        for r in ranges.prefix(validCount) {
            if abs(r.mMinimum - r.mMaximum) < 1.0 {
                rates.insert(r.mMinimum)
            } else {
                rates.insert(r.mMinimum)
                rates.insert(r.mMaximum)
                // Expand continuous ranges with standard audio sample rates
                for std in Self.standardSampleRates where std >= r.mMinimum && std <= r.mMaximum {
                    rates.insert(std)
                }
            }
        }
        return rates.sorted()
    }
    
    public func isDeviceRunning(id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &isRunning)
        return status == noErr && isRunning != 0
    }
    
    public func isProcessRunningAudioOutput(pid: pid_t) -> Bool {
        if #available(macOS 14.0, *) {
            var procPID = pid
            var procObjID: AudioObjectID = kAudioObjectUnknown
            var objSize = UInt32(MemoryLayout<AudioObjectID>.size)
            var transAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let st1 = AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &transAddr,
                UInt32(MemoryLayout<pid_t>.size),
                &procPID,
                &objSize,
                &procObjID
            )
            guard st1 == noErr, procObjID != kAudioObjectUnknown else {
                return false
            }
            var isRunningOutput: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let st2 = AudioObjectGetPropertyData(procObjID, &runAddr, 0, nil, &runSize, &isRunningOutput)
            return st2 == noErr && isRunningOutput != 0
        }
        return true
    }
    
    public func isAnyExternalProcessRunningAudio(excludingPID: pid_t = getpid()) -> Bool {
        if #available(macOS 14.0, *) {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
                  size > 0 else {
                return false
            }
            let count = Int(size) / MemoryLayout<AudioObjectID>.stride
            var procIDs = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &procIDs) == noErr else {
                return false
            }
            let validCount = min(count, Int(size) / MemoryLayout<AudioObjectID>.stride)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            for procObjID in procIDs.prefix(validCount) where procObjID != kAudioObjectUnknown {
                var isRunningOutput: UInt32 = 0
                var runSize = UInt32(MemoryLayout<UInt32>.size)
                guard AudioObjectGetPropertyData(procObjID, &runAddr, 0, nil, &runSize, &isRunningOutput) == noErr,
                      isRunningOutput != 0 else {
                    continue
                }
                var pid: pid_t = 0
                var pidSize = UInt32(MemoryLayout<pid_t>.size)
                if AudioObjectGetPropertyData(procObjID, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
                   pid != excludingPID {
                    return true
                }
            }
            return false
        } else {
            if let defID = getDefaultOutputDeviceID() {
                return isDeviceRunning(id: defID)
            }
            return false
        }
    }
    
    // MARK: - Switching Sample Rate & Locking Maximum Physical Bit Depth
    @discardableResult
    public func ensureMaximumPhysicalBitDepth(id: AudioObjectID, targetSampleRate: Float64? = nil) -> Int? {
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streamsAddr, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }
        let streamCount = Int(size) / MemoryLayout<AudioStreamID>.stride
        var streamIDs = [AudioStreamID](repeating: 0, count: streamCount)
        guard AudioObjectGetPropertyData(id, &streamsAddr, 0, nil, &size, &streamIDs) == noErr,
              let firstStream = streamIDs.first else {
            return nil
        }
        
        var physAddr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var currentFormat = AudioStreamBasicDescription()
        var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(firstStream, &physAddr, 0, nil, &fmtSize, &currentFormat) == noErr else {
            return nil
        }
        
        let desiredRate = targetSampleRate ?? getNominalSampleRate(id: id) ?? currentFormat.mSampleRate
        var availAddr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var availSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(firstStream, &availAddr, 0, nil, &availSize) == noErr, availSize > 0 else {
            return Int(currentFormat.mBitsPerChannel)
        }
        let rangeCount = Int(availSize) / MemoryLayout<AudioStreamRangedDescription>.stride
        guard rangeCount > 0 else { return Int(currentFormat.mBitsPerChannel) }
        var rangedFormats = [AudioStreamRangedDescription](repeating: AudioStreamRangedDescription(), count: rangeCount)
        guard AudioObjectGetPropertyData(firstStream, &availAddr, 0, nil, &availSize, &rangedFormats) == noErr else {
            return Int(currentFormat.mBitsPerChannel)
        }
        let validCount = min(rangeCount, Int(availSize) / MemoryLayout<AudioStreamRangedDescription>.stride)
        
        // Pick the highest bit-depth mixable Linear PCM physical format matching the target sample rate & channel count.
        // Strictly exclude kAudioFormatFlagIsNonMixable (0x40) so macOS system audio & Process Tap continue mixing cleanly.
        var bestFormat: AudioStreamBasicDescription? = nil
        for item in rangedFormats.prefix(validCount) {
            let fmt = item.mFormat
            guard fmt.mFormatID == kAudioFormatLinearPCM else { continue }
            guard (fmt.mFormatFlags & kAudioFormatFlagIsNonMixable) == 0 else { continue }
            guard fmt.mChannelsPerFrame == currentFormat.mChannelsPerFrame else { continue }
            
            let rateMatches = abs(fmt.mSampleRate - desiredRate) < 1.0
                || (desiredRate >= item.mSampleRateRange.mMinimum - 1.0 && desiredRate <= item.mSampleRateRange.mMaximum + 1.0)
            guard rateMatches else { continue }
            
            var candidate = fmt
            if abs(candidate.mSampleRate - desiredRate) >= 1.0 {
                candidate.mSampleRate = desiredRate
            }
            if let existing = bestFormat {
                let candIsFloat = (candidate.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                let existIsFloat = (existing.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                if candidate.mBitsPerChannel > existing.mBitsPerChannel
                    || (candidate.mBitsPerChannel == existing.mBitsPerChannel && candIsFloat && !existIsFloat)
                    || (candidate.mBitsPerChannel == existing.mBitsPerChannel && candIsFloat == existIsFloat && candidate.mBytesPerFrame > existing.mBytesPerFrame) {
                    bestFormat = candidate
                }
            } else {
                bestFormat = candidate
            }
        }
        
        guard var chosen = bestFormat else {
            return Int(currentFormat.mBitsPerChannel)
        }
        
        let currentIsNonMixable = (currentFormat.mFormatFlags & kAudioFormatFlagIsNonMixable) != 0
        let needsUpgrade = chosen.mBitsPerChannel > currentFormat.mBitsPerChannel
            || abs(chosen.mSampleRate - currentFormat.mSampleRate) >= 1.0
            || currentIsNonMixable
        guard needsUpgrade else {
            return Int(currentFormat.mBitsPerChannel)
        }
        
        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(firstStream, &physAddr, &isSettable) == noErr, isSettable.boolValue else {
            return Int(currentFormat.mBitsPerChannel)
        }
        
        let setStatus = AudioObjectSetPropertyData(
            firstStream,
            &physAddr,
            0,
            nil,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &chosen
        )
        if setStatus == noErr {
            print("💎 [CoreAudio] Upgraded physical format on [\(id)] \"\(getDeviceName(id: id))\" to \(Int(chosen.mSampleRate)) Hz / \(chosen.mBitsPerChannel)-bit")
            return Int(chosen.mBitsPerChannel)
        }
        return Int(currentFormat.mBitsPerChannel)
    }
    
    @discardableResult
    public func setNominalSampleRate(id: AudioObjectID, sampleRate: Float64) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable: DarwinBoolean = false
        let settableStatus = AudioObjectIsPropertySettable(id, &address, &isSettable)
        guard settableStatus == noErr, isSettable.boolValue else {
            return false
        }
        
        var newRate = sampleRate
        let size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectSetPropertyData(id, &address, 0, nil, size, &newRate)
        if status == noErr && isSelectableOutputDevice(id: id) {
            _ = ensureMaximumPhysicalBitDepth(id: id, targetSampleRate: sampleRate)
        }
        return status == noErr
    }
    
    // MARK: - Listing All Output Devices
    public func getAllOutputDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.stride
        var deviceIDs = [AudioObjectID](repeating: 0, count: count)
        let status = deviceIDs.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, baseAddress)
        }
        guard status == noErr else { return [] }
        
        let validCount = Int(size) / MemoryLayout<AudioObjectID>.stride
        let defaultID = getDefaultOutputDeviceID()
        var list = [AudioDeviceInfo]()
        for id in deviceIDs.prefix(validCount) where isOutputDevice(id: id) {
            list.append(AudioDeviceInfo(
                id: id,
                name: getDeviceName(id: id),
                uid: getDeviceUID(id: id),
                isOutput: true,
                isDefaultOutput: id == defaultID,
                currentSampleRate: getNominalSampleRate(id: id) ?? 0,
                supportedSampleRates: getAvailableSampleRates(id: id)
            ))
        }
        return list
    }
    
    // MARK: - Listeners for Dynamic Audio Events
    public func addDefaultDeviceListener(onChanged: @escaping @Sendable (AudioObjectID) -> Void) -> AudioObjectPropertyListenerBlock {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            if let newDefault = CoreAudioHardware.shared.getDefaultOutputDeviceID() {
                onChanged(newDefault)
            }
        }
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
        return block
    }
    
    public func removeDefaultDeviceListener(block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
    }

    public func addDevicesListListener(onChanged: @escaping @Sendable () -> Void) -> AudioObjectPropertyListenerBlock {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            onChanged()
        }
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
        return block
    }

    public func removeDevicesListListener(block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
    }
    
    public func addRateListener(deviceID: AudioObjectID, onChanged: @escaping @Sendable (Float64) -> Void) -> AudioObjectPropertyListenerBlock {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            if let rate = CoreAudioHardware.shared.getNominalSampleRate(id: deviceID) {
                onChanged(rate)
            }
        }
        AudioObjectAddPropertyListenerBlock(
            deviceID,
            &address,
            listenerQueue,
            block
        )
        return block
    }
    
    public func removeRateListener(deviceID: AudioObjectID, block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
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
