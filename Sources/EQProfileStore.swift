import Foundation

// MARK: - User-Created Custom EQ Profile (Auto-Saved on Band Edits)
public struct UserEQProfile: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var mode: EQMode
    public var gains: [Float64]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        mode: EQMode,
        gains: [Float64],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.gains = gains
        self.updatedAt = updatedAt
    }
}

// MARK: - Per-Output-Device EQ Snapshot (Keyed by CoreAudio Device UID)
public struct DeviceEQState: Codable, Sendable, Equatable {
    public var deviceUID: String
    public var deviceName: String
    public var isEnabled: Bool
    public var mode: EQMode
    public var bands31: [EQBandConfig]
    public var bands10: [EQBandConfig]
    public var presetName: String
    public var activeCustomProfileID: UUID?
    public var updatedAt: Date

    public init(
        deviceUID: String,
        deviceName: String,
        isEnabled: Bool,
        mode: EQMode,
        bands31: [EQBandConfig],
        bands10: [EQBandConfig],
        presetName: String,
        activeCustomProfileID: UUID?,
        updatedAt: Date = Date()
    ) {
        self.deviceUID = deviceUID
        self.deviceName = deviceName
        self.isEnabled = isEnabled
        self.mode = mode
        self.bands31 = bands31
        self.bands10 = bands10
        self.presetName = presetName
        self.activeCustomProfileID = activeCustomProfileID
        self.updatedAt = updatedAt
    }

    public static func defaultFlat(
        uid: String,
        name: String,
        mode: EQMode = .thirtyOneBand,
        isEnabled: Bool = true
    ) -> DeviceEQState {
        let b31 = EQMode.thirtyOneBand.frequencies.map {
            EQBandConfig(frequency: $0, gainDB: 0.0, q: EQMode.thirtyOneBand.defaultQ, filterType: .peaking)
        }
        let b10 = EQMode.tenBand.frequencies.map {
            EQBandConfig(frequency: $0, gainDB: 0.0, q: EQMode.tenBand.defaultQ, filterType: .peaking)
        }
        return DeviceEQState(
            deviceUID: uid,
            deviceName: name,
            isEnabled: isEnabled,
            mode: mode,
            bands31: b31,
            bands10: b10,
            presetName: "Flat (原音直通)",
            activeCustomProfileID: nil,
            updatedAt: Date()
        )
    }

    public func bands(for targetMode: EQMode) -> [EQBandConfig] {
        let candidate = (targetMode == .thirtyOneBand) ? bands31 : bands10
        if candidate.count == targetMode.bandCount {
            return candidate
        }
        return targetMode.frequencies.map {
            EQBandConfig(frequency: $0, gainDB: 0.0, q: targetMode.defaultQ, filterType: .peaking)
        }
    }

    public var shortSummary: String {
        if !isEnabled { return "已关闭" }
        if activeCustomProfileID != nil { return "✦ \(presetName)" }
        let activeBands = bands(for: mode)
        if activeBands.allSatisfy({ abs($0.gainDB) <= 0.05 }) {
            return "Flat"
        }
        return presetName
    }
}

// MARK: - Persistent Store for Custom EQ Profiles & Per-Device EQ Memory
public final class EQProfileStore: @unchecked Sendable {
    public static let shared = EQProfileStore()

    private let defaults = UserDefaults.standard
    private let lock = NSLock()

    private let kCustomProfilesKey = "EQUserCustomProfiles"
    private let kPerDeviceProfilesKey = "EQPerDeviceProfiles"
    private let kPerDeviceEnabledKey = "EQPerDeviceEnabled"
    private let kGlobalSnapshotKey = "EQGlobalSnapshot"

    private var customProfilesCache: [UserEQProfile]
    private var deviceStatesCache: [String: DeviceEQState]
    private var globalStateCache: DeviceEQState?
    private var perDeviceEnabledCache: Bool

