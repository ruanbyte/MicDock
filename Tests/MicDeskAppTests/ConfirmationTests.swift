import AppKit
import Testing
@testable import MicDeskApp

private func reviewed() -> ConfirmationGate {
    var gate = ConfirmationGate(now: 0)
    #expect(gate.update(now: 0.2, reader: true, draft: "") == .ignore)
    #expect(gate.update(now: 2, reader: true, draft: "", press: 2) == .stop)
    #expect(gate.update(now: 2.1, reader: true, draft: "draft", press: 2.1) == .ignore)
    #expect(gate.update(now: 2.5, reader: false, draft: "draft") == .ignore)
    #expect(gate.update(now: 3, reader: false, draft: "draft") == .ignore)
    #expect(gate.phase == .review)
    return gate
}

private func prompt() -> ConfirmationGate {
    var gate = reviewed()
    #expect(gate.update(now: 6.5, reader: false, draft: "draft", press: 6.5) == .show)
    gate.presented(at: 6.6)
    return gate
}

@MainActor private final class LocalDraft: NSObject {
    var sent = [String]()
    let editor = NSTextField(string: "draft")
    @objc func submit() { sent.append(editor.stringValue) }
}

@Test @MainActor func isolatedSendOnlyOnceAfterReview() {
    let draft = LocalDraft()
    let button = NSButton(title: "Send", target: draft, action: #selector(LocalDraft.submit))
    var gate = prompt()
    for time in [7.7, 7.71, 8.7] {
        if gate.update(now: time, reader: false, draft: draft.editor.stringValue, press: time) == .send {
            button.performClick(nil)
        }
    }
    #expect(draft.sent == ["draft"])
}

@Test func sendNeverFollowsTimeoutFocusLossOrDraftEdits() {
    for text: String? in [nil, "", "edited", "draft "] {
        var gate = prompt()
        #expect(gate.update(now: 7.8, reader: false, draft: text, press: 7.8) == .cancel)
        #expect(gate.update(now: 8.1, reader: false, draft: "draft", press: 8.1) == .cancel)
    }
    for time in [6.61, 7.349, 11.6, 12] {
        var gate = prompt()
        #expect(gate.update(now: time, reader: false, draft: "draft", press: time) == .cancel)
    }
    var gate = prompt()
    #expect(gate.update(now: 8.4, reader: true, draft: "draft", press: 8.4) == .cancel)
    gate = prompt()
    #expect(gate.update(now: 8.4, reader: false, draft: "draft", press: 7.7) == .cancel)
    gate = reviewed()
    #expect(gate.update(now: 34, reader: false, draft: "draft", press: 34) == .cancel)
    for label in ["Stop","Queue","Send later","Steer","停止","排队",""] {
        #expect(ReviewAction.resolve([label], app: DictationApp.codex) != .send)
    }
    #expect(ReviewAction.resolve(["Send", "发送"], app: DictationApp.codex) == .send)
}

@Test func missingReaderUnstableOrEmptyTranscriptNeverArms() {
    var gate = ConfirmationGate(now: 0)
    #expect(gate.update(now: 1, reader: false, draft: "draft", press: 1) == .stop)
    #expect(gate.update(now: 2, reader: false, draft: "draft", press: 2) == .cancel)
    gate = ConfirmationGate(now: 0)
    _ = gate.update(now: 0.5, reader: true, draft: "")
    _ = gate.update(now: 2, reader: true, draft: "", press: 2)
    for (i, text) in ["", "", "partial", "changed", "final"].enumerated() {
        let t = 3 + Double(i)
        #expect(gate.update(now: t, reader: false, draft: text, press: t) == .ignore)
        #expect(gate.phase == .transcribing)
    }
    #expect(gate.update(now: 22, reader: false, draft: "final", press: 22) == .cancel)
}

@Test func busyComposerOnlyArmsWhenActionActuallyAppears() {
    var gate = stoppedWithDraft("")
    for t in [3.0, 3.5] {
        _ = gate.update(now: t, reader: false, draft: "hello") {
            ReviewAction.resolve(["Stop"], app: DictationApp.codex) != nil
        }
        #expect(gate.phase == .transcribing)
    }
    _ = gate.update(now: 4, reader: false, draft: "hello") {
        ReviewAction.resolve(["Steer"], app: DictationApp.codex) == .steer
    }
    #expect(gate.phase == .review)
}

@Test func remountOnlyInsideOriginalComposerBeforeReview() {
    #expect(ChatComposer.canRebind(sameBody: true, classes: ["ProseMirror"], watching: false))
    #expect(!ChatComposer.canRebind(sameBody: false, classes: ["ProseMirror"], watching: false))
    #expect(!ChatComposer.canRebind(sameBody: true, classes: ["ProseMirror"], watching: true))
    #expect(!ChatComposer.canRebind(sameBody: true, classes: [], watching: false))
}

@Test func resumeRequiresFreshDictationAndNewText() {
    var g = reviewed()
    #expect(g.update(now: 4.55, reader: false, draft: "draft", press: 4.45) == .resume)
    #expect(g.update(now: 7, reader: true, draft: "") == .ignore)
    #expect(g.update(now: 8, reader: true, draft: "", press: 8) == .stop)
    for t in [9.0, 10.0] {
        #expect(g.update(now: t, reader: false, draft: "draft") == .ignore)
        #expect(g.phase == .transcribing)
    }
    _ = g.update(now: 11, reader: false, draft: "draft continued")
    _ = g.update(now: 12, reader: false, draft: "draft continued")
    #expect(g.phase == .review)
    #expect(g.update(now: 16, reader: false, draft: "draft continued", press: 16) == .show)
    for t in [4.5, 4.749, 8.75, 10.0] {
        var gate = reviewed()
        #expect(gate.update(now: t, reader: false, draft: "draft", press: t) == .cancel)
    }
}

@Test func delayedToolbarDoesNotUseUpTheSelectionWindow() {
    var gate = ConfirmationGate(now: 0)
    _ = gate.update(now: 0.4, reader: true, draft: "")
    _ = gate.update(now: 2, reader: true, draft: "", press: 2)
    for t in [3.0, 3.6, 4.0, 4.5] {
        _ = gate.update(now: t, reader: false, draft: "draft", canOffer: { false })
        #expect(gate.phase == .transcribing)
    }
    _ = gate.update(now: 5, reader: false, draft: "draft")
    #expect(gate.phase == .review)
    gate.presented(at: 5.2)
    #expect(gate.update(now: 6.6, reader: false, draft: "draft", press: 6.6) == .resume)
}

@Test func expiryEndsBothPromptsAndCannotSend() {
    for var gate in [reviewed(), prompt()] {
        #expect(gate.update(now: 12, reader: false, draft: "draft") == .cancel)
        #expect(gate.phase == .ended)
        #expect(gate.update(now: 13, reader: false, draft: "draft", press: 13) == .cancel)
    }
}

private func stoppedWithDraft(_ original: String) -> ConfirmationGate {
    var gate = ConfirmationGate(now: 0, baseline: original)
    _ = gate.update(now: 0.4, reader: true, draft: "")
    #expect(gate.update(now: 2, reader: true, draft: "", press: 2) == .stop)
    return gate
}

@Test @MainActor func reviewSendsWholeMixedDraftOnlyAfterConfirmation() {
    let original = "开头\n结尾"
    let message = LocalDraft()
    let button = NSButton(title: "Send", target: message, action: #selector(LocalDraft.submit))
    for whole in ["开头\nNew text 结尾", original + "，追加一句。"] {
        var gate = stoppedWithDraft(original)
        message.editor.stringValue = whole
        _ = gate.update(now: 3, reader: false, draft: whole)
        _ = gate.update(now: 3.6, reader: false, draft: whole)
        #expect(gate.phase == .review && gate.text == whole)
        #expect(gate.update(now: 6, reader: false, draft: whole, press: 6) == .show)
        var edited = gate
        #expect(edited.update(now: 7, reader: false, draft: String(whole.dropFirst()), press: 7) == .cancel)
        if gate.update(now: 7, reader: false, draft: message.editor.stringValue, press: 7) == .send {
            button.performClick(nil)
        }
    }
    #expect(message.sent == ["开头\nNew text 结尾", original + "，追加一句。"])
}

@Test func oldDraftAloneCannotArmEvenWhenToolbarAlreadyHasSend() {
    for stale in ["old draft", "old draft ", "old  draft", "old", ""] {
        var gate = stoppedWithDraft("old draft")
        for time in [3.0, 4, 6, 8] {
            #expect(gate.update(now: time, reader: false, draft: stale, press: time) == .ignore)
            #expect(gate.phase == .transcribing)
        }
    }
}

@Test func reviewAndSendRequiresTwoDistinctPresses() {
    var gate = reviewed()
    #expect(gate.update(now: 4.75, reader: false, draft: "draft", press: 4.75) == .show)
    gate.presented(at: 4.875)
    var early = gate
    #expect(early.update(now: 5.624, reader: false, draft: "draft", press: 5.624) == .cancel)
    #expect(gate.update(now: 5.625, reader: false, draft: "draft", press: 5.625) == .send)
}
