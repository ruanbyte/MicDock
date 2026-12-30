import SwiftUI

/// The 16-point menu template and the small in-window mark share the master
/// artwork. The vector fallback also covers SwiftPM tools without a bundle.
struct BrandMark: View {
    var size: CGFloat = 18

    static let image: NSImage = {
        let mark = NSImage(named: "MicDock-Menu") ?? NSImage(size: .init(width: 16, height: 16), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineCapStyle = .round
            for (x, top, bottom) in [(4.5, 4.5, 7.5), (8.0, 2.0, 10.0), (11.5, 4.5, 7.5)] {
                path.move(to: .init(x: x, y: top))
                path.line(to: .init(x: x, y: bottom))
            }
            path.move(to: .init(x: 1, y: 10))
            path.line(to: .init(x: 1, y: 11.5))
            path.curve(to: .init(x: 3.5, y: 14), controlPoint1: .init(x: 1, y: 13.167), controlPoint2: .init(x: 1.833, y: 14))
            path.line(to: .init(x: 12.5, y: 14))
            path.curve(to: .init(x: 15, y: 11.5), controlPoint1: .init(x: 14.167, y: 14), controlPoint2: .init(x: 15, y: 13.167))
            path.line(to: .init(x: 15, y: 10))
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        mark.size = .init(width: 16, height: 16)
        mark.isTemplate = true
        return mark
    }()

    var body: some View {
        Image(nsImage: Self.image).renderingMode(.template).resizable()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct MicDockTitle: View {
    var body: some View {
        HStack(spacing: 8) {
            BrandMark()
            Text("MicDock").font(.system(size: 20, weight: .semibold)).tracking(-0.55)
        }.accessibilityElement(children: .combine)
    }
}

struct MenuBadge: View {
    let desk: DeskController
    @AppStorage(DesktopOption.showCharge) private var showCharge = false

    var body: some View {
        let charge = showCharge && desk.active && !desk.reconnecting ? desk.battery.map(ChargeLabel.text) : nil
        let symbol = desk.reconnecting ? "arrow.clockwise.circle" :
            desk.recording ? (desk.recordingPaused ? "pause.circle" : "record.circle") :
            desk.muted ? "mic.slash.fill" : nil
        let mark = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } ?? BrandMark.image
        let capturing = desk.active && desk.hasFrames && !desk.reconnecting
        let status = desk.muted && desk.systemInput ? (desk.zh ? "已静音" : "Muted") :
            desk.active && !desk.recording && !desk.reconnecting ?
                (capturing ? (desk.zh ? "收音中" : "Mic on") : (desk.zh ? "准备中" : "Starting")) : desk.status
        Image(nsImage: Self.badge(mark, active: capturing && symbol == nil, charge: charge))
            .renderingMode(.template)
            .accessibilityLabel(["MicDock", desk.model.displayName, status, charge].compactMap { $0 }.joined(separator: ", "))
    }

    // macOS menu extras can discard sibling Text views. Draw the optional
    // percentage and the live dot into one template, only on a status change.
    static func badge(_ mark: NSImage, active: Bool, charge: String?) -> NSImage {
        if !active && charge == nil { return mark }
        let label = NSAttributedString(string: charge ?? "", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.black
        ])
        let textOffset: CGFloat = active ? 26 : 20
        let width = charge == nil ? 22 : textOffset + ceil(label.size().width)
        let image = NSImage(size: .init(width: width, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            mark.draw(in: NSRect(x: 0, y: 1, width: 16, height: 16))
            if active { NSBezierPath(ovalIn: NSRect(x: 17, y: 12, width: 4, height: 4)).fill() }
            label.draw(at: NSPoint(x: textOffset, y: (18 - label.size().height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }
}
