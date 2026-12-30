import Foundation

public enum AudioSourcePriority: Int, Comparable, Sendable {
    case idle = 0
    case systemFallback = 10
    case browserVideo = 20
    case standardAudio = 30
    case losslessMusic = 40
    case hiResLossless = 50
    
    public static func < (lhs: AudioSourcePriority, rhs: AudioSourcePriority) -> Bool {
        return lhs.rawValue < rhs.rawValue
    }
}

public struct AudioStreamRequest: Sendable, Equatable {
    public let sourceName: String
    public let sampleRate: Float64
    public let bitDepth: Int?
    public let priority: AudioSourcePriority
    public let timestamp: Date
    public let trackIdentifier: String?
    
    public init(
        sourceName: String,
        sampleRate: Float64,
        bitDepth: Int? = nil,
        priority: AudioSourcePriority,
        trackIdentifier: String? = nil,
        timestamp: Date = Date()
    ) {
        self.sourceName = sourceName
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.priority = priority
        self.trackIdentifier = trackIdentifier
        self.timestamp = timestamp
    }
}

public final class RateArbiter: @unchecked Sendable {
    public static let shared = RateArbiter()
    
    public var defaultFallbackRate: Float64 = 44100.0
    public var preferIntegerMultiples: Bool = true
    public var debounceInterval: TimeInterval = 0.80
    public var idleCooldownTime: TimeInterval = 5.0
    
    private let lock = NSLock()
    private let arbiterQueue = DispatchQueue(label: "com.antigravity.macautorate.arbiter", qos: .userInitiated)
    private var activeRequests = [String: AudioStreamRequest]()
    private var lastSwitchTime: Date = .distantPast
    private var pendingWorkItem: DispatchWorkItem?
    
    private init() {}
    
    // MARK: - Best Match Logic
    public func hasActiveRequest(for sourceName: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeRequests[sourceName] != nil
    }
    
    public func getActiveRequest(for sourceName: String) -> AudioStreamRequest? {
        lock.lock()
        defer { lock.unlock() }
        return activeRequests[sourceName]
    }
    
    public func resolveBestSampleRate(requested: Float64, supportedRates: [Float64]) -> Float64? {
        guard !supportedRates.isEmpty else { return nil }
        
        // 1. Exact match (return exact hardware-supported value)
        if let exact = supportedRates.first(where: { abs($0 - requested) < 1.0 }) {
            return exact
        }
        
        // 2. Integer multiple matching within the same clock family (44.1k vs 48k)
        if preferIntegerMultiples {
            let reqInt = Int(requested.rounded())
            let is44kFamily = (reqInt % 44100 == 0)
            let is48kFamily = (reqInt % 48000 == 0)
            
            if is44kFamily || is48kFamily {
                let baseFamilyRate = is44kFamily ? 44100 : 48000
                let sameFamily = supportedRates.filter { Int($0.rounded()) % baseFamilyRate == 0 }
                
                // Prefer lowest integer multiple >= requested (lossless integer upsampling)
                if let bestGreater = sameFamily.filter({ $0 >= requested }).min() {
                    return bestGreater
                }
                // Otherwise highest integer factor <= requested (same-family downsampling)
                if let bestLesser = sameFamily.filter({ $0 <= requested }).max() {
                    return bestLesser
                }
            }
        }
        
        // 3. Fallback: closest supported rate
        return supportedRates.min(by: { abs($0 - requested) < abs($1 - requested) })
    }
    
    private func selectWinnerLocked() -> AudioStreamRequest? {
        return activeRequests.values.max { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.timestamp < rhs.timestamp
        }
    }
    
    // MARK: - Request Arbitration
    private var pendingTargetRate: Float64? = nil
    private var pendingFireTime: Date? = nil
    /// Monotonic generation counter; avoids capturing the DispatchWorkItem inside its own block (retain cycle).
    private var pendingGeneration: UInt64 = 0

    /// Cancels any scheduled (not yet fired) sample-rate switch.
    public func cancelPending() {
        lock.lock()
        pendingGeneration &+= 1
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pendingTargetRate = nil
        pendingFireTime = nil
        lock.unlock()
    }
    
