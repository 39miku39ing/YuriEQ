import AppKit
import Foundation
import CoreAudio
import AVFoundation

// Disable block buffering for daemon logging
setbuf(__stdoutp, nil)
setbuf(__stderrp, nil)

func redirectOutputToLog() {
    // Keep terminal output when run interactively, and keep LaunchAgent-configured log files.
    if isatty(STDOUT_FILENO) != 0 { return }
    var st = stat()
    if fstat(STDOUT_FILENO, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { return }
    let logPath = "/tmp/yurieq.log"
    // Simple size cap: truncate when larger than 5 MB
    var lst = stat()
    let shouldTruncate = lstat(logPath, &lst) == 0 && lst.st_size > 5 * 1024 * 1024
    let flags = O_CREAT | O_WRONLY | O_NOFOLLOW | (shouldTruncate ? O_TRUNC : O_APPEND)
    let logFD = open(logPath, flags, 0o644)
    if logFD != -1 {
        dup2(logFD, STDOUT_FILENO)
        dup2(logFD, STDERR_FILENO)
        close(logFD)
    }
}

// Global lock file descriptor kept open across app lifetime
private var globalLockFD: Int32 = -1

func printUsage() {
    print("""
    YuriEQ (v1.0.2) - 64-bit Master Equalizer & Global Dynamic Sample Rate Controller for macOS
    Eliminates Mac SRC by automatically matching DAC sample rates to active audio streams.

    Usage:
      yurieq run [--device <name>] [--headless]  Run the dynamic rate switcher (default: Menu Bar mode)
      yurieq status                              Show all audio devices and supported sample rates
      yurieq eq                                  Open 31-Band Master Equalizer & Spectrum visualizer
      yurieq set <rate> [--device <name>]        Manually set device sample rate (e.g. 96000)
      yurieq install-service [--device <name>]   Install background LaunchAgent daemon
      yurieq uninstall-service                   Remove LaunchAgent daemon
      yurieq version                             Show version and release notes
      yurieq help                                Show this help message

    Features:
      • Real-time Menu Bar display: 🎵 96.0 kHz / 24-bit
      • 31-Band 64-bit CoreAudio Process Tap Master Equalizer & 60 FPS vDSP Spectrum
      • Zero polling / Ultra-low CPU (< 0.05%)
      • Automatic Apple Music & NetEase Cloud Music Lossless & Hi-Res sample rate switching
      • DAC protection with anti-jitter debouncing and integer-multiple scaling

    Examples:
      yurieq run
      yurieq run --device "J.C Acoustics"
      yurieq set 96000
    """)
}

func printStatus() {
    let hw = CoreAudioHardware.shared
    let devices = hw.getAllOutputDevices()
    let defaultID = hw.getDefaultOutputDeviceID()
    
    print("=== YuriEQ Audio Output Devices ===")
    for dev in devices {
        let isDef = (dev.id == defaultID) ? " [Default Output]" : ""
        let isRunning = hw.isDeviceRunning(id: dev.id) ? " (Playing)" : " (Idle)"
        let bitDepth = hw.getDevicePhysicalBitDepth(id: dev.id).map { "\($0)-bit" } ?? "Unknown"
        print("• [\(dev.id)] \(dev.name)\(isDef)\(isRunning)")
        print("    UID: \(dev.uid)")
        print("    Current Rate: \(Int(dev.currentSampleRate)) Hz | Bit Depth: \(bitDepth)")
        print("    Supported Rates: \(dev.supportedSampleRates.map { "\(Int($0))" }.joined(separator: ", "))")
    }
}

func parseDeviceArg(args: [String]) -> String? {
    if let idx = args.firstIndex(of: "--device"), idx + 1 < args.count {
        return args[idx + 1]
    }
    return nil
}

func installLaunchAgent(targetDevice: String?) {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let launchAgentsDir = home.appendingPathComponent("Library/LaunchAgents")
    let plistURL = launchAgentsDir.appendingPathComponent("com.antigravity.yurieq.plist")
    
    let execPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let resolvedExecPath = (execPath.hasPrefix("/") ? execPath : URL(fileURLWithPath: execPath).path)
    
    var programArgs = [resolvedExecPath, "run"]
    if let dev = targetDevice {
        programArgs.append(contentsOf: ["--device", dev])
    }
    
    let logDir = home.appendingPathComponent("Library/Logs/YuriEQ")
    try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
    let stdoutPath = logDir.appendingPathComponent("daemon.log").path
    let stderrPath = logDir.appendingPathComponent("error.log").path
    
    // Improved plist with conditional KeepAlive and BTM association (macOS 13/14/15 compliant)
    let plistDict: [String: Any] = [
        "Label": "com.antigravity.yurieq",
        "ProgramArguments": programArgs,
        "RunAtLoad": true,
        "KeepAlive": [
            "SuccessfulExit": false
        ],
        "AssociatedBundleIdentifiers": [
            "com.antigravity.yurieq"
        ],
        "ThrottleInterval": 5,
        "ProcessType": "Interactive",
        "StandardOutPath": stdoutPath,
        "StandardErrorPath": stderrPath
    ]
    
    do {
        try fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        try data.write(to: plistURL)
        // Unload any previously loaded instance first so re-install picks up new arguments
        let bootoutProc = Process()
        bootoutProc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        bootoutProc.arguments = ["bootout", "gui/\(getuid())", plistURL.path]
        bootoutProc.standardError = FileHandle.nullDevice
        bootoutProc.standardOutput = FileHandle.nullDevice
        if (try? bootoutProc.run()) != nil {
            bootoutProc.waitUntilExit()
        }
        let bootProc = Process()
        bootProc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        bootProc.arguments = ["bootstrap", "gui/\(getuid())", plistURL.path]
        var bootOK = false
        if (try? bootProc.run()) != nil {
            bootProc.waitUntilExit()
            bootOK = bootProc.terminationStatus == 0
        }
        if bootOK {
            print("✅ LaunchAgent installed to: \(plistURL.path)")
        } else {
            print("❌ LaunchAgent plist written to \(plistURL.path), but launchctl bootstrap failed.")
        }
    } catch {
        print("❌ Failed to create LaunchAgent: \(error)")
    }
}

func uninstallLaunchAgent() {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let plistURL = home.appendingPathComponent("Library/LaunchAgents/com.antigravity.yurieq.plist")
    
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    proc.arguments = ["bootout", "gui/\(getuid())", plistURL.path]
    if (try? proc.run()) != nil {
        proc.waitUntilExit()
    }
    
    try? fm.removeItem(at: plistURL)
    print("✅ LaunchAgent uninstalled.")
}

let daemonLockPath = "/tmp/com.antigravity.yurieq.lock"

func registerRemoteControlNotifications() {
    DistributedNotificationCenter.default().addObserver(
        forName: NSNotification.Name("com.antigravity.yurieq.setSampleRate"),
        object: nil,
        queue: .main
    ) { notification in
        guard let userInfo = notification.userInfo else { return }
        let parsedRate: Float64?
        if let num = userInfo["rate"] as? NSNumber {
            parsedRate = num.doubleValue
        } else if let dbl = userInfo["rate"] as? Double {
            parsedRate = dbl
        } else {
            parsedRate = nil
        }
        guard let rate = parsedRate, rate > 0 else { return }
        let rawDevice = userInfo["device"] as? String
        let filter = (rawDevice?.isEmpty == false) ? rawDevice : nil
        AutoRateDaemon.shared.applyManualSampleRate(rate, deviceFilter: filter)
    }
}

func isDaemonLockActive() -> Bool {
    let fd = open(daemonLockPath, O_RDONLY)
    guard fd != -1 else { return false }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK {
        return true
    }
    flock(fd, LOCK_UN)
    return false
}

// MARK: - App Delegate for AppKit lifecycle
final class AppDelegate: NSObject, NSApplicationDelegate {
    let targetDevice: String?
    
    init(targetDevice: String?) {
        self.targetDevice = targetDevice
        super.init()
    }
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.setup()
        
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.antigravity.yurieq.openEQ"),
            object: nil,
            queue: .main
        ) { _ in
            DispatchQueue.main.async {
                EQWindowController.shared.showPanel()
            }
        }
        registerRemoteControlNotifications()
        
        // Modern macOS 14.2+ uses native CoreAudio Process Tap (Zero Microphone, Zero Orange Dot)
        if #available(macOS 14.2, *) {
            // Pure user-space zero-dot audio tap
        } else {
            // Prompt for Audio Input (Microphone) permission required by macOS TCC for BlackHole fallback
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    print("🎤 [TCC] Audio input authorization result: \(granted)")
                    if granted {
                        DispatchQueue.main.async {
                            EQBridgeEngine.shared.configureDevices()
                            EQWindowController.shared.updateLiveStatus()
                        }
                    }
                }
            }
        }
        
        AutoRateDaemon.shared.start(targetName: targetDevice)
        print("🖥️ [UI] Status Bar Item activated. Real-time sample rate & bit depth displayed in macOS menu bar.")
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        print("🛑 Application terminating. Stopping daemon...")
        EQWindowController.stopVisualizerIfLoaded()
        AutoRateDaemon.shared.stop()
        EQBridgeEngine.shared.shutdown()
    }
}

