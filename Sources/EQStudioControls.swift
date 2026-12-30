import AppKit
import Foundation

// MARK: - Visual Theme Selection
public enum EQVisualTheme: String, Sendable {
    case artwork = "artwork"
    case frostedLight = "frostedLight"
}

// MARK: - Shared Stage Geometry
public enum EQStageMetrics {
    public static let leftGutterWidth: CGFloat = 40.0
    public static let rightPadding: CGFloat = 14.0
    public static let topReadoutHeight: CGFloat = 30.0
    public static let bottomFreqHeight: CGFloat = 28.0
    public static let trackInsetTop: CGFloat = 10.0
    public static let trackInsetBottom: CGFloat = 10.0

    public static func trackBottomY(in bounds: NSRect) -> CGFloat {
        return bottomFreqHeight + trackInsetBottom
    }

    public static func trackTopY(in bounds: NSRect) -> CGFloat {
        return max(trackBottomY(in: bounds) + 1.0, bounds.height - topReadoutHeight - trackInsetTop)
    }

    public static func trackHeight(in bounds: NSRect) -> CGFloat {
        return max(1.0, trackTopY(in: bounds) - trackBottomY(in: bounds))
    }

    public static func plotRect(in bounds: NSRect) -> NSRect {
        let bottom = trackBottomY(in: bounds)
        let top = trackTopY(in: bounds)
        let width = max(1.0, bounds.width - leftGutterWidth - rightPadding)
        return NSRect(x: leftGutterWidth, y: bottom, width: width, height: max(1.0, top - bottom))
    }

    public static func bandCenterX(index: Int, count: Int, in bounds: NSRect) -> CGFloat {
        let plot = plotRect(in: bounds)
        let colW = plot.width / CGFloat(max(1, count))
        return plot.minX + colW * (CGFloat(index) + 0.5)
    }

    public static func yForGain(_ gainDB: Double, in bounds: NSRect) -> CGFloat {
        let clamped = max(-12.0, min(12.0, gainDB))
        let norm = (clamped + 12.0) / 24.0
        return trackBottomY(in: bounds) + CGFloat(norm) * trackHeight(in: bounds)
    }

    public static func gainForY(_ y: CGFloat, in bounds: NSRect) -> Double {
        let bottom = trackBottomY(in: bounds)
        let h = trackHeight(in: bounds)
        let norm = max(0.0, min(1.0, Double((y - bottom) / h)))
        return -12.0 + norm * 24.0
    }
}

// MARK: - Dual Studio Theme Palette (Candlelight Symphony Artwork + Frosted Pearl Light)
@MainActor
public enum StudioTheme {
    private static let themeKey = "EQVisualTheme"

    public static var current: EQVisualTheme = {
        if let raw = UserDefaults.standard.string(forKey: themeKey),
           let parsed = EQVisualTheme(rawValue: raw) {
            return parsed
        }
        return .artwork
    }() {
        didSet {
            UserDefaults.standard.set(current.rawValue, forKey: themeKey)
        }
    }