    /// Pass nil to re-evaluate the live requests without changing their timestamps or priority.
    public func submitRequest(
        _ request: AudioStreamRequest?,
        supportedRatesProvider: @escaping @Sendable () -> (currentRate: Float64, supported: [Float64]),
        apply: @escaping @Sendable (Float64, AudioStreamRequest) -> Void
    ) {
        let state = supportedRatesProvider()
        lock.lock()
        if let request {
            activeRequests[request.sourceName] = request
            if request.priority >= .standardAudio && request.sourceName != "SystemAudio" {
                activeRequests.removeValue(forKey: "SystemAudio")
            }
        }
        
        guard let winner = self.selectWinnerLocked(),
              let targetRate = self.resolveBestSampleRate(requested: winner.sampleRate, supportedRates: state.supported) else {
            lock.unlock()
            return
        }
        guard abs(targetRate - state.currentRate) >= 1.0 else {
            // Winner already matches hardware: drop any obsolete pending switch to a different rate
            if let pending = pendingTargetRate, abs(pending - targetRate) >= 1.0 {
                pendingGeneration &+= 1
                pendingWorkItem?.cancel()
                pendingWorkItem = nil
                pendingTargetRate = nil
                pendingFireTime = nil
            }
            lock.unlock()
            return
        }
        
        let elapsedSinceLast = Date().timeIntervalSince(lastSwitchTime)
        // High priority requests (.hiResLossless / .losslessMusic) take fast-path (10ms);
        // .standardAudio (Apple Music AppleScript 44.1k placeholder) waits 1.2s so authoritative
        // LogStreamMonitor events can arrive and cancel it without an unnecessary 44.1k bounce;
        // .browserVideo / fallback audio waits 150ms.
        let baseDelay: TimeInterval
        if winner.priority >= .losslessMusic {
            baseDelay = 0.35
        } else if winner.priority == .standardAudio {
            baseDelay = 1.2
        } else {
            baseDelay = 0.20
        }
        let delay = elapsedSinceLast < debounceInterval ? max(debounceInterval - elapsedSinceLast, baseDelay) : baseDelay
        let fireTime = Date().addingTimeInterval(delay)
        
        // Fast-path: keep an already scheduled switch to the same rate only if it fires no later than this one
        if let pending = pendingTargetRate, abs(pending - targetRate) < 1.0, pendingWorkItem != nil,
           let existingFire = pendingFireTime, existingFire <= fireTime {
            lock.unlock()
            return
        }
        
        pendingWorkItem?.cancel()
        pendingGeneration &+= 1
        let generation = pendingGeneration
        pendingTargetRate = targetRate
        pendingFireTime = fireTime
        
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let liveState = supportedRatesProvider()
            
            self.lock.lock()
            guard self.pendingGeneration == generation else {
                self.lock.unlock()
                return
            }
            self.pendingWorkItem = nil
            self.pendingTargetRate = nil
            self.pendingFireTime = nil
            guard let currentWinner = self.selectWinnerLocked(),
                  let liveTarget = self.resolveBestSampleRate(requested: currentWinner.sampleRate, supportedRates: liveState.supported),
                  abs(liveTarget - liveState.currentRate) >= 1.0 else {
                self.lock.unlock()
                return
            }
            self.lastSwitchTime = Date()
            self.lock.unlock()
            
            // Call outside lock to prevent deadlock
            apply(liveTarget, currentWinner)
        }
        pendingWorkItem = workItem
        lock.unlock()
        
        arbiterQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
    
    public func revokeRequest(
        sourceNames: [String],
        supportedRatesProvider: @escaping @Sendable () -> (currentRate: Float64, supported: [Float64]),
        apply: @escaping @Sendable (Float64, String) -> Void
    ) {
        lock.lock()
        for name in sourceNames {
            activeRequests.removeValue(forKey: name)
        }
        // If only generic SystemAudio remains after a primary music source stops/pauses,
        // purge SystemAudio as well because CoreAudio's IO buffer takes ~2s to wind down.
        if activeRequests.count == 1 && activeRequests["SystemAudio"] != nil {
            activeRequests.removeValue(forKey: "SystemAudio")
        }
        let hasRemainingActive = !activeRequests.isEmpty
        
        // Audiophile best practice: If no other stream is active, retain the current sample rate on idle!
        // This completely eliminates DAC relocking stutter when pausing and resuming tracks.
        guard hasRemainingActive else {
            pendingGeneration &+= 1
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            pendingTargetRate = nil
            pendingFireTime = nil
            lock.unlock()
            return
        }
        
        let delay = debounceInterval
        pendingWorkItem?.cancel()
        pendingGeneration &+= 1
        let generation = pendingGeneration
        pendingWorkItem = nil
        pendingTargetRate = nil
        pendingFireTime = nil
        
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let state = supportedRatesProvider()
            
            self.lock.lock()
            guard self.pendingGeneration == generation else {
                self.lock.unlock()
                return
            }
            self.pendingWorkItem = nil
            self.pendingTargetRate = nil
            self.pendingFireTime = nil
            var targetToApply: Float64?
            var reason = ""
            
            if let winner = self.selectWinnerLocked(),
               let targetRate = self.resolveBestSampleRate(requested: winner.sampleRate, supportedRates: state.supported) {
                if abs(targetRate - state.currentRate) >= 1.0 {
                    targetToApply = targetRate
                    reason = "\(winner.sourceName) (\(winner.priority))"
                    self.lastSwitchTime = Date()
                }
            }
            self.lock.unlock()
            
            if let rate = targetToApply {
                apply(rate, reason)
            }
        }
        pendingWorkItem = workItem
        lock.unlock()
        
        arbiterQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
}
