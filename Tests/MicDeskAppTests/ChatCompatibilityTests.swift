import AppKit
import MicDeskCore
import Testing
@testable import MicDeskApp

@Test func nativeGeminiButtonNeedsBothNamesAndCannotEscapeGemini() {
    let labels = ["Submit", "Send (return)"]
    #expect(Submission.resolve(app: DictationApp.gemini, labels: labels, actions: ["AXPress"], key: .returnKey) == .press(.send))
    for id in DictationApp.known where id != DictationApp.gemini {
        #expect(ReviewAction.resolve(labels, app: id) == nil)
    }
    for other in [["Submit"], ["Send (return)"], ["Submit", "Cancel"], labels + ["Stop"]] {
        #expect(ReviewAction.resolve(other, app: DictationApp.gemini) == nil)
    }
    #expect(Submission.resolve(app: DictationApp.gemini, labels: labels, actions: ["AXRaise"], key: .returnKey) == nil)
}

@Test func geminiDictationUsesTheDesktopShortcut() {
    #expect(DictationApp(id: DictationApp.gemini).preset?.label(false) == "⌘D")
    #expect(DictationApp(id: DictationApp.bot).preset?.label(false) == "⌘D")
}

@Test @MainActor func receiverModelsCanConfigureSinglePressReviewSeparatelyFromLinkKeys() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    for model in MicModel.allCases {
        desk.select(.device(model))
        desk.choose(.input(nil))
        desk.singleAction = .dictate
        #expect(!desk.previewKeysOnly)
        #expect(!desk.allowsMultiPress)
        #expect(desk.canConfigureSend)
        #expect(!desk.ready)
    }
}

@Test @MainActor func builtInIsOfferedOnlyForMatchedChatControls() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    for id in [DictationApp.claude, DictationApp.build] {
        let route = try #require(DictationApp(id: id).recommended)
        #expect(route == .builtIn)
        desk.setProfile(route, for: id)
    }
    desk.setProfile(.builtIn, for: DictationApp.weChat)
    #expect(desk.profile(for: DictationApp.weChat) == nil)
    let restored = DeskController(preferences: prefs)
    #expect(restored.profile(for: DictationApp.claude) == .builtIn)
    #expect(restored.profile(for: DictationApp.build) == .builtIn)
    #expect(restored.profile(for: DictationApp.codex) == .toggle(.codex))
    #expect(DictationApp(id: DictationApp.chat).recommended == .toggle(.codex))
}

