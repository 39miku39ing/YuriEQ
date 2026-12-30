import AppKit
import Foundation

@MainActor
public final class SpectrumVisualizerView: NSView {
    private var animationTimer: Timer?
    private var lastFrameWasSilent = false
    
    // Cached CoreGraphics rendering resources for both Artwork & Frosted Light themes
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let barGradientDualArtwork: CGGradient?
    private let barGradientSoloArtwork: CGGradient?
    private let curveFillGradientDualArtwork: CGGradient?
    private let curveFillGradientSoloArtwork: CGGradient?

    private let barGradientDualLight: CGGradient?
    private let barGradientSoloLight: CGGradient?
    private let curveFillGradientDualLight: CGGradient?
    private let curveFillGradientSoloLight: CGGradient?

    private let peakCGColorArtwork = NSColor(calibratedRed: 0.878, green: 0.957, blue: 1.000, alpha: 0.80).cgColor
    private let curveGlowCGColorArtwork = NSColor(calibratedRed: 0.408, green: 0.722, blue: 1.000, alpha: 0.50).cgColor
    private let curveStrokeCGColorArtwork = NSColor(calibratedRed: 0.560, green: 0.840, blue: 1.000, alpha: 0.82).cgColor

    private let peakCGColorLight = NSColor(calibratedRed: 0.008, green: 0.518, blue: 0.780, alpha: 0.65).cgColor
    private let curveGlowCGColorLight = NSColor(calibratedRed: 0.220, green: 0.741, blue: 0.973, alpha: 0.30).cgColor
    private let curveStrokeCGColorLight = NSColor(calibratedRed: 0.008, green: 0.518, blue: 0.780, alpha: 0.68).cgColor
    
    public override var isFlipped: Bool {
        return false // Standard CoreGraphics coordinates (origin at bottom-left)
    }
    
