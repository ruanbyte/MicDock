import Foundation

/// One immutable snapshot per dictation keeps the HUD, button and final
/// submission deadline in sync even if preferences change during a session.
struct ReviewTiming: Codable, Equatable, Sendable {
    enum Choice: String, Codable, Sendable {
        case resume, review
        var other: Self { self == .resume ? .review : .resume }
    }

    var first: Choice = .resume
    var resumeDuration = 1.5
    var reviewDuration = 4.0
    var confirmationDuration = 5.0
    var confirmationDelay = 0.75

    static let resumeRange = 0.5...10.0
    static let reviewRange = 1.0...10.0
    // Even at the longest lock and shortest countdown, one full second
    // remains to confirm. Neither guard can be disabled in preferences.
    static let confirmationRange = 3.0...10.0
    static let delayRange = 0.75...2.0
    static let transition = 0.25
    static let key = "dictation.reviewTiming.v1"

    var validated: Self {
        guard Self.resumeRange.contains(resumeDuration), Self.reviewRange.contains(reviewDuration),
              Self.confirmationRange.contains(confirmationDuration), Self.delayRange.contains(confirmationDelay)
        else { return Self() }
        return self
    }

    func duration(of choice: Choice) -> Double {
        choice == .resume ? resumeDuration : reviewDuration
    }

    var secondStart: Double { duration(of: first) + Self.transition }
    var choiceDuration: Double { secondStart + duration(of: first.other) }

    func choice(at elapsed: Double) -> Choice? {
        guard elapsed >= 0, elapsed < choiceDuration else { return nil }
        if elapsed < duration(of: first) { return first }
        return elapsed >= secondStart ? first.other : nil
    }

    static func load(from preferences: UserDefaults) -> Self {
        guard let data = preferences.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved.validated
    }

    func save(to preferences: UserDefaults) {
        preferences.set(try? JSONEncoder().encode(validated), forKey: Self.key)
    }
}
