import Foundation
import CoreAudio
import AppKit
import Darwin
import Dispatch

public struct NeteaseTrackFormat: Sendable {
    public let sampleRate: Float64
    public let bitDepth: Int?
    public let channels: Int
    public let formatName: String
    public let trackIdentifier: String?
    public let trackName: String?
    public let artist: String?
    
    public init(
        sampleRate: Float64,
        bitDepth: Int? = nil,
        channels: Int = 2,
        formatName: String = "FLAC",
        trackIdentifier: String? = nil,
        trackName: String? = nil,
        artist: String? = nil
    ) {
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
        self.formatName = formatName
        self.trackIdentifier = trackIdentifier
        self.trackName = trackName
        self.artist = artist
    }
}

public final class NeteaseSniffer: @unchecked Sendable {
    public static let shared = NeteaseSniffer()
    
    public var onFormatDetected: (@Sendable (NeteaseTrackFormat) -> Void)?
    public var onPlaybackStopped: (@Sendable () -> Void)?
    
    private let stateLock = NSLock()
    private var _hasPermissionError = false
    public var hasPermissionError: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _hasPermissionError
    }
    public var onPermissionStatusChanged: (@Sendable (Bool) -> Void)?
    
    private let queue = DispatchQueue(label: "com.antigravity.yurieq.neteasesniffer", qos: .utility)
    private var isRunning = false
    private var neteasePID: pid_t?
    private var scanTimer: DispatchSourceTimer?
    
    // Pre-allocated aligned buffer for up to 8192 FDs (avoids 64KB/s heap churn & alignment traps)
    private let maxFDCount = 8192
    private var fdBuffer = [proc_fdinfo](repeating: proc_fdinfo(), count: 8192)
    
    private var lastDecodedFile: String?
    private var lastDecodedRate: Float64?
    private var lastFileOffsets: [String: off_t] = [:]
    private var firstEmptyScanTime: Date?
    private let emptyScanGraceSeconds: TimeInterval = 1.5
    
    private typealias MRRegisterForNowPlayingNotificationsFunc = @convention(c) (DispatchQueue) -> Void
    private typealias MRGetNowPlayingInfoFunc = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private var mrGetNowPlayingInfo: MRGetNowPlayingInfoFunc?
    
    private init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW) {
            if let regSym = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications") {
                let registerFunc = unsafeBitCast(regSym, to: MRRegisterForNowPlayingNotificationsFunc.self)
                registerFunc(DispatchQueue.main)
            }
            if let getSym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
                self.mrGetNowPlayingInfo = unsafeBitCast(getSym, to: MRGetNowPlayingInfoFunc.self)
            }
        }
    }
    
    public func start() {
        queue.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            self.isRunning = true
            
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.handleNowPlayingChanged),
                name: NSNotification.Name("kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.handleNowPlayingChanged),
                name: NSNotification.Name("kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"),
                object: nil
            )
            
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(self.handleWorkspaceAppLaunched(_:)),
                name: NSWorkspace.didLaunchApplicationNotification,
                object: nil
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(self.handleWorkspaceAppTerminated(_:)),
                name: NSWorkspace.didTerminateApplicationNotification,
                object: nil
            )
            
            if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.163music").first {
                self.neteasePID = existing.processIdentifier
                self.armScanTimer()
                print("[NeteaseSniffer] 🚀 Active kernel FD + MediaRemote sniffer started (NetEase PID: \(existing.processIdentifier)).")
                self.scanActivePlaybackOnQueue()
            } else {
                self.neteasePID = nil
                print("[NeteaseSniffer] 🔋 Event-driven sniffer armed (0.0% CPU while NetEase is closed).")
            }
        }
    }
    
    public func stop() {
        queue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.isRunning = false
            NotificationCenter.default.removeObserver(self)
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            self.disarmScanTimer()
            self.neteasePID = nil
            self.clearPlaybackState()
        }
    }
    
    private func armScanTimer() {
        guard scanTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + 0.3, repeating: 1.0, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            self?.scanActivePlaybackOnQueue()
        }
        timer.resume()
        self.scanTimer = timer
    }
    
    private func disarmScanTimer() {
        scanTimer?.cancel()
        scanTimer = nil
    }
    
    @objc private func handleWorkspaceAppLaunched(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.netease.163music" else {
            return
        }
        let pid = app.processIdentifier
        queue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.neteasePID = pid
            self.armScanTimer()
            print("[NeteaseSniffer] ▶️ NetEase launched (PID: \(pid)) -> Sniffer armed.")
            self.scanActivePlaybackOnQueue()
        }
    }
    
    @objc private func handleWorkspaceAppTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.netease.163music" else {
            return
        }
        queue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.disarmScanTimer()
            self.neteasePID = nil
            if self.lastDecodedFile != nil {
                self.clearPlaybackState()
                print("[NeteaseSniffer] ⏹ NetEase exited -> Disarmed sniffer (0.0% CPU).")
                self.onPlaybackStopped?()
            } else {
                self.clearPlaybackState()
            }
        }
    }
    
    public func scanActivePlayback() {
        queue.async { [weak self] in
            self?.scanActivePlaybackOnQueue()
        }
    }
    
    @objc private func handleNowPlayingChanged() {
        queue.async { [weak self] in
            guard let self = self, self.isRunning, self.neteasePID != nil else { return }
            self.scanActivePlaybackOnQueue()
        }
    }
    
    private func clearPlaybackState() {
        lastDecodedFile = nil
        lastDecodedRate = nil
        lastFileOffsets.removeAll()
        firstEmptyScanTime = nil
    }
    
    private func updatePermissionError(_ hasError: Bool) {
        stateLock.lock()
        let changed = (_hasPermissionError != hasError)
        _hasPermissionError = hasError
        stateLock.unlock()
        
        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.onPermissionStatusChanged?(hasError)
            }
        }
    }
    
    // MARK: - Kernel FD Scan via libproc (Strictly on self.queue)
    private func scanActivePlaybackOnQueue() {
        dispatchPrecondition(condition: .onQueue(queue))
        
        // Fast-path 1: Only inspect if NetEase is running (tracked via NSWorkspace events, zero LaunchServices polling)
        guard let pid = self.neteasePID else {
            return
        }
        if kill(pid, 0) != 0 && errno == ESRCH {
            disarmScanTimer()
            self.neteasePID = nil
            let hadFile = (self.lastDecodedFile != nil)
            clearPlaybackState()
            if hadFile {
                print("[NeteaseSniffer] ⏹ NetEase process vanished (PID: \(pid)) -> Disarmed sniffer.")
                self.onPlaybackStopped?()
            }
            return
        }
        
        // Fast-path 2: Check if NetEase is actively outputting audio via CoreAudio (prevents stale paused FDs from locking DAC)
        if !CoreAudioHardware.shared.isProcessRunningAudioOutput(pid: pid) {
            if lastDecodedFile != nil {
                let now = Date()
                if let first = firstEmptyScanTime {
                    if now.timeIntervalSince(first) >= emptyScanGraceSeconds {
                        clearPlaybackState()
                        print("[NeteaseSniffer] ⏹ NetEase audio output paused/idle. Releasing DAC arbitration.")
                        self.onPlaybackStopped?()
                    }
                } else {
                    firstEmptyScanTime = now
                }
            }
            return
        }
        let bufferByteSize = Int32(maxFDCount * MemoryLayout<proc_fdinfo>.stride)
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fdBuffer, bufferByteSize)
        guard size > 0 else { return }
        let count = min(Int(size) / MemoryLayout<proc_fdinfo>.stride, maxFDCount)
        
        let expectedVnodeSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        var candidateFiles = [(path: String, offset: off_t, delta: off_t)]()
        var currentOffsets: [String: off_t] = [:]
        
        for i in 0..<count {
            let fdInfo = fdBuffer[i]
            if fdInfo.proc_fdtype == PROX_FDTYPE_VNODE {
                var vnodeInfo = vnode_fdinfowithpath()
                let vSize = proc_pidfdinfo(pid, fdInfo.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, expectedVnodeSize)
                if vSize >= expectedVnodeSize {
                    let path = withUnsafeBytes(of: &vnodeInfo.pvip.vip_path) { rawBuf -> String in
                        let slice = rawBuf.prefix(while: { $0 != 0 })
                        return String(decoding: slice, as: UTF8.self)
                    }
                    let lowerPath = path.lowercased()
                    if lowerPath.contains(".uc!") || lowerPath.hasSuffix(".flac") || lowerPath.hasSuffix(".mp3") || lowerPath.hasSuffix(".m4a") {
                        let offset = vnodeInfo.pfi.fi_offset
                        let fdKey = "\(fdInfo.proc_fd):\(path)"
                        let prevOffset = lastFileOffsets[fdKey]
                        // Only treat as actively advancing when offset actually increased from a prior sample
                        let delta: off_t = (prevOffset == nil) ? 0 : (offset - prevOffset!)
                        currentOffsets[fdKey] = max(currentOffsets[fdKey] ?? 0, offset)
                        candidateFiles.append((path: path, offset: offset, delta: delta))
                    }
                }
            }
        }
        self.lastFileOffsets = currentOffsets
        
        guard !candidateFiles.isEmpty else {
            if lastDecodedFile != nil {
                let now = Date()
                if let first = firstEmptyScanTime {
                    if now.timeIntervalSince(first) >= emptyScanGraceSeconds {
                        clearPlaybackState()
                        print("[NeteaseSniffer] ⏹ NetEase closed playback audio files.")
                        self.onPlaybackStopped?()
                    }
                } else {
                    firstEmptyScanTime = now
                }
            }
            return
        }
        firstEmptyScanTime = nil
        
        // Sort priority: 1) Actively advancing FD (delta > 0), 2) Largest offset
        candidateFiles.sort { lhs, rhs in
            let lhsActive = lhs.delta > 0
            let rhsActive = rhs.delta > 0
            if lhsActive != rhsActive {
                return lhsActive
            }
            return lhs.offset > rhs.offset
        }
        
        let target = candidateFiles[0]
        let filePath = target.path
        let fileName = URL(fileURLWithPath: filePath).lastPathComponent
        
        if fileName == lastDecodedFile && lastDecodedRate != nil {
            return
        }
        
        print("[NeteaseSniffer] 🔍 Found \(candidateFiles.count) candidate audio files in PID \(pid): \(candidateFiles.map { URL(fileURLWithPath: $0.path).lastPathComponent })")
        
        guard let parsed = decodeAudioFileHeader(atPath: filePath) else {
            print("[NeteaseSniffer] ⚠️ Failed to decode header of \(fileName)")
            return
        }
        
        self.lastDecodedFile = fileName
        self.lastDecodedRate = parsed.sampleRate
        
        // 1. Immediately emit detected format so DAC hardware switches instantly
        let detected = NeteaseTrackFormat(
            sampleRate: parsed.sampleRate,
            bitDepth: parsed.bitDepth,
            channels: parsed.channels,
            formatName: parsed.formatName,
            trackIdentifier: fileName,
            trackName: nil,
            artist: nil
        )
        print("[NeteaseSniffer] 🎯 Found playing track: \(fileName) -> \(parsed.formatName) \(Int(parsed.sampleRate)) Hz / \(parsed.bitDepth ?? 16)-bit")
        self.onFormatDetected?(detected)
        
        // 2. Enrich NowPlaying metadata on self.queue with strict track identity check
        if let getInfo = self.mrGetNowPlayingInfo {
            getInfo(self.queue) { [weak self] cfInfo in
                guard let self = self,
                      self.isRunning,
                      self.lastDecodedFile == fileName,
                      let info = cfInfo as? [String: Any] else { return }
                let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String
                let artist = info["kMRMediaRemoteNowPlayingInfoArtist"] as? String
                if title != nil || artist != nil {
                    let enriched = NeteaseTrackFormat(
                        sampleRate: parsed.sampleRate,
                        bitDepth: parsed.bitDepth,
                        channels: parsed.channels,
                        formatName: parsed.formatName,
                        trackIdentifier: fileName,
                        trackName: title,
                        artist: artist
                    )
                    self.onFormatDetected?(enriched)
                }
            }
        }
    }
    
    // MARK: - Audio Header Decoder
    internal func decodeAudioFileHeader(atPath path: String) -> (sampleRate: Float64, bitDepth: Int?, channels: Int, formatName: String)? {
        let fd = open(path, O_RDONLY)
        if fd == -1 {
            let err = errno
            if err == EPERM || err == EACCES {
                if !self.hasPermissionError {
                    print("[NeteaseSniffer] ⚠️ POSIX open failed (errno=\(err)). macOS Full Disk Access required to read NetEase cache.")
                    self.updatePermissionError(true)
                }
                return inferFormatFromCacheFilename(path: path)
            } else {
                print("[NeteaseSniffer] ⚠️ POSIX open failed for \(path): errno=\(err)")
            }
            return nil
        }
        defer { close(fd) }
        
        if self.hasPermissionError {
            self.updatePermissionError(false)
        }
        
        let isXORObfuscated = path.lowercased().contains(".uc!")
        
        func readDecryptedHeader(at offset: off_t, count: Int = 64) -> [UInt8]? {
            var buf = [UInt8](repeating: 0, count: count)
            let n = pread(fd, &buf, count, offset)
            guard n >= 24 else { return nil }
            if isXORObfuscated {
                for i in 0..<n { buf[i] ^= 0xA3 }
            }
            return Array(buf.prefix(n))
        }
        
        guard var data = readDecryptedHeader(at: 0) else {
            print("[NeteaseSniffer] ⚠️ Read too short from \(path)")
            return nil
        }
        
        // Skip leading ID3v2 tag (and any trailing zero padding) if present (common in FLAC & MP3 files)
        if data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33 && data.count >= 10 {
            let flags = data[5]
            let footerSize = (flags & 0x10) != 0 ? 10 : 0
            let tagSize = (Int(data[6] & 0x7F) << 21)
                        | (Int(data[7] & 0x7F) << 14)
                        | (Int(data[8] & 0x7F) << 7)
                        | Int(data[9] & 0x7F)
            var audioOffset = off_t(10 + tagSize + footerSize)
            var foundPostID3: [UInt8]? = nil
            // Scan up to 4 KB past the declared ID3v2 boundary to skip encoder zero-padding
            for _ in 0..<8 {
                guard let chunk = readDecryptedHeader(at: audioOffset, count: 512) else {
                    // Header not fully downloaded yet; return nil so we retry on next poll without caching MP3
                    return nil
                }
                if let firstNonZero = chunk.firstIndex(where: { $0 != 0x00 }) {
                    if chunk.count - firstNonZero >= 24 {
                        foundPostID3 = Array(chunk[firstNonZero...])
                    } else {
                        foundPostID3 = readDecryptedHeader(at: audioOffset + off_t(firstNonZero), count: 64)
                    }
                    break
                }
                audioOffset += off_t(chunk.count)
            }
            guard let postID3Data = foundPostID3 else {
                return nil
            }
            data = postID3Data
        }
        
        // A. FLAC Check: "fLaC" (0x66, 0x4C, 0x61, 0x43)
        if data.count >= 22 && data[0] == 0x66 && data[1] == 0x4C && data[2] == 0x61 && data[3] == 0x43 {
            let sr = (Int(data[18]) << 12) | (Int(data[19]) << 4) | (Int(data[20]) >> 4)
            let ch = ((Int(data[20]) >> 1) & 0x07) + 1
            let bps = (((Int(data[20]) & 1) << 4) | (Int(data[21]) >> 4)) + 1
            if sr >= 8000 && sr <= 768000 {
                return (sampleRate: Float64(sr), bitDepth: bps, channels: ch, formatName: "FLAC")
            } else {
                print("[NeteaseSniffer] ⚠️ Invalid FLAC sample rate: \(sr)")
            }
        }
        
        // B. MP3 Check: MPEG Audio Frame Sync (0xFF, 0xE0) supporting MPEG-1, MPEG-2, and MPEG-2.5
        if data.count >= 4 && data[0] == 0xFF && (data[1] & 0xE0) == 0xE0 {
            let versionBits = (data[1] >> 3) & 0x03
            let layerBits = (data[1] >> 1) & 0x03
            let srIndex = Int((data[2] >> 2) & 0x03)
            if versionBits != 0x01 && layerBits != 0x00 && srIndex < 3 {
                let mp3Rate: Float64
                switch versionBits {
                case 0x03: // MPEG-1
                    mp3Rate = [44100.0, 48000.0, 32000.0][srIndex]
                case 0x02: // MPEG-2
                    mp3Rate = [22050.0, 24000.0, 16000.0][srIndex]
                case 0x00: // MPEG-2.5
                    mp3Rate = [11025.0, 12000.0, 8000.0][srIndex]
                default:
                    mp3Rate = 44100.0
                }
                let channelMode = (data[3] >> 6) & 0x03
                let channels = (channelMode == 0x03) ? 1 : 2
                return (sampleRate: mp3Rate, bitDepth: 16, channels: channels, formatName: "MP3")
            }
        }
        
        // C. AAC / M4A / ALAC: "ftyp" at offset 4 — walk top-level MP4 boxes to inspect moov/.../alac
        if data.count >= 8 && data[4] == 0x66 && data[5] == 0x74 && data[6] == 0x79 && data[7] == 0x70 {
            if let alacInfo = parseMP4AlacAtom(fd: fd, xorObfuscated: isXORObfuscated) {
                return alacInfo
            }
            return (sampleRate: 44100.0, bitDepth: 16, channels: 2, formatName: "AAC")
        }
        
        let magic = data.prefix(4).map { String(format: "%02x", $0) }.joined(separator: " ")
        print("[NeteaseSniffer] ⚠️ Unknown audio magic: [\(magic)] for \(path)")
        return nil
    }

    private func parseMP4AlacAtom(fd: Int32, xorObfuscated: Bool) -> (sampleRate: Float64, bitDepth: Int, channels: Int, formatName: String)? {
        func readDecrypted(offset: off_t, count: Int) -> [UInt8]? {
            guard count > 0 else { return nil }
            var buf = [UInt8](repeating: 0, count: count)
            let n = pread(fd, &buf, count, offset)
            guard n > 0 else { return nil }
            if xorObfuscated {
                for i in 0..<n { buf[i] ^= 0xA3 }
            }
            return Array(buf.prefix(n))
        }

        // Walk top-level MP4 boxes to locate 'moov' (cap box count to prevent malformed loops)
        var cursor: off_t = 0
        var moovOffset: off_t? = nil
        var moovSize: Int = 0
        for _ in 0..<32 {
            guard let hdr = readDecrypted(offset: cursor, count: 16), hdr.count >= 8 else { break }
            let boxSize32 = (UInt64(hdr[0]) << 24) | (UInt64(hdr[1]) << 16) | (UInt64(hdr[2]) << 8) | UInt64(hdr[3])
            var boxSize: UInt64 = boxSize32
            var headerLen: off_t = 8
            if boxSize32 == 1 {
                guard hdr.count >= 16 else { break }
                boxSize = (UInt64(hdr[8]) << 56) | (UInt64(hdr[9]) << 48) | (UInt64(hdr[10]) << 40) | (UInt64(hdr[11]) << 32)
                        | (UInt64(hdr[12]) << 24) | (UInt64(hdr[13]) << 16) | (UInt64(hdr[14]) << 8) | UInt64(hdr[15])
                headerLen = 16
            }
            guard boxSize >= UInt64(headerLen) else { break }
            // 'moov' = 0x6D 0x6F 0x6F 0x76
            if hdr[4] == 0x6D && hdr[5] == 0x6F && hdr[6] == 0x6F && hdr[7] == 0x76 {
                moovOffset = cursor
                moovSize = Int(min(boxSize, 512 * 1024))
                break
            }
            let step = off_t(min(boxSize, UInt64(Int64.max / 2)))
            let (nextCursor, overflow) = cursor.addingReportingOverflow(step)
            guard !overflow else { break }
            cursor = nextCursor
        }

        guard let mOff = moovOffset, moovSize >= 36,
              let bytes = readDecrypted(offset: mOff, count: moovSize),
              bytes.count >= 36 else {
            return nil
        }

        // Child 'alac' specific config atom layout: [size=0x00000024 (4)][type='alac' (4)][ver+flags (4)][frameLen (4)][compat (1)][bitDepth (1)]...[sampleRate (4) at +32]
        for idx in 0...(bytes.count - 36) {
            if bytes[idx] == 0x00 && bytes[idx + 1] == 0x00 && bytes[idx + 2] == 0x00 && bytes[idx + 3] == 0x24 &&
               bytes[idx + 4] == 0x61 && bytes[idx + 5] == 0x6C && bytes[idx + 6] == 0x61 && bytes[idx + 7] == 0x63 {
                let bitDepth = Int(bytes[idx + 17])
                let sr = (UInt32(bytes[idx + 32]) << 24)
                       | (UInt32(bytes[idx + 33]) << 16)
                       | (UInt32(bytes[idx + 34]) << 8)
                       | UInt32(bytes[idx + 35])
                if sr >= 8000 && sr <= 768000 {
                    let validBit = (bitDepth == 16 || bitDepth == 24 || bitDepth == 32) ? bitDepth : 24
                    return (sampleRate: Float64(sr), bitDepth: validBit, channels: 2, formatName: "ALAC")
                }
            }
        }
        return nil
    }
    
    private func inferFormatFromCacheFilename(path: String) -> (sampleRate: Float64, bitDepth: Int?, channels: Int, formatName: String) {
        let fileName = URL(fileURLWithPath: path).lastPathComponent
        let parts = fileName.components(separatedBy: "-_-_")
        if parts.count >= 2 {
            let qualityTag = parts[1]
            let numericTag = Int(qualityTag) ?? 0
            // Normalize bps tags (e.g. 999000 -> 999) if greater than 10000
            let kbps = numericTag >= 10000 ? (numericTag / 1000) : numericTag
            
            switch kbps {
            case 2500...:
                print("[NeteaseSniffer] 🔮 Inferred from cache tag [\(qualityTag)]: FLAC Hi-Res 96000 Hz / 24-bit")
                return (sampleRate: 96000.0, bitDepth: 24, channels: 2, formatName: "FLAC (Hi-Res)")
            case 1500..<2500:
                print("[NeteaseSniffer] 🔮 Inferred from cache tag [\(qualityTag)]: FLAC Hi-Res 48000 Hz / 24-bit")
                return (sampleRate: 48000.0, bitDepth: 24, channels: 2, formatName: "FLAC (Hi-Res)")
            case 500..<1500:
                print("[NeteaseSniffer] 🔮 Inferred from cache tag [\(qualityTag)]: FLAC SQ 44100 Hz / 16-bit")
                return (sampleRate: 44100.0, bitDepth: 16, channels: 2, formatName: "FLAC (SQ)")
            case 200..<500:
                print("[NeteaseSniffer] 🔮 Inferred from cache tag [\(qualityTag)]: AAC/MP3 44100 Hz / 16-bit")
                return (sampleRate: 44100.0, bitDepth: 16, channels: 2, formatName: "MP3 (320k)")
            default:
                print("[NeteaseSniffer] 🔮 Inferred from cache tag [\(qualityTag)]: MP3/PCM 44100 Hz / 16-bit")
                return (sampleRate: 44100.0, bitDepth: 16, channels: 2, formatName: "MP3")
            }
        }
        return (sampleRate: 44100.0, bitDepth: 16, channels: 2, formatName: "PCM")
    }
}
