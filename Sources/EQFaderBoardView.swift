import AppKit
import Foundation

@MainActor
private final class VerticallyCenteredTextFieldCell: NSTextFieldCell {
    private func centeredRect(for bounds: NSRect) -> NSRect {
        var rect = super.drawingRect(forBounds: bounds)
        let textSize = cellSize(forBounds: bounds)
        let dy = max(0.0, (rect.height - textSize.height) * 0.5)
        rect.origin.y += dy
        rect.size.height -= dy
        return rect
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        centeredRect(for: rect)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: centeredRect(for: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: centeredRect(for: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

@MainActor
public final class EQFaderBoardView: NSView, NSTextFieldDelegate {
    public var bands: [EQBandConfig] = [] {
        didSet {
            if oldValue.count != bands.count {
                dismissInlineEditor(commit: false)
                draggingBandIndex = nil
                lastDraggedBandIndex = nil
                hoveredBandIndex = nil
            } else {
                if let d = draggingBandIndex, d >= bands.count { draggingBandIndex = nil }
                if let l = lastDraggedBandIndex, l >= bands.count { lastDraggedBandIndex = nil }
                if let h = hoveredBandIndex, h >= bands.count { hoveredBandIndex = nil }
            }
            needsDisplay = true
        }
    }
    public var isEQEnabled: Bool = true {
        didSet { needsDisplay = true }
    }

    public var onBandGainChanged: ((_ index: Int, _ gainDB: Double) -> Void)?
    public var onBatchBandGainsChanged: ((_ updates: [(Int, Double)]) -> Void)?

    private var hoveredBandIndex: Int? = nil
    private var isHoveringReadout: Bool = false
    private var draggingBandIndex: Int? = nil
    private var lastDraggedBandIndex: Int? = nil
    private var lastDragWindowY: CGFloat = 0.0
    private var wasShiftDown: Bool = false
    private var fineDragGain: Double = 0.0
    private var scrollGainAccumulator: Double = 0.0
    private var lastScrolledBandIndex: Int? = nil
    private var trackingAreaRef: NSTrackingArea?

    private var editingBandIndex: Int? = nil
    private var inlineEditor: NSTextField? = nil
    private var isStartingEditor: Bool = false
    private var isCommittingEditor: Bool = false

    public var isEditingInline: Bool { inlineEditor != nil }

    public func shouldDismissEditorForWindowClick(_ windowPoint: NSPoint) -> Bool {
        guard let editor = inlineEditor else { return false }
        let localPt = convert(windowPoint, from: nil)
        if bounds.contains(localPt) || editor.frame.contains(localPt) {
            return false
        }
        return true
    }

    // Cached CoreGraphics resources for both themes
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let splineFillGradientArtwork: CGGradient?
    private let splineFillGradientLight: CGGradient?
    private let splineFillGradientBypassed: CGGradient?
    private let capGradientArtwork: CGGradient?
    private let capGradientLight: CGGradient?

    private static let anchorFrequencies31: Set<Int> = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    public override var isFlipped: Bool { false }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override init(frame frameRect: NSRect) {
        let artworkColors = [
            NSColor(calibratedRed: 1.000, green: 0.792, blue: 0.392, alpha: 0.24).cgColor,
            NSColor(calibratedRed: 1.000, green: 0.792, blue: 0.392, alpha: 0.02).cgColor
        ] as CFArray
        self.splineFillGradientArtwork = CGGradient(colorsSpace: colorSpace, colors: artworkColors, locations: [0.0, 1.0])

        let lightColors = [
            NSColor(calibratedRed: 0.145, green: 0.388, blue: 0.922, alpha: 0.14).cgColor,
            NSColor(calibratedRed: 0.145, green: 0.388, blue: 0.922, alpha: 0.01).cgColor
        ] as CFArray
        self.splineFillGradientLight = CGGradient(colorsSpace: colorSpace, colors: lightColors, locations: [0.0, 1.0])

        let bypassedColors = [
            NSColor(calibratedRed: 0.58, green: 0.64, blue: 0.72, alpha: 0.10).cgColor,
            NSColor(calibratedRed: 0.58, green: 0.64, blue: 0.72, alpha: 0.01).cgColor
        ] as CFArray
        self.splineFillGradientBypassed = CGGradient(colorsSpace: colorSpace, colors: bypassedColors, locations: [0.0, 1.0])

        // Warm Pearl-Ivory & Brushed Brass cap gradient for Artwork theme
        let capArtColors = [
            NSColor(calibratedRed: 1.000, green: 0.984, blue: 0.949, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.902, green: 0.839, blue: 0.729, alpha: 1.0).cgColor
        ] as CFArray
        self.capGradientArtwork = CGGradient(colorsSpace: colorSpace, colors: capArtColors, locations: [0.0, 1.0])

        // Machined ceramic-white cap gradient for Light theme
        let capLightColors = [
            NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.910, green: 0.929, blue: 0.961, alpha: 1.0).cgColor
        ] as CFArray
        self.capGradientLight = CGGradient(colorsSpace: colorSpace, colors: capLightColors, locations: [0.0, 1.0])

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
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private func bandIndex(at point: NSPoint) -> Int? {
        let count = bands.count
        guard count > 0 else { return nil }
        let plot = EQStageMetrics.plotRect(in: bounds)
        guard point.x >= plot.minX - 6.0 && point.x <= plot.maxX + 6.0 else { return nil }
        let colW = plot.width / CGFloat(count)
        let idx = Int(floor((point.x - plot.minX) / colW))
        return max(0, min(count - 1, idx))
    }

    private func snapGain(_ raw: Double, fineMode: Bool) -> Double {
        let clamped = max(-12.0, min(12.0, raw))
        if fineMode {
            return (clamped * 10.0).rounded() / 10.0
        }
        if abs(clamped) < 0.28 {
            return 0.0
        }
        return (clamped * 10.0).rounded() / 10.0
    }

    // MARK: - Mouse & Scroll Interactions
    private func isPointInGainReadout(_ pt: NSPoint) -> Bool {
        pt.y >= bounds.height - EQStageMetrics.topReadoutHeight - 2.0 && pt.y <= bounds.height
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next = bandIndex(at: pt)
        let nextReadout = (next != nil) && isPointInGainReadout(pt)
        if next != hoveredBandIndex || nextReadout != isHoveringReadout {
            hoveredBandIndex = next
            isHoveringReadout = nextReadout
            needsDisplay = true
        }
        if nextReadout && editingBandIndex == nil {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if hoveredBandIndex != nil || isHoveringReadout {
            hoveredBandIndex = nil
            isHoveringReadout = false
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    public override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = bandIndex(at: pt) else {
            dismissInlineEditor(commit: true)
            return
        }

        if isPointInGainReadout(pt) {
            draggingBandIndex = nil
            lastDraggedBandIndex = nil
            beginInlineEdit(for: idx)
            return
        }

        dismissInlineEditor(commit: true)

        if event.clickCount == 2 || event.modifierFlags.contains(.option) {
            draggingBandIndex = nil
            lastDraggedBandIndex = nil
            if abs(bands[idx].gainDB) > 0.001 {
                bands[idx].gainDB = 0.0
                onBandGainChanged?(idx, 0.0)
            }
            return
        }

        draggingBandIndex = idx
        lastDraggedBandIndex = idx
        hoveredBandIndex = idx
        isHoveringReadout = false
        lastDragWindowY = event.locationInWindow.y
        wasShiftDown = event.modifierFlags.contains(.shift)
        fineDragGain = bands[idx].gainDB

        if !wasShiftDown {
            let newGain = snapGain(EQStageMetrics.gainForY(pt.y, in: bounds), fineMode: false)
            fineDragGain = newGain
            if abs(bands[idx].gainDB - newGain) > 0.001 {
                bands[idx].gainDB = newGain
                onBandGainChanged?(idx, newGain)
            }
        }
        needsDisplay = true
    }

    // MARK: - Inline Gain Editing
    public func refreshInlineEditorTheme() {
        guard let editor = inlineEditor else { return }
        styleInlineEditor(editor)
    }

    public func dismissInlineEditor(commit: Bool) {
        guard inlineEditor != nil else { return }
        if commit {
            commitInlineEdit()
        } else {
            tearDownInlineEditor()
        }
    }

    private func beginInlineEdit(for index: Int) {
        guard index >= 0 && index < bands.count else { return }
        if editingBandIndex == index, let existing = inlineEditor {
            isStartingEditor = true
            defer { isStartingEditor = false }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            if existing.currentEditor() == nil {
                window?.makeFirstResponder(existing)
            }
            existing.currentEditor()?.selectAll(nil)
            return
        }

        dismissInlineEditor(commit: true)

        isStartingEditor = true
        defer { isStartingEditor = false }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        editingBandIndex = index
        hoveredBandIndex = index
        isHoveringReadout = true

        let cx = EQStageMetrics.bandCenterX(index: index, count: bands.count, in: bounds)
        let editorW: CGFloat = bands.count > 16 ? 44.0 : 56.0
        let editorH: CGFloat = 22.0
        let editorX = max(4.0, min(bounds.width - editorW - 4.0, cx - editorW * 0.5))
        let editorY = bounds.height - EQStageMetrics.topReadoutHeight + (EQStageMetrics.topReadoutHeight - editorH) * 0.5

        let val = bands[index].gainDB
        let formatted = abs(val) < 0.05 ? "0.0" : String(format: "%+.1f", val)

        let field = NSTextField(frame: NSRect(x: editorX, y: editorY, width: editorW, height: editorH))
        field.cell = VerticallyCenteredTextFieldCell(textCell: formatted)
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.focusRingType = .none
        field.alignment = .center
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byClipping
        field.wantsLayer = true
        field.layer?.cornerRadius = 4.5
        field.layer?.borderWidth = 1.25
        field.stringValue = formatted
        field.delegate = self
        styleInlineEditor(field)

        addSubview(field)
        inlineEditor = field
        needsDisplay = true

        if field.currentEditor() == nil {
            window?.makeFirstResponder(field)
        }
        field.currentEditor()?.selectAll(nil)
    }

    private func styleInlineEditor(_ field: NSTextField) {
        let isArt = StudioTheme.isArtwork
        field.font = NSFont.monospacedDigitSystemFont(ofSize: bands.count > 16 ? 9.5 : 10.5, weight: .bold)
        field.textColor = StudioTheme.textPrimary
        field.backgroundColor = isArt
            ? NSColor(calibratedRed: 0.145, green: 0.130, blue: 0.195, alpha: 0.96)
            : NSColor(calibratedWhite: 1.0, alpha: 0.96)
        field.layer?.borderColor = StudioTheme.primaryAccent.cgColor
    }

    private func tearDownInlineEditor() {
        guard let editor = inlineEditor else { return }
        isCommittingEditor = true
        inlineEditor = nil
        editingBandIndex = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        isCommittingEditor = false
        needsDisplay = true
    }

    private func commitInlineEdit() {
        guard !isCommittingEditor else { return }
        guard let idx = editingBandIndex, let editor = inlineEditor else { return }
        isCommittingEditor = true
        let raw = editor.currentEditor()?.string ?? editor.stringValue
        if idx >= 0 && idx < bands.count, let parsed = parseGainInput(raw) {
            applyEditedGain(parsed, for: idx)
        }
        inlineEditor = nil
        editingBandIndex = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        isCommittingEditor = false
        needsDisplay = true
    }

    private func applyEditedGain(_ gain: Double, for index: Int) {
        guard index >= 0 && index < bands.count else { return }
        let clamped = max(-12.0, min(12.0, (gain * 10.0).rounded() / 10.0))
        if abs(bands[index].gainDB - clamped) > 0.001 {
            bands[index].gainDB = clamped
            onBandGainChanged?(index, clamped)
        }
    }

    private func parseGainInput(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        // Normalize full-width digits, signs, decimal separators, and strip optional "dB" suffix.
        let map: [Character: Character] = [
            "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
            "５": "5", "６": "6", "７": "7", "８": "8", "９": "9",
            "＋": "+", "－": "-", "—": "-", "–": "-", "−": "-",
            "。": ".", "．": ".", "，": "."
        ]
        s = String(s.map { map[$0] ?? $0 })
        s = s.replacingOccurrences(of: "db", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let val = Double(s), val.isFinite else { return nil }
        return max(-12.0, min(12.0, (val * 10.0).rounded() / 10.0))
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard !isCommittingEditor && !isStartingEditor else { return }
        guard let editor = inlineEditor, (obj.object as AnyObject?) === editor else { return }
        commitInlineEdit()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineEdit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            tearDownInlineEditor()
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if let idx = editingBandIndex, bands.count > 1 {
                let targetIdx = (idx + 1) % bands.count
                commitInlineEdit()
                DispatchQueue.main.async { [weak self] in
                    self?.beginInlineEdit(for: targetIdx)
                }
                return true
            }
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            if let idx = editingBandIndex, bands.count > 1 {
                let targetIdx = (idx - 1 + bands.count) % bands.count
                commitInlineEdit()
                DispatchQueue.main.async { [weak self] in
                    self?.beginInlineEdit(for: targetIdx)
                }
                return true
            }
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) || commandSelector == #selector(NSResponder.moveUpAndModifySelection(_:)) {
            if let idx = editingBandIndex {
                let isFine = (commandSelector == #selector(NSResponder.moveUpAndModifySelection(_:))) || NSEvent.modifierFlags.contains(.shift)
                let step = isFine ? 0.1 : 0.5
                let base = parseGainInput(textView.string) ?? bands[idx].gainDB
                let next = min(12.0, ((base + step) * 10.0).rounded() / 10.0)
                applyEditedGain(next, for: idx)
                let formatted = abs(next) < 0.05 ? "0.0" : String(format: "%+.1f", next)
                textView.string = formatted
                textView.selectAll(nil)
                return true
            }
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) || commandSelector == #selector(NSResponder.moveDownAndModifySelection(_:)) {
            if let idx = editingBandIndex {
                let isFine = (commandSelector == #selector(NSResponder.moveDownAndModifySelection(_:))) || NSEvent.modifierFlags.contains(.shift)
                let step = isFine ? 0.1 : 0.5
                let base = parseGainInput(textView.string) ?? bands[idx].gainDB
                let next = max(-12.0, ((base - step) * 10.0).rounded() / 10.0)
                applyEditedGain(next, for: idx)
                let formatted = abs(next) < 0.05 ? "0.0" : String(format: "%+.1f", next)
                textView.string = formatted
                textView.selectAll(nil)
                return true
            }
        }
        return false
    }

    public override func mouseDragged(with event: NSEvent) {
        guard draggingBandIndex != nil else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let isShift = event.modifierFlags.contains(.shift)
        let deltaY = event.locationInWindow.y - lastDragWindowY
        lastDragWindowY = event.locationInWindow.y

        if isShift, let lockedIdx = draggingBandIndex {
            if !wasShiftDown {
                fineDragGain = bands[lockedIdx].gainDB
            }
            let trackH = EQStageMetrics.trackHeight(in: bounds)
            let deltaDB = Double(deltaY / trackH) * 24.0 * 0.25
            fineDragGain = max(-12.0, min(12.0, fineDragGain + deltaDB))
            let newGain = snapGain(fineDragGain, fineMode: true)
            wasShiftDown = true
            if abs(bands[lockedIdx].gainDB - newGain) > 0.001 {
                bands[lockedIdx].gainDB = newGain
                onBandGainChanged?(lockedIdx, newGain)
            }
            return
        }
        wasShiftDown = false

        guard let curIdx = bandIndex(at: pt) else { return }
        hoveredBandIndex = curIdx
        let targetGain = snapGain(EQStageMetrics.gainForY(pt.y, in: bounds), fineMode: false)

        if let prevIdx = lastDraggedBandIndex, prevIdx != curIdx {
            let startIdx = min(prevIdx, curIdx)
            let endIdx = max(prevIdx, curIdx)
            let startVal = bands[prevIdx].gainDB
            let endVal = targetGain
            let span = abs(curIdx - prevIdx)
            var updates: [(Int, Double)] = []
            for i in startIdx...endIdx {
                let t = span > 0 ? Double(abs(i - prevIdx)) / Double(span) : 1.0
                let interp = snapGain(startVal + (endVal - startVal) * t, fineMode: false)
                if abs(bands[i].gainDB - interp) > 0.001 {
                    bands[i].gainDB = interp
                    updates.append((i, interp))
                }
            }
            lastDraggedBandIndex = curIdx
            draggingBandIndex = curIdx
            if !updates.isEmpty {
                onBatchBandGainsChanged?(updates)
            }
        } else {
            lastDraggedBandIndex = curIdx
            draggingBandIndex = curIdx
            if abs(bands[curIdx].gainDB - targetGain) > 0.001 {
                bands[curIdx].gainDB = targetGain
                onBandGainChanged?(curIdx, targetGain)
            }
        }
    }

    public override func mouseUp(with event: NSEvent) {
        draggingBandIndex = nil
        lastDraggedBandIndex = nil
        wasShiftDown = false
        needsDisplay = true
    }

    public override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if editingBandIndex != nil {
            dismissInlineEditor(commit: true)
        }
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = bandIndex(at: pt) else {
            super.scrollWheel(with: event)
            return
        }
        let dy = event.scrollingDeltaY
        guard abs(dy) > 0.01 else { return }
        hoveredBandIndex = idx

        let rawStep: Double
        if event.hasPreciseScrollingDeltas {
            rawStep = Double(dy) * 0.08 * (event.modifierFlags.contains(.shift) ? 0.35 : 1.0)
        } else {
            rawStep = (dy > 0 ? 0.5 : -0.5) * (event.modifierFlags.contains(.shift) ? 0.4 : 1.0)
        }

        if lastScrolledBandIndex != idx || event.phase == .began {
            lastScrolledBandIndex = idx
            scrollGainAccumulator = bands[idx].gainDB
        }
        scrollGainAccumulator = max(-12.0, min(12.0, scrollGainAccumulator + rawStep))
        let next = snapGain(scrollGainAccumulator, fineMode: true)
        if abs(bands[idx].gainDB - next) > 0.001 {
            bands[idx].gainDB = next
            onBandGainChanged?(idx, next)
        }
    }

    // MARK: - CoreGraphics Drawing
    public override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 10.0, bounds.height > 10.0 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let count = bands.count
        guard count > 0 else { return }

        let isArt = StudioTheme.isArtwork
        let is31 = count > 15
        let plot = EQStageMetrics.plotRect(in: bounds)
        let colW = plot.width / CGFloat(count)
        let zeroY = EQStageMetrics.yForGain(0.0, in: bounds)
        let trackBottom = EQStageMetrics.trackBottomY(in: bounds)
        let trackTop = EQStageMetrics.trackTopY(in: bounds)

        // 1. Left Gutter dB Scale Labels (horizontal reference lines removed for a cleaner stage)
        let dbLevels: [Double] = [12, 6, 0, -6, -12]
        let gutterFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        for db in dbLevels {
            let y = round(EQStageMetrics.yForGain(db, in: bounds)) + 0.5
            let isZero = (db == 0)

            let labelStr = db > 0 ? "+\(Int(db))" : "\(Int(db))"
            let color = isZero ? StudioTheme.textSecondary : StudioTheme.textTertiary
            let attr = NSAttributedString(string: labelStr, attributes: [.font: gutterFont, .foregroundColor: color])
            let sz = attr.size()
            attr.draw(at: NSPoint(
                x: EQStageMetrics.leftGutterWidth - sz.width - 8.0,
                y: y - sz.height * 0.5
            ))
        }

        // 2. Vertical Octave Anchor Guides & Active Column Spotlight
        for i in 0..<count {
            let cx = EQStageMetrics.bandCenterX(index: i, count: count, in: bounds)
            let isAnchor = !is31 || Self.anchorFrequencies31.contains(Int(bands[i].frequency))
            let isHighlighted = (i == hoveredBandIndex || i == draggingBandIndex || i == editingBandIndex)

            if isHighlighted {
                let colRect = CGRect(x: cx - colW * 0.45, y: trackBottom - 4.0, width: colW * 0.90, height: (trackTop - trackBottom) + 8.0)
                let colPath = CGPath(roundedRect: colRect, cornerWidth: 5.0, cornerHeight: 5.0, transform: nil)
                ctx.saveGState()
                ctx.addPath(colPath)
                ctx.setFillColor(StudioTheme.primaryAccent.withAlphaComponent(isArt ? 0.10 : 0.055).cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            } else if isAnchor {
                let guideColor = isArt
                    ? NSColor(calibratedRed: 1.000, green: 0.961, blue: 0.878, alpha: 0.06)
                    : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.05)
                ctx.saveGState()
                ctx.setStrokeColor(guideColor.cgColor)
                ctx.setLineWidth(0.75)
                ctx.move(to: CGPoint(x: round(cx) + 0.5, y: trackBottom))
                ctx.addLine(to: CGPoint(x: round(cx) + 0.5, y: trackTop))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 3. Smooth EQ Response Curve (Catmull-Rom Spline)
        var nodePoints = [CGPoint]()
        nodePoints.reserveCapacity(count + 2)
        let firstY = EQStageMetrics.yForGain(bands[0].gainDB, in: bounds)
        nodePoints.append(CGPoint(x: plot.minX, y: firstY))
        for i in 0..<count {
            let cx = EQStageMetrics.bandCenterX(index: i, count: count, in: bounds)
            let cy = EQStageMetrics.yForGain(bands[i].gainDB, in: bounds)
            nodePoints.append(CGPoint(x: cx, y: cy))
        }
        let lastY = EQStageMetrics.yForGain(bands[count - 1].gainDB, in: bounds)
        nodePoints.append(CGPoint(x: plot.maxX, y: lastY))

        let splinePath = CGMutablePath()
        splinePath.move(to: nodePoints[0])
        for i in 0..<(nodePoints.count - 1) {
            let p0 = (i > 0) ? nodePoints[i - 1] : nodePoints[i]
            let p1 = nodePoints[i]
            let p2 = nodePoints[i + 1]
            let p3 = (i + 2 < nodePoints.count) ? nodePoints[i + 2] : p2

            let tension: CGFloat = 0.28
            let cp1Y = max(trackBottom, min(trackTop, p1.y + (p2.y - p0.y) * tension))
            let cp2Y = max(trackBottom, min(trackTop, p2.y - (p3.y - p1.y) * tension))
            let cp1 = CGPoint(x: p1.x + (p2.x - p0.x) * tension, y: cp1Y)
            let cp2 = CGPoint(x: p2.x - (p3.x - p1.x) * tension, y: cp2Y)
            splinePath.addCurve(to: p2, control1: cp1, control2: cp2)
        }

        let hasNonFlat = bands.contains { abs($0.gainDB) > 0.05 }
        if hasNonFlat, let areaPath = splinePath.mutableCopy() {
            areaPath.addLine(to: CGPoint(x: plot.maxX, y: zeroY))
            areaPath.addLine(to: CGPoint(x: plot.minX, y: zeroY))
            areaPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(areaPath)
            ctx.clip()
            let fillGrad = isEQEnabled
                ? (isArt ? splineFillGradientArtwork : splineFillGradientLight)
                : splineFillGradientBypassed
            if let fg = fillGrad {
                ctx.drawLinearGradient(
                    fg,
                    start: CGPoint(x: plot.midX, y: trackTop),
                    end: CGPoint(x: plot.midX, y: trackBottom),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        ctx.saveGState()
        let strokeColor = isEQEnabled ? StudioTheme.primaryAccent : StudioTheme.slateMuted
        if isEQEnabled && hasNonFlat {
            ctx.setShadow(offset: .zero, blur: isArt ? 5.0 : 3.5, color: StudioTheme.primaryGlow.cgColor)
        }
        ctx.addPath(splinePath)
        ctx.setStrokeColor(strokeColor.withAlphaComponent(isEQEnabled ? 0.95 : 0.60).cgColor)
        ctx.setLineWidth(isEQEnabled ? 2.1 : 1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // 4. Bipolar Tracks, Machined Fader Caps & Typography
        let capWidth = is31 ? min(colW * 0.58, 17.0) : 26.0
        let capHeight: CGFloat = 9.0
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: is31 ? 8.8 : 10.5, weight: .semibold)
        let freqAnchorFont = NSFont.systemFont(ofSize: is31 ? 9.2 : 11.0, weight: .semibold)
        let freqMinorFont = NSFont.systemFont(ofSize: is31 ? 8.8 : 11.0, weight: .regular)

        let boostTextColor = isArt
            ? StudioTheme.primaryAccent
            : NSColor(calibratedRed: 0.114, green: 0.306, blue: 0.847, alpha: 1.0)
        let cutTextColor = isArt
            ? StudioTheme.coralCut
            : NSColor(calibratedRed: 0.851, green: 0.282, blue: 0.231, alpha: 1.0)

        for i in 0..<count {
            let band = bands[i]
            let cx = EQStageMetrics.bandCenterX(index: i, count: count, in: bounds)
            let cy = EQStageMetrics.yForGain(band.gainDB, in: bounds)
            let isHighlighted = (i == hoveredBandIndex || i == draggingBandIndex || i == editingBandIndex)

            // Recessed track slot
            let slotRect = CGRect(x: cx - 1.5, y: trackBottom, width: 3.0, height: trackTop - trackBottom)
            let slotPath = CGPath(roundedRect: slotRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            let slotFill = isArt
                ? NSColor(calibratedRed: 0.04, green: 0.03, blue: 0.06, alpha: 0.55)
                : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.10)
            ctx.saveGState()
            ctx.addPath(slotPath)
            ctx.setFillColor(slotFill.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            // Center-origin active fill (rounded)
            if abs(band.gainDB) > 0.05 {
                let minY = min(zeroY, cy)
                let h = abs(cy - zeroY)
                if h > 0.25 {
                    let activeRect = CGRect(x: cx - 1.5, y: minY, width: 3.0, height: h)
                    let r = min(1.5, h * 0.5)
                    let activePath = CGPath(roundedRect: activeRect, cornerWidth: r, cornerHeight: r, transform: nil)
                let activeColor: NSColor
                if !isEQEnabled {
                    activeColor = StudioTheme.slateMuted
                } else {
                    activeColor = band.gainDB >= 0 ? StudioTheme.primaryAccent : StudioTheme.coralCut
                }
                ctx.saveGState()
                ctx.addPath(activePath)
                ctx.setFillColor(activeColor.withAlphaComponent(0.92).cgColor)
                ctx.fillPath()
                ctx.restoreGState()
                }
            }

            // Machined fader cap with soft elevation shadow
            let capRect = CGRect(x: cx - capWidth * 0.5, y: cy - capHeight * 0.5, width: capWidth, height: capHeight)
            let capPath = CGPath(roundedRect: capRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1.5),
                blur: 3.5,
                color: NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.08, alpha: isArt ? 0.55 : 0.22).cgColor
            )
            ctx.addPath(capPath)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(capPath)
            ctx.clip()
            if let grad = isArt ? capGradientArtwork : capGradientLight {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: capRect.midX, y: capRect.maxY),
                    end: CGPoint(x: capRect.midX, y: capRect.minY),
                    options: []
                )
            }
            ctx.restoreGState()

            let capBorderColor: NSColor
            if isHighlighted {
                capBorderColor = StudioTheme.primaryAccent
            } else if isArt {
                capBorderColor = NSColor(calibratedRed: 1.000, green: 0.855, blue: 0.569, alpha: 0.55)
            } else {
                capBorderColor = NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.20)
            }
            ctx.saveGState()
            ctx.addPath(capPath)
            ctx.setStrokeColor(capBorderColor.cgColor)
            ctx.setLineWidth(isHighlighted ? 1.25 : 0.85)
            ctx.strokePath()
            ctx.restoreGState()

            // Center notch slit on cap
            let notchColor: NSColor
            if !isEQEnabled {
                notchColor = StudioTheme.slateMuted
            } else if band.gainDB < -0.05 {
                notchColor = StudioTheme.coralCut
            } else if band.gainDB > 0.05 || isHighlighted {
                notchColor = StudioTheme.primaryAccent
            } else {
                notchColor = StudioTheme.textTertiary
            }
            ctx.saveGState()
            ctx.setFillColor(notchColor.cgColor)
            ctx.fill(CGRect(x: capRect.minX + 2.5, y: cy - 0.9, width: max(2.0, capWidth - 5.0), height: 1.8))
            ctx.restoreGState()

            // Top gain readout (hidden while inline editor is active on this band)
            if i != editingBandIndex {
                let gainStr = abs(band.gainDB) < 0.05 ? "0.0" : String(format: "%+.1f", band.gainDB)
                let valColor: NSColor
                if isHighlighted {
                    valColor = isArt
                        ? StudioTheme.textPrimary
                        : NSColor(calibratedRed: 0.118, green: 0.227, blue: 0.541, alpha: 1.0)
                } else if !isEQEnabled {
                    valColor = StudioTheme.textTertiary
                } else if band.gainDB > 0.05 {
                    valColor = boostTextColor
                } else if band.gainDB < -0.05 {
                    valColor = cutTextColor
                } else {
                    valColor = isArt
                        ? NSColor(calibratedRed: 1.000, green: 0.961, blue: 0.878, alpha: 0.42)
                        : NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.28)
                }

                let valAttr = NSAttributedString(string: gainStr, attributes: [.font: valFont, .foregroundColor: valColor])
                let valSize = valAttr.size()
                let valY = bounds.height - EQStageMetrics.topReadoutHeight + (EQStageMetrics.topReadoutHeight - valSize.height) * 0.5
                if isHighlighted {
                    let pillW = max(valSize.width + 8.0, 26.0)
                    let pillX = max(4.0, min(bounds.width - pillW - 4.0, cx - pillW * 0.5))
                    let pillRect = CGRect(x: pillX, y: valY - 2.0, width: pillW, height: valSize.height + 4.0)
                    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
                    let hoveringEditable = isHoveringReadout && editingBandIndex == nil
                    ctx.saveGState()
                    ctx.addPath(pillPath)
                    ctx.setFillColor(StudioTheme.primaryAccent.withAlphaComponent(hoveringEditable ? (isArt ? 0.30 : 0.18) : (isArt ? 0.22 : 0.12)).cgColor)
                    ctx.fillPath()
                    ctx.addPath(pillPath)
                    ctx.setStrokeColor(StudioTheme.primaryAccent.withAlphaComponent(hoveringEditable ? 0.80 : 0.45).cgColor)
                    ctx.setLineWidth(hoveringEditable ? 1.0 : 0.75)
                    ctx.strokePath()
                    ctx.restoreGState()
                }
                valAttr.draw(at: NSPoint(x: cx - valSize.width * 0.5, y: valY))
            }

            // Bottom frequency label
            let freqText = Self.formatFrequency(band.frequency)
            let isAnchor = !is31 || Self.anchorFrequencies31.contains(Int(band.frequency))
            let freqColor: NSColor
            if isHighlighted {
                freqColor = StudioTheme.primaryAccent
            } else if isAnchor {
                freqColor = isArt ? StudioTheme.textSecondary : NSColor(calibratedRed: 0.20, green: 0.255, blue: 0.333, alpha: 1.0)
            } else {
                freqColor = StudioTheme.textTertiary
            }
            let freqAttr = NSAttributedString(
                string: freqText,
                attributes: [.font: isAnchor ? freqAnchorFont : freqMinorFont, .foregroundColor: freqColor]
            )
            let freqSize = freqAttr.size()
            let freqY = (EQStageMetrics.bottomFreqHeight - freqSize.height) * 0.5
            freqAttr.draw(at: NSPoint(x: cx - freqSize.width * 0.5, y: freqY))
        }
    }

    private static func formatFrequency(_ frequency: Float64) -> String {
        if frequency >= 1000 {
            let kVal = frequency / 1000.0
            if kVal == floor(kVal) {
                return "\(Int(kVal))k"
            }
            return String(format: "%.1fk", kVal)
        } else if frequency == 31.5 {
            return "31.5"
        }
        return "\(Int(frequency))"
    }
}
