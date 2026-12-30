import AppKit
import CoreAudio
import Foundation
import AVFoundation

@MainActor
private final class StudioStatusLEDView: NSView {
    var isOn: Bool = true {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 12) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dotRect = CGRect(x: 2.5, y: 2.5, width: 7.0, height: 7.0)
        ctx.saveGState()
        if isOn {
            ctx.setShadow(offset: .zero, blur: 4.5, color: StudioTheme.emeraldLED.withAlphaComponent(0.9).cgColor)
            ctx.setFillColor(StudioTheme.emeraldLED.cgColor)
        } else {
            ctx.setFillColor(StudioTheme.slateMuted.cgColor)
        }
        ctx.fillEllipse(in: dotRect)
        ctx.restoreGState()
    }
}

@MainActor
public final class EQWindowController: NSWindowController, NSWindowDelegate, NSMenuDelegate {
    public private(set) static var isInitialized = false
    public static func stopVisualizerIfLoaded() {
        if isInitialized {
            shared.visualizerView?.stopAnimation()
        }
    }
    public static let shared: EQWindowController = {
        isInitialized = true
        return EQWindowController()
    }()

    private var chassisView: StudioChassisView!
    private var visualEffect: NSVisualEffectView!
    private var stageBezel: StudioStageBezelView!
    private var visualizerView: SpectrumVisualizerView!
    private var faderBoard: EQFaderBoardView!

    private enum PresetMenuEntry {
        case customProfile(UUID)
        case builtIn(EQPreset)
        case createNew
        case duplicateCurrent
        case renameActive
        case deleteActive
        case customPlaceholder
    }

    private enum DeviceMenuEntry {
        case switchToDevice(id: AudioObjectID, uid: String, name: String)
        case togglePerDevice
        case copyToDevice(uid: String, name: String)
        case applyFromDevice(uid: String)
        case resetDevice(uid: String)
        case resetCurrentDevice
        case infoOnly
    }

    // Header controls
    private let brandLabel = NSTextField(labelWithString: "YuriEQ")
    private let specLabel = NSTextField(labelWithString: "频谱")
    private var powerButton: StudioPowerButton!
    private var isDeviceMenuOpen = false
    private var isPresetMenuOpen = false

    private var modeSegmented: StudioSegmentedControl!
    private var visualizerSegmented: StudioSegmentedControl!
    private var presetContainer: StudioPresetContainer!
    private let presetPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var newEQButton: StudioActionButton!
    private var resetButton: StudioActionButton!
    private var bitBadge: StudioBadgeView!

    // Footer telemetry
    private let footerDivider = NSView()
    private let statusLED = StudioStatusLEDView(frame: .zero)
    private let statusTextLabel = NSTextField(labelWithString: "64-bit EQ 已生效")
    private let dotSep = NSTextField(labelWithString: "·")
    private var deviceSelectorContainer: StudioDeviceSelectorContainer!
    private let devicePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var perDeviceToggleButton: StudioPerDeviceToggleButton!
    private var themeToggleButton: StudioThemeToggleButton!
    private let rateBadge = StudioBadgeView(text: "48.0 kHz", accentColor: StudioTheme.primaryAccent)
    private let engineBadge = StudioBadgeView(text: "CoreAudio Tap · 零重采样", accentColor: StudioTheme.textSecondary)
    private var autoPreampButton: StudioAutoPreampButton!

    private final class EQStudioPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        var onLeftMouseDown: ((NSPoint) -> Void)?