// MARK: - Main Entry Point
let rawArgs = Array(CommandLine.arguments.dropFirst())
// Filter out macOS LaunchServices parameters like -psn_0_xxxxxx
let args = rawArgs.filter { !$0.hasPrefix("-psn") }

let command: String
if let first = args.first {
    if first.hasPrefix("-") && !["-h", "--help", "-v", "--version"].contains(first) {
        // Option passed directly (e.g. -NSDocumentRevisionsDebugMode) defaults to "run"
        command = "run"
    } else {
        command = first
    }
} else {
    command = "run"
}

let deviceFilter = parseDeviceArg(args: args)

switch command {
case "status":
    printStatus()

case "set":
    guard args.count >= 2, let rate = Float64(args[1]), rate.isFinite, rate > 0 else {
        print("Error: Missing or invalid sample rate value. Example: yurieq set 96000")
        exit(1)
    }
    let hw = CoreAudioHardware.shared
    var targetID = hw.getDefaultOutputDeviceID()
    let effectiveFilter = deviceFilter ?? (isDaemonLockActive()
        ? (UserDefaults(suiteName: "com.antigravity.yurieq")?.string(forKey: "PreferredDeviceName")
            ?? UserDefaults.standard.string(forKey: "PreferredDeviceName"))
        : nil)
    if let filter = effectiveFilter {
        let devs = hw.getAllOutputDevices()
        if let found = devs.first(where: { $0.name.localizedCaseInsensitiveContains(filter) }) {
            targetID = found.id
        } else if deviceFilter != nil {
            print("Error: No output device matches \"\(filter)\".")
            exit(1)
        }
    }
    guard let devID = targetID else {
        print("Error: Target output device not found.")
        exit(1)
    }
    let name = hw.getDeviceName(id: devID)
    let supported = hw.getAvailableSampleRates(id: devID)
    guard supported.contains(where: { abs($0 - rate) < 1.0 }) else {
        print("Error: Sample rate \(Int(rate)) Hz is not supported by \"\(name)\".")
        print("Supported: \(supported.map { "\(Int($0))" }.joined(separator: ", "))")
        exit(1)
    }
    if isDaemonLockActive() {
        var info: [AnyHashable: Any] = ["rate": NSNumber(value: rate)]
        if let filter = deviceFilter {
            info["device"] = filter
        }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.antigravity.yurieq.setSampleRate"),
            object: nil,
            userInfo: info,
            deliverImmediately: true
        )
        let deadline = Date().addingTimeInterval(2.0)
        var confirmed = false
        while Date() < deadline {
            if let cur = hw.getNominalSampleRate(id: devID), abs(cur - rate) < 1.0 {
                confirmed = true
                break
            }
            usleep(25_000)
        }
        if confirmed {
            print("✅ Successfully set \"\(name)\" sample rate to \(Int(rate)) Hz (via YuriEQ pop-free engine)")
        } else {
            print("❌ Timed out waiting for YuriEQ daemon to switch \"\(name)\" to \(Int(rate)) Hz.")
            exit(1)
        }
    } else if hw.setNominalSampleRate(id: devID, sampleRate: rate) {
        print("✅ Successfully set \"\(name)\" sample rate to \(Int(rate)) Hz")
    } else {
        print("❌ Failed to set sample rate.")
        exit(1)
    }

