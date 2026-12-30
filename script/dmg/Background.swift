import AppKit

// The icon labels and both icons belong to Finder. Draw only the artwork
// between and around them so the labels can follow the user's language.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width = 600, height = 388

func color(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}

func title(_ string: String, y: CGFloat, font: NSFont, ink: NSColor, kern: CGFloat = 0) {
    let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink, .kern: kern])
    let size = text.size()
    text.draw(at: CGPoint(x: round((CGFloat(width) - size.width) / 2),
                          y: round(CGFloat(height) - y - size.height / 2)))
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
        pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let rect = NSRect(origin: .zero, size: bitmap.size)
    NSGradient(starting: color(252, 253, 255), ending: color(226, 237, 247))!.draw(in: rect, angle: -90)

    title("MicDock", y: 59, font: .systemFont(ofSize: 29, weight: .semibold), ink: color(24, 31, 41), kern: -0.85)

    // A short waveform turns into the drag arrow, centered on the icon row.
    let y = CGFloat(height - 171)
    let blue = color(42, 113, 171)
    for (i, h) in [5, 10, 19, 34, 17, 26, 12, 7].enumerated() {
        blue.withAlphaComponent(0.34 + 0.085 * CGFloat(i)).setFill()
        NSBezierPath(roundedRect: NSRect(x: 254 + i * 6, y: Int(y) - h / 2, width: 3, height: h),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }
    blue.setStroke()
    let arrow = NSBezierPath()
    arrow.lineWidth = 3
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: CGPoint(x: 305, y: y))
    arrow.line(to: CGPoint(x: 344, y: y))
    arrow.move(to: CGPoint(x: 334, y: y + 10))
    arrow.line(to: CGPoint(x: 344, y: y))
    arrow.line(to: CGPoint(x: 334, y: y - 10))
    arrow.stroke()

    let ink = color(64, 81, 100)
    title("Drag MicDock to Applications", y: 288, font: .systemFont(ofSize: 15, weight: .medium), ink: ink)
    title("将 MicDock 拖入「应用程序」", y: 311, font: .systemFont(ofSize: 13), ink: ink)
    NSGraphicsContext.restoreGraphicsState()

    let filename = scale == 1 ? "background.tiff" : "background@2x.tiff"
    try bitmap.representation(using: .tiff, properties: [:])!.write(to: output.appendingPathComponent(filename))
}