    public static let artworkImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "ThemeArtwork", withExtension: "jpg"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        let devPath = FileManager.default.currentDirectoryPath + "/Resources/ThemeArtwork.jpg"
        if FileManager.default.fileExists(atPath: devPath),
           let img = NSImage(contentsOfFile: devPath) {
            return img
        }
        return nil
    }()

    public static var isArtwork: Bool { current == .artwork }

    // Primary EQ Accent: Sunflower Candlelight Gold (Artwork) vs Cobalt Blue (Frosted Light)
    public static var primaryAccent: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.792, blue: 0.392, alpha: 1.0)   // #FFCA64
            : NSColor(calibratedRed: 0.145, green: 0.388, blue: 0.922, alpha: 1.0)   // #2563EB
    }

    public static var primaryGlow: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.760, blue: 0.320, alpha: 0.55)
            : NSColor(calibratedRed: 0.145, green: 0.388, blue: 0.922, alpha: 0.30)
    }

    // Negative Cut Accent: Warm Lamp-Ruby Coral vs Coral-Terracotta
    public static var coralCut: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.949, green: 0.518, blue: 0.420, alpha: 1.0)   // #F2846B
            : NSColor(calibratedRed: 0.863, green: 0.337, blue: 0.275, alpha: 1.0)
    }

    // Status LED
    public static var emeraldLED: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.255, green: 0.855, blue: 0.620, alpha: 1.0)
            : NSColor(calibratedRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0)
    }

    // Hi-Res Badge Accent: Moonlight Window Blue vs Deep Sky Cyan
    public static var cyanAccent: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.408, green: 0.722, blue: 1.000, alpha: 1.0)   // #68B8FF
            : NSColor(calibratedRed: 0.008, green: 0.518, blue: 0.780, alpha: 1.0)
    }

    // Typography & Neutrals
    public static var slateMuted: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.62, green: 0.58, blue: 0.54, alpha: 0.72)
            : NSColor(calibratedRed: 0.58, green: 0.64, blue: 0.72, alpha: 0.75)
    }

    public static var textPrimary: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.973, blue: 0.925, alpha: 1.0)   // #FFF8EC Warm Ivory
            : NSColor(calibratedRed: 0.059, green: 0.090, blue: 0.165, alpha: 1.0)
    }

    public static var textSecondary: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.843, green: 0.796, blue: 0.722, alpha: 1.0)   // #D7CBB8 Warm Almond
            : NSColor(calibratedRed: 0.278, green: 0.333, blue: 0.412, alpha: 1.0)
    }

    public static var textTertiary: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.620, green: 0.576, blue: 0.518, alpha: 1.0)   // #9E9384
            : NSColor(calibratedRed: 0.580, green: 0.639, blue: 0.722, alpha: 1.0)
    }

    // Control Surfaces
    public static var controlFill: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.094, green: 0.078, blue: 0.110, alpha: 0.68)
            : NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92)
    }

    public static var controlHover: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.145, green: 0.122, blue: 0.165, alpha: 0.82)
            : NSColor(calibratedRed: 0.945, green: 0.961, blue: 0.976, alpha: 1.0)
    }

    public static var controlPressed: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.070, green: 0.058, blue: 0.085, alpha: 0.90)
            : NSColor(calibratedRed: 0.886, green: 0.910, blue: 0.941, alpha: 1.0)
    }

    public static var controlBorder: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.855, blue: 0.569, alpha: 0.22)
            : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.12)
    }

    public static var segmentedTrackFill: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 0.075, green: 0.062, blue: 0.090, alpha: 0.66)
            : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.055)
    }

    public static var activePillFill: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.792, blue: 0.392, alpha: 0.22)
            : NSColor(calibratedWhite: 1.0, alpha: 1.0)
    }

    public static var activePillBorder: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.840, blue: 0.520, alpha: 0.50)
            : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.09)
    }

    public static var dividerColor: NSColor {
        isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.855, blue: 0.569, alpha: 0.14)
            : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.08)
    }
}

// MARK: - Studio Chassis Background (Artwork Painting + Scrim OR Frosted Pearl)
@MainActor
public final class StudioChassisView: NSView {
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private lazy var lightBgGradient: CGGradient? = {
        let colors = [
            NSColor(calibratedRed: 0.975, green: 0.980, blue: 0.990, alpha: 0.94).cgColor,
            NSColor(calibratedRed: 0.935, green: 0.947, blue: 0.967, alpha: 0.96).cgColor
        ] as CFArray
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0])
    }()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if StudioTheme.isArtwork {
            if let img = StudioTheme.artworkImage {
                // Draw aspect-fill artwork with balanced framing around the girl, lamp, and musicians
                let imgSize = img.size
                if imgSize.width > 0 && imgSize.height > 0 {
                    let scale = max(bounds.width / imgSize.width, bounds.height / imgSize.height)
                    let drawW = imgSize.width * scale
                    let drawH = imgSize.height * scale
                    let drawX = (bounds.width - drawW) * 0.46
                    let drawY = (bounds.height - drawH) * 0.50
                    img.draw(
                        in: NSRect(x: drawX, y: drawY, width: drawW, height: drawH),
                        from: NSRect(origin: .zero, size: imgSize),
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                }
            } else {
                // Dark twilight fallback gradient when artwork asset is unavailable so ivory text remains legible
                ctx.setFillColor(NSColor(calibratedRed: 0.085, green: 0.072, blue: 0.112, alpha: 1.0).cgColor)
                ctx.fill(bounds)
            }

            // Smoked twilight-glass scrims on header (top 54pt) & footer (bottom 44pt) for crisp UI contrast
            ctx.setFillColor(NSColor(calibratedRed: 0.070, green: 0.059, blue: 0.086, alpha: 0.58).cgColor)
            ctx.fill(CGRect(x: 0, y: bounds.height - 54.0, width: bounds.width, height: 54.0))

            ctx.setFillColor(NSColor(calibratedRed: 0.070, green: 0.059, blue: 0.086, alpha: 0.66).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 44.0))

            // Side subtle margins
            ctx.setFillColor(NSColor(calibratedRed: 0.070, green: 0.059, blue: 0.086, alpha: 0.36).cgColor)
            ctx.fill(CGRect(x: 0, y: 44.0, width: 16.0, height: max(0, bounds.height - 98.0)))
            ctx.fill(CGRect(x: bounds.width - 16.0, y: 44.0, width: 16.0, height: max(0, bounds.height - 98.0)))

            // Warm candlelight top rim
            ctx.setFillColor(NSColor(calibratedRed: 1.000, green: 0.855, blue: 0.569, alpha: 0.26).cgColor)
            ctx.fill(CGRect(x: 0, y: bounds.height - 1.0, width: bounds.width, height: 1.0))
        } else {
            if let grad = lightBgGradient {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: bounds.height),
                    end: CGPoint(x: 0, y: 0),
                    options: []
                )
            }
            ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.90).cgColor)
            ctx.fill(CGRect(x: 0, y: bounds.height - 1.0, width: bounds.width, height: 1.0))
        }
    }
}

