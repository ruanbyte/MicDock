import AppKit
import Testing
@testable import MicDeskApp

@Test func rightShiftAloneIsCapturedOnRelease() throws {
    var input = ChordInput()
    let down = input.record(type: .flagsChanged, code: 60, flags: 0x20004)
    #expect(down == .pending)
    let up = input.record(type: .flagsChanged, code: 60, flags: 0)
    #expect(up == .captured(.rightShift))
    let events = try #require(DictationChord.rightShift.keyEvents())
    #expect(events.down.type == .flagsChanged && events.up.type == .flagsChanged)
    #expect(events.down.flags.rawValue == 0x20004 && events.up.flags.rawValue == 0)
    #expect(events.down.getIntegerValueField(.keyboardEventKeycode) == 60)
    #expect(events.up.getIntegerValueField(.keyboardEventKeycode) == 60)
    for (code, modifier) in DictationChord.modifiers {
        var other = ChordInput()
        _ = other.record(type: .flagsChanged, code: code, flags: modifier.mask | modifier.side)
        let result = other.record(type: .flagsChanged, code: code, flags: 0)
        #expect(result == .captured(.init(code: code, flags: 0)))
    }
}

@Test func comboIsNotMistakenForSingleModifier() {
    var input = ChordInput()
    _ = input.record(type: .flagsChanged, code: 60, flags: 0x20004)
    _ = input.record(type: .flagsChanged, code: 55, flags: 0x12000c)
    let combo = input.record(type: .keyDown, code: 2, flags: 0x12000c)
    #expect(combo == .captured(.codex))
    let enter = input.record(type: .keyDown, code: 36, flags: 0x100000)
    #expect(enter == .unsupported)
    let cancel = input.record(type: .keyDown, code: 53, flags: 0)
    #expect(cancel == .cancel)
}

@Test @MainActor func byAppMigrationAndOverridesKeepCodex() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let old = [DictationApp.codex: DictationChord.codex, "custom": DictationChord.global("X")!]
    prefs.set(try JSONEncoder().encode(old), forKey: "dictation.bindings")
    prefs.set("inApp", forKey: "dictation.target")
    let desk = DeskController(preferences: prefs)
    #expect(desk.appBindings == old)
    #expect(DictationApp(id: DictationApp.weChat).preset == .hold(.fn))
    #expect(desk.profile(for: DictationApp.weChat) == nil)
    #expect(desk.profile(for: "unknown") == nil)
    #expect(desk.profile(for: DictationApp.codex) == .toggle(.codex))
    desk.setProfile(.hold(.rightShift), for: DictationApp.weChat)
    desk.setProfile(.voiceInk, for: DictationApp.chat)
    let saved = DeskController(preferences: prefs)
    #expect(saved.profile(for: DictationApp.weChat) == .hold(.rightShift))
    #expect(saved.profile(for: DictationApp.codex, mode: .codex) == .toggle(.codex))
    #expect(saved.profile(for: DictationApp.codex, mode: .chat) == .voiceInk)
    #expect(saved.profile(for: DictationApp.codex, mode: .unknown) == nil)
    #expect(saved.profile(for: "custom") == .toggle(.global("X")!))
    #expect(OpenAIMode.parse("Switch mode, current mode: Codex") == .codex)
    #expect(OpenAIMode.parse("Switch mode, current mode: ChatGPT") == .chat)
    #expect(OpenAIMode.parse("Codex") == .unknown)
    #expect(DictationApp(id: DictationApp.bot).preset?.chord?.display == "⌘D")
    #expect(DictationApp(id: DictationApp.build).preset?.chord?.display == "⇧⌘Space")
    saved.setProfile(nil, for: DictationApp.weChat)
    #expect(DeskController(preferences: prefs).profile(for: DictationApp.weChat) == nil)
}

@Test @MainActor func holdReleasesOnceOnDeactivationReconfigureAndSleep() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    let app = NSRunningApplication.current
    var count = 0
    desk.heldDictation.arm(pid: app.processIdentifier) { count += 1 }
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didDeactivateApplicationNotification,
        object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: app])
    #expect(count == 1 && !desk.heldDictation.active)
    desk.heldDictation.stop()
    #expect(count == 1)
    desk.heldDictation.arm(pid: app.processIdentifier) { count += 1 }
    desk.setProfile(.hold(.rightShift), for: DictationApp.weChat)
    #expect(count == 2 && !desk.heldDictation.active)
    desk.heldDictation.arm(pid: app.processIdentifier) { count += 1 }
    desk.prepareForSleep()
    #expect(count == 3 && !desk.heldDictation.active)
}


// The test runner has no foreground window. Model both states without
// stealing keyboard focus from the real app, using actual AppKit events.
private final class TestShortcutSheet: NSWindow {
    var focusedForTest = false
    override var isKeyWindow: Bool { focusedForTest }
}

@Test @MainActor func shortcutSheetCapturesModifierAndRemovesItsMonitor() throws {
    _ = NSApplication.shared
    let window = TestShortcutSheet(contentRect: NSRect(x: 0, y: 0, width: 120, height: 40),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let view = ChordRecorder.Capture()
    var results: [ChordInput.Result] = []
    view.finish = { results.append($0) }
    window.contentView = view
    defer { view.stop(); window.orderOut(nil) }
    let events = try #require(DictationChord.rightShift.keyEvents())
    for e in [events.down, events.up] { NSApp.sendEvent(try #require(NSEvent(cgEvent: e))) }
    #expect(results.isEmpty)
    window.focusedForTest = true
    for e in [events.down, events.up] {
        let event = try #require(NSEvent(cgEvent: e))
        NSApp.sendEvent(event)
    }
    #expect(results == [.captured(.rightShift)])
    view.stop()
    for e in [events.down, events.up] { NSApp.sendEvent(try #require(NSEvent(cgEvent: e))) }
    #expect(results.count == 1)
}