case "install-service":
    installLaunchAgent(targetDevice: deviceFilter)

case "uninstall-service":
    uninstallLaunchAgent()

case "eq":
    DistributedNotificationCenter.default().postNotificationName(
        NSNotification.Name("com.antigravity.yurieq.openEQ"),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    print("🎛 [YuriEQ] Sent request to open Master Equalizer & Spectrum Analyzer window.")

case "version", "-v", "--version":
    print("""
    YuriEQ Version 1.0.2 (Build 102) - Universal 2 (Apple Silicon & Intel)
    
    【v1.0.2 版本更新说明 / Release Notes】
    • [超低功耗] Apple Music 日志流按需启停（--process 过滤 + 闲置 15s 自动释放），待机 0% 子进程开销。
    • [智能休眠] Process Tap 支持 Flat 直通零功耗旁路与全系统静音 15s 自动休眠，释放 USB DAC 与 coreaudiod。
    • [事件驱动] 网易云嗅探器接入 NSWorkspace 进程启停通知，未打开时 0 唤醒。
    • [无爆音切频] 切频期间保持 .muted 静音屏障不断开，同步等待 25ms 淡出 + 80ms USB PLL 稳锁 + 40ms 零电平预热 + 35ms 淡入。
    
    【v1.0.1 版本更新说明 / Release Notes】
    • [全新架构] 深度重命名为 YuriEQ，集成专业 31 段高保真均衡器与动态采样率引擎。
    • [网易云免SRC] 新增基于 macOS 内核 libproc 的文件描述符 (FD) 智能嗅探引擎，彻底消除网易云软重采样。
    • [双轨音频解码] 支持 0xA3 实时异或流式头解码与网易云无损缓存品质标签推断回退。
    • [前置ID3v2兼容] 独家支持前置 ID3v2 标签 FLAC 识别与 28-bit Synchsafe 长度计算，杜绝 Hi-Res 误判。
    • [微秒切歌防抖] 引入切歌缓冲双周期防抖与 MediaRemote 专有队列时序锁，杜绝切歌硬件跳变。
    • [系统沙盒引导] 状态栏菜单新增一键打开系统设置授予「完全磁盘访问权限」并自动定位。
    • [CoreAudio Tap] macOS 14.2+ 硬件级零延迟 Process Tap，无麦克风权限要求，无系统橙色录音圆点。
    """)

case "run":
    redirectOutputToLog()
    // 1. Single-Instance Guard: Check running bundle instances
    if let bundleID = Bundle.main.bundleIdentifier {
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if runningApps.count > 1 {
            print("⚠️ YuriEQ is already running (Bundle ID: \(bundleID)). Exiting duplicate instance.")
            exit(0)
        }
    }
    
    // 2. Single-Instance Guard: POSIX lock for both CLI and App bundle
    globalLockFD = open(daemonLockPath, O_CREAT | O_RDWR, 0o600)
    if globalLockFD == -1 || flock(globalLockFD, LOCK_EX | LOCK_NB) != 0 {
        print("⚠️ Another YuriEQ instance holds the process lock. Exiting duplicate instance.")
        exit(0)
    }
    
    let isHeadless = args.contains("--headless")
    
    if !isHeadless {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate(targetDevice: deviceFilter)
        app.delegate = delegate

        // Route SIGINT/SIGTERM through NSApp.terminate so applicationWillTerminate cleanup runs
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let guiSigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        guiSigInt.setEventHandler { NSApplication.shared.terminate(nil) }
        guiSigInt.resume()
        let guiSigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        guiSigTerm.setEventHandler { NSApplication.shared.terminate(nil) }
        guiSigTerm.resume()

        withExtendedLifetime((delegate, guiSigInt, guiSigTerm)) {
            app.run()
        }
    } else {
        print("🖥️ [CLI] Running in headless daemon mode.")
        registerRemoteControlNotifications()
        let daemon = AutoRateDaemon.shared
        daemon.isHeadlessMode = true
        daemon.start(targetName: deviceFilter)
        
        // Ignore default POSIX signals and handle safely via GCD DispatchSource
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        
        let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigIntSource.setEventHandler {
            print("\nInterrupted. Shutting down...")
            AutoRateDaemon.shared.stop()
            exit(0)
        }
        sigIntSource.resume()
        
        let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigTermSource.setEventHandler {
            print("\nTerminated. Shutting down...")
            AutoRateDaemon.shared.stop()
            exit(0)
        }
        sigTermSource.resume()
        
        withExtendedLifetime((sigIntSource, sigTermSource)) {
            RunLoop.main.run()
        }
    }

case "help", "--help", "-h":
    printUsage()

default:
    print("Unknown command: \(command)")
    printUsage()
    exit(1)
}
