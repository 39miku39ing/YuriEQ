import AppKit
import CoreAudio
import Foundation
import ServiceManagement

@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    public static let shared = StatusBarController()
    
    private var statusItem: NSStatusItem?
    
    // Status cached state
    private var currentRate: Float64 = 44100.0
    private var currentBitDepth: Int? = 16
    private var isPlaying: Bool = false
    private var currentTrackName: String?
    private var currentArtist: String?
    
    // Menu items
    private let deviceInfoMenuItem = NSMenuItem(title: "🔊 正在检测设备...", action: nil, keyEquivalent: "")
    private let formatInfoMenuItem = NSMenuItem(title: "⚡️ 44.1 kHz • 16-bit", action: nil, keyEquivalent: "")
    private let trackInfoMenuItem = NSMenuItem(title: "⏹ 空闲中", action: nil, keyEquivalent: "")
    private let autoSwitchMenuItem = NSMenuItem(title: "自动采样率跟随 (Auto-Switch)", action: #selector(toggleAutoSwitch), keyEquivalent: "a")
    private let neteaseStatusItem = NSMenuItem(title: "🟢 网易云全自动免 SRC 嗅探器: 已启用", action: nil, keyEquivalent: "")
    private let neteasePermissionItem = NSMenuItem(title: "⚠️ 授予「完全磁盘访问权限」以精确读取网易云Hi-Res", action: #selector(openFullDiskAccessSettings), keyEquivalent: "")
    private let devicesSubMenu = NSMenu()
    private let ratesSubMenu = NSMenu()
    private let eqSubMenu = NSMenu()
    private let launchAtLoginMenuItem = NSMenuItem(title: "开机自启 (Launch at Login)", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    
    public override init() {
        super.init()
    }
    
    public func setup() {
        guard statusItem == nil else { return }
        
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = item
        
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        
        // 1. Info Header Section
        deviceInfoMenuItem.isEnabled = false
        formatInfoMenuItem.isEnabled = false
        trackInfoMenuItem.isEnabled = false
        
        menu.addItem(deviceInfoMenuItem)
        menu.addItem(formatInfoMenuItem)
        menu.addItem(trackInfoMenuItem)
        menu.addItem(NSMenuItem.separator())
        
        // 2. Control Section
        autoSwitchMenuItem.target = self
        autoSwitchMenuItem.state = AutoRateDaemon.shared.isAutoSwitchingEnabled ? .on : .off
        menu.addItem(autoSwitchMenuItem)
        
        neteaseStatusItem.isEnabled = false
        menu.addItem(neteaseStatusItem)
        
        neteasePermissionItem.target = self
        neteasePermissionItem.isHidden = true
        menu.addItem(neteasePermissionItem)
        
        NeteaseSniffer.shared.onPermissionStatusChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshMenuData()
            }
        }

        EQBridgeEngine.shared.onEQStateChanged = {
            DispatchQueue.main.async {
                StatusBarController.shared.refreshEQState()
                if EQWindowController.isInitialized {
                    EQWindowController.shared.handleExternalEQStateChange()
                }
            }
        }
        
        // Submenu: Audio Devices
        let devicesItem = NSMenuItem(title: "输出设备 (Audio Devices)", action: nil, keyEquivalent: "")
        devicesItem.submenu = devicesSubMenu
        menu.addItem(devicesItem)
        
        // Submenu: Manual Sample Rate
        let ratesItem = NSMenuItem(title: "手动锁定采样率 (Manual Rate)", action: nil, keyEquivalent: "")
        ratesItem.submenu = ratesSubMenu
        menu.addItem(ratesItem)
        
        // Submenu: 64-Bit Hi-Res EQ
        let eqItem = NSMenuItem(title: "🎛 均衡器 (64-bit Hi-Res EQ)", action: nil, keyEquivalent: "")
        eqItem.submenu = eqSubMenu
        menu.addItem(eqItem)
        menu.addItem(NSMenuItem.separator())
        
        // 3. System Section
        launchAtLoginMenuItem.target = self
        updateLaunchAtLoginState()
        menu.addItem(launchAtLoginMenuItem)
        
        let aboutItem = NSMenuItem(title: "关于 YuriEQ (v1.0.2)...", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)
        menu.addItem(NSMenuItem.separator())
        
        let quitItem = NSMenuItem(title: "退出 YuriEQ", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        
        item.menu = menu
        
        refreshMenuData()
        renderStatusButton()
    }
    
    // MARK: - Public State Updates
    public func update(
        sampleRate: Float64,
        bitDepth: Int? = nil,
        isPlaying: Bool? = nil,
        trackName: String? = nil,
        artist: String? = nil
    ) {
        if sampleRate > 0 {
            self.currentRate = sampleRate
            self.currentBitDepth = bitDepth.flatMap { $0 > 0 ? $0 : nil }
        }
        if let playing = isPlaying { self.isPlaying = playing }
        if let t = trackName {
            self.currentTrackName = t
            let trimmedArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.currentArtist = (trimmedArtist?.isEmpty == false) ? trimmedArtist : nil
        } else if let a = artist {
            let trimmedArtist = a.trimmingCharacters(in: .whitespacesAndNewlines)
            self.currentArtist = trimmedArtist.isEmpty ? nil : trimmedArtist
        }
        
        renderStatusButton()
        refreshMenuData()
        if EQWindowController.isInitialized {
            EQWindowController.shared.syncSlidersWithBands()
            EQWindowController.shared.updateDeviceMenu()
            EQWindowController.shared.updateLiveStatus()
        }
    }
    
    // MARK: - Render Status Bar Button
    private func renderStatusButton() {
        guard let button = statusItem?.button else { return }
        
        let rateStr = formatSampleRate(currentRate)
        let bitStr = (currentBitDepth != nil) ? "\(currentBitDepth!)b" : "PCM"
        let icon = isPlaying ? "🎵" : "💤"
        let eqBadge = EQBridgeEngine.shared.isEnabled ? " • EQ" : ""
        
        button.title = "\(icon) \(rateStr) / \(bitStr)\(eqBadge)"
    }
    
    private func formatSampleRate(_ rate: Float64) -> String {
        let khz = rate / 1000.0
        if khz.truncatingRemainder(dividingBy: 1.0) == 0 {
            return String(format: "%.0f kHz", khz)
        } else {
            return String(format: "%.1f kHz", khz)
        }
    }
    
    public func refreshEQState() {
        renderStatusButton()
    }

    public func menuWillOpen(_ menu: NSMenu) {
        refreshMenuData()
    }
    
    // MARK: - Refresh Menu Content
    private func refreshMenuData() {
        let hw = CoreAudioHardware.shared
        let daemon = AutoRateDaemon.shared
        autoSwitchMenuItem.state = daemon.isAutoSwitchingEnabled ? .on : .off
        
        let devID = daemon.targetDeviceID ?? hw.getDefaultOutputDeviceID()
        let devName = devID != nil ? hw.getDeviceName(id: devID!) : "未连接设备"
        
        let bridgeTag = EQBridgeEngine.shared.isEnabled ? " (CoreAudio Tap)" : ""
        deviceInfoMenuItem.title = "🔊 \(devName)\(bridgeTag)"
        let bitStr = currentBitDepth != nil ? "\(currentBitDepth!)-bit" : "PCM"
        let hiResLabel = currentRate > 48000 ? " (Hi-Res)" : ""
        let eqLabel = EQBridgeEngine.shared.isEnabled ? " • 64-bit EQ" : ""
        formatInfoMenuItem.title = "⚡️ \(formatSampleRate(currentRate)) • \(bitStr)\(hiResLabel)\(eqLabel)"
        
        if isPlaying, let track = currentTrackName, !track.isEmpty {
            let artistStr = (currentArtist?.isEmpty == false) ? " - \(currentArtist!)" : ""
            trackInfoMenuItem.title = "▶️ \(track)\(artistStr)"
        } else if isPlaying {
            trackInfoMenuItem.title = "▶️ 正在播放"
        } else {
            trackInfoMenuItem.title = "⏹ 空闲中"
        }
        
        // NetEase Permission & Status Refresh
        if NeteaseSniffer.shared.hasPermissionError {
            neteasePermissionItem.isHidden = false
            neteasePermissionItem.attributedTitle = NSAttributedString(
                string: "⚠️ 授予「完全磁盘访问权限」以精确读取网易云 (点击授权)",
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.boldSystemFont(ofSize: 13)
                ]
            )
            neteaseStatusItem.title = "🟡 网易云免 SRC: 智能标签推断中 (未授完全磁盘访问)"
        } else {
            neteasePermissionItem.isHidden = true
            neteaseStatusItem.title = "🟢 网易云全自动免 SRC 嗅探器: 已启用"
        }
        
        // Rebuild Devices Submenu
        devicesSubMenu.removeAllItems()
        let selectableDevices = hw.getSelectableOutputDevices()
        for dev in selectableDevices {
            let item = NSMenuItem(title: dev.name, action: #selector(selectDevice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = dev.id
            item.state = (dev.id == devID) ? .on : .off
            devicesSubMenu.addItem(item)
        }
        
        // Rebuild Rates Submenu
        ratesSubMenu.removeAllItems()
        let autoItem = NSMenuItem(title: "自动适应 (Auto)", action: #selector(selectAutoRate), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = daemon.isAutoSwitchingEnabled ? .on : .off
        ratesSubMenu.addItem(autoItem)
        ratesSubMenu.addItem(NSMenuItem.separator())
        
        if let devID = devID {
            let supported = hw.getAvailableSampleRates(id: devID)
            for rate in supported {
                let item = NSMenuItem(title: "\(formatSampleRate(rate)) (\(Int(rate)) Hz)", action: #selector(selectManualRate(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = rate
                item.state = (!daemon.isAutoSwitchingEnabled && abs(rate - currentRate) < 1.0) ? .on : .off
                ratesSubMenu.addItem(item)
            }
        }
        
        // Rebuild EQ Submenu
        rebuildEQSubmenu()
    }
    
    private func rebuildEQSubmenu() {
        eqSubMenu.removeAllItems()
        let eqEngine = EQBridgeEngine.shared
        
        let enableItem = NSMenuItem(title: "启用高保真均衡器 (Enable EQ)", action: #selector(toggleEQ), keyEquivalent: "e")
        enableItem.target = self
        enableItem.state = eqEngine.isEnabled ? .on : .off
        eqSubMenu.addItem(enableItem)
        
        let panelItem = NSMenuItem(title: "打开 64-Bit 均衡器与动态频谱 (EQ & Visualizer)...", action: #selector(openEQPanel), keyEquivalent: "")
        panelItem.target = self
        eqSubMenu.addItem(panelItem)

        let themeLabel = (StudioTheme.current == .artwork) ? "切换界面主题: ✦ 烛光交响绘卷 (点击切换亮色)" : "切换界面主题: ☀ 纯净亮色 (点击切换绘卷)"
        let themeItem = NSMenuItem(title: themeLabel, action: #selector(toggleEQTheme), keyEquivalent: "")
        themeItem.target = self
        eqSubMenu.addItem(themeItem)

        let perDeviceItem = NSMenuItem(title: "按输出设备独立记忆 EQ", action: #selector(togglePerDeviceEQFromMenu), keyEquivalent: "")
        perDeviceItem.target = self
        perDeviceItem.state = eqEngine.isPerDeviceEQEnabled ? .on : .off
        eqSubMenu.addItem(perDeviceItem)

        let preampDB = eqEngine.currentPreampDB
        let preampSuffix = (eqEngine.isAutoPreampEnabled && preampDB < -0.05) ? String(format: " (%.1f dB)", preampDB) : ""
        let autoPreampItem = NSMenuItem(title: "自动前级防削波\(preampSuffix)", action: #selector(toggleAutoPreampFromMenu), keyEquivalent: "")
        autoPreampItem.target = self
        autoPreampItem.state = eqEngine.isAutoPreampEnabled ? .on : .off
        eqSubMenu.addItem(autoPreampItem)

        let scopeHeader = NSMenuItem(
            title: "当前设备: \(eqEngine.activeDeviceName) (\(eqEngine.isPerDeviceEQEnabled ? "独立 EQ" : "全局 EQ"))",
            action: nil,
            keyEquivalent: ""
        )
        scopeHeader.isEnabled = false
        eqSubMenu.addItem(scopeHeader)
        eqSubMenu.addItem(NSMenuItem.separator())

        let customProfiles = EQProfileStore.shared.allCustomProfiles()
        if !customProfiles.isEmpty {
            let customHeader = NSMenuItem(title: "我的 EQ (自动记忆):", action: nil, keyEquivalent: "")
            customHeader.isEnabled = false
            eqSubMenu.addItem(customHeader)
            for profile in customProfiles {
                let item = NSMenuItem(title: "✦ \(profile.name)", action: #selector(selectCustomProfileFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = profile.id
                item.state = (eqEngine.activeCustomProfileID == profile.id) ? .on : .off
                eqSubMenu.addItem(item)
            }
            eqSubMenu.addItem(NSMenuItem.separator())
        }

        let presetHeader = NSMenuItem(title: "内置调音预设 (Presets):", action: nil, keyEquivalent: "")
        presetHeader.isEnabled = false
        eqSubMenu.addItem(presetHeader)

        var matchedBuiltIn = false
        for p in EQPreset.builtInPresets {
            let item = NSMenuItem(title: p.name, action: #selector(selectPresetFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = p
            let isMatch = (eqEngine.activeCustomProfileID == nil && eqEngine.currentPresetName == p.name)
            if isMatch { matchedBuiltIn = true }
            item.state = isMatch ? .on : .off
            eqSubMenu.addItem(item)
        }

        if eqEngine.activeCustomProfileID == nil && !matchedBuiltIn {
            let customItem = NSMenuItem(title: eqEngine.currentPresetName, action: nil, keyEquivalent: "")
            customItem.state = .on
            eqSubMenu.addItem(customItem)
        }
    }
    
    // MARK: - Menu Actions
    @objc private func toggleAutoSwitch() {
        let daemon = AutoRateDaemon.shared
        daemon.isAutoSwitchingEnabled.toggle()
        autoSwitchMenuItem.state = daemon.isAutoSwitchingEnabled ? .on : .off
        refreshMenuData()
    }
    
    @objc private func selectDevice(_ sender: NSMenuItem) {
        if let devID = sender.representedObject as? AudioObjectID {
            AutoRateDaemon.shared.switchOutputDevice(id: devID, followSystemDefault: true)
            refreshMenuData()
        } else if let name = sender.representedObject as? String {
            AutoRateDaemon.shared.selectDevice(name: name)
            EQBridgeEngine.shared.configureDevices(targetPhysicalName: name)
            refreshMenuData()
        }
    }
    
    @objc private func selectAutoRate() {
        let daemon = AutoRateDaemon.shared
        daemon.isAutoSwitchingEnabled = true
        autoSwitchMenuItem.state = .on
        refreshMenuData()
    }
    
    @objc private func selectManualRate(_ sender: NSMenuItem) {
        guard let rate = sender.representedObject as? Float64 else { return }
        let daemon = AutoRateDaemon.shared
        daemon.isAutoSwitchingEnabled = false
        autoSwitchMenuItem.state = .off
        
        daemon.applyManualSampleRate(rate)
        refreshMenuData()
    }
    
    @objc private func toggleEQ() {
        let engine = EQBridgeEngine.shared
        engine.isEnabled.toggle()
        renderStatusButton()
        refreshMenuData()
        if EQWindowController.isInitialized {
            EQWindowController.shared.syncSlidersWithBands()
            EQWindowController.shared.updateDeviceMenu()
            EQWindowController.shared.updateLiveStatus()
        }
    }
    
    @objc private func openEQPanel() {
        EQWindowController.shared.showPanel()
    }
    
    @objc private func toggleEQTheme() {
        let next: EQVisualTheme = (StudioTheme.current == .artwork) ? .frostedLight : .artwork
        StudioTheme.current = next
        if EQWindowController.isInitialized {
            EQWindowController.shared.applyTheme(next)
        } else {
            refreshMenuData()
        }
    }
    
    @objc private func togglePerDeviceEQFromMenu() {
        let next = !EQBridgeEngine.shared.isPerDeviceEQEnabled
        EQBridgeEngine.shared.setPerDeviceEQEnabled(next)
        refreshMenuData()
    }

    @objc private func toggleAutoPreampFromMenu() {
        EQBridgeEngine.shared.isAutoPreampEnabled.toggle()
        refreshMenuData()
        if EQWindowController.isInitialized {
            EQWindowController.shared.updateLiveStatus()
        }
    }

    @objc private func selectCustomProfileFromMenu(_ sender: NSMenuItem) {
        guard let profileID = sender.representedObject as? UUID else { return }
        EQBridgeEngine.shared.applyCustomProfile(id: profileID)
        renderStatusButton()
        refreshMenuData()
        if EQWindowController.isInitialized {
            EQWindowController.shared.handleExternalEQStateChange()
        }
    }

    @objc private func selectPresetFromMenu(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? EQPreset else { return }
        EQBridgeEngine.shared.applyBuiltInPreset(preset)
        renderStatusButton()
        refreshMenuData()
        if EQWindowController.isInitialized {
            EQWindowController.shared.handleExternalEQStateChange()
        }
    }
    
    @objc private func toggleLaunchAtLogin() {
        if Bundle.main.bundleIdentifier == "com.antigravity.yurieq" {
            let service = SMAppService.mainApp
            if service.status == .enabled {
                try? service.unregister()
            } else {
                try? service.register()
            }
        } else {
            let fm = FileManager.default
            let plistURL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/com.antigravity.yurieq.plist")
            if fm.fileExists(atPath: plistURL.path) {
                uninstallLaunchAgent()
            } else {
                installLaunchAgent(targetDevice: AutoRateDaemon.shared.preferredDeviceName)
            }
        }
        updateLaunchAtLoginState()
    }
    
    private func updateLaunchAtLoginState() {
        if Bundle.main.bundleIdentifier == "com.antigravity.yurieq" {
            launchAtLoginMenuItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        } else {
            let fm = FileManager.default
            let plistURL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/com.antigravity.yurieq.plist")
            launchAtLoginMenuItem.state = fm.fileExists(atPath: plistURL.path) ? .on : .off
        }
    }
    
    @objc private func showAbout() {
        let alert = NSAlert()
        alert.messageText = "YuriEQ (v1.0.2)"
        alert.informativeText = """
        macOS 64-bit 硬件级 31 段高保真均衡器与全局动态采样率直通控制器
        
        【v1.0.2 版本更新说明】
        • 超低后台功耗：Apple Music 日志流按需启停；Flat 直通旁路与静音 15s 自动休眠，待机功耗趋近 0%。
        • 零爆音切频：切频期间保持静音屏障不泄漏，引入异步淡出确认 + 80ms PLL 稳锁 + 40ms 零电平预热与 35ms 平滑淡入。
        
        【v1.0.1 版本更新说明】
        • 全新架构升级：正式更名为 YuriEQ，支持网易云音乐内核级免 SRC 与 31 段 64-bit 硬件 EQ。
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    
    @objc private func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([appURL])
    }
    
    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
