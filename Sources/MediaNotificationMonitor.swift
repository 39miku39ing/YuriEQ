import Foundation

public struct TrackMetadata: Sendable {
    public let appName: String
    public let trackName: String?
    public let artist: String?
    public let persistentID: String?
    public let trackKind: String?
    public let playerState: String
    public let sampleRate: Float64?
    public let isStreamingPlaceholderRate: Bool
    public let isNewTrack: Bool
}

public final class MediaNotificationMonitor: @unchecked Sendable {
    public static let shared = MediaNotificationMonitor()
    
    public var onTrackChanged: (@Sendable (TrackMetadata) -> Void)?
    public var onPlaybackStopped: (@Sendable (String) -> Void)?
    
    private let stateLock = NSLock()
    private var _isRunning = false
    private var isRunning: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _isRunning }
        set { stateLock.lock(); _isRunning = newValue; stateLock.unlock() }
    }
    private let workQueue = DispatchQueue(label: "com.antigravity.macautorate.media", qos: .utility)
    private var lastMusicTrackKey: String?
    
    private init() {}
    
    public func start() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            self.isRunning = true
            
            let center = DistributedNotificationCenter.default()
            center.addObserver(
                self,
                selector: #selector(self.handleMusicNotification(_:)),
                name: NSNotification.Name("com.apple.Music.playerInfo"),
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
            center.addObserver(
                self,
                selector: #selector(self.handleSpotifyNotification(_:)),
                name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
            
            self.workQueue.async { [weak self] in
                self?.checkMusicStatusInitial()
            }
        }
    }
    
    public func stop() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            self.isRunning = false
            DistributedNotificationCenter.default().removeObserver(self)
        }
    }
    
    // MARK: - Handlers
    @objc private func handleMusicNotification(_ notification: Notification) {
        let playerState = (notification.userInfo?["Player State"] as? String) ?? "Unknown"
        let notifTrackName = notification.userInfo?["Name"] as? String
        let notifArtist = notification.userInfo?["Artist"] as? String
        let notifPID: String?
        if let pidNum = notification.userInfo?["PersistentID"] as? NSNumber {
            notifPID = String(format: "%016llX", UInt64(bitPattern: pidNum.int64Value))
        } else {
            notifPID = nil
        }
        
        workQueue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            
            if playerState.lowercased() == "playing" {
                let info = self.queryAppleMusicTrackDetails()
                let trackName = notifTrackName ?? info.name
                let artist = notifArtist ?? info.artist
                let pid = notifPID ?? info.persistentID
                let trackKey = pid ?? "\(trackName ?? "")|\(artist ?? "")"
                
                let isNewTrack = (trackKey != self.lastMusicTrackKey)
                self.lastMusicTrackKey = trackKey
                
                // Apple Music online catalog tracks have kind "Apple Music AAC音频文件" / "Apple Music AAC audio file"
                // and report a static placeholder sample rate of 44100 in AppleScript until (and often even after)
                // lossless HLS negotiation completes.
                let kindLower = (info.kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isCloudCatalogTrack = kindLower.isEmpty
                    || kindLower.contains("apple music")
                    || kindLower.contains("aac")
                    || kindLower.contains("mpeg")
                    || kindLower.contains("unknown")
                let isPlaceholder44k = isCloudCatalogTrack && (info.sampleRate == nil || abs((info.sampleRate ?? 0) - 44100.0) < 1.0)
                
                let meta = TrackMetadata(
                    appName: "Music",
                    trackName: trackName,
                    artist: artist,
                    persistentID: pid,
                    trackKind: info.kind,
                    playerState: playerState,
                    sampleRate: info.sampleRate,
                    isStreamingPlaceholderRate: isPlaceholder44k,
                    isNewTrack: isNewTrack
                )
                self.onTrackChanged?(meta)
            } else {
                self.onPlaybackStopped?("Music")
            }
        }
    }
    
    @objc private func handleSpotifyNotification(_ notification: Notification) {
        let playerState = (notification.userInfo?["Player State"] as? String) ?? "Unknown"
        let trackName = notification.userInfo?["Name"] as? String
        let artist = notification.userInfo?["Artist"] as? String
        
        workQueue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            
            if playerState.lowercased() == "playing" {
                let meta = TrackMetadata(
                    appName: "Spotify",
                    trackName: trackName,
                    artist: artist,
                    persistentID: nil,
                    trackKind: "Spotify Ogg",
                    playerState: playerState,
                    sampleRate: 44100.0,
                    isStreamingPlaceholderRate: false,
                    isNewTrack: true
                )
                self.onTrackChanged?(meta)
            } else {
                self.onPlaybackStopped?("Spotify")
            }
        }
    }
    
    private func checkMusicStatusInitial() {
        let info = queryAppleMusicTrackDetails()
        guard info.state?.lowercased() == "playing" else { return }
        
        let trackKey = info.persistentID ?? "\(info.name ?? "")|\(info.artist ?? "")"
        self.lastMusicTrackKey = trackKey
        
        let kindLower = (info.kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isCloudCatalogTrack = kindLower.isEmpty
            || kindLower.contains("apple music")
            || kindLower.contains("aac")
            || kindLower.contains("mpeg")
            || kindLower.contains("unknown")
        let isPlaceholder44k = isCloudCatalogTrack && (info.sampleRate == nil || abs((info.sampleRate ?? 0) - 44100.0) < 1.0)
        
        let meta = TrackMetadata(
            appName: "Music",
            trackName: info.name,
            artist: info.artist,
            persistentID: info.persistentID,
            trackKind: info.kind,
            playerState: info.state ?? "playing",
            sampleRate: info.sampleRate,
            isStreamingPlaceholderRate: isPlaceholder44k,
            isNewTrack: true
        )
        onTrackChanged?(meta)
    }
    
    public func queryAppleMusicTrackDetails() -> (
        state: String?,
        sampleRate: Float64?,
        name: String?,
        artist: String?,
        kind: String?,
        persistentID: String?
    ) {
        let scriptSource = """
        if application "Music" is running then
            tell application "Music"
                if player state is playing then
                    set t to current track
                    return (player state as string) & "|||" & (sample rate of t as string) & "|||" & (name of t as string) & "|||" & (artist of t as string) & "|||" & (kind of t as string) & "|||" & (persistent ID of t as string)
                end if
            end tell
        end if
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", scriptSource]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let sema = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sema.signal() }
        do {
            try proc.run()
        } catch {
            return (nil, nil, nil, nil, nil, nil)
        }
        if sema.wait(timeout: .now() + 2.5) == .timedOut {
            if proc.isRunning { proc.terminate() }
            return (nil, nil, nil, nil, nil, nil)
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard proc.terminationStatus == 0,
              let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return (nil, nil, nil, nil, nil, nil)
        }
        let parts = raw.components(separatedBy: "|||")
        guard parts.count >= 6 else {
            return (nil, nil, nil, nil, nil, nil)
        }
        let state = parts[0].isEmpty ? nil : parts[0]
        let rateVal = Float64(parts[1]) ?? 0
        let sampleRate: Float64? = rateVal > 0 ? rateVal : nil
        let name = parts[2].isEmpty ? nil : parts[2]
        let artist = parts[3].isEmpty ? nil : parts[3]
        let kind = parts[4].isEmpty ? nil : parts[4]
        let pid = parts[5].isEmpty ? nil : parts[5]
        return (state, sampleRate, name, artist, kind, pid)
    }
    
    public func queryAppleMusicSampleRate() -> Float64? {
        return queryAppleMusicTrackDetails().sampleRate
    }
}