// MARK: - Studio Stage Bezel
@MainActor
public final class StudioStageBezelView: NSView {
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private lazy var lightStageGradient: CGGradient? = {
        let colors = [
            NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.99).cgColor,
            NSColor(calibratedRed: 0.968, green: 0.976, blue: 0.990, alpha: 0.99).cgColor
        ] as CFArray
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0])
    }()

    private lazy var artworkEdgeVignette: CGGradient? = {
        let colors = [
            NSColor(calibratedRed: 0.055, green: 0.047, blue: 0.075, alpha: 0.24).cgColor,
            NSColor(calibratedRed: 0.055, green: 0.047, blue: 0.075, alpha: 0.48).cgColor
        ] as CFArray
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0])
    }()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(12.0, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        if StudioTheme.isArtwork {
            // Subtle protective twilight tint so artwork glows clearly behind faders
            if let vig = artworkEdgeVignette {
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                let radius = max(bounds.width, bounds.height) * 0.62
                ctx.drawRadialGradient(
                    vig,
                    startCenter: center, startRadius: radius * 0.15,
                    endCenter: center, endRadius: radius,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            // Dedicated soft dark scrims strictly behind dB gutter & top/bottom typography bands
            let stripColor = NSColor(calibratedRed: 0.055, green: 0.047, blue: 0.075, alpha: 0.46).cgColor
            ctx.setFillColor(stripColor)
            ctx.fill(CGRect(x: 0, y: bounds.height - EQStageMetrics.topReadoutHeight, width: bounds.width, height: EQStageMetrics.topReadoutHeight))
            ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: EQStageMetrics.bottomFreqHeight))
            ctx.fill(CGRect(x: 0, y: EQStageMetrics.bottomFreqHeight, width: EQStageMetrics.leftGutterWidth - 2.0, height: max(0, bounds.height - EQStageMetrics.topReadoutHeight - EQStageMetrics.bottomFreqHeight)))
        } else if let grad = lightStageGradient {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: bounds.height),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }
        ctx.restoreGState()

        let borderColor = StudioTheme.isArtwork
            ? NSColor(calibratedRed: 1.000, green: 0.855, blue: 0.569, alpha: 0.28)
            : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.10)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Studio Power Toggle Pill (EQ ON / BYPASS)