    private static func makeArtworkBarGradient(colorSpace: CGColorSpace, alpha: CGFloat) -> CGGradient? {
        let colors = [
            NSColor(calibratedRed: 0.231, green: 0.510, blue: 0.965, alpha: alpha * 0.28).cgColor,
            NSColor(calibratedRed: 0.408, green: 0.722, blue: 1.000, alpha: alpha * 0.72).cgColor,
            NSColor(calibratedRed: 0.737, green: 0.902, blue: 1.000, alpha: alpha).cgColor
        ] as CFArray
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0])
    }

    private static func makeArtworkCurveFillGradient(colorSpace: CGColorSpace, alpha: CGFloat) -> CGGradient? {
        let colors = [
            NSColor(calibratedRed: 0.231, green: 0.510, blue: 0.965, alpha: alpha * 0.16).cgColor,
            NSColor(calibratedRed: 0.408, green: 0.722, blue: 1.000, alpha: alpha).cgColor
        ] as CFArray
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0])
    }

    private static func makeBarGradient(colorSpace: CGColorSpace, alpha: CGFloat) -> CGGradient? {
        let colors = [
            NSColor(calibratedRed: 0.39, green: 0.40, blue: 0.95, alpha: alpha * 0.22).cgColor,
            NSColor(calibratedRed: 0.055, green: 0.647, blue: 0.914, alpha: alpha * 0.68).cgColor,
            NSColor(calibratedRed: 0.024, green: 0.714, blue: 0.831, alpha: alpha * 0.92).cgColor
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.55, 1.0]
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations)
    }
    
    private static func makeCurveFillGradient(colorSpace: CGColorSpace, alpha: CGFloat) -> CGGradient? {
        let colors = [
            NSColor(calibratedRed: 0.220, green: 0.741, blue: 0.973, alpha: alpha * 0.15).cgColor,
            NSColor(calibratedRed: 0.055, green: 0.647, blue: 0.914, alpha: alpha * 0.85).cgColor
        ] as CFArray
        let locations: [CGFloat] = [0.0, 1.0]
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations)
    }
    
    public override init(frame frameRect: NSRect) {
        self.barGradientDualArtwork = Self.makeArtworkBarGradient(colorSpace: colorSpace, alpha: 0.34)
        self.barGradientSoloArtwork = Self.makeArtworkBarGradient(colorSpace: colorSpace, alpha: 0.54)
        self.curveFillGradientDualArtwork = Self.makeArtworkCurveFillGradient(colorSpace: colorSpace, alpha: 0.18)
        self.curveFillGradientSoloArtwork = Self.makeArtworkCurveFillGradient(colorSpace: colorSpace, alpha: 0.30)

        self.barGradientDualLight = Self.makeBarGradient(colorSpace: colorSpace, alpha: 0.24)
        self.barGradientSoloLight = Self.makeBarGradient(colorSpace: colorSpace, alpha: 0.42)
        self.curveFillGradientDualLight = Self.makeCurveFillGradient(colorSpace: colorSpace, alpha: 0.15)
        self.curveFillGradientSoloLight = Self.makeCurveFillGradient(colorSpace: colorSpace, alpha: 0.26)
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layer?.masksToBounds = false
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    
    public func invalidateIdleCache() {
        lastFrameWasSilent = false
    }
    
    public func startAnimation() {
        guard animationTimer == nil,
              window?.isVisible == true,
              SpectrumAnalyzer.shared.visualStyle != .off else { return }
        lastFrameWasSilent = false
        SpectrumAnalyzer.shared.start()
        
        // 60 FPS animation timer (auto-stops if window is hidden/closed)
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                guard self.window?.isVisible == true else {
                    self.stopAnimation()
                    return
                }
                let active = SpectrumAnalyzer.shared.processFFT()
                if active {
                    self.lastFrameWasSilent = false
                    self.needsDisplay = true
                } else if !self.lastFrameWasSilent {
                    self.lastFrameWasSilent = true
                    self.needsDisplay = true
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.animationTimer = timer
    }
    
    public func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        lastFrameWasSilent = false
        SpectrumAnalyzer.shared.stop()
        self.needsDisplay = true
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window?.isVisible == true {
            startAnimation()
        } else {
            stopAnimation()
        }
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        let style = SpectrumAnalyzer.shared.visualStyle
        guard style != .off else { return }
        
        let (levels, peaks) = SpectrumAnalyzer.shared.getLatestLevels()
        let count = levels.count
        guard count > 0 else { return }
        
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isArt = StudioTheme.isArtwork
        
        let plot = EQStageMetrics.plotRect(in: bounds)
        let bottomY = plot.minY
        let availableHeight = plot.height
        let colWidth = plot.width / CGFloat(count)
        
        // 1. Draw Spectrum Bars (if style == .bars or .dual)
        if style == .bars || style == .dual {
            let barWidth = min(colWidth * 0.54, 18.0)
            let cornerRadius = min(barWidth * 0.4, 3.5)
            let peakWidth = barWidth * 1.1
            
            let barsPath = CGMutablePath()
            let peaksPath = CGMutablePath()
            
            for i in 0..<count {
                let colCenterX = EQStageMetrics.bandCenterX(index: i, count: count, in: bounds)
                let barHeight = max(2.0, CGFloat(levels[i]) * availableHeight)
                let barRect = CGRect(
                    x: colCenterX - barWidth * 0.5,
                    y: bottomY,
                    width: barWidth,
                    height: barHeight
                )
                let cr = min(cornerRadius, barWidth * 0.5, barHeight * 0.5)
                barsPath.addRoundedRect(in: barRect, cornerWidth: cr, cornerHeight: cr)
                
                // Peak Hold Line
                let peakY = bottomY + max(2.0, CGFloat(peaks[i]) * availableHeight)
                if peakY > bottomY + 3.0 {
                    let peakRect = CGRect(
                        x: colCenterX - peakWidth * 0.5,
                        y: peakY - 1.0,
                        width: peakWidth,
                        height: 1.8
                    )
                    peaksPath.addRoundedRect(in: peakRect, cornerWidth: 0.9, cornerHeight: 0.9)
                }
            }
            
            if !barsPath.isEmpty {
                ctx.saveGState()
                ctx.addPath(barsPath)
                ctx.clip()
                let grad = isArt
                    ? ((style == .dual) ? barGradientDualArtwork : barGradientSoloArtwork)
                    : ((style == .dual) ? barGradientDualLight : barGradientSoloLight)
                if let gradient = grad {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: plot.midX, y: bottomY),
                        end: CGPoint(x: plot.midX, y: bottomY + availableHeight),
                        options: []
                    )
                }
                ctx.restoreGState()
            }
            
            if !peaksPath.isEmpty {
                ctx.saveGState()
                ctx.setFillColor(isArt ? peakCGColorArtwork : peakCGColorLight)
                ctx.addPath(peaksPath)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
        
        // 2. Draw Smooth Fluid Curve (if style == .curve or .dual)
        if style == .curve || style == .dual {
            let maxLevel = levels.max() ?? 0.0
            var points = [CGPoint]()
            points.reserveCapacity(count + 2)
            
            // Left boundary anchor
            points.append(CGPoint(x: plot.minX, y: bottomY + CGFloat(levels[0]) * availableHeight))
            
            for i in 0..<count {
                let colCenterX = EQStageMetrics.bandCenterX(index: i, count: count, in: bounds)
                let y = bottomY + CGFloat(levels[i]) * availableHeight
                points.append(CGPoint(x: colCenterX, y: y))
            }
            
            // Right boundary anchor
            points.append(CGPoint(x: plot.maxX, y: bottomY + CGFloat(levels[count - 1]) * availableHeight))
            
            if points.count >= 2 {
                // Build smooth cubic curve
                let curvePath = CGMutablePath()
                curvePath.move(to: points[0])
                
                for i in 0..<(points.count - 1) {
                    let p0 = (i > 0) ? points[i - 1] : points[i]
                    let p1 = points[i]
                    let p2 = points[i + 1]
                    let p3 = (i + 2 < points.count) ? points[i + 2] : p2
                    
                    let tension: CGFloat = 0.3
                    let maxY = bottomY + availableHeight
                    let cp1 = CGPoint(
                        x: p1.x + (p2.x - p0.x) * tension,
                        y: max(bottomY, min(maxY, p1.y + (p2.y - p0.y) * tension))
                    )
                    let cp2 = CGPoint(
                        x: p2.x - (p3.x - p1.x) * tension,
                        y: max(bottomY, min(maxY, p2.y - (p3.y - p1.y) * tension))
                    )
                    curvePath.addCurve(to: p2, control1: cp1, control2: cp2)
                }
                
                // 2.1 Fill under curve
                if maxLevel >= 0.001, let fillPath = curvePath.mutableCopy() {
                    fillPath.addLine(to: CGPoint(x: plot.maxX, y: bottomY))
                    fillPath.addLine(to: CGPoint(x: plot.minX, y: bottomY))
                    fillPath.closeSubpath()
                    
                    ctx.saveGState()
                    ctx.addPath(fillPath)
                    ctx.clip()
                    let fGrad = isArt
                        ? ((style == .dual) ? curveFillGradientDualArtwork : curveFillGradientSoloArtwork)
                        : ((style == .dual) ? curveFillGradientDualLight : curveFillGradientSoloLight)
                    if let fillGrad = fGrad {
                        ctx.drawLinearGradient(
                            fillGrad,
                            start: CGPoint(x: plot.midX, y: bottomY),
                            end: CGPoint(x: plot.midX, y: bottomY + availableHeight),
                            options: []
                        )
                    }
                    ctx.restoreGState()
                }
                
                // 2.2 Stroke Curve with subtle neon glow (skip shadow blur when flat silent)
                ctx.saveGState()
                if maxLevel >= 0.001 {
                    ctx.setShadow(offset: .zero, blur: 4.5, color: isArt ? curveGlowCGColorArtwork : curveGlowCGColorLight)
                }
                ctx.addPath(curvePath)
                ctx.setLineWidth(1.6)
                ctx.setStrokeColor(isArt ? curveStrokeCGColorArtwork : curveStrokeCGColorLight)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
    }
}
