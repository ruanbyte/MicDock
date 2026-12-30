import AppKit
import Testing
@testable import MicDeskApp

@Test @MainActor func telegramRoutingKeepsExistingProfilesAndTiming() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set("inApp", forKey: "dictation.target")
    let desk = DeskController(preferences: prefs)
    let tg = DictationApp.telegram
    #expect(desk.effectiveRoute(for: "unlisted") == nil)
    desk.setProfile(DictationApp(id: tg).recommended, for: tg)
    desk.setProfile(.hold(.rightShift), for: DictationApp.weChat)
    desk.fallbackTarget = .voiceInk
    #expect(desk.effectiveRoute(for: tg) == .system)
    #expect(desk.effectiveRoute(for: "unlisted") == .voiceInk)
    #expect(desk.effectiveRoute(for: DictationChord.voiceID) == nil)
    #expect(desk.effectiveRoute(for: nil) == nil)
    desk.dictationTarget = .voiceInk
    #expect(desk.effectiveRoute(for: tg) == .voiceInk)
    #expect(desk.effectiveRoute(for: DictationApp.weChat) == .voiceInk)
    desk.dictationTarget = .global
    #expect(desk.effectiveRoute(for: tg) == .external)
    desk.dictationTarget = .system
    #expect(desk.effectiveRoute(for: DictationApp.weChat) == .system)
    desk.dictationTarget = .inApp
    desk.setProfile(.voiceInk, for: tg)
    desk.setProfile(.external, for: tg)
    desk.reviewTiming = ReviewTiming(first: .review, reviewDuration: 3)
    let restored = DeskController(preferences: prefs)
    #expect(restored.effectiveRoute(for: tg) == .voiceInk)
    #expect(restored.sharedTarget == .system)
    #expect(restored.fallbackTarget == .voiceInk)
    #expect(restored.effectiveRoute(for: DictationApp.codex) == .toggle(.codex))
    #expect(restored.effectiveRoute(for: DictationApp.weChat) == .hold(.rightShift))
    #expect(restored.reviewTiming == desk.reviewTiming)
}

@Test func telegramNeverUsesKeyboardSubmissionOrVoiceMessage() {
    #expect(SystemDictation.command("startDictation:") == .start)
    #expect(SystemDictation.command("stopDictation:") == .stop)
    #expect(SystemDictation.command("toggleRecording:") == nil)
    #expect(TelegramComposer.isMessageField("Write a message..."))
    #expect(TelegramComposer.isMessageField("输入消息…"))
    #expect(!TelegramComposer.isMessageField("Search"))
    func resolve(_ label: String, _ action: String) -> Submission? {
        Submission.resolve(app: DictationApp.telegram, labels: [label], actions: [action], key: .returnKey)
    }
    #expect(resolve("Send", kAXPressAction) == .press(.send))
    #expect(resolve("Send", kAXRaiseAction) == nil)
    #expect(resolve("Send voice message", kAXPressAction) == nil)
    #expect(resolve("Queue", kAXPressAction) == nil)
}

@Test func voiceInkAutoSendBlocksUnsafeMode() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    func blocked(_ json: String) -> Bool {
        prefs.set(Data(json.utf8), forKey: "modeConfigurationsV2")
        return DictationChord.voiceInkMaySend(prefs)
    }
    #expect(blocked("invalid"))
    #expect(blocked(#"[{"autoSendKey":"return"}]"#))
    #expect(blocked(#"[{"isAutoSendEnabled":true}]"#))
    #expect(blocked(#"[{"outputMode":"other"}]"#))
    #expect(!blocked(#"[{"autoSendKey":"none","outputMode":"paste"},{"isEnabled":false,"autoSendKey":"return"}]"#))
}

@Test func globalProviderCannotCarryOverToAnotherChatApp() {
    let session = GlobalDictationGuard(target: 42, route: .voiceInk, providerID: "a")
    #expect(session.blocks(target: 43, route: .voiceInk, providerID: "a", active: true))
    #expect(session.blocks(target: 42, route: .system, providerID: nil, active: true))
    #expect(session.blocks(target: 42, route: .voiceInk, providerID: "b", active: nil))
    #expect(!session.blocks(target: 42, route: .voiceInk, providerID: "a", active: true))
    #expect(!session.blocks(target: 43, route: .system, providerID: nil, active: false))
}

@Test func onlyUseConfiguredDoubleControlForSystemDictation() {
    func enabled(_ enabled: Bool, _ kind: String, _ values: [Int]) -> Bool {
        SystemDictation.doubleControl(["164": ["enabled": enabled, "value": ["type": kind, "parameters": values]]])
    }
    #expect(!SystemDictation.doubleControl(nil))
    #expect(!enabled(false, "modifier", [262144, 4294705151]))
    #expect(!enabled(true, "standard", [262144, 4294705151]))
    #expect(!enabled(true, "modifier", [524288, 4294443007]))
    #expect(enabled(true, "modifier", [262144, 4294705151]))
}

@Test func voiceInkStopNeverPressesStartOrProcessingControls() {
    #expect(VoiceInkStop.matches("Stop recording"))
    #expect(VoiceInkStop.matches("停止录音"))
    #expect(!VoiceInkStop.matches("Start recording"))
    #expect(!VoiceInkStop.matches("Transcribing recording"))
    #expect(!VoiceInkStop.matches("Stop recording and send"))
    #expect(!VoiceInkStop.matches(nil))
}
