import AppKit

let size = NSSize(width: 720, height: 430)
let bounds = NSRect(origin: .zero, size: size)
let ink = NSColor(srgbRed: 0.07, green: 0.14, blue: 0.20, alpha: 1)
let secondary = NSColor(srgbRed: 0.23, green: 0.34, blue: 0.42, alpha: 1)
let arrowColor = NSColor(srgbRed: 0.08, green: 0.37, blue: 0.34, alpha: 1)

func centeredText(_ text: String, at y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: paragraph
    ]).draw(in: NSRect(x: 32, y: y, width: bounds.width - 64, height: size * 1.7))
}

let product = CommandLine.arguments[1]
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let background = NSImage(size: size, flipped: true) { frame in
    let upper = NSColor(srgbRed: 0.97, green: 0.99, blue: 1, alpha: 1)
    let lower = NSColor(srgbRed: 0.91, green: 0.96, blue: 0.96, alpha: 1)
    NSGradient(starting: upper, ending: lower)?.draw(in: frame, angle: 90)

    centeredText(product, at: 24, size: 13, weight: .semibold, color: secondary)
    centeredText("把 App 拖到「應用程式」", at: 48, size: 28, weight: .bold, color: ink)

    for centerX: CGFloat in [184, 536] {
        let ring = NSBezierPath(ovalIn: NSRect(x: centerX - 55, y: 121, width: 110, height: 110))
        NSColor.white.withAlphaComponent(0.77).setFill()
        ring.fill()
        ink.withAlphaComponent(0.08).setStroke()
        ring.lineWidth = 1
        ring.stroke()
    }
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 281, y: 176))
    arrow.line(to: NSPoint(x: 439, y: 176))
    arrow.move(to: NSPoint(x: 421, y: 158))
    arrow.line(to: NSPoint(x: 439, y: 176))
    arrow.line(to: NSPoint(x: 421, y: 194))
    arrowColor.setStroke()
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.stroke()

    ink.withAlphaComponent(0.10).setFill()
    NSBezierPath(rect: NSRect(x: 132, y: 263, width: 456, height: 1)).fill()
    centeredText("複製完成後，從「應用程式」開啟。", at: 276, size: 13, weight: .medium, color: secondary)
    return true
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    background.draw(in: bounds)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 1 ? "" : "@2x"
    try bitmap.representation(using: .png, properties: [:])!.write(
        to: output.appendingPathComponent("install\(suffix).png")
    )
}
