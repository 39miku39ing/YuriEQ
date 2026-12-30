import AppKit
import Foundation
import Darwin

public struct DetectedAudioFormat: Sendable {
    public let sampleRate: Float64
    public let bitDepth: Int?
    public let itemToken: String?
    public let sourceSubsystem: String
    public let rawMessage: String
}

public final class LogStreamMonitor: @unchecked Sendable {
    public static let shared = LogStreamMonitor()
    
    public var onFormatDetected: (@Sendable (DetectedAudioFormat) -> Void)?
    public var onMusicTerminated: (@Sendable () -> Void)?
    
    private var process: Process?
    private var pipe: Pipe?
    private var isRunning = false
    private var isStreamDesired = false
    private var sessionGeneration: UInt64 = 0
    private var lineBuffer = Data()
    private let queue = DispatchQueue(label: "com.antigravity.yurieq.logstream", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<UInt8>()
    
    private var idleStopWorkItem: DispatchWorkItem?
    
    private let logPredicate = """
    process == "Music" && \
    (eventMessage CONTAINS "fpfs_ReportAudioPlaybackThroughFigLog" || \
     eventMessage CONTAINS "subaq_performStartupSync" || \
     eventMessage CONTAINS "subaq_buildCAAudioQueue" || \
     eventMessage CONTAINS "ACAppleLosslessDecoder")
    """
    
    private let pidFilePath = "/tmp/com.antigravity.macautorate.logstream.pid"
    private var restartCount = 0
    private var processStartTime: Date?
    
    // Pre-buffering metadata cache: maps queue item token (e.g. "RP/YH.95") or decoder sequence to bitDepth
    private var pendingBitDepthByToken = [String: Int]()
    private var pendingBitDepthOrder = [String]()
    private var lastBuildingToken: String?
    private var lastKnownDecoderBitDepth: Int?
    
    // Ordered history of synced AudioQueue tokens & maximum sequence number to prevent ping-pong loops
    private var syncedQueueTokens = [String]()
    private var maxSyncedQueueSeq: Int = -1
    private var lastReportedFormat: (rate: Float64, bitDepth: Int?, time: Date)?
    private var currentItemToken: String?
    private var currentTrackPeakRate: Float64?
    private var lastFigNewItemTime: Date?
    private var pendingStartupQueues = [String: (rate: Float64, aqSec: Double)]()
    private var pendingStartupQueueOrder = [String]()
    private var isBackfilling: Bool = false
    private var deferredBackfillFormat: DetectedAudioFormat?
    
    private func extractTokenSequence(_ token: String) -> Int? {
        guard let dotIdx = token.lastIndex(of: ".") else { return nil }
        return Int(token[token.index(after: dotIdx)...])
    }
    
    // 1. Authoritative Commit Log: FigStreamPlayer -> fpfs_ReportAudioPlaybackThroughFigLog
    // Example: "... [Rendition Lossless] [SampleRate 96000] [BitDepth 24] [Immersive rendering no]"
    private let figPlayerRateRegex = try! NSRegularExpression(pattern: #"\[SampleRate\s+(\d+)\]"#)
    private let figPlayerBitRegex = try! NSRegularExpression(pattern: #"\[BitDepth\s+(\d+)\]"#)
    private let figPlayerTokenRegex = try! NSRegularExpression(pattern: #"<0x[0-9a-fA-F]+\|([^>]+)>"#)
    
    // 2. Authoritative Hardware Startup Sync Log: subaq_performStartupSync
    // Example: "subaq_performStartupSync: [0x76c8fcdc00:0x76d9ce8000] RP/YH.95 AudioQueueGetCurrentTime -> timeStamp { mFlags 0x7, mSampleTime -448 (-0.005 seconds), faq->srcASBD->mSampleRate 96000"
    private let startupSyncRegex = try! NSRegularExpression(
        pattern: #"subaq_performStartupSync:\s*\[[^\]]+\]\s*([^\s]+)\s+AudioQueueGetCurrentTime\s*->\s*timeStamp\s*\{[^}]*mSampleTime\s+[-\d]+\s+\(([-\d.]+)\s+seconds\),\s*faq->srcASBD->mSampleRate\s+([0-9.]+)"#
    )
    private let startedCallbackRegex = try! NSRegularExpression(
        pattern: #"subaq_performStartupSync:\s*\[[^\]]+\]\s*([^\s]+)\s+calling startedCallback with \(AQ time [-\d.]+\)\s+media time\s+([-\d.]+)"#
    )
    
    // 3. Pre-buffer Queue Build Log (ONLY used to associate item token with subsequent ALAC decoder bit depth, NEVER triggers rate switch!)
    // Example: "subaq_buildCAAudioQueue: [0x76c8fcdc00:0x76d9ce8000] RP/YH.95 Creating AudioQueue with format:'qlac', framesPerPacket:4096, sampleRate:96000"
    private let buildQueueTokenRegex = try! NSRegularExpression(
        pattern: #"subaq_buildCAAudioQueue:\s*\[[^\]]+\]\s*([^\s]+)\s+Creating AudioQueue"#
    )
    
    // 4. ALAC Decoder Log (ONLY used to cache bitDepth for the pre-building token, NEVER triggers rate switch!)
    // Example: "ACAppleLosslessDecoder.cpp:681 (0x76b4636300) Input format: 2 ch, 96000 Hz, alac (0x00000003) from 24-bit source"
    private let alacBitRegex = try! NSRegularExpression(pattern: #"from\s*(\d+)-bit\s*source"#)
    
    private init() {
        queue.setSpecific(key: queueKey, value: 1)
    }

    private func runOnQueueSync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return body()
        }
        return queue.sync(execute: body)
    }
    
    public func start() {
        queue.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            self.isRunning = true
            self.lineBuffer.removeAll(keepingCapacity: true)
            self.killOrphanedLogProcess()
            
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(self.handleWorkspaceAppTerminated(_:)),
                name: NSWorkspace.didTerminateApplicationNotification,
                object: nil
            )
            
            print("[LogStreamMonitor] 🔋 On-demand Music log sniffer armed (0.0% CPU while Apple Music is idle).")
            
            if let musicApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first,
               CoreAudioHardware.shared.isProcessRunningAudioOutput(pid: musicApp.processIdentifier) {
                self.notifyMusicActive()
            }
        }
    }
    
    public func stop() {
        runOnQueueSync {
            guard self.isRunning else { return }
            self.isRunning = false
            self.isStreamDesired = false
            self.sessionGeneration &+= 1
            self.idleStopWorkItem?.cancel()
            self.idleStopWorkItem = nil
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            self.cleanupProcess()
        }
    }
    
    @objc private func handleWorkspaceAppTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.apple.Music" else {
            return
        }
        notifyMusicInactive(afterDelay: 0.0)
        onMusicTerminated?()
    }
    
    public func notifyMusicActive() {
        queue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.isStreamDesired = true
            self.idleStopWorkItem?.cancel()
            self.idleStopWorkItem = nil
            
            if self.process == nil || self.process?.isRunning == false {
                self.sessionGeneration &+= 1
                let gen = self.sessionGeneration
                print("[LogStreamMonitor] ▶️ Apple Music active -> Starting kernel-filtered log stream.")
                self.startLogProcess()
                self.runRecentLogBackfill(generation: gen)
            }
        }
    }
    
    public func notifyMusicInactive(afterDelay: TimeInterval = 15.0) {
        queue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.idleStopWorkItem?.cancel()
            // Immediately invalidate any in-flight async log backfill from before pause/stop
            self.sessionGeneration &+= 1
            
            if afterDelay <= 0 {
                self.isStreamDesired = false
                self.resetSessionStateLocked()
                if self.process != nil {
                    self.cleanupProcess()
                    print("[LogStreamMonitor] 💤 Apple Music closed -> Stopped log stream subprocess (0.0% CPU).")
                }
                return
            }
            
            let item = DispatchWorkItem { [weak self] in
                guard let self = self, self.isRunning else { return }
                self.isStreamDesired = false
                self.sessionGeneration &+= 1
                // Allow consumeBackfillData to run when Music resumes from idle
                self.currentItemToken = nil
                self.lastReportedFormat = nil
                if self.process != nil {
                    self.cleanupProcess()
                    print("[LogStreamMonitor] 💤 Apple Music idle for \(Int(afterDelay))s -> Stopped log stream subprocess (0.0% CPU).")
                }
            }
            self.idleStopWorkItem = item
            self.queue.asyncAfter(deadline: .now() + afterDelay, execute: item)
        }
    }
    
    private func runRecentLogBackfill(generation: UInt64) {
        let predicate = self.logPredicate
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
            proc.arguments = ["show", "--last", "5s", "--style", "ndjson", "--predicate", predicate]
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard !data.isEmpty, let self = self else { return }
                self.queue.async { [weak self] in
                    self?.consumeBackfillData(data, expectedGeneration: generation)
                }
            } catch {
                // Non-fatal; live log stream will pick up subsequent events
            }
        }
    }
    
    private func resetSessionStateLocked() {
        syncedQueueTokens.removeAll()
        maxSyncedQueueSeq = -1
        lastReportedFormat = nil
        currentItemToken = nil
        currentTrackPeakRate = nil
        lastFigNewItemTime = nil
        pendingStartupQueues.removeAll()
        pendingStartupQueueOrder.removeAll()
        deferredBackfillFormat = nil
        lastBuildingToken = nil
        lastKnownDecoderBitDepth = nil
        pendingBitDepthByToken.removeAll()
        pendingBitDepthOrder.removeAll()
    }

    public func resetState() {
        queue.async { [weak self] in
            self?.resetSessionStateLocked()
        }
    }
    
    private func isProcessLogStream(pid: pid_t) -> Bool {
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if length > 0, let nullIndex = pathBuffer.firstIndex(of: 0) {
            let path = String(decoding: pathBuffer[..<nullIndex].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return path.hasSuffix("/log")
        }
        return false
    }
    
    private func killOrphanedLogProcess() {
        if let pidStr = try? String(contentsOfFile: pidFilePath, encoding: .utf8),
           let pid = pid_t(pidStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
            // Verify PID is actually /usr/bin/log before sending SIGTERM to prevent accidental kill of recycled PID
            if kill(pid, 0) == 0 && isProcessLogStream(pid: pid) {
                kill(pid, SIGTERM)
                print("[LogStreamMonitor] Terminated orphaned log stream process (PID: \(pid))")
            }
        }
        try? FileManager.default.removeItem(atPath: pidFilePath)
    }
    
    private func cleanupProcess() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let proc = process {
            proc.terminationHandler = nil
            if proc.isRunning {
                proc.terminate()
            }
        }
        process = nil
        pipe = nil
        lineBuffer.removeAll()
        try? FileManager.default.removeItem(atPath: pidFilePath)
    }
    
    private func startLogProcess() {
        cleanupProcess()
        killOrphanedLogProcess()
        
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        
        // Filter via NSPredicate (process == "Music" && ...) without --process flag,
        // because macOS /usr/bin/log ignores --predicate when --process is also passed.
        // Note: We intentionally EXCLUDE "asbdSampleRate" (mediaFormatinfo) from triggering switches
        // because Apple Music logs mediaFormatinfo for the NEXT track 1.5~3.5s after current track starts!
        proc.arguments = ["stream", "--level", "default", "--predicate", logPredicate, "--style", "ndjson"]
        
        let outputPipe = Pipe()
        proc.standardOutput = outputPipe
        proc.standardError = FileHandle.nullDevice
        
        self.process = proc
        self.pipe = outputPipe
        
        let handle = outputPipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] fileHandle in
            let chunk = fileHandle.availableData
            if chunk.isEmpty {
                fileHandle.readabilityHandler = nil
                return
            }
            guard let self = self else { return }
            self.queue.async { [weak self] in
                self?.consumeDataChunk(chunk)
            }
        }
        
        proc.terminationHandler = { [weak self] proc in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self else { return }
                guard self.process === proc else { return }
                guard self.isRunning, self.isStreamDesired else {
                    self.cleanupProcess()
                    return
                }
                
                let uptime = self.processStartTime.map { Date().timeIntervalSince($0) } ?? 0
                if uptime > 10.0 {
                    self.restartCount = 0
                } else {
                    self.restartCount += 1
                }
                
                let delay: TimeInterval = (self.restartCount > 5) ? 30.0 : 2.0
                self.cleanupProcess()
                self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, self.isRunning, self.isStreamDesired,
                          self.process == nil || self.process?.isRunning == false else { return }
                    self.startLogProcess()
                }
            }
        }
        
        do {
            try proc.run()
            self.processStartTime = Date()
            let pidStr = "\(proc.processIdentifier)\n"
            try? pidStr.write(toFile: pidFilePath, atomically: true, encoding: .utf8)
        } catch {
            print("[LogStreamMonitor] Failed to start log stream: \(error)")
            cleanupProcess()
        }
    }
    
    private func consumeDataChunk(_ chunk: Data) {
        guard isRunning, isStreamDesired else { return }
        lineBuffer.append(chunk)
        
        let newline = UInt8(ascii: "\n")
        while let newlineIndex = lineBuffer.firstIndex(of: newline) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<newlineIndex)
            lineBuffer.removeSubrange(lineBuffer.startIndex...newlineIndex)
            
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{") else { continue }
            parseLogJSON(trimmed, rawData: Data(trimmed.utf8))
        }
        
        if lineBuffer.count > 256 * 1024 {
            lineBuffer.removeAll(keepingCapacity: true)
        }
    }
    
    internal func runBackfillForTesting(
        isRunning: Bool,
        isStreamDesired: Bool,
        expectedGenerationOffset: UInt64 = 0,
        data: Data
    ) {
        runOnQueueSync {
            let prevRunning = self.isRunning
            let prevDesired = self.isStreamDesired
            self.resetSessionStateLocked()
            self.isRunning = isRunning
            self.isStreamDesired = isStreamDesired
            let targetGen = self.sessionGeneration &+ expectedGenerationOffset
            self.consumeBackfillData(data, expectedGeneration: targetGen)
            self.isRunning = prevRunning
            self.isStreamDesired = prevDesired
            self.resetSessionStateLocked()
        }
    }

    internal func consumeBackfillData(_ data: Data, expectedGeneration: UInt64? = nil) {
        guard isRunning,
              isStreamDesired,
              expectedGeneration == nil || expectedGeneration == sessionGeneration,
              self.currentItemToken == nil,
              self.lastReportedFormat == nil,
              let text = String(data: data, encoding: .utf8) else { return }
        isBackfilling = true
        deferredBackfillFormat = nil
        defer {
            isBackfilling = false
            deferredBackfillFormat = nil
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{") else { continue }
            parseLogJSON(trimmed, rawData: Data(trimmed.utf8))
        }
        let latest = deferredBackfillFormat
        deferredBackfillFormat = nil
        isBackfilling = false
        if let latest = latest {
            emitAuthoritativeFormat(
                sampleRate: latest.sampleRate,
                bitDepth: latest.bitDepth,
                itemToken: latest.itemToken,
                subsystem: latest.sourceSubsystem,
                rawMessage: latest.rawMessage
            )
        }
    }
    
    private func parseLogJSON(_ jsonString: String, rawData: Data) {
        guard jsonString.contains("fpfs_ReportAudioPlaybackThroughFigLog") ||
              jsonString.contains("subaq_performStartupSync") ||
              jsonString.contains("subaq_buildCAAudioQueue") ||
              jsonString.contains("ACAppleLosslessDecoder") else {
            return
        }
        
        guard let json = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
              let eventMessage = json["eventMessage"] as? String else {
            return
        }
        
        let subsystem = (json["subsystem"] as? String) ?? "com.apple.coremedia"
        
        // Stage A (Pre-buffer metadata capture ONLY): Record which item token is currently building an AudioQueue
        if eventMessage.contains("subaq_buildCAAudioQueue") {
            if let token = firstMatch(in: eventMessage, regex: buildQueueTokenRegex) {
                lastBuildingToken = token
                pendingBitDepthOrder.removeAll(where: { $0 == token })
                pendingBitDepthOrder.append(token)
                // Deterministic FIFO eviction: retain last 32 tokens
                while pendingBitDepthOrder.count > 64 {
                    let oldest = pendingBitDepthOrder.removeFirst()
                    pendingBitDepthByToken.removeValue(forKey: oldest)
                }
            }
            return
        }
        
        // Stage B (Pre-buffer metadata capture ONLY): Associate ALAC bitDepth with the building item token
        // NEVER emit onFormatDetected here because ACAppleLosslessDecoder runs up to 60s early for the NEXT track!
        if eventMessage.contains("ACAppleLosslessDecoder") {
            if let bitStr = firstMatch(in: eventMessage, regex: alacBitRegex),
               let bitDepth = Int(bitStr) {
                lastKnownDecoderBitDepth = bitDepth
                if let token = lastBuildingToken {
                    pendingBitDepthByToken[token] = bitDepth
                }
            }
            return
        }
        
        // Stage C (AUTHORITATIVE PLAYBACK START #1): FigStreamPlayer commits audio rendition to hardware
        if eventMessage.contains("fpfs_ReportAudioPlaybackThroughFigLog") {
            if let rateStr = firstMatch(in: eventMessage, regex: figPlayerRateRegex),
               let rate = Double(rateStr), rate > 0 {
                let rawBit = firstMatch(in: eventMessage, regex: figPlayerBitRegex).flatMap { Int($0) }
                let validBit = (rawBit != nil && rawBit! > 0) ? rawBit : nil
                let token = firstMatch(in: eventMessage, regex: figPlayerTokenRegex)
                if let token = token, token != currentItemToken {
                    // New track token: never inherit stale decoder bit depth from previous ALAC track
                    lastKnownDecoderBitDepth = nil
                }
                let bitDepth = validBit
                    ?? (token.flatMap { pendingBitDepthByToken[$0] })
                    ?? lastKnownDecoderBitDepth
                    ?? 16
                
                if let token = token {
                    if token != currentItemToken {
                        // Genuine new FigStreamPlayer item started: reset track-scoped ratchet
                        currentItemToken = token
                        currentTrackPeakRate = rate
                        if !isBackfilling {
                            lastFigNewItemTime = Date()
                        }
                    } else {
                        // Same FigStreamPlayer item: never downgrade mid-song on HLS ABR dip;
                        // allow equal rate only if bitDepth strictly upgrades.
                        let isBitDepthUpgrade = bitDepth > (lastReportedFormat?.bitDepth ?? 0)
                        if let peak = currentTrackPeakRate, rate <= peak + 0.5, !isBitDepthUpgrade {
                            return
                        }
                        currentTrackPeakRate = max(currentTrackPeakRate ?? 0, rate)
                    }
                } else {
                    if let peak = currentTrackPeakRate, rate < peak - 1.0 {
                        return
                    }
                    currentTrackPeakRate = max(currentTrackPeakRate ?? 0, rate)
                }
                
                emitAuthoritativeFormat(
                    sampleRate: rate,
                    bitDepth: bitDepth,
                    itemToken: token,
                    subsystem: subsystem,
                    rawMessage: eventMessage
                )
            }
            return
        }
        
        // Stage D (AUTHORITATIVE PLAYBACK START #2): FigAudioQueue performs hardware startup clock sync
        if eventMessage.contains("subaq_performStartupSync") {
            let nsRange = NSRange(eventMessage.startIndex..<eventMessage.endIndex, in: eventMessage)
            if let match = startupSyncRegex.firstMatch(in: eventMessage, range: nsRange),
               match.numberOfRanges >= 4,
               let tokenRange = Range(match.range(at: 1), in: eventMessage),
               let timeRange = Range(match.range(at: 2), in: eventMessage),
               let rateRange = Range(match.range(at: 3), in: eventMessage) {
                let token = String(eventMessage[tokenRange])
                let sampleTimeSec = Double(eventMessage[timeRange]) ?? 0.0
                guard let rate = Double(eventMessage[rateRange]), rate > 0 else { return }

                // 1. Ignore if this queue token has already been synced
                if syncedQueueTokens.contains(token) {
                    return
                }

                // 2. Ignore strictly older positive-time queues (flushed remnants); allow negative pre-roll queues
                if sampleTimeSec >= 0, let seq = extractTokenSequence(token) {
                    if maxSyncedQueueSeq > 0 && seq < maxSyncedQueueSeq {
                        return
                    }
                }

                // 3. Brand-new queue startup must be near AQ time 0 (< 0.25s)
                if sampleTimeSec >= 0.25 {
                    return
                }

                pendingStartupQueueOrder.removeAll(where: { $0 == token })
                pendingStartupQueueOrder.append(token)
                while pendingStartupQueueOrder.count > 32 {
                    let oldest = pendingStartupQueueOrder.removeFirst()
                    pendingStartupQueues.removeValue(forKey: oldest)
                }
                pendingStartupQueues[token] = (rate: rate, aqSec: sampleTimeSec)
                return
            }

            if let match = startedCallbackRegex.firstMatch(in: eventMessage, range: nsRange),
               match.numberOfRanges >= 3,
               let tokenRange = Range(match.range(at: 1), in: eventMessage),
               let mediaRange = Range(match.range(at: 2), in: eventMessage) {
                let token = String(eventMessage[tokenRange])
                let mediaTime = Double(eventMessage[mediaRange]) ?? 0.0
                guard let pending = pendingStartupQueues.removeValue(forKey: token),
                      !syncedQueueTokens.contains(token) else {
                    return
                }

                if syncedQueueTokens.count > 64 {
                    syncedQueueTokens.removeFirst()
                }
                syncedQueueTokens.append(token)
                if let seq = extractTokenSequence(token) {
                    maxSyncedQueueSeq = max(maxSyncedQueueSeq, seq)
                }

                let rate = pending.rate
                let isTrackStartAtZero = (mediaTime < 1.5) && (pending.aqSec < 0.05)

                if isTrackStartAtZero {
                    let coveredByRecentFigItem = lastFigNewItemTime.map { Date().timeIntervalSince($0) < 0.6 } ?? false
                    if !coveredByRecentFigItem {
                        currentItemToken = nil
                        currentTrackPeakRate = rate
                    } else {
                        currentTrackPeakRate = max(currentTrackPeakRate ?? 0, rate)
                    }
                } else {
                    if let peak = currentTrackPeakRate {
                        if rate < peak - 1.0 {
                            print("[LogStreamMonitor] 🛡️ Holding track peak rate \(Int(peak)) Hz (ignoring mid-track HLS ABR dip to \(Int(rate)) Hz [\(token)])")
                            return
                        } else if rate > peak + 0.5 {
                            currentTrackPeakRate = rate
                        }
                    } else {
                        currentTrackPeakRate = rate
                    }
                }

                let bitDepth = pendingBitDepthByToken[token] ?? lastKnownDecoderBitDepth
                emitAuthoritativeFormat(
                    sampleRate: rate,
                    bitDepth: bitDepth,
                    itemToken: token,
                    subsystem: subsystem,
                    rawMessage: eventMessage
                )
            }
            return
        }
    }
    
    private func emitAuthoritativeFormat(
        sampleRate: Float64,
        bitDepth: Int?,
        itemToken: String?,
        subsystem: String,
        rawMessage: String
    ) {
        let now = Date()
        let effectiveBitDepth = (bitDepth != nil && bitDepth! > 0) ? bitDepth : (lastReportedFormat?.bitDepth ?? 16)

        if isBackfilling {
            deferredBackfillFormat = DetectedAudioFormat(
                sampleRate: sampleRate,
                bitDepth: effectiveBitDepth,
                itemToken: itemToken,
                sourceSubsystem: subsystem,
                rawMessage: rawMessage
            )
            return
        }

        // Suppress duplicate identical emissions (e.g. FigStreamPlayer + subaq_performStartupSync or EQ tap rebind sync)
        // while still allowing a same-rate bit-depth upgrade (e.g. 16-bit placeholder -> 24-bit) within 2s.
        if let last = lastReportedFormat,
           abs(last.rate - sampleRate) < 1.0 {
            let isBitDepthUpgrade = (effectiveBitDepth ?? 0) > (last.bitDepth ?? 0)
            if !isBitDepthUpgrade && (last.bitDepth == effectiveBitDepth || now.timeIntervalSince(last.time) < 2.0) {
                return
            }
        }
        lastReportedFormat = (sampleRate, effectiveBitDepth, now)

        onFormatDetected?(DetectedAudioFormat(
            sampleRate: sampleRate,
            bitDepth: effectiveBitDepth,
            itemToken: itemToken,
            sourceSubsystem: subsystem,
            rawMessage: rawMessage
        ))
    }
    
    private func firstMatch(in text: String, regex: NSRegularExpression) -> String? {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}
