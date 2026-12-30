import Testing
@testable import MicDeskApp

private func telegramGate(_ source: ConfirmationGate.Source = .telegramSystem) -> ConfirmationGate {
    ConfirmationGate(now: 0, baseline: "已有文字", source: source)
}

@Test func telegramFirstAudioAndStopInSamePoll() {
    var gate = telegramGate()
    #expect(gate.update(now: 1.9, reader: true, draft: "", press: 1.8) == .stop)
    #expect(gate.phase == .transcribing)
    _ = gate.update(now: 2.2, reader: false, draft: "已有文字，新内容")
    _ = gate.update(now: 2.8, reader: false, draft: "已有文字，新内容")
    #expect(gate.phase == .review)
}

@Test func telegramLayoutAndDelayedTranscript() {
    var gate = telegramGate()
    _ = gate.update(now: 0.6, reader: true, draft: "")
    _ = gate.update(now: 1.1, reader: true, draft: nil, refreshing: true)
    #expect(gate.phase == .listening)
    #expect(gate.update(now: 1.3, reader: true, draft: "", press: 1.3) == .stop)
    _ = gate.update(now: 1.6, reader: false, draft: "已有文字")
    _ = gate.update(now: 2.5, reader: false, draft: "已有文字附加")
    _ = gate.update(now: 2.8, reader: false, draft: nil, refreshing: true)
    _ = gate.update(now: 3.2, reader: false, draft: "已有文字附加")
    #expect(gate.phase == .transcribing)
    _ = gate.update(now: 3.4, reader: false, draft: "已有文字附加！")
    _ = gate.update(now: 4.0, reader: false, draft: "已有文字附加！")
    #expect(gate.phase == .review)
    #expect(gate.text == "已有文字附加！")
}

@Test func telegramOnlyToleratesKnownShortGapsBeforeReview() {
    for source in [ConfirmationGate.Source.standard, .telegram, .telegramSystem] {
        var gate = telegramGate(source)
        _ = gate.update(now: 1, reader: true, draft: "")
        var changed = gate
        #expect(changed.update(now: 1.1, reader: true, draft: nil) == .cancel)
        let gap = gate.update(now: 1.1, reader: true, draft: nil, refreshing: true)
        if source == .standard {
            #expect(gap == .cancel)
            continue
        }
        #expect(gap == .ignore)
        var prolonged = gate
        #expect(prolonged.update(now: 2, reader: true, draft: "") == .cancel)
        #expect(gate.update(now: 1.3, reader: true, draft: nil, press: 1.3, refreshing: true) == .stop)
        #expect(gate.phase == .transcribing)
        _ = gate.update(now: 1.6, reader: false, draft: "已有文字 新内容")
        _ = gate.update(now: 2.2, reader: false, draft: "已有文字 新内容")
        #expect(gate.phase == .review)
        var review = gate
        #expect(review.update(now: 2.4, reader: false, draft: nil, refreshing: true) == .cancel)
        #expect(gate.update(now: 4.5, reader: false, draft: gate.text, press: 4.5) == .show)
        #expect(gate.update(now: 5.7, reader: false, draft: nil, press: 5.7, refreshing: true) == .cancel)
    }
}

@Test func telegramAudioGapNeedsActualStopAndNewText() {
    var gate = telegramGate()
    _ = gate.update(now: 2, reader: true, draft: "")
    #expect(gate.update(now: 2.2, reader: false, draft: "") == .ignore)
    #expect(gate.phase == .listening)
    var passive = gate
    #expect(passive.update(now: 2.5, reader: false, draft: "新增") == .cancel)
    #expect(gate.update(now: 2.3, reader: false, draft: "", press: 2.29) == .stop)
    #expect(gate.phase == .transcribing)
    for i in 1...20 {
        _ = gate.update(now: 2.3 + 0.25 * Double(i), reader: false, draft: "已有文字")
        #expect(gate.phase == .transcribing)
    }
    #expect(gate.update(now: 22.31, reader: false, draft: "新增") == .cancel)
    for source in [ConfirmationGate.Source.standard, .telegram] {
        var other = telegramGate(source)
        _ = other.update(now: 2, reader: true, draft: "")
        #expect(other.update(now: 2.2, reader: false, draft: "", press: 2.2) == .cancel)
    }
}

@Test func telegramReviewOrderAndResumeStayBoundToTheSameDraft() {
    for method in ConfirmationMethod.allCases {
        for first in [ReviewTiming.Choice.review, .resume] {
            for delay in [0.15, 0.5, 1.0, 2.8, 7.0, 16.0] {
                var g = ConfirmationGate(now: 0, baseline: "old", confirmation: method,
                                         timing: ReviewTiming(first: first), source: .telegramSystem)
                _ = g.update(now: 0.6, reader: true, draft: "")
                _ = g.update(now: 1, reader: true, draft: "", press: 1)
                let t = 1 + delay
                _ = g.update(now: t, reader: false, draft: "old + new")
                _ = g.update(now: t + 0.6, reader: false, draft: "old + new") { false }
                #expect(g.phase == .transcribing)
                _ = g.update(now: t + 0.8, reader: false, draft: "old + new")
                #expect(g.phase == .review)
                let time = t + 0.8
                var resume = g
                let next = time + (first == .resume ? 0.4 : 4.6)
                #expect(resume.update(now: next, reader: false, draft: g.text, press: next) == .resume)
                #expect(resume.source == .telegramSystem)
                let review = time + (first == .resume ? 2 : 0.4)
                #expect(g.update(now: review, reader: false, draft: g.text, press: review) == .show)
                for draft: String? in [nil, "", "old", "changed"] {
                    var copy = g
                    #expect(copy.update(now: review + 1, reader: false, draft: draft, press: review + 1, via: method) == .cancel)
                }
                #expect(g.update(now: review + 1, reader: false, draft: g.text, press: review + 1, via: method) == .send)
                #expect(g.update(now: review + 2, reader: false, draft: g.text, press: review + 2, via: method) == .cancel)
            }
        }
    }
}

@Test func telegramIncompleteAudioSampleRequiresFreshStability() {
    var gate = telegramGate()
    _ = gate.update(now: 1, reader: true, draft: "")
    _ = gate.update(now: 2, reader: true, draft: "", press: 2)
    _ = gate.update(now: 2.2, reader: false, draft: "已有文字 新内容")
    gate.audioUnavailable()
    _ = gate.update(now: 2.8, reader: false, draft: "已有文字 新内容")
    #expect(gate.phase == .transcribing)
    _ = gate.update(now: 3.4, reader: false, draft: "已有文字 新内容")
    #expect(gate.phase == .review)
}

@Test func telegramPreReviewGapsCannotReviveStaleOrMissingPress() {
    for press in [0.2, 1.5] {
        var gate = telegramGate()
        _ = gate.update(now: 0.6, reader: true, draft: "")
        #expect(gate.update(now: 0.8, reader: false, draft: "", press: press) == .cancel)
    }
    var noAudio = telegramGate()
    _ = noAudio.update(now: 1, reader: false, draft: "", press: 1)
    #expect(noAudio.phase == .ended)
    var standard = telegramGate(.standard)
    _ = standard.update(now: 1, reader: true, draft: "", press: 1)
    #expect(standard.phase == .ended)
}