    private struct LossyDecodable<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.value = try? container.decode(T.self)
        }
    }

    private init() {
        if let data = defaults.data(forKey: kCustomProfilesKey) {
            if let decoded = try? JSONDecoder().decode([UserEQProfile].self, from: data) {
                self.customProfilesCache = decoded
            } else if let lossy = try? JSONDecoder().decode([LossyDecodable<UserEQProfile>].self, from: data) {
                self.customProfilesCache = lossy.compactMap { $0.value }
            } else {
                self.customProfilesCache = []
            }
        } else {
            self.customProfilesCache = []
        }

        if let data = defaults.data(forKey: kPerDeviceProfilesKey) {
            if let decoded = try? JSONDecoder().decode([String: DeviceEQState].self, from: data) {
                self.deviceStatesCache = decoded
            } else if let lossy = try? JSONDecoder().decode([String: LossyDecodable<DeviceEQState>].self, from: data) {
                self.deviceStatesCache = lossy.compactMapValues { $0.value }
            } else {
                self.deviceStatesCache = [:]
            }
        } else {
            self.deviceStatesCache = [:]
        }

        if let data = defaults.data(forKey: kGlobalSnapshotKey),
           let decoded = try? JSONDecoder().decode(DeviceEQState.self, from: data) {
            self.globalStateCache = decoded
        } else {
            self.globalStateCache = nil
        }

        if defaults.object(forKey: kPerDeviceEnabledKey) == nil {
            self.perDeviceEnabledCache = true
            defaults.set(true, forKey: kPerDeviceEnabledKey)
        } else {
            self.perDeviceEnabledCache = defaults.bool(forKey: kPerDeviceEnabledKey)
        }
    }

    // MARK: - Per-Device Toggle
    public var isPerDeviceEQEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return perDeviceEnabledCache
        }
        set {
            lock.lock()
            perDeviceEnabledCache = newValue
            defaults.set(newValue, forKey: kPerDeviceEnabledKey)
            lock.unlock()
        }
    }

    // MARK: - Custom EQ Profiles
    public func allCustomProfiles() -> [UserEQProfile] {
        lock.lock()
        defer { lock.unlock() }
        return customProfilesCache
    }

    public func customProfile(id: UUID) -> UserEQProfile? {
        lock.lock()
        defer { lock.unlock() }
        return customProfilesCache.first(where: { $0.id == id })
    }

    public func createCustomProfile(name: String, mode: EQMode, gains: [Float64]) -> UserEQProfile {
        lock.lock()
        defer { lock.unlock() }

        let resolvedName = deduplicatedNameLocked(rawName: name, excludingID: nil)
        let normalized = normalizeGains(gains, count: mode.bandCount)
        let profile = UserEQProfile(
            id: UUID(),
            name: resolvedName,
            mode: mode,
            gains: normalized,
            updatedAt: Date()
        )
        customProfilesCache.append(profile)
        persistCustomProfilesLocked()
        return profile
    }

    public func updateCustomProfileGains(id: UUID, gains: [Float64]) {
        lock.lock()
        defer { lock.unlock() }

        guard let idx = customProfilesCache.firstIndex(where: { $0.id == id }) else { return }
        let count = customProfilesCache[idx].mode.bandCount
        guard gains.count == count else { return }
        customProfilesCache[idx].gains = normalizeGains(gains, count: count)
        customProfilesCache[idx].updatedAt = Date()
        persistCustomProfilesLocked()
    }

    public func renameCustomProfile(id: UUID, newName: String) -> UserEQProfile? {
        lock.lock()
        defer { lock.unlock() }

        guard let idx = customProfilesCache.firstIndex(where: { $0.id == id }) else { return nil }
        let resolvedName = deduplicatedNameLocked(rawName: newName, excludingID: id)
        customProfilesCache[idx].name = resolvedName
        customProfilesCache[idx].updatedAt = Date()
        let updated = customProfilesCache[idx]
        persistCustomProfilesLocked()

        var devicesChanged = false
        for (uid, var state) in deviceStatesCache where state.activeCustomProfileID == id {
            state.presetName = resolvedName
            deviceStatesCache[uid] = state
            devicesChanged = true
        }
        if devicesChanged {
            persistDeviceStatesLocked()
        }

        if var g = globalStateCache, g.activeCustomProfileID == id {
            g.presetName = resolvedName
            globalStateCache = g
            persistGlobalStateLocked()
        }

        return updated
    }

    public func deleteCustomProfile(id: UUID) {
        lock.lock()
        defer { lock.unlock() }

        let deleted = customProfilesCache.first(where: { $0.id == id })
        customProfilesCache.removeAll { $0.id == id }
        persistCustomProfilesLocked()

        func bakeDeletedProfile(into state: inout DeviceEQState) {
            if let profile = deleted {
                let norm = normalizeGains(profile.gains, count: profile.mode.bandCount)
                let rebuilt = zip(profile.mode.frequencies, norm).map {
                    EQBandConfig(frequency: $0, gainDB: $1, q: profile.mode.defaultQ, filterType: .peaking)
                }
                state.mode = profile.mode
                if profile.mode == .thirtyOneBand {
                    state.bands31 = rebuilt
                } else {
                    state.bands10 = rebuilt
                }
                let isFlat = norm.allSatisfy { abs($0) <= 0.05 }
                state.presetName = isFlat ? "Flat (原音直通)" : "自定义 (Custom)"
            } else {
                state.presetName = "自定义 (Custom)"
            }
            state.activeCustomProfileID = nil
        }

        var devicesChanged = false
        for (uid, var state) in deviceStatesCache where state.activeCustomProfileID == id {
            bakeDeletedProfile(into: &state)
            deviceStatesCache[uid] = state
            devicesChanged = true
        }
        if devicesChanged {
            persistDeviceStatesLocked()
        }

        if var g = globalStateCache, g.activeCustomProfileID == id {
            bakeDeletedProfile(into: &g)
            globalStateCache = g
            persistGlobalStateLocked()
        }
    }

    // MARK: - Per-Device States
    public func deviceState(forUID uid: String) -> DeviceEQState? {
        lock.lock()
        defer { lock.unlock() }
        return deviceStatesCache[uid]
    }

    public func saveDeviceState(_ state: DeviceEQState) {
        lock.lock()
        defer { lock.unlock() }
        deviceStatesCache[state.deviceUID] = state
        persistDeviceStatesLocked()
    }

    public func removeDeviceState(forUID uid: String) {
        lock.lock()
        defer { lock.unlock() }
        deviceStatesCache.removeValue(forKey: uid)
        persistDeviceStatesLocked()
    }

    public func allSavedDeviceStates() -> [DeviceEQState] {
        lock.lock()
        defer { lock.unlock() }
        return deviceStatesCache.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Global Snapshot (used when per-device mode is OFF)
    public func globalState() -> DeviceEQState? {
        lock.lock()
        defer { lock.unlock() }
        return globalStateCache
    }

    public func saveGlobalState(_ state: DeviceEQState) {
        lock.lock()
        defer { lock.unlock() }
        globalStateCache = state
        persistGlobalStateLocked()
    }

    // MARK: - Private Helpers (must hold lock)
    private func deduplicatedNameLocked(rawName: String, excludingID: UUID?) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if trimmed.isEmpty {
            base = "我的 EQ \(customProfilesCache.count + 1)"
        } else {
            base = trimmed
        }

        let existing = Set(customProfilesCache.filter { $0.id != excludingID }.map { $0.name })
        if !existing.contains(base) {
            return base
        }

        var suffix = 2
        while existing.contains("\(base) (\(suffix))") {
            suffix += 1
        }
        return "\(base) (\(suffix))"
    }

    private func normalizeGains(_ gains: [Float64], count: Int) -> [Float64] {
        var result = [Float64](repeating: 0.0, count: count)
        for i in 0..<min(count, gains.count) {
            let raw = gains[i].isFinite ? gains[i] : 0.0
            let clamped = max(-12.0, min(12.0, raw))
            result[i] = (clamped * 10.0).rounded() / 10.0
        }
        return result
    }

    private func persistCustomProfilesLocked() {
        if let data = try? JSONEncoder().encode(customProfilesCache) {
            defaults.set(data, forKey: kCustomProfilesKey)
        }
    }

    private func persistDeviceStatesLocked() {
        if let data = try? JSONEncoder().encode(deviceStatesCache) {
            defaults.set(data, forKey: kPerDeviceProfilesKey)
        }
    }

    private func persistGlobalStateLocked() {
        if let g = globalStateCache, let data = try? JSONEncoder().encode(g) {
            defaults.set(data, forKey: kGlobalSnapshotKey)
        }
    }
}
