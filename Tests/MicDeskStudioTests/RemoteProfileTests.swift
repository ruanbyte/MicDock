import Foundation
import MicDeskCore
import Testing
@testable import MicDeskStudio

@Test func safeDefaultsAcrossModels() {
    let profile = RemoteProfile()
    #expect(Set(MicModel.allCases.map(RemoteProfile.storage)).count == MicModel.allCases.count)
    for key in MicTwoKey.allCases {
        #expect(profile[key, .single].action == (key == .link ? .dictate : .off))
        #expect(profile[key, .double].action == .off)
    }
}

@Test func profileRoundTripIsolatedFromOtherButtons() throws {
    var profile = RemoteProfile()
    var custom = RemoteShortcut(.custom)
    custom.modifiers = ["⌘", "⌃"]
    custom.key = "F"
    profile[.power, .double] = custom
    profile.interval = 420
    let restored = RemoteProfile.restore(try JSONEncoder().encode(profile))
    #expect(restored[.power, .double] == custom)
    #expect(restored[.power, .double].display(false) == "⌃⌘F")
    #expect(restored[.power, .single].action == .off)
    #expect(restored[.link, .double].action == .off)
    #expect(restored.interval == 420)
    #expect(RemoteShortcut(.dictate).display(true) == "⌥⇧空格")
}

@Test func malformedPreferencesFallBackToSafeDefaults() throws {
    var profile = RemoteProfile()
    profile[.power, .single] = RemoteShortcut(.send)
    profile.interval = -1
    let invalid = RemoteProfile.restore(try JSONEncoder().encode(profile))
    #expect(invalid.interval == 330)
    #expect(invalid[.power, .single].action == .off)
    var untrusted = RemoteShortcut(.custom)
    untrusted.key = "not-a-shortcut"
    profile.interval = 310
    profile[.record, .double] = untrusted
    let badKey = RemoteProfile.restore(try JSONEncoder().encode(profile))
    #expect(badKey[.record, .double].action == .off)
    #expect(RemoteProfile.restore(Data([0x22, 0xff])).interval == 330)
}

@Test func tapTimingDoesNotDoubleFire() {
    var sequence = Rehearsal()
    #expect(sequence.tap(.link, at: 0, interval: 0) == .single)
    #expect(sequence.tap(.link, at: 100, interval: 300) == nil)
    let first = sequence.revision
    #expect(sequence.tap(.link, at: 120, interval: 300) == nil)
    #expect(sequence.revision == first)
    #expect(sequence.tap(.link, at: 390, interval: 300) == .double)
    #expect(sequence.expire(first, at: 400) == nil)
    #expect(sequence.tap(.link, at: 500, interval: 300) == nil)
    let second = sequence.revision
    #expect(sequence.expire(second, at: 799) == nil)
    #expect(sequence.expire(second, at: 800) == .single)
    #expect(sequence.expire(second, at: 801) == nil)
}

@Test func interruptedOrSwitchedPressCannotComplete() {
    var sequence = Rehearsal()
    #expect(sequence.tap(.link, at: 0, interval: 300) == nil)
    let first = sequence.revision
    #expect(sequence.tap(.power, at: 100, interval: 300) == nil)
    let next = sequence.revision
    #expect(sequence.expire(first, at: 410) == nil)
    sequence.cancel()
    #expect(sequence.expire(next, at: 415) == nil)
    #expect(sequence.tap(.power, at: 420, interval: 300) == nil)
    #expect(sequence.tap(.power, at: 780, interval: 300) == nil)
    let last = sequence.revision
    #expect(sequence.expire(last, at: 1100) == .single)
}

@Test func calibrateOnlyIntentionalTaps() {
    #expect(RemoteProfile.calibrated(5) == nil)
    #expect(RemoteProfile.calibrated(80) == 180)
    #expect(RemoteProfile.calibrated(246) == 306)
    #expect(RemoteProfile.calibrated(620) == 650)
    #expect(RemoteProfile.calibrated(710) == nil)
}

@Test func triplePreviewDoesNotAlsoShowDouble() {
    var taps = Rehearsal()
    #expect(taps.tap(.link, at: 0, interval: 300, triple: true) == nil)
    #expect(taps.tap(.link, at: 200, interval: 300, triple: true) == nil)
    let old = taps.revision
    #expect(taps.tap(.link, at: 390, interval: 300, triple: true) == .triple)
    #expect(taps.expire(old, at: 510) == nil)
}
