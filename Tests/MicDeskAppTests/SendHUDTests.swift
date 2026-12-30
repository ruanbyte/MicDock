import AppKit
import SwiftUI
import Testing
@testable import MicDeskApp

@Test @MainActor func sendHUDLockAndExpiryBoundaries() {
    let locked = SendPrompt(zh: false, elapsed: 0.749, cancel: {})
    let ready = SendPrompt(zh: true, elapsed: 0.75, cancel: {})
    let last = SendPrompt(zh: false, elapsed: 4.999, cancel: {})
    let expired = SendPrompt(zh: true, elapsed: 5, cancel: {})
    #expect(!locked.ready && locked.seconds == 5)
    #expect(ready.ready && ready.seconds == 5)
    #expect(last.ready && last.seconds == 1)
    #expect(!expired.ready && expired.seconds == 0)
    let blue = SendPrompt(zh: false, elapsed: 1.499, choosing: true, cancel: {})
    let transition = SendPrompt(zh: false, elapsed: 1.5, choosing: true, cancel: {})
    let gold = SendPrompt(zh: false, elapsed: 1.75, choosing: true, cancel: {})
    #expect(blue.resuming && !blue.ready)
    #expect(transition.transitioning && !transition.resuming)
    #expect(!gold.transitioning && !gold.ready && gold.seconds == 4)
    #expect(gold.instruction == "Click to Review & Send")
    let usb = SendPrompt(zh: false, elapsed: 1, confirm: {}, cancel: {})
    let waiting = SendPrompt(zh: false, elapsed: 0.6, confirm: {}, cancel: {})
    #expect(usb.ready && usb.instruction == "Click here to send")
    #expect(!waiting.ready && waiting.instruction == "Review your message")
    let hud = SendHUD()
    var canceled = false
    hud.show(zh: true, start: ProcessInfo.processInfo.systemUptime - 6) { canceled = true }
    #expect(canceled && !hud.visible)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_DESKTOP_RENDER"] != nil))
@MainActor func renderSendHUD() throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["MICDESK_DESKTOP_RENDER"])
    let preview = VStack(spacing: 16) {
        SendPrompt(zh: true, elapsed: 14, hint: .waiting, app: "微信", cancel: {})
        SendPrompt(zh: true, elapsed: 2, choosing: true, intent: .steer, cancel: {})
        SendPrompt(zh: false, elapsed: 0.2, choosing: true, cancel: {})
        SendPrompt(zh: false, elapsed: 3.5, choosing: true, intent: .queue, cancel: {})
        SendPrompt(zh: false, elapsed: 0.45, cancel: {})
        SendPrompt(zh: false, elapsed: 1.25, intent: .steer, cancel: {})
        SendPrompt(zh: true, elapsed: 3.5, app: "微信", cancel: {})
        SendPrompt(zh: false, elapsed: 1, app: "Grok Bot", confirm: {}, cancel: {})
        SendPrompt(zh: false, elapsed: 0.5, timing: ReviewTiming(first: .review), choosing: true,
                   app: "Telegram", cancel: {})
        SendPrompt(zh: true, elapsed: 4.5, timing: ReviewTiming(first: .review), choosing: true,
                   app: "Telegram", cancel: {})
    }.padding(22).background(Color(white: 0.93))
    let renderer = ImageRenderer(content: preview)
    renderer.scale = 2
    let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("send-hud.png"))

    let progress = HStack(spacing: 20) {
        ForEach([false, true], id: \.self) { zh in
            VStack(spacing: 14) {
                ForEach([SendHint.capturing, .finishing, .waiting, .dictationOnly, .focus, .busy, .changed,
                         .autoSend, .stopManually, .unconfirmed], id: \.self) { hint in
                    SendPrompt(zh: zh, elapsed: 0.5, hint: hint, app: hint == .dictationOnly ? "Notes" : "Telegram", cancel: {})
                }
            }
        }
    }.padding(22).background(Color(white: 0.93))
    let activity = ImageRenderer(content: progress)
    activity.scale = 2
    let status = NSBitmapImageRep(cgImage: try #require(activity.cgImage))
    let png = try #require(status.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("dictation-hud.png"))
}

@Test func dictationTipsOnlyDescribeVerifiedActivity() {
    #expect(SendHint.progress(phase: .starting, reading: false, attributed: false, elapsed: 0.2) == nil)
    #expect(SendHint.progress(phase: .listening, reading: true, attributed: false, elapsed: 1.0) == nil)
    #expect(SendHint.progress(phase: .listening, reading: false, attributed: true, elapsed: 1.0) == nil)
    #expect(SendHint.progress(phase: .listening, reading: true, attributed: true, elapsed: 1.0) == .capturing)
    #expect(SendHint.progress(phase: .transcribing, reading: true, attributed: true, elapsed: 0.3) == nil)
    #expect(SendHint.progress(phase: .transcribing, reading: true, attributed: true, elapsed: 0.8) == .finishing)
    #expect(SendHint.progress(phase: .transcribing, reading: false, attributed: true, elapsed: 0.9) == .waiting)
    for phase in [ConfirmationGate.Phase.review, .confirming, .ended] {
        #expect(SendHint.progress(phase: phase, reading: false, attributed: true, elapsed: 1.5) == nil)
    }
}

@Test @MainActor func optionalDictationTipsNeverHideSafetyPrompts() throws {
    let suite = "local.micdock.tests." + UUID().uuidString
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    #expect(SendHint.showsProgress(in: preferences))
    preferences.set(false, forKey: SendHint.progressKey)
    #expect(!SendHint.showsProgress(in: preferences))
    let optional: [SendHint] = [.capturing, .dictationOnly, .finishing, .waiting]
    let font = NSFont.systemFont(ofSize: 16, weight: .semibold)
    // Exclude the margins, icon, dismiss button and three HStack gaps.
    let available = SendPrompt.size.width - 33 - 44 - 30 - 42
    for hint in SendHint.allCases {
        #expect(hint.shouldPresent(in: preferences) == !optional.contains(hint))
        #expect(NSImage(systemSymbolName: hint.symbol, accessibilityDescription: nil) != nil)
        for zh in [false, true] {
            let status = SendPrompt(zh: zh, elapsed: 1, hint: hint, app: "Telegram", cancel: {})
            #expect(!status.ready)
            #expect(!status.instruction.isEmpty && !status.caption.isEmpty)
            let width = (status.instruction as NSString).size(withAttributes: [.font: font]).width
            #expect(width * 0.87 <= available)
            if optional.contains(hint) { #expect(status.caption.contains("Telegram")) }
        }
    }
    preferences.set(true, forKey: SendHint.progressKey)
    #expect(SendHint.allCases.allSatisfy { $0.shouldPresent(in: preferences) })
}