@MainActor
public final class StudioPowerButton: NSControl {
    public var isOn: Bool = true {
        didSet { needsDisplay = true }
    }
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override var intrinsicContentSize: NSSize { NSSize(width: 82, height: 26) }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        isOn.toggle()
        sendAction(action, to: target)
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = rect.height * 0.5
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        let fillColor: NSColor
        let strokeColor: NSColor
        if StudioTheme.isArtwork {
            if isOn {
                fillColor = isHovered
                    ? NSColor(calibratedRed: 0.11, green: 0.25, blue: 0.19, alpha: 0.85)
                    : NSColor(calibratedRed: 0.08, green: 0.19, blue: 0.15, alpha: 0.78)
                strokeColor = StudioTheme.emeraldLED.withAlphaComponent(0.55)
            } else {
                fillColor = isHovered ? StudioTheme.controlHover : StudioTheme.controlFill
                strokeColor = StudioTheme.controlBorder
            }
        } else {
            if isOn {
                fillColor = isHovered
                    ? StudioTheme.emeraldLED.withAlphaComponent(0.18)
                    : StudioTheme.emeraldLED.withAlphaComponent(0.12)
                strokeColor = StudioTheme.emeraldLED.withAlphaComponent(0.38)
            } else {
                fillColor = isHovered
                    ? NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.09)
                    : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.05)
                strokeColor = StudioTheme.controlBorder
            }
        }

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(fillColor.cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        // Glowing LED dot
        let dotDiameter: CGFloat = 6.5
        let dotRect = CGRect(
            x: 11.0,
            y: (bounds.height - dotDiameter) * 0.5,
            width: dotDiameter,
            height: dotDiameter
        )
        ctx.saveGState()
        if isOn {
            ctx.setShadow(offset: .zero, blur: 4.5, color: StudioTheme.emeraldLED.withAlphaComponent(0.75).cgColor)
            ctx.setFillColor(StudioTheme.emeraldLED.cgColor)
        } else {
            ctx.setFillColor(StudioTheme.slateMuted.cgColor)
        }
        ctx.fillEllipse(in: dotRect)
        ctx.restoreGState()

        let title = isOn ? "EQ ON" : "BYPASS"
        let textColor: NSColor
        if StudioTheme.isArtwork {
            textColor = isOn ? StudioTheme.textPrimary : StudioTheme.textSecondary
        } else {
            textColor = isOn
                ? NSColor(calibratedRed: 0.016, green: 0.471, blue: 0.341, alpha: 1.0)
                : NSColor(calibratedRed: 0.392, green: 0.455, blue: 0.545, alpha: 1.0)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: textColor
        ]
        let attrStr = NSAttributedString(string: title, attributes: attrs)
        let size = attrStr.size()
        let textX = 23.0 + ((bounds.width - 28.0) - size.width) * 0.5
        let textY = (bounds.height - size.height) * 0.5 + 0.5
        attrStr.draw(at: NSPoint(x: textX, y: textY))
    }
}

