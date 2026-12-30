import AppKit
import Testing
@testable import MicDeskApp

@Test func recognizedDesktopActionsRequireExactUnambiguousLabels() {
    for id in DictationApp.known {
        #expect(ReviewAction.resolve(["Send", "Send message"], app: id) == .send)
        #expect(ReviewAction.resolve(["发送"], app: id) == .send)
        for labels in [["Stop"], ["停止"], ["Stop generating"], ["Send later"], ["Send", "Stop"],
                       ["Queue", "Send"], ["Steer", "Queue"], [""], ["Submit"], ["Send payment"]] {
            #expect(ReviewAction.resolve(labels, app: id) == nil)
        }
        for (label, action) in [("Steer", ReviewAction.steer), ("Queue", .queue), ("插话", .steer), ("排队", .queue)] {
            #expect(ReviewAction.resolve([label], app: id) == (id == DictationApp.codex ? action : nil))
        }
    }
    #expect(ReviewAction.resolve(["Send"], app: "com.apple.Safari") == nil)
    #expect(ReviewAction.resolve(["Send prompt"], app: DictationApp.gemini) == .send)
    #expect(ReviewAction.resolve(["Send prompt"], app: DictationApp.weChat) == nil)
}

@Test func confirmationBindsTheControlAndItsMeaning() {
    let button = AXUIElementCreateApplication(getpid())
    let other = AXUIElementCreateSystemWide()
    let pinned = BoundSubmission(button: button, submission: .press(.steer))
    #expect(pinned == BoundSubmission(button: button, submission: .press(.steer)))
    #expect(pinned != BoundSubmission(button: other, submission: .press(.steer)))
    #expect(pinned != BoundSubmission(button: button, submission: .press(.send)))
    #expect(pinned != BoundSubmission(button: button, submission: .press(.queue)))
    #expect(BoundSubmission(button: button, submission: .weChat(.returnKey)) !=
            BoundSubmission(button: button, submission: .weChat(.commandReturn)))
}

@Test func returnIsScopedToWeChatRaiseOnly() {
    for key in WeChatSendKey.allCases {
        for id in DictationApp.known {
            #expect(Submission.resolve(app: id, labels: ["发送"], actions: ["AXPress"], key: key) == .press(.send))
            #expect(Submission.resolve(app: id, labels: ["发送"], actions: ["AXRaise"], key: key)
                    == (id == DictationApp.weChat ? .weChat(key) : nil))
            #expect(Submission.resolve(app: id, labels: ["发送"], actions: [], key: key) == nil)
            #expect(Submission.resolve(app: id, labels: ["Stop"], actions: ["AXRaise"], key: key) == nil)
        }
    }
    #expect(WeChatSendKey.returnKey.flags.isEmpty)
    #expect(WeChatSendKey.commandReturn.flags == .maskCommand)
    #expect(!DictationChord(code: 36, flags: 0).isAppShortcut)
}

@Test @MainActor func weChatKeyPersistsIndependentlyOfDictation() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    desk.singleAction = .dictate
    desk.doubleAction = .off
    desk.tripleAction = .off
    desk.setProfile(nil, for: DictationApp.codex)
    #expect(!desk.canConfigureSend)
    desk.setProfile(.hold(.rightShift), for: DictationApp.weChat)
    #expect(desk.canConfigureSend)
    #expect(desk.weChatSendKey == .returnKey)
    desk.weChatSendKey = .commandReturn
    let reopened = DeskController(preferences: prefs)
    #expect(reopened.weChatSendKey == .commandReturn)
    #expect(reopened.profile(for: DictationApp.weChat) == .hold(.rightShift))
    desk.dictationTarget = .global
    #expect(!desk.canConfigureSend)
}

@Test @MainActor func soundSettingsCannotKeepAnAttributedReaderAlive() {
    let path = "/Applications/Example.app"
    #expect(DictationReader.matches("test.app", id: "test.app.helper", path: path, executable: nil))
    #expect(DictationReader.matches("test.app", id: nil, path: path, executable: path + "/Contents/Helpers/Recorder"))
    #expect(!DictationReader.matches("test.app", id: "test.app2", path: path, executable: path + "2/Contents/MacOS/App"))
    var reader = DictationReader(app: .current, route: .hold(.rightShift), deviceBusy: true)
    let samples = [false, true, false].map { reader.observe(provider: $0, deviceBusy: true) }
    #expect(samples == [false, true, false])
}

@Test @MainActor func localReviewAfterHoldDoesNotRestartOrSendTwice() throws {
    let hold = HeldDictation()
    var releases = 0
    var clicks = 0
    hold.arm(pid: NSRunningApplication.current.processIdentifier) { releases += 1 }
    var gate = ConfirmationGate(now: 0, baseline: "A")
    _ = gate.update(now: 0.5, reader: true, draft: "")
    if gate.update(now: 1, reader: true, draft: "", press: 1) == .stop { hold.stop() }
    #expect(releases == 1 && !hold.active)
    _ = gate.update(now: 2, reader: false, draft: "AB")
    _ = gate.update(now: 2.5, reader: false, draft: "AB")
    #expect(gate.update(now: 5, reader: false, draft: "AB", press: 5) == .show)
    for stamp in [6.0, 6.2] {
        if gate.update(now: stamp, reader: false, draft: "AB", press: stamp) == .send { clicks += 1 }
    }
    #expect(clicks == 1 && releases == 1 && gate.text == "AB")
    for action in [ReviewAction.steer, .queue, .send] {
        let review = SendPrompt(zh: false, elapsed: 2, choosing: true, intent: action, cancel: {})
        let confirm = SendPrompt(zh: false, elapsed: 1, intent: action, cancel: {})
        #expect(review.instruction == "Click to Review & " + action.title(false))
        #expect(confirm.instruction == "Click again to " + action.rawValue)
    }
}

@Test func disappearingAudioProcessCannotCancelOnePollOrAuthorizeAPress() {
    enum LostProcess: Error { case gone }
    var calls = 0
    let result = DictationReader.snapshot {
        calls += 1
        if calls == 1 { throw LostProcess.gone }
        return true
    }
    #expect(result == true && calls == 2)
    #expect(DictationReader.snapshot { throw LostProcess.gone } == nil)

    var gap = AudioSampleGap()
    let canWait = [0.0, 0.15, 0.3, 0.36].map { gap.canWait(now: $0, press: nil) }
    #expect(canWait == [true, true, true, false])
    gap.reset()
    let atPress = gap.canWait(now: 2.0, press: 2)
    #expect(!atPress)
}