@Test func onlyExactDictationButtonsCanStartOrEndNativeInput() {
    #expect(VoiceControl.match(["Dictate","Dictate"], app: DictationApp.claude) == .start)
    #expect(VoiceControl.match(["Stop dictation"], app: DictationApp.claude) == .stop)
    #expect(VoiceControl.match(["Start voice input"], app: DictationApp.build) == .start)
    #expect(VoiceControl.match(["Stop recording"], app: DictationApp.build) == .stop)
    for id in DictationApp.known {
        for bad in [["Start voice chat"],["Stop"],["Send"],["Cancel recording"],["Dictate","Stop"],["Stop recording","Send message"],[""]] {
            #expect(VoiceControl.match(bad, app: id) == nil)
        }
        if id != DictationApp.build { #expect(VoiceControl.match(["Stop recording"], app: id) == nil) }
    }
}

@Test func applicationAccessibilityIsLimitedToConfiguredElectronClients() {
    let profiles: [String:AppDictation] = [
        DictationApp.claude:.builtIn, DictationApp.bot:.toggle(.codex),
        DictationApp.weChat:.hold(.rightShift), DictationApp.codex:.toggle(.codex),
        DictationApp.chat:.voiceInk, "unrelated.app":.toggle(.codex)]
    #expect(ComposerAccess.required(for: profiles, review: false) == [DictationApp.claude])
    #expect(ComposerAccess.required(for: profiles, review: true) == [DictationApp.claude, DictationApp.bot])
    #expect(ComposerAccess.required(for: [:], review: true).isEmpty)
}

@Test func activeReaderOnToggleMeansStopNotAnInputError() {
    #expect(ReviewStart.evaluate(input: true, route: .toggle(.codex)) == .stopOnly)
    #expect(ReviewStart.evaluate(input: false, route: .toggle(.codex)) == .prepare)
    #expect(ReviewStart.evaluate(input: nil, route: .toggle(.codex)) == .uncertain)
    #expect(ReviewStart.evaluate(input: true, route: .builtIn) == .busy)
    #expect(ReviewStart.evaluate(input: true, route: .hold(.rightShift)) == .busy)
}

@Test(arguments: MicModel.allCases, DictationApp.known)
func reviewRequiresItsOwnTransportAndTheSameDraft(_ model: MicModel, _ app: String) throws {
    let labels = app == DictationApp.gemini ? ["Submit", "Send (return)"] : ["Send"]
    let actions = app == DictationApp.weChat ? ["AXRaise"] : ["AXPress"]
    let submission = try #require(Submission.resolve(app: app, labels: labels, actions: actions, key: .returnKey))
    #expect(submission.action == .send)
    for method in ConfirmationMethod.allCases {
        if method == .button && !RadioProfile.allCases.contains(where: { $0.model == model }) { continue }
        var gate = ConfirmationGate(now: 1, baseline: "earlier", confirmation: method)
        #expect(gate.update(now: 1.3, reader: true, draft: "") == .ignore)
        #expect(gate.update(now: 2, reader: true, draft: "", press: 2) == .stop)
        let text = "earlier and new"
        _ = gate.update(now: 3, reader: false, draft: text)
        _ = gate.update(now: 3.6, reader: false, draft: text)
        #expect(gate.phase == .review)
        var resume = gate
        #expect(resume.update(now: 4, reader: false, draft: text, press: 4) == .resume)
        #expect(resume.confirmation == method)
        #expect(gate.update(now: 6, reader: false, draft: text, press: 6) == .show)
        var changed = gate
        #expect(changed.update(now: 7, reader: false, draft: text + "!", press: 7, via: method) == .cancel)
        var early = gate
        #expect(early.update(now: 6.3, reader: false, draft: text, press: 6.3, via: method) == .cancel)
        var stale = gate
        #expect(stale.update(now: 7, reader: false, draft: nil, press: 7, via: method) == .cancel)
        if method == .onScreen {
            #expect(gate.update(now: 7, reader: false, draft: text, press: 7) == .ignore)
            #expect(gate.phase == .confirming)
        } else {
            var wrong = gate
            #expect(wrong.update(now: 7, reader: false, draft: text, press: 7, via: .onScreen) == .cancel)
        }
        #expect(gate.update(now: 8, reader: false, draft: text, press: 8, via: method) == .send)
        #expect(gate.update(now: 9, reader: false, draft: text, press: 9, via: method) == .cancel)
    }
}

@Test @MainActor func lostNativeStopKeepsOnlyTheOriginalOwnerAndNeverRetriesAutomatically() {
    final class Owner: NativeVoiceOwner {
        var voiceHasEnded = false
        var available = false
        var attempts = [Bool]()
        func stopVoice(restoreFocus: Bool) -> Bool {
            attempts.append(restoreFocus)
            return available
        }
    }
    let original = Owner()
    var session = NativeVoiceSession()
    session.begin(original)
    let first = session.stop(userPressed: false)
    #expect(!first)
    #expect(session.active && session.needsManualStop)
    original.available = true
    let retried = session.stop(userPressed: false)
    #expect(!retried)
    #expect(original.attempts == [false])
    let stopped = session.stop(userPressed: true)
    #expect(stopped)
    #expect(original.attempts == [false, true])
    #expect(!session.active && !session.needsManualStop)
    session.begin(original)
    original.voiceHasEnded = true
    session.discardIfEnded()
    #expect(!session.active && original.attempts.count == 2)
}

@Test func reusedVoiceButtonMustStillPerformTheSameActionAtPressTime() {
    let app = DictationApp.build
    let expected = VoiceControl.stop
    #expect(expected.matchesCurrent(["Stop recording"], app: app, enabled: true))
    #expect(!expected.matchesCurrent(["Stop recording"], app: app, enabled: false))
    #expect(!expected.matchesCurrent(["Send"], app: app, enabled: true))
    #expect(!expected.matchesCurrent(["Start voice input"], app: app, enabled: true))
    #expect(!expected.matchesCurrent(["Stop recording", "Send"], app: app, enabled: true))
}

@Test @MainActor func sharedModeLabelMatchesActualProfileSelection() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    let codex = DictationApp(id: DictationApp.codex)
    func label() -> String { codex.profileName(separateChat: desk.appProfiles[DictationApp.chat] != nil) }
    #expect(label() == "Codex / ChatGPT")
    #expect(desk.profile(for: codex.bundle, mode: .chat) == .toggle(.codex))
    desk.setProfile(.voiceInk, for: DictationApp.chat)
    #expect(label() == "Codex")
    #expect(desk.profile(for: codex.bundle, mode: .chat) == .voiceInk)
    #expect(desk.profile(for: codex.bundle, mode: .codex) == .toggle(.codex))
    desk.choose(.demo)
    #expect(desk.previewKeysOnly && !desk.canConfigureSend)
}