// MARK: - Studio Segmented Pill Bar
@MainActor
public final class StudioSegmentedControl: NSControl {
    public var labels: [String] {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var selectedSegment: Int = 0 {
        didSet { needsDisplay = true }
    }
    private var hoveredSegment: Int? = nil
    private var trackingAreaRef: NSTrackingArea?
    private let segmentPaddingH: CGFloat = 11.0

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public init(labels: [String], selectedSegment: Int = 0, target: AnyObject? = nil, action: Selector? = nil) {
        self.labels = labels
        self.selectedSegment = selectedSegment
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func segmentWidths() -> [CGFloat] {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        return labels.map { label in
            let w = (label as NSString).size(withAttributes: [.font: font]).width
            return ceil(w + segmentPaddingH * 2.0)
        }
    }

    public override var intrinsicContentSize: NSSize {
        let widths = segmentWidths()
        let total = widths.reduce(0, +) + 4.0
        return NSSize(width: max(40.0, total), height: 26.0)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func segmentIndex(at point: NSPoint) -> Int? {
        guard !labels.isEmpty else { return nil }
        let widths = segmentWidths()
        let totalPreferred = widths.reduce(0, +)
        let scale = totalPreferred > 0 ? (bounds.width - 4.0) / totalPreferred : 1.0
        var x: CGFloat = 2.0
        for (i, w) in widths.enumerated() {
            let sw = w * scale
            if point.x >= x && point.x <= x + sw {
                return i
            }
            x += sw
        }
        return nil
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next = segmentIndex(at: pt)
        if next != hoveredSegment {
            hoveredSegment = next
            needsDisplay = true
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if hoveredSegment != nil {
            hoveredSegment = nil
            needsDisplay = true
        }
    }

    public override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = segmentIndex(at: pt), idx != selectedSegment {
            selectedSegment = idx
            sendAction(action, to: target)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4.0, bounds.height > 5.0,
              let ctx = NSGraphicsContext.current?.cgContext, !labels.isEmpty else { return }

        let outerRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outerR = min(8.0, outerRect.width * 0.5, outerRect.height * 0.5)
        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: outerR, cornerHeight: outerR, transform: nil)
        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.setFillColor(StudioTheme.segmentedTrackFill.cgColor)
        ctx.fillPath()
        ctx.addPath(outerPath)
        ctx.setStrokeColor(StudioTheme.controlBorder.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let widths = segmentWidths()
        let totalPreferred = widths.reduce(0, +)
        let scale = totalPreferred > 0 ? (bounds.width - 4.0) / totalPreferred : 1.0

        var x: CGFloat = 2.0
        for (i, label) in labels.enumerated() {
            let sw = widths[i] * scale
            let segRect = CGRect(x: x + 0.5, y: 2.5, width: max(1.0, sw - 1.0), height: max(1.0, bounds.height - 5.0))
            let segR = min(6.0, segRect.width * 0.5, segRect.height * 0.5)
            let isSelected = (i == selectedSegment)
            let isHovered = (i == hoveredSegment && !isSelected)

            if isSelected {
                let pillPath = CGPath(roundedRect: segRect, cornerWidth: segR, cornerHeight: segR, transform: nil)
                ctx.saveGState()
                if !StudioTheme.isArtwork {
                    ctx.setShadow(
                        offset: CGSize(width: 0, height: -1.0),
                        blur: 2.5,
                        color: NSColor(calibratedRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.14).cgColor
                    )
                }
                ctx.addPath(pillPath)
                ctx.setFillColor(StudioTheme.activePillFill.cgColor)
                ctx.fillPath()
                ctx.restoreGState()

                ctx.saveGState()
                ctx.addPath(pillPath)
                ctx.setStrokeColor(StudioTheme.activePillBorder.cgColor)
                ctx.setLineWidth(0.75)
                ctx.strokePath()
                ctx.restoreGState()
            } else if isHovered {
                let pillPath = CGPath(roundedRect: segRect, cornerWidth: segR, cornerHeight: segR, transform: nil)
                ctx.saveGState()
                ctx.addPath(pillPath)
                let hoverTint = StudioTheme.isArtwork
                    ? NSColor(calibratedWhite: 1.0, alpha: 0.08)
                    : NSColor(calibratedRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.045)
                ctx.setFillColor(hoverTint.cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            }

            let font = NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .regular)
            let selectedColor = StudioTheme.isArtwork
                ? StudioTheme.primaryAccent
                : NSColor(calibratedRed: 0.114, green: 0.306, blue: 0.847, alpha: 1.0)
            let color = isSelected ? selectedColor : StudioTheme.textSecondary
            let attrStr = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: color])
            let size = attrStr.size()
            attrStr.draw(at: NSPoint(
                x: segRect.minX + (segRect.width - size.width) * 0.5,
                y: segRect.minY + (segRect.height - size.height) * 0.5 + 0.5
            ))
            x += sw
        }
    }
}

// MARK: - Studio Action Capsule Button
@MainActor
public final class StudioActionButton: NSControl {
    public var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public init(title: String, target: AnyObject? = nil, action: Selector? = nil) {
        self.title = title
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let w = (title as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: ceil(w + 22.0), height: 26.0)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        if wasPressed && bounds.contains(pt) {
            sendAction(action, to: target)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(7.0, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        let fill = isPressed
            ? StudioTheme.controlPressed
            : (isHovered ? StudioTheme.controlHover : StudioTheme.controlFill)
        let stroke = isHovered ? StudioTheme.primaryAccent.withAlphaComponent(0.45) : StudioTheme.controlBorder

        ctx.saveGState()
        if !isPressed && !StudioTheme.isArtwork {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1.0),
                blur: 2.0,
                color: NSColor(calibratedRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.06).cgColor
            )
        }
        ctx.addPath(path)
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let attrStr = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: isHovered ? StudioTheme.textPrimary : StudioTheme.textSecondary
            ]
        )
        let size = attrStr.size()
        attrStr.draw(at: NSPoint(
            x: (bounds.width - size.width) * 0.5,
            y: (bounds.height - size.height) * 0.5 + 0.5
        ))
    }
}

// MARK: - Monospaced Telemetry Badge
@MainActor
public final class StudioBadgeView: NSView {
    private var text: String
    private var accentColor: NSColor
    private var fontSize: CGFloat

