import Foundation
import Testing
@testable import MicDeskApp

private func timedReview(_ timing: ReviewTiming, confirmation: ConfirmationMethod = .button) -> ConfirmationGate {
    var gate = ConfirmationGate(now: 1, confirmation: confirmation, timing: timing)
    _ = gate.update(now: 1.3, reader: true, draft: "")
    #expect(gate.update(now: 2, reader: true, draft: "", press: 2) == .stop)
    _ = gate.update(now: 3, reader: false, draft: "test")
    _ = gate.update(now: 3.6, reader: false, draft: "test")
    #expect(gate.phase == .review)
    gate.presented(at: 4)
    return gate
}

@Test func reviewTimingDefaultsAndSafePersistence() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let original = ReviewTiming.load(from: prefs)
    #expect(original.first == .resume && original.resumeDuration == 1.5)
    #expect(original.reviewDuration == 4 && original.choiceDuration == 5.75)
    #expect(original.confirmationDuration == 5 && original.confirmationDelay == 0.75)
    var custom = ReviewTiming(first: .review, resumeDuration: 3, reviewDuration: 2,
                              confirmationDuration: 8, confirmationDelay: 1.5)
    custom.save(to: prefs)
    #expect(ReviewTiming.load(from: prefs) == custom)
    var gate = timedReview(custom)
    custom.first = .resume
    #expect(gate.update(now: 5, reader: false, draft: "test", press: 5) == .show)
    custom.confirmationDelay = 0
    prefs.set(try JSONEncoder().encode(custom), forKey: ReviewTiming.key)
    #expect(ReviewTiming.load(from: prefs) == original)
    #expect(timedReview(custom).timing == original)
    prefs.set(Data("broken".utf8), forKey: ReviewTiming.key)
    #expect(ReviewTiming.load(from: prefs) == original)
}

@Test @MainActor func reviewFirstUsesTheSameScheduleOnScreenAndOnTheButton() {
    let timing = ReviewTiming(first: .review, resumeDuration: 3, reviewDuration: 2,
                              confirmationDuration: 8, confirmationDelay: 1.5)
    let review = SendPrompt(zh: false, elapsed: 1, timing: timing, choosing: true, cancel: {})
    #expect(review.instruction == "Click to Review & Send" && review.seconds == 1)
    let locked = SendPrompt(zh: true, elapsed: 2, timing: timing, choosing: true, cancel: {})
    #expect(locked.transitioning && !locked.resuming)
    let resume = SendPrompt(zh: false, elapsed: 2.25, timing: timing, choosing: true, cancel: {})
    #expect(resume.resuming && resume.seconds == 3 && resume.instruction == "Press to keep dictating")
    let confirmation = SendPrompt(zh: false, elapsed: 1.49, timing: timing, cancel: {})
    #expect(!confirmation.ready && confirmation.seconds == 7)
    #expect(SendPrompt(zh: true, elapsed: 1.5, timing: timing, cancel: {}).ready)
    #expect(!SendPrompt(zh: true, elapsed: 8, timing: timing, cancel: {}).ready)

    var gate = timedReview(timing)
    var resumeGate = gate
    #expect(resumeGate.update(now: 6.25, reader: false, draft: "test", press: 6.25) == .resume)
    #expect(resumeGate.timing == timing && resumeGate.phase == .starting)
    #expect(gate.update(now: 4.75, reader: false, draft: "test", press: 4.75) == .show)
    gate.presented(at: 5)
    var early = gate
    #expect(early.update(now: 6.49, reader: false, draft: "test", press: 6.49) == .cancel)
    var expired = gate
    #expect(expired.update(now: 13, reader: false, draft: "test", press: 12.99) == .cancel)
    #expect(gate.update(now: 12, reader: false, draft: "test", press: 12) == .send)
    #expect(gate.update(now: 12.5, reader: false, draft: "test", press: 12.5) == .cancel)
}

@Test(arguments: [ReviewTiming.Choice.resume, .review])
func reorderedReviewNeverReinterpretsALatePress(_ first: ReviewTiming.Choice) {
    let timing = ReviewTiming(first: first, resumeDuration: 1, reviewDuration: 1)
    for (now, press) in [(5.0, 5.0), (5.25, 5.1), (5.26, 4.99), (6.25, 6.2)] {
        var gate = timedReview(timing)
        #expect(gate.update(now: now, reader: false, draft: "test", press: press) == .cancel)
    }
    var usb = timedReview(timing, confirmation: .onScreen)
    let reviewStamp = first == .review ? 4.5 : 5.5
    #expect(usb.update(now: reviewStamp, reader: false, draft: "test", press: reviewStamp) == .show)
    let afterLock = reviewStamp + 1
    #expect(usb.update(now: afterLock, reader: false, draft: "test", press: afterLock) == .ignore)
    #expect(usb.update(now: afterLock, reader: false, draft: "changed", press: afterLock, via: .onScreen) == .cancel)
}
