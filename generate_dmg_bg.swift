import AppKit
import CoreGraphics

let width: CGFloat = 660
let height: CGFloat = 440

func renderCanvas(scale: CGFloat) -> NSBitmapImageRep {
    let pixelW = Int(width * scale)
    let pixelH = Int(height * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to allocate NSBitmapImageRep")
    }
    // Critical: Set logical point size to 660x440 so Finder treats 2x as 144 DPI (660x440 pt), NOT 1320x880 pt!
    rep.size = NSSize(width: width, height: height)
    
    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create NSGraphicsContext")
    }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    
    // 1. Background Gradient (Deep modern slate / dark glass theme)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.11, alpha: 1.0).cgColor
    ] as CFArray
    let bgLocations: [CGFloat] = [0.0, 1.0]
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: bgLocations) {
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
    }
    
    // 2. Subtle top header glow (startRadius: 0 prevents center black dot!)
    let glowColors = [
        NSColor(calibratedRed: 0.35, green: 0.52, blue: 0.98, alpha: 0.15).cgColor,
        NSColor(calibratedRed: 0.35, green: 0.52, blue: 0.98, alpha: 0.0).cgColor
    ] as CFArray
    if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glowGrad,
            startCenter: CGPoint(x: width / 2, y: height - 38),
            startRadius: 0,
            endCenter: CGPoint(x: width / 2, y: height - 38),
            endRadius: 280,
            options: [.drawsBeforeStartLocation]
        )
    }
    
    // 3. Header Title & Subtitle
    let titlePara = NSMutableParagraphStyle()
    titlePara.alignment = .center
    
    let titleAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 22, weight: .bold),
        .foregroundColor: NSColor(calibratedWhite: 0.97, alpha: 1.0),
        .paragraphStyle: titlePara
    ]
    let subAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor(calibratedWhite: 0.68, alpha: 1.0),
        .paragraphStyle: titlePara
    ]
    
    let titleText = "YuriEQ (v1.0.2)"
    let subText = "macOS 64-bit 硬件级母带均衡器 · 全局动态采样率直通消除 SRC"
    
    titleText.draw(in: NSRect(x: 0, y: height - 42, width: width, height: 28), withAttributes: titleAttr)
    subText.draw(in: NSRect(x: 0, y: height - 64, width: width, height: 20), withAttributes: subAttr)
    
    // 4. Drag & Drop Visual Indicator (Between Left x:165 and Right x:495, y:250 in CG = y:190 from top in Finder)
    let arrowCenter = CGPoint(x: 330, y: 250)
    
    ctx.saveGState()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.45, green: 0.65, blue: 1.0, alpha: 0.45).cgColor)
    ctx.setLineWidth(2.5)
    let dashes: [CGFloat] = [6.0, 4.0]
    ctx.setLineDash(phase: 0, lengths: dashes)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 240, y: arrowCenter.y))
    ctx.addLine(to: CGPoint(x: 415, y: arrowCenter.y))
    ctx.strokePath()
    ctx.restoreGState()
    
    ctx.saveGState()
    ctx.setFillColor(NSColor(calibratedRed: 0.48, green: 0.68, blue: 1.0, alpha: 0.95).cgColor)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 430, y: arrowCenter.y))
    ctx.addLine(to: CGPoint(x: 414, y: arrowCenter.y + 7))
    ctx.addLine(to: CGPoint(x: 414, y: arrowCenter.y - 7))
    ctx.closePath()
    ctx.fillPath()
    ctx.restoreGState()
    
    let arrowLabelPara = NSMutableParagraphStyle()
    arrowLabelPara.alignment = .center
    let arrowLabelAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
        .foregroundColor: NSColor(calibratedRed: 0.58, green: 0.76, blue: 1.0, alpha: 0.92),
        .paragraphStyle: arrowLabelPara
    ]
    "拖拽完成安装".draw(in: NSRect(x: 270, y: arrowCenter.y + 10, width: 120, height: 18), withAttributes: arrowLabelAttr)
    
    // 5. Instruction Card at Bottom
    let cardRect = NSRect(x: 34, y: 18, width: width - 68, height: 128)
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 12, yRadius: 12)
    
    ctx.saveGState()
    ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.06).cgColor)
    cardPath.fill()
    
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.14).cgColor)
    ctx.setLineWidth(1.0)
    cardPath.stroke()
    ctx.restoreGState()
    
    let tipHeaderAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11.5, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.36, alpha: 1.0)
    ]
    let tipBodyAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor(calibratedWhite: 0.88, alpha: 1.0)
    ]
    let codeAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
        .foregroundColor: NSColor(calibratedRed: 0.42, green: 0.92, blue: 0.68, alpha: 1.0)
    ]
    
    let p1 = NSMutableAttributedString()
    p1.append(NSAttributedString(string: "📌 安装指引：", attributes: tipHeaderAttr))
    p1.append(NSAttributedString(string: "将上方 YuriEQ 图标拖移至右侧 Applications 文件夹即可完成安装。", attributes: tipBodyAttr))
    p1.draw(in: NSRect(x: 50, y: cardRect.maxY - 28, width: cardRect.width - 32, height: 20))
    
    let p2 = NSMutableAttributedString()
    p2.append(NSAttributedString(string: "⚠️ 首次打开若提示无法验证开发者：", attributes: tipHeaderAttr))
    p2.append(NSAttributedString(string: "请打开「系统设置 ➔ 隐私与安全性」，往下滑点击「仍要打开」。", attributes: tipBodyAttr))
    p2.draw(in: NSRect(x: 50, y: cardRect.maxY - 54, width: cardRect.width - 32, height: 20))
    
    let p3 = NSMutableAttributedString()
    p3.append(NSAttributedString(string: "⚡️ 终端快捷指令（解除隔离）：", attributes: tipHeaderAttr))
    p3.append(NSAttributedString(string: "xattr -cr /Applications/YuriEQ.app", attributes: codeAttr))
    p3.draw(in: NSRect(x: 50, y: cardRect.maxY - 80, width: cardRect.width - 32, height: 20))
    
    let p4 = NSMutableAttributedString()
    p4.append(NSAttributedString(string: "✨ 核心特性：", attributes: tipHeaderAttr))
    p4.append(NSAttributedString(string: "Apple Music & 网易云无损 Hi-Res 动态免 SRC 直通，31 段高保真均衡器。", attributes: tipBodyAttr))
    p4.draw(in: NSRect(x: 50, y: cardRect.maxY - 106, width: cardRect.width - 32, height: 20))
    
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let rep1x = renderCanvas(scale: 1.0)
let rep2x = renderCanvas(scale: 2.0)

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/dmg_background.png"
if let png2x = rep2x.representation(using: .png, properties: [:]) {
    try! png2x.write(to: URL(fileURLWithPath: outputPath))
}
if let png1x = rep1x.representation(using: .png, properties: [:]) {
    try! png1x.write(to: URL(fileURLWithPath: "/tmp/yurieq_bg_1x.png"))
}
print("✅ DMG background (144 DPI Retina + 72 DPI 1x) created at: \(outputPath)")