    public init(text: String, accentColor: NSColor = StudioTheme.textSecondary, fontSize: CGFloat = 10.0) {
        self.text = text
        self.accentColor = accentColor
        self.fontSize = fontSize
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public func update(text: String, accentColor: NSColor) {
        if self.text != text || self.accentColor != accentColor {
            self.text = text
            self.accentColor = accentColor
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    public override var intrinsicContentSize: NSSize {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let w = (text as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: ceil(w + 14.0), height: 20.0)
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(5.5, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(accentColor.withAlphaComponent(StudioTheme.isArtwork ? 0.16 : 0.10).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(accentColor.withAlphaComponent(StudioTheme.isArtwork ? 0.36 : 0.24).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let attrStr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: accentColor])
        let size = attrStr.size()
        attrStr.draw(at: NSPoint(
            x: (bounds.width - size.width) * 0.5,
            y: (bounds.height - size.height) * 0.5 + 0.5
        ))
    }
}

// MARK: - Studio Preset Popup Container
@MainActor
public final class StudioPresetContainer: NSView {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override var intrinsicContentSize: NSSize { NSSize(width: 146, height: 26) }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(7.0, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        if !StudioTheme.isArtwork {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1.0),
                blur: 2.0,
                color: NSColor(calibratedRed: 0.059, green: 0.090, blue: 0.165, alpha: 0.06).cgColor
            )
        }
        ctx.addPath(path)
        ctx.setFillColor((isHovered ? StudioTheme.controlHover : StudioTheme.controlFill).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        let stroke = isHovered ? StudioTheme.primaryAccent.withAlphaComponent(0.45) : StudioTheme.controlBorder
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let cx = bounds.width - 13.0
        let cy = bounds.height * 0.5
        ctx.setStrokeColor(StudioTheme.textSecondary.cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.move(to: CGPoint(x: cx - 3.0, y: cy + 1.8))
        ctx.addLine(to: CGPoint(x: cx, y: cy + 4.8))
        ctx.addLine(to: CGPoint(x: cx + 3.0, y: cy + 1.8))
        ctx.move(to: CGPoint(x: cx - 3.0, y: cy - 1.8))
        ctx.addLine(to: CGPoint(x: cx, y: cy - 4.8))
        ctx.addLine(to: CGPoint(x: cx + 3.0, y: cy - 1.8))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Studio Theme Toggle Pill (绘卷 / 亮色)
@MainActor
public final class StudioThemeToggleButton: NSControl {
    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override var intrinsicContentSize: NSSize { NSSize(width: 68, height: 20) }

    public init(target: AnyObject? = nil, action: Selector? = nil) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        if wasPressed && bounds.contains(pt) {
            sendAction(action, to: target)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(5.5, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        let accent = StudioTheme.primaryAccent
        let fillAlpha: CGFloat = isPressed ? 0.28 : (isHovered ? 0.22 : (StudioTheme.isArtwork ? 0.16 : 0.10))
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(accent.withAlphaComponent(fillAlpha).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(accent.withAlphaComponent(isHovered ? 0.55 : 0.30).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let title = StudioTheme.isArtwork ? "✦ 绘卷" : "☀ 亮色"
        let font = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        let attrStr = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: accent])
        let size = attrStr.size()
        attrStr.draw(at: NSPoint(
            x: (bounds.width - size.width) * 0.5,
            y: (bounds.height - size.height) * 0.5 + 0.5
        ))
    }
}

// MARK: - Footer Output Device Selector Container
@MainActor
public final class StudioDeviceSelectorContainer: NSView {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override var intrinsicContentSize: NSSize { NSSize(width: 170, height: 22) }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(6.0, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor((isHovered ? StudioTheme.controlHover : StudioTheme.controlFill).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        let stroke = isHovered ? StudioTheme.primaryAccent.withAlphaComponent(0.45) : StudioTheme.controlBorder
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let cx = bounds.width - 10.5
        let cy = bounds.height * 0.5
        ctx.setStrokeColor(StudioTheme.textSecondary.cgColor)
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: cx - 3.0, y: cy + 1.2))
        ctx.addLine(to: CGPoint(x: cx, y: cy - 1.8))
        ctx.addLine(to: CGPoint(x: cx + 3.0, y: cy + 1.2))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Footer Per-Device EQ Memory Toggle Pill
@MainActor
public final class StudioPerDeviceToggleButton: NSControl {
    public var isPerDevice: Bool = true {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public init(target: AnyObject? = nil, action: Selector? = nil) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var intrinsicContentSize: NSSize {
        let title = isPerDevice ? "分设备 EQ" : "全局 EQ"
        let font = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        let w = (title as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: ceil(w + (isPerDevice ? 22.0 : 16.0)), height: 20.0)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        if wasPressed && bounds.contains(pt) {
            sendAction(action, to: target)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(5.5, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        let accent = isPerDevice ? StudioTheme.emeraldLED : StudioTheme.textSecondary
        let fillAlpha: CGFloat
        if isPressed {
            fillAlpha = 0.24
        } else if isHovered {
            fillAlpha = isPerDevice ? 0.20 : 0.14
        } else {
            fillAlpha = isPerDevice ? (StudioTheme.isArtwork ? 0.14 : 0.10) : (StudioTheme.isArtwork ? 0.10 : 0.06)
        }

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(accent.withAlphaComponent(fillAlpha).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(accent.withAlphaComponent(isHovered ? 0.55 : (isPerDevice ? 0.34 : 0.22)).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let title = isPerDevice ? "分设备 EQ" : "全局 EQ"
        let font = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        let textColor = isPerDevice ? (StudioTheme.isArtwork ? StudioTheme.textPrimary : accent) : StudioTheme.textSecondary
        let attrStr = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: textColor])
        let size = attrStr.size()

        if isPerDevice {
            let dotSize: CGFloat = 5.0
            let totalW = dotSize + 5.0 + size.width
            let startX = (bounds.width - totalW) * 0.5
            let dotRect = CGRect(x: startX, y: (bounds.height - dotSize) * 0.5, width: dotSize, height: dotSize)
            ctx.saveGState()
            ctx.setFillColor(StudioTheme.emeraldLED.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.restoreGState()
            attrStr.draw(at: NSPoint(x: startX + dotSize + 5.0, y: (bounds.height - size.height) * 0.5 + 0.5))
        } else {
            attrStr.draw(at: NSPoint(x: (bounds.width - size.width) * 0.5, y: (bounds.height - size.height) * 0.5 + 0.5))
        }
    }
}

// MARK: - Footer Auto-Preamp Anti-Clipping Pill
@MainActor
public final class StudioAutoPreampButton: NSControl {
    public var isAutoPreampEnabled: Bool = true {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    public var preampDB: Double = 0.0 {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public init(target: AnyObject? = nil, action: Selector? = nil) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var displayTitle: String {
        if !isAutoPreampEnabled {
            return "防削波 关"
        }
        if preampDB < -0.05 {
            return String(format: "防削波 %.1f dB", preampDB)
        }
        return "防削波 0.0 dB"
    }

    public override var intrinsicContentSize: NSSize {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .semibold)
        let w = (displayTitle as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: ceil(w + 16.0), height: 20.0)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        if wasPressed && bounds.contains(pt) {
            sendAction(action, to: target)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2.0, bounds.height > 2.0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = min(5.5, rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        let isAttenuating = isAutoPreampEnabled && preampDB < -0.05
        let accent = isAutoPreampEnabled
            ? (isAttenuating ? StudioTheme.emeraldLED : StudioTheme.primaryAccent)
            : StudioTheme.coralCut
        let fillAlpha: CGFloat
        if isPressed {
            fillAlpha = 0.24
        } else if isHovered {
            fillAlpha = 0.20
        } else {
            fillAlpha = isAutoPreampEnabled ? (StudioTheme.isArtwork ? 0.14 : 0.10) : (StudioTheme.isArtwork ? 0.12 : 0.08)
        }

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(accent.withAlphaComponent(fillAlpha).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(accent.withAlphaComponent(isHovered ? 0.55 : 0.32).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .semibold)
        let textColor = isAutoPreampEnabled ? (StudioTheme.isArtwork ? StudioTheme.textPrimary : accent) : StudioTheme.coralCut
        let attrStr = NSAttributedString(string: displayTitle, attributes: [.font: font, .foregroundColor: textColor])
        let size = attrStr.size()
        attrStr.draw(at: NSPoint(x: (bounds.width - size.width) * 0.5, y: (bounds.height - size.height) * 0.5 + 0.5))
    }
}
