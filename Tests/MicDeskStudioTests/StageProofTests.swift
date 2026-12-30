import AppKit
import MicDeskCore
import SwiftUI
import Testing
@testable import MicDeskStudio

// Deliver events to the actual SwiftUI tracking area in an offscreen panel.
// No global event posting or cursor movement is necessary.
private final class StageCrossing: NSEvent, @unchecked Sendable {
    var area: NSTrackingArea?
    var source: NSEvent!
    var entering = false
    override var type: NSEvent.EventType { entering ? .mouseEntered : .mouseExited }
    override var trackingArea: NSTrackingArea? { area }
    override var window: NSWindow? { source.window }
    override var windowNumber: Int { source.windowNumber }
    override var locationInWindow: NSPoint { source.locationInWindow }
    override var timestamp: TimeInterval { source.timestamp }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var trackingNumber: Int { 1 }
}

// Exercise both the smallest inspector and the wider desktop layout, using
// the same rectangular Metal target as the interactive view.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_STAGE_BITMAP"] == "1"
    && ProcessInfo.processInfo.environment["MICDESK_PROFILE"] != nil))
@MainActor func inspectStageChrome() async throws {
    _ = NSApplication.shared
    let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MICDESK_PROFILE"]))
    for (model, width, height, dark) in [(MicModel.second, 430, 355, false), (.mini, 510, 420, true)] {
        let size = CGSize(width: width,height: height)
        let root = DeviceStage(model: model, chinese: dark, state: .idle)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, dark ? .dark : .light)
        let view = NSHostingView(rootView: root)
        let rect = NSRect(origin: NSPoint(x: -10500, y: -10500), size: size)
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.setFrameOrigin(rect.origin)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(200))

        func crossEdge(_ enter: Bool) async throws {
            let event = StageCrossing()
            event.entering = enter
            event.source = try #require(NSEvent.mouseEvent(with: .mouseMoved,
                location: enter ? NSPoint(x: 120, y: 110) : NSPoint(x: -20, y: -10),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            let area: NSTrackingArea = try #require(view.trackingAreas.first {
                $0.owner === view && $0.options.contains(.mouseEnteredAndExited)
            })
            event.area = area
            if enter { view.mouseEntered(with: event) } else { view.mouseExited(with: event) }
            try await Task.sleep(for: .milliseconds(250))
        }

        func render(_ suffix: String) throws -> NSBitmapImageRep {
            window.layoutIfNeeded()
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            #expect(view.bounds.size == size)
            let pixels = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: pixels)
            let middle = try #require(pixels.colorAt(x: pixels.pixelsWide/2, y: pixels.pixelsHigh/2))
            let corner = try #require(pixels.colorAt(x: 4, y: 4))
            #expect(middle != corner)
            let png = try #require(pixels.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(Instrument(model).slug + suffix))
            return pixels
        }
        let idle = try render("-stage.png")
        try await crossEdge(true)
        let hover = try render("-stage-hover.png")
        try await crossEdge(false)
        let after = try render("-stage-exit.png")
        #expect(idle.tiffRepresentation == after.tiffRepresentation)
        // The three symbols share one fixed bottom-trailing group. Nothing
        // else (in particular the model and old left-hand label) should move.
        let ratio = idle.pixelsWide / width
        func changes(_ x: Range<Int>, _ y: Range<Int>) -> Int {
            var result = 0
            for i in x {
                for j in y where idle.colorAt(x: i * ratio, y: j * ratio) != hover.colorAt(x: i * ratio, y: j * ratio) {
                    result += 1
                }
            }
            return result
        }
        for edge in [96, 63, 30] {
            #expect(changes((width-edge-10)..<(width-edge+10), (height-38)..<(height-18)) > 12)
        }
        #expect(changes(0..<130, (height-48)..<height) == 0)
        #expect(changes((width/2-18)..<(width/2+18), (height/2-18)..<(height/2+18)) == 0)
    }
}