        override func sendEvent(_ event: NSEvent) {
            if event.type == .leftMouseDown {
                onLeftMouseDown?(event.locationInWindow)
            }
            super.sendEvent(event)
        }
    }

    private init() {
        let initialMode = EQBridgeEngine.shared.currentMode
        let initWidth: CGFloat = (initialMode == .thirtyOneBand) ? 1120 : 940
        let initHeight: CGFloat = 448

        let panel = EQStudioPanel(
            contentRect: NSRect(x: 0, y: 0, width: initWidth, height: initHeight),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "YuriEQ • 64-Bit Master Equalizer"
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.appearance = NSAppearance(named: StudioTheme.isArtwork ? .darkAqua : .aqua)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.center()

        super.init(window: panel)
        panel.delegate = self
        setupUI(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI(in window: NSWindow) {
        let targetAppearance = NSAppearance(named: StudioTheme.isArtwork ? .darkAqua : .aqua)

        visualEffect = NSVisualEffectView(frame: window.contentView!.bounds)
        visualEffect.autoresizingMask = [.width, .height]
        visualEffect.material = StudioTheme.isArtwork ? .hudWindow : .underWindowBackground
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.appearance = targetAppearance
        window.contentView = visualEffect

        chassisView = StudioChassisView(frame: visualEffect.bounds)
        chassisView.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(chassisView)

        // 1. Unified Header Bar
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        chassisView.addSubview(headerView)

        brandLabel.font = .systemFont(ofSize: 14.0, weight: .bold)
        brandLabel.textColor = StudioTheme.textPrimary
        brandLabel.translatesAutoresizingMaskIntoConstraints = false

        bitBadge = StudioBadgeView(text: "64-BIT", accentColor: StudioTheme.primaryAccent, fontSize: 9.0)
        bitBadge.translatesAutoresizingMaskIntoConstraints = false

        powerButton = StudioPowerButton(frame: .zero)
        powerButton.isOn = EQBridgeEngine.shared.isEnabled
        powerButton.target = self
        powerButton.action = #selector(powerButtonToggled(_:))
        powerButton.translatesAutoresizingMaskIntoConstraints = false

        let leftGroup = NSStackView(views: [brandLabel, bitBadge, powerButton])
        leftGroup.orientation = .horizontal
        leftGroup.alignment = .centerY
        leftGroup.spacing = 8.0
        leftGroup.translatesAutoresizingMaskIntoConstraints = false

        modeSegmented = StudioSegmentedControl(
            labels: ["31 段", "10 段"],
            selectedSegment: (EQBridgeEngine.shared.currentMode == .thirtyOneBand) ? 0 : 1,
            target: self,
            action: #selector(modeChanged(_:))
        )
        modeSegmented.translatesAutoresizingMaskIntoConstraints = false

        specLabel.font = .systemFont(ofSize: 11.0, weight: .medium)
        specLabel.textColor = StudioTheme.textTertiary
        specLabel.translatesAutoresizingMaskIntoConstraints = false

        let initialStyleIndex = UserDefaults.standard.object(forKey: "SpectrumVisualStyle") as? Int ?? 2
        let clampedStyle = min(max(0, initialStyleIndex), 3)
        if let style = SpectrumAnalyzer.VisualStyle(rawValue: clampedStyle) {
            SpectrumAnalyzer.shared.visualStyle = style
        }
        visualizerSegmented = StudioSegmentedControl(
            labels: ["柱状", "曲线", "双显", "关闭"],
            selectedSegment: clampedStyle,
            target: self,
            action: #selector(visualizerStyleChanged(_:))
        )
        visualizerSegmented.translatesAutoresizingMaskIntoConstraints = false

        let centerGroup = NSStackView(views: [modeSegmented, specLabel, visualizerSegmented])
        centerGroup.orientation = .horizontal
        centerGroup.alignment = .centerY
        centerGroup.spacing = 8.0
        centerGroup.translatesAutoresizingMaskIntoConstraints = false

        presetContainer = StudioPresetContainer(frame: .zero)
        presetContainer.translatesAutoresizingMaskIntoConstraints = false
        presetPopUp.isBordered = false
        presetPopUp.font = .systemFont(ofSize: 11.5, weight: .medium)
        presetPopUp.lineBreakMode = .byTruncatingTail
        presetPopUp.appearance = targetAppearance
        (presetPopUp.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        presetPopUp.target = self
        presetPopUp.action = #selector(presetChanged(_:))
        presetPopUp.translatesAutoresizingMaskIntoConstraints = false
        presetContainer.addSubview(presetPopUp)
        updatePresetsMenu()

        newEQButton = StudioActionButton(title: "+ 新建", target: self, action: #selector(promptCreateNewEQ))
        newEQButton.toolTip = "新建自定义 EQ 方案并自动记忆"
        newEQButton.translatesAutoresizingMaskIntoConstraints = false

        resetButton = StudioActionButton(title: "归零", target: self, action: #selector(resetToFlat))
        resetButton.toolTip = "将当前所有频段归零 (Flat)"
        resetButton.translatesAutoresizingMaskIntoConstraints = false

        let rightGroup = NSStackView(views: [presetContainer, newEQButton, resetButton])
        rightGroup.orientation = .horizontal
        rightGroup.alignment = .centerY
        rightGroup.spacing = 6.0
        rightGroup.translatesAutoresizingMaskIntoConstraints = false

        headerView.addSubview(leftGroup)
        headerView.addSubview(centerGroup)
        headerView.addSubview(rightGroup)

        // 2. Recessed Stage (Spectrum bottom layer + Custom Fader Board top layer)
        stageBezel = StudioStageBezelView(frame: .zero)
        stageBezel.translatesAutoresizingMaskIntoConstraints = false
        chassisView.addSubview(stageBezel)

        visualizerView = SpectrumVisualizerView(frame: .zero)
        visualizerView.translatesAutoresizingMaskIntoConstraints = false
        stageBezel.addSubview(visualizerView)

        faderBoard = EQFaderBoardView(frame: .zero)
        faderBoard.translatesAutoresizingMaskIntoConstraints = false
        faderBoard.bands = EQBridgeEngine.shared.bands
        faderBoard.isEQEnabled = EQBridgeEngine.shared.isEnabled
        faderBoard.onBandGainChanged = { [weak self] idx, gainDB in
            self?.handleSingleBandEdit(index: idx, gainDB: gainDB)
        }
        faderBoard.onBatchBandGainsChanged = { [weak self] updates in
            self?.handleBatchBandEdits(updates)
        }
        stageBezel.addSubview(faderBoard)

        if let studioPanel = window as? EQStudioPanel {
            studioPanel.onLeftMouseDown = { [weak self] windowPt in
                guard let self = self, self.faderBoard.shouldDismissEditorForWindowClick(windowPt) else { return }
                let presetHit = self.presetContainer.convert(self.presetContainer.bounds, to: nil).contains(windowPt)
                let resetHit = self.resetButton.convert(self.resetButton.bounds, to: nil).contains(windowPt)
                self.faderBoard.dismissInlineEditor(commit: !(presetHit || resetHit))
            }
        }

        // 3. Footer Telemetry Strip
        footerDivider.wantsLayer = true
        footerDivider.layer?.backgroundColor = StudioTheme.dividerColor.cgColor
        footerDivider.translatesAutoresizingMaskIntoConstraints = false
        chassisView.addSubview(footerDivider)

        let footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false
        chassisView.addSubview(footerView)

        statusLED.translatesAutoresizingMaskIntoConstraints = false
        statusTextLabel.font = .systemFont(ofSize: 11.0, weight: .semibold)
        statusTextLabel.textColor = StudioTheme.textPrimary
        statusTextLabel.translatesAutoresizingMaskIntoConstraints = false

        dotSep.font = .systemFont(ofSize: 11.0, weight: .bold)
        dotSep.textColor = StudioTheme.textTertiary
        dotSep.translatesAutoresizingMaskIntoConstraints = false

        deviceSelectorContainer = StudioDeviceSelectorContainer(frame: .zero)
        deviceSelectorContainer.toolTip = "切换输出设备并自动载入该设备的独立 EQ"
        deviceSelectorContainer.translatesAutoresizingMaskIntoConstraints = false

        devicePopUp.isBordered = false
        devicePopUp.font = .systemFont(ofSize: 11.0, weight: .medium)
        devicePopUp.appearance = targetAppearance
        devicePopUp.lineBreakMode = .byTruncatingTail
        (devicePopUp.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        devicePopUp.target = self
        devicePopUp.action = #selector(deviceMenuItemSelected(_:))
        devicePopUp.translatesAutoresizingMaskIntoConstraints = false
        deviceSelectorContainer.addSubview(devicePopUp)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(devicePopUpWillPopUp),
            name: NSPopUpButton.willPopUpNotification,
            object: devicePopUp
        )

        perDeviceToggleButton = StudioPerDeviceToggleButton(target: self, action: #selector(togglePerDeviceEQ))
        perDeviceToggleButton.isPerDevice = EQBridgeEngine.shared.isPerDeviceEQEnabled
        perDeviceToggleButton.toolTip = "开启后按输出设备独立记忆和自动切换 EQ"
        perDeviceToggleButton.translatesAutoresizingMaskIntoConstraints = false

        let footerLeft = NSStackView(views: [statusLED, statusTextLabel, dotSep, deviceSelectorContainer, perDeviceToggleButton])
        footerLeft.orientation = .horizontal
        footerLeft.alignment = .centerY
        footerLeft.spacing = 6.0
        footerLeft.translatesAutoresizingMaskIntoConstraints = false

        themeToggleButton = StudioThemeToggleButton(target: self, action: #selector(toggleTheme))
        themeToggleButton.translatesAutoresizingMaskIntoConstraints = false
        rateBadge.translatesAutoresizingMaskIntoConstraints = false
        engineBadge.translatesAutoresizingMaskIntoConstraints = false
        autoPreampButton = StudioAutoPreampButton(target: self, action: #selector(toggleAutoPreamp))
        autoPreampButton.isAutoPreampEnabled = EQBridgeEngine.shared.isAutoPreampEnabled
        autoPreampButton.preampDB = EQBridgeEngine.shared.currentPreampDB
        autoPreampButton.toolTip = "严格前级余量：开启后按曲线峰值提前整体衰减；关闭时保留原声响度，由内置透明前瞻限幅器保护瞬态不削波"
        autoPreampButton.translatesAutoresizingMaskIntoConstraints = false

        let footerRight = NSStackView(views: [themeToggleButton, rateBadge, engineBadge, autoPreampButton])
        footerRight.orientation = .horizontal
        footerRight.alignment = .centerY
        footerRight.spacing = 6.0
        footerRight.translatesAutoresizingMaskIntoConstraints = false

        footerView.addSubview(footerLeft)
        footerView.addSubview(footerRight)

        let centerXConstraint = centerGroup.centerXAnchor.constraint(equalTo: headerView.centerXAnchor)
        centerXConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            chassisView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            chassisView.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            chassisView.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            chassisView.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),

            headerView.topAnchor.constraint(equalTo: chassisView.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: chassisView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: chassisView.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 50.0),

            leftGroup.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 74.0),
            leftGroup.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            centerXConstraint,
            centerGroup.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            centerGroup.leadingAnchor.constraint(greaterThanOrEqualTo: leftGroup.trailingAnchor, constant: 12.0),

            rightGroup.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -16.0),
            rightGroup.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            rightGroup.leadingAnchor.constraint(greaterThanOrEqualTo: centerGroup.trailingAnchor, constant: 12.0),

            presetContainer.widthAnchor.constraint(equalToConstant: 152.0),
            presetContainer.heightAnchor.constraint(equalToConstant: 26.0),
            presetPopUp.leadingAnchor.constraint(equalTo: presetContainer.leadingAnchor, constant: 4.0),
            presetPopUp.trailingAnchor.constraint(equalTo: presetContainer.trailingAnchor, constant: -20.0),
            presetPopUp.topAnchor.constraint(equalTo: presetContainer.topAnchor),
            presetPopUp.bottomAnchor.constraint(equalTo: presetContainer.bottomAnchor),

            stageBezel.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 4.0),
            stageBezel.leadingAnchor.constraint(equalTo: chassisView.leadingAnchor, constant: 16.0),
            stageBezel.trailingAnchor.constraint(equalTo: chassisView.trailingAnchor, constant: -16.0),
            stageBezel.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -10.0),

            visualizerView.leadingAnchor.constraint(equalTo: stageBezel.leadingAnchor),
            visualizerView.trailingAnchor.constraint(equalTo: stageBezel.trailingAnchor),
            visualizerView.topAnchor.constraint(equalTo: stageBezel.topAnchor),
            visualizerView.bottomAnchor.constraint(equalTo: stageBezel.bottomAnchor),

            faderBoard.leadingAnchor.constraint(equalTo: stageBezel.leadingAnchor),
            faderBoard.trailingAnchor.constraint(equalTo: stageBezel.trailingAnchor),
            faderBoard.topAnchor.constraint(equalTo: stageBezel.topAnchor),
            faderBoard.bottomAnchor.constraint(equalTo: stageBezel.bottomAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: chassisView.leadingAnchor, constant: 16.0),
            footerDivider.trailingAnchor.constraint(equalTo: chassisView.trailingAnchor, constant: -16.0),
            footerDivider.bottomAnchor.constraint(equalTo: footerView.topAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 1.0),

            footerView.leadingAnchor.constraint(equalTo: chassisView.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: chassisView.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: chassisView.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 34.0),

            deviceSelectorContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 110.0),
            deviceSelectorContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 210.0),
            deviceSelectorContainer.heightAnchor.constraint(equalToConstant: 22.0),
            devicePopUp.leadingAnchor.constraint(equalTo: deviceSelectorContainer.leadingAnchor, constant: 4.0),
            devicePopUp.trailingAnchor.constraint(equalTo: deviceSelectorContainer.trailingAnchor, constant: -14.0),
            devicePopUp.topAnchor.constraint(equalTo: deviceSelectorContainer.topAnchor),
            devicePopUp.bottomAnchor.constraint(equalTo: deviceSelectorContainer.bottomAnchor),

            footerLeft.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16.0),
            footerLeft.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            footerLeft.trailingAnchor.constraint(lessThanOrEqualTo: footerRight.leadingAnchor, constant: -12.0),

            footerRight.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -16.0),
            footerRight.centerYAnchor.constraint(equalTo: footerView.centerYAnchor)
        ])

        updateDeviceMenu()
        updateLiveStatus()
    }

    public func applyTheme(_ theme: EQVisualTheme) {
        StudioTheme.current = theme
        let targetAppearance = NSAppearance(named: StudioTheme.isArtwork ? .darkAqua : .aqua)
        window?.appearance = targetAppearance
        visualEffect?.appearance = targetAppearance
        visualEffect?.material = StudioTheme.isArtwork ? .hudWindow : .underWindowBackground
        presetPopUp.appearance = targetAppearance
        devicePopUp.appearance = targetAppearance

        brandLabel.textColor = StudioTheme.textPrimary
        specLabel.textColor = StudioTheme.textTertiary
        dotSep.textColor = StudioTheme.textTertiary
        footerDivider.layer?.backgroundColor = StudioTheme.dividerColor.cgColor

        bitBadge.update(text: "64-BIT", accentColor: StudioTheme.primaryAccent)
        autoPreampButton.needsDisplay = true

        updateLiveStatus()

        chassisView.needsDisplay = true
        stageBezel.needsDisplay = true
        powerButton.needsDisplay = true
        modeSegmented.needsDisplay = true
        visualizerSegmented.needsDisplay = true
        presetContainer.needsDisplay = true
        faderBoard.refreshInlineEditorTheme()
        newEQButton.needsDisplay = true
        resetButton.needsDisplay = true
        deviceSelectorContainer.needsDisplay = true
        perDeviceToggleButton.needsDisplay = true
        themeToggleButton.needsDisplay = true
        faderBoard.needsDisplay = true
        visualizerView.invalidateIdleCache()
        visualizerView.needsDisplay = true

        StatusBarController.shared.refreshEQState()
    }

    @objc private func toggleTheme() {
        let next: EQVisualTheme = (StudioTheme.current == .artwork) ? .frostedLight : .artwork
        applyTheme(next)
    }

    private func updatePresetsMenu() {
        let menu = NSMenu()
        menu.delegate = self
        let customProfiles = EQProfileStore.shared.allCustomProfiles()
        let activeID = EQBridgeEngine.shared.activeCustomProfileID
        let currentMode = EQBridgeEngine.shared.currentMode
        let currentName = EQBridgeEngine.shared.currentPresetName
        var selectedItem: NSMenuItem? = nil

        if !customProfiles.isEmpty {
            let header = NSMenuItem(title: "我的 EQ (自动记忆)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            for profile in customProfiles {
                let modeTag = (profile.mode != currentMode)
                    ? (profile.mode == .thirtyOneBand ? " [31段]" : " [10段]")
                    : ""
                let item = NSMenuItem(title: "✦ \(profile.name)\(modeTag)", action: nil, keyEquivalent: "")
                item.representedObject = PresetMenuEntry.customProfile(profile.id)
                menu.addItem(item)
                if activeID == profile.id {
                    selectedItem = item
                }
            }
            menu.addItem(NSMenuItem.separator())
        }

        let builtInHeader = NSMenuItem(
            title: "内置预设 (\(currentMode == .thirtyOneBand ? "31段" : "10段"))",
            action: nil,
            keyEquivalent: ""
        )
        builtInHeader.isEnabled = false
        menu.addItem(builtInHeader)

        let presets = (currentMode == .thirtyOneBand) ? EQPreset.builtIn31Presets : EQPreset.builtIn10Presets
        for p in presets {
            let item = NSMenuItem(title: p.name, action: nil, keyEquivalent: "")
            item.representedObject = PresetMenuEntry.builtIn(p)
            menu.addItem(item)
            if activeID == nil && currentName == p.name {
                selectedItem = item
            }
        }

        if activeID == nil && selectedItem == nil {
            let customItem = NSMenuItem(title: "自定义 (Custom)", action: nil, keyEquivalent: "")
            customItem.representedObject = PresetMenuEntry.customPlaceholder
            menu.addItem(customItem)
            selectedItem = customItem
        }

        menu.addItem(NSMenuItem.separator())

        let createItem = NSMenuItem(title: "＋ 新建 EQ...", action: nil, keyEquivalent: "")
        createItem.representedObject = PresetMenuEntry.createNew
        menu.addItem(createItem)

        if let activeID = activeID, let activeProfile = EQProfileStore.shared.customProfile(id: activeID) {
            let renameItem = NSMenuItem(title: "✎ 重命名「\(activeProfile.name)」...", action: nil, keyEquivalent: "")
            renameItem.representedObject = PresetMenuEntry.renameActive
            menu.addItem(renameItem)

            let dupItem = NSMenuItem(title: "⧉ 复制为新 EQ...", action: nil, keyEquivalent: "")
            dupItem.representedObject = PresetMenuEntry.duplicateCurrent
            menu.addItem(dupItem)

            let delItem = NSMenuItem(title: "🗑 删除「\(activeProfile.name)」", action: nil, keyEquivalent: "")
            delItem.representedObject = PresetMenuEntry.deleteActive
            menu.addItem(delItem)
        } else if EQBridgeEngine.shared.bands.contains(where: { abs($0.gainDB) > 0.05 }) {
            let saveCurrentItem = NSMenuItem(title: "⧉ 将当前曲线存为新 EQ...", action: nil, keyEquivalent: "")
            saveCurrentItem.representedObject = PresetMenuEntry.duplicateCurrent
            menu.addItem(saveCurrentItem)
        }

        presetPopUp.menu = menu
        if let sel = selectedItem {
            presetPopUp.select(sel)
        }
    }

    private func handleSingleBandEdit(index: Int, gainDB: Double) {
        EQBridgeEngine.shared.updateSingleBand(index: index, gainDB: gainDB)
        if EQBridgeEngine.shared.activeCustomProfileID == nil {
            updatePresetsMenu()
        }
        updateLiveStatus()
        StatusBarController.shared.refreshEQState()
    }

    private func handleBatchBandEdits(_ updates: [(Int, Double)]) {
        EQBridgeEngine.shared.updateBatchBands(updates)
        if EQBridgeEngine.shared.activeCustomProfileID == nil {
            updatePresetsMenu()
        }
        updateLiveStatus()
        StatusBarController.shared.refreshEQState()
    }

    private func resizeWindowForCurrentMode(animated: Bool) {
        guard let window = self.window else { return }
        let targetWidth: CGFloat = (EQBridgeEngine.shared.currentMode == .thirtyOneBand) ? 1120 : 940
        guard abs(window.frame.size.width - targetWidth) > 1.0 else { return }
        var frame = window.frame
        let oldWidth = frame.size.width
        frame.origin.x -= (targetWidth - oldWidth) / 2
        frame.size.width = targetWidth
        if let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = max(screenFrame.minX, min(screenFrame.maxX - targetWidth, frame.origin.x))
        }
        window.setFrame(frame, display: true, animate: animated)
    }

    @objc private func modeChanged(_ sender: StudioSegmentedControl) {
        faderBoard.dismissInlineEditor(commit: true)
        let newMode: EQMode = (sender.selectedSegment == 0) ? .thirtyOneBand : .tenBand
        EQBridgeEngine.shared.setMode(newMode)
        resizeWindowForCurrentMode(animated: true)
        syncSlidersWithBands()
        updateLiveStatus()
        StatusBarController.shared.refreshEQState()
    }

    @objc private func visualizerStyleChanged(_ sender: StudioSegmentedControl) {
        if let style = SpectrumAnalyzer.VisualStyle(rawValue: sender.selectedSegment) {
            SpectrumAnalyzer.shared.visualStyle = style
            UserDefaults.standard.set(sender.selectedSegment, forKey: "SpectrumVisualStyle")
            if style == .off {
                visualizerView?.stopAnimation()
            } else {
                visualizerView?.startAnimation()
            }
            visualizerView?.invalidateIdleCache()
            visualizerView?.needsDisplay = true
            EQBridgeEngine.shared.notifyVisualizerStateChanged()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        faderBoard.dismissInlineEditor(commit: true)
        visualizerView?.stopAnimation()
    }

    public func windowDidResignKey(_ notification: Notification) {
        faderBoard.dismissInlineEditor(commit: true)
    }

    public func updateLiveStatus() {
        let rate = EQBridgeEngine.shared.currentSampleRate
        let khz = rate / 1000.0
        let isEnabled = EQBridgeEngine.shared.isEnabled
        powerButton.isOn = isEnabled
        faderBoard.isEQEnabled = isEnabled
        statusLED.isOn = isEnabled
        perDeviceToggleButton.isPerDevice = EQBridgeEngine.shared.isPerDeviceEQEnabled
        autoPreampButton.isAutoPreampEnabled = EQBridgeEngine.shared.isAutoPreampEnabled
        autoPreampButton.preampDB = EQBridgeEngine.shared.currentPreampDB

        statusTextLabel.stringValue = isEnabled ? "64-bit EQ 已生效" : "EQ 旁路直通"
        statusTextLabel.textColor = isEnabled ? StudioTheme.textPrimary : StudioTheme.textSecondary

        let rateText: String
        if khz.truncatingRemainder(dividingBy: 1.0) == 0 {
            rateText = String(format: "%.0f kHz", khz)
        } else {
            rateText = String(format: "%.1f kHz", khz)
        }
        let isHiRes = rate > 48000.0
        rateBadge.update(
            text: rateText,
            accentColor: isHiRes ? StudioTheme.cyanAccent : StudioTheme.primaryAccent
        )
        engineBadge.update(
            text: "CoreAudio Tap · 零重采样",
            accentColor: isEnabled ? StudioTheme.textSecondary : StudioTheme.textTertiary
        )
    }

    @objc private func toggleAutoPreamp() {
        EQBridgeEngine.shared.isAutoPreampEnabled.toggle()
        updateLiveStatus()
        StatusBarController.shared.refreshEQState()
    }

    @objc private func powerButtonToggled(_ sender: StudioPowerButton) {
        EQBridgeEngine.shared.isEnabled = sender.isOn
        updateLiveStatus()
        updateDeviceMenu()
        StatusBarController.shared.refreshEQState()
    }

    @objc private func presetChanged(_ sender: NSPopUpButton) {
        faderBoard.dismissInlineEditor(commit: false)
        guard let entry = sender.selectedItem?.representedObject as? PresetMenuEntry else { return }

        switch entry {
        case .customProfile(let id):
            EQBridgeEngine.shared.applyCustomProfile(id: id)
            resizeWindowForCurrentMode(animated: true)
            syncSlidersWithBands()
            updateLiveStatus()
            updateDeviceMenu()
            StatusBarController.shared.refreshEQState()

        case .builtIn(let preset):
            EQBridgeEngine.shared.applyBuiltInPreset(preset)
            syncSlidersWithBands()
            updateLiveStatus()
            updateDeviceMenu()
            StatusBarController.shared.refreshEQState()

        case .createNew:
            updatePresetsMenu()
            promptCreateNewEQ()

        case .duplicateCurrent:
            updatePresetsMenu()
            let baseName = EQBridgeEngine.shared.activeCustomProfileID.flatMap { EQProfileStore.shared.customProfile(id: $0)?.name }
            presentCreateNewEQSheet(
                defaultName: baseName.map { "\($0) 副本" },
                preferCurrentCurve: true
            )

        case .renameActive:
            updatePresetsMenu()
            promptRenameActiveEQ()

        case .deleteActive:
            updatePresetsMenu()
            promptDeleteActiveEQ()

        case .customPlaceholder:
            break
        }
    }

    @objc private func createSheetRadioChanged(_ sender: NSButton) {
        // Shared non-nil action enables AppKit's automatic radio group mutual exclusion.
    }

    @objc private func devicePopUpWillPopUp() {
        updateDeviceMenu()
    }

    @objc private func promptCreateNewEQ() {
        presentCreateNewEQSheet(defaultName: nil, preferCurrentCurve: nil)
    }

    private func presentCreateNewEQSheet(defaultName: String? = nil, preferCurrentCurve: Bool? = nil) {
        guard let window = self.window else { return }
        faderBoard.dismissInlineEditor(commit: true)

        let alert = NSAlert()
        alert.messageText = "新建自定义 EQ"
        alert.informativeText = "创建后支持在下拉菜单一键切换，调节任意频段推子时会自动记忆该 EQ 方案。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "创建并切换")
        alert.addButton(withTitle: "取消")

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 290, height: 78))
        let nameField = NSTextField(frame: NSRect(x: 0, y: 48, width: 290, height: 24))
        nameField.placeholderString = "例如：HD650 人声、深夜低音"
        let suggestedCount = EQProfileStore.shared.allCustomProfiles().count + 1
        nameField.stringValue = defaultName ?? "我的 EQ \(suggestedCount)"
        nameField.bezelStyle = .roundedBezel

        let hasNonFlat = EQBridgeEngine.shared.bands.contains { abs($0.gainDB) > 0.05 }
        let useCurrent = preferCurrentCurve ?? hasNonFlat

        let currentRadio = NSButton(radioButtonWithTitle: "基于当前频段曲线", target: self, action: #selector(createSheetRadioChanged(_:)))
        currentRadio.frame = NSRect(x: 0, y: 22, width: 290, height: 20)
        currentRadio.state = useCurrent ? .on : .off

        let flatRadio = NSButton(radioButtonWithTitle: "从 Flat (归零) 新建", target: self, action: #selector(createSheetRadioChanged(_:)))
        flatRadio.frame = NSRect(x: 0, y: 0, width: 290, height: 20)
        flatRadio.state = useCurrent ? .off : .on

        accessory.addSubview(nameField)
        accessory.addSubview(currentRadio)
        accessory.addSubview(flatRadio)

        alert.accessoryView = accessory
        alert.window.initialFirstResponder = nameField

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self = self, response == .alertFirstButtonReturn else { return }
            let startFlat = (flatRadio.state == .on)
            _ = EQBridgeEngine.shared.createAndSelectCustomProfile(name: nameField.stringValue, startFlat: startFlat)
            self.syncSlidersWithBands()
            self.updateLiveStatus()
            self.updateDeviceMenu()
            StatusBarController.shared.refreshEQState()
        }
    }

    private func promptRenameActiveEQ() {
        guard let window = self.window,
              let pid = EQBridgeEngine.shared.activeCustomProfileID,
              let profile = EQProfileStore.shared.customProfile(id: pid) else { return }
        faderBoard.dismissInlineEditor(commit: true)

        let alert = NSAlert()
        alert.messageText = "重命名 EQ 方案"
        alert.informativeText = "修改「\(profile.name)」的名称："
        alert.alertStyle = .informational
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        nameField.stringValue = profile.name
        nameField.bezelStyle = .roundedBezel
        alert.accessoryView = nameField
        alert.window.initialFirstResponder = nameField

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self = self, response == .alertFirstButtonReturn else { return }
            _ = EQBridgeEngine.shared.renameActiveCustomProfile(to: nameField.stringValue)
            self.updatePresetsMenu()
            self.updateDeviceMenu()
            StatusBarController.shared.refreshEQState()
        }
    }

    private func promptDeleteActiveEQ() {
        guard let window = self.window,
              let pid = EQBridgeEngine.shared.activeCustomProfileID,
              let profile = EQProfileStore.shared.customProfile(id: pid) else { return }
        faderBoard.dismissInlineEditor(commit: true)

        let alert = NSAlert()
        alert.messageText = "删除 EQ 方案「\(profile.name)」？"
        alert.informativeText = "删除后将从「我的 EQ」列表移除，当前频段曲线会保留为自定义状态。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self = self, response == .alertFirstButtonReturn else { return }
            EQBridgeEngine.shared.deleteActiveCustomProfile()
            self.updatePresetsMenu()
            self.updateDeviceMenu()
            StatusBarController.shared.refreshEQState()
        }
    }

    // MARK: - Footer Output Device Selector & Per-Device EQ
    public func updateDeviceMenu() {
        guard !isDeviceMenuOpen, devicePopUp.menu?.highlightedItem == nil else { return }
        let menu = NSMenu()
        menu.delegate = self
        let hw = CoreAudioHardware.shared
        let selectable = hw.getSelectableOutputDevices()
        let savedStates = EQProfileStore.shared.allSavedDeviceStates()
        let savedByUID = Dictionary(uniqueKeysWithValues: savedStates.map { ($0.deviceUID, $0) })
        let activeUID = EQBridgeEngine.shared.activeDeviceUID
        let activeID = EQBridgeEngine.shared.physicalDACDeviceID ?? AutoRateDaemon.shared.targetDeviceID
        let isPerDevice = EQBridgeEngine.shared.isPerDeviceEQEnabled

        let header = NSMenuItem(
            title: isPerDevice ? "输出设备 (切换时自动载入独立 EQ)" : "输出设备 (当前为全局共享 EQ)",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        var selectedItem: NSMenuItem? = nil
        var connectedUIDs = Set<String>()

        for dev in selectable {
            connectedUIDs.insert(dev.uid)
            let isCurrent = (activeUID != nil && dev.uid == activeUID) || (activeUID == nil && dev.id == activeID)
            let item = NSMenuItem(title: dev.name, action: nil, keyEquivalent: "")
            item.representedObject = DeviceMenuEntry.switchToDevice(id: dev.id, uid: dev.uid, name: dev.name)
            menu.addItem(item)
            if isCurrent {
                selectedItem = item
            }
        }

        if selectedItem == nil {
            let fallback = NSMenuItem(title: EQBridgeEngine.shared.activeDeviceName, action: nil, keyEquivalent: "")
            fallback.representedObject = DeviceMenuEntry.infoOnly
            menu.addItem(fallback)
            selectedItem = fallback
        }

        menu.addItem(NSMenuItem.separator())

        let currentSummary: String
        if let uid = activeUID, let st = savedByUID[uid], isPerDevice {
            currentSummary = st.shortSummary
        } else {
            currentSummary = EQBridgeEngine.shared.currentPresetName
        }
        let curInfo = NSMenuItem(title: "当前 EQ 状态：\(currentSummary)", action: nil, keyEquivalent: "")
        curInfo.isEnabled = false
        menu.addItem(curInfo)

        let perDevItem = NSMenuItem(title: "按输出设备独立记忆 EQ", action: nil, keyEquivalent: "")
        perDevItem.state = isPerDevice ? .on : .off
        perDevItem.representedObject = DeviceMenuEntry.togglePerDevice
        menu.addItem(perDevItem)

        // Copy current EQ to other connected or saved devices
        var copyTargets: [(uid: String, name: String)] = []
        for dev in selectable where dev.uid != activeUID {
            copyTargets.append((dev.uid, dev.name))
        }
        for st in savedStates where !connectedUIDs.contains(st.deviceUID) && st.deviceUID != activeUID {
            copyTargets.append((st.deviceUID, "\(st.deviceName) (离线)"))
        }

        if !copyTargets.isEmpty {
            let copyMenuItem = NSMenuItem(title: "复制当前 EQ 到其他设备", action: nil, keyEquivalent: "")
            let copySub = NSMenu()
            for target in copyTargets {
                let subItem = NSMenuItem(title: target.name, action: #selector(deviceMenuSubAction(_:)), keyEquivalent: "")
                subItem.target = self
                subItem.representedObject = DeviceMenuEntry.copyToDevice(uid: target.uid, name: target.name.replacingOccurrences(of: " (离线)", with: ""))
                copySub.addItem(subItem)
            }
            copyMenuItem.submenu = copySub
            menu.addItem(copyMenuItem)
        }

        // Offline saved devices management
        let offlineSaved = savedStates.filter { !connectedUIDs.contains($0.deviceUID) }
        if !offlineSaved.isEmpty {
            menu.addItem(NSMenuItem.separator())
            let offlineHeader = NSMenuItem(title: "已记忆的离线设备", action: nil, keyEquivalent: "")
            offlineHeader.isEnabled = false
            menu.addItem(offlineHeader)

            for st in offlineSaved {
                let offItem = NSMenuItem(title: "\(st.deviceName) (\(st.shortSummary))", action: nil, keyEquivalent: "")
                let sub = NSMenu()

                let applyItem = NSMenuItem(title: "载入此设备 EQ 到当前设备", action: #selector(deviceMenuSubAction(_:)), keyEquivalent: "")
                applyItem.target = self
                applyItem.representedObject = DeviceMenuEntry.applyFromDevice(uid: st.deviceUID)
                sub.addItem(applyItem)

                let copyHere = NSMenuItem(title: "将当前 EQ 复制到此设备", action: #selector(deviceMenuSubAction(_:)), keyEquivalent: "")
                copyHere.target = self
                copyHere.representedObject = DeviceMenuEntry.copyToDevice(uid: st.deviceUID, name: st.deviceName)
                sub.addItem(copyHere)

                sub.addItem(NSMenuItem.separator())

                let clearItem = NSMenuItem(title: "清除此设备记忆", action: #selector(deviceMenuSubAction(_:)), keyEquivalent: "")
                clearItem.target = self
                clearItem.representedObject = DeviceMenuEntry.resetDevice(uid: st.deviceUID)
                sub.addItem(clearItem)

                offItem.submenu = sub
                menu.addItem(offItem)
            }
        }

        menu.addItem(NSMenuItem.separator())
        let resetCurItem = NSMenuItem(title: "重设当前设备 EQ 为 Flat", action: nil, keyEquivalent: "")
        resetCurItem.representedObject = DeviceMenuEntry.resetCurrentDevice
        menu.addItem(resetCurItem)

        devicePopUp.menu = menu
        if let sel = selectedItem {
            devicePopUp.select(sel)
        }
    }

    @objc private func deviceMenuItemSelected(_ sender: NSPopUpButton) {
        faderBoard.dismissInlineEditor(commit: true)
        guard let entry = sender.selectedItem?.representedObject as? DeviceMenuEntry else {
            updateDeviceMenu()
            return
        }
        handleDeviceMenuEntry(entry)
    }

    @objc private func deviceMenuSubAction(_ sender: NSMenuItem) {
        faderBoard.dismissInlineEditor(commit: true)
        guard let entry = sender.representedObject as? DeviceMenuEntry else { return }
        handleDeviceMenuEntry(entry)
    }

    private func handleDeviceMenuEntry(_ entry: DeviceMenuEntry) {
        var isAsyncSwitch = false
        switch entry {
        case .switchToDevice(let id, _, _):
            AutoRateDaemon.shared.switchOutputDevice(id: id, followSystemDefault: true)
            isAsyncSwitch = true
        case .togglePerDevice:
            EQBridgeEngine.shared.setPerDeviceEQEnabled(!EQBridgeEngine.shared.isPerDeviceEQEnabled)
        case .copyToDevice(let uid, let name):
            EQBridgeEngine.shared.copyCurrentEQ(toDeviceUID: uid, targetName: name)
        case .applyFromDevice(let uid):
            EQBridgeEngine.shared.applySavedDeviceEQ(fromUID: uid)
        case .resetDevice(let uid):
            EQBridgeEngine.shared.resetDeviceProfile(forUID: uid)
        case .resetCurrentDevice:
            EQBridgeEngine.shared.resetCurrentToFlat()
        case .infoOnly:
            break
        }
        if !isAsyncSwitch {
            updateDeviceMenu()
        }
        syncSlidersWithBands()
        updateLiveStatus()
        StatusBarController.shared.refreshEQState()
    }

    @objc private func togglePerDeviceEQ() {
        faderBoard.dismissInlineEditor(commit: true)
        EQBridgeEngine.shared.setPerDeviceEQEnabled(!EQBridgeEngine.shared.isPerDeviceEQEnabled)
        syncSlidersWithBands()
        updateDeviceMenu()
        updateLiveStatus()
        StatusBarController.shared.refreshEQState()
    }

    public func handleExternalEQStateChange() {
        faderBoard.dismissInlineEditor(commit: false)
        resizeWindowForCurrentMode(animated: true)
        syncSlidersWithBands()
        updateDeviceMenu()
        updateLiveStatus()
    }

    @objc private func resetToFlat() {
        faderBoard.dismissInlineEditor(commit: false)
        EQBridgeEngine.shared.resetCurrentToFlat()
        syncSlidersWithBands()
        updateLiveStatus()
        updateDeviceMenu()
        StatusBarController.shared.refreshEQState()
    }

    public func syncSlidersWithBands() {
        let newModeSegment = (EQBridgeEngine.shared.currentMode == .thirtyOneBand) ? 0 : 1
        if modeSegmented.selectedSegment != newModeSegment {
            modeSegmented.selectedSegment = newModeSegment
        }
        // Only rebuild presets menu if the window is not actively tracking a popup menu
        if !isPresetMenuOpen && presetPopUp.menu?.highlightedItem == nil {
            updatePresetsMenu()
        }
        faderBoard.bands = EQBridgeEngine.shared.bands
    }

    public func menuWillOpen(_ menu: NSMenu) {
        if menu === devicePopUp.menu {
            isDeviceMenuOpen = true
        } else if menu === presetPopUp.menu {
            isPresetMenuOpen = true
        }
    }

    public func menuDidClose(_ menu: NSMenu) {
        if menu === devicePopUp.menu {
            isDeviceMenuOpen = false
        } else if menu === presetPopUp.menu {
            isPresetMenuOpen = false
        }
    }

    public func showPanel() {
        resizeWindowForCurrentMode(animated: false)
        syncSlidersWithBands()
        updateDeviceMenu()
        updateLiveStatus()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        visualizerView?.startAnimation()
        EQBridgeEngine.shared.notifyVisualizerStateChanged()
    }
}
