import AVFoundation
import Testing
@testable import MicDeskApp

@Test func libraryFiltersByNameAndModelWithoutMatchingPrivateFolders() {
    let file = URL(fileURLWithPath: "/private/example/interview.WAV")
    let mic = Take(url: file, duration: 20, model: .mini, demo: false)
    let demo = Take(url: file, duration: 20, model: .mini, demo: true)
    let recovered = Take(url: file, duration: 20, model: nil, demo: false)
    #expect(mic.matches("  VIEW.wav ", source: .microphone))
    #expect(mic.matches("mic mini", source: .all))
    #expect(!mic.matches("example", source: .all))
    #expect(!demo.matches("Mini", source: .microphone))
    #expect(demo.matches("Mini", source: .demo))
    #expect(!recovered.matches("", source: .microphone))
    #expect(recovered.matches("interview", source: .all))
}

@MainActor private final class SilentPlayer: TakePlayer {
    weak var delegate: (any AVAudioPlayerDelegate)?
    var currentTime = 0.0
    var duration = 35.0
    var canPlay = true
    var active = false
    func play() -> Bool { active = canPlay; return active }
    func pause() { active = false }
    func stop() { active = false; currentTime = 0 }
}

@Test @MainActor func libraryPlaybackSurvivesPauseAndStopsOnFileRemoval() throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = Take(url: URL(fileURLWithPath: "/first.wav"), duration: 35, model: .second, demo: false)
    let next = Take(url: URL(fileURLWithPath: "/next.wav"), duration: 35, model: .mini, demo: true)
    let a = SilentPlayer(), b = SilentPlayer()
    let shelf = RecordingShelf(defaults: defaults) { url in url == first.url ? a : b }
    shelf.remember(first)
    shelf.remember(next)
    shelf.play(first)
    #expect(a.active && shelf.playing == first.url)
    a.currentTime = 12
    shelf.play(first)
    #expect(shelf.paused && !a.active && shelf.position == 12)
    shelf.seek(to: -10)
    #expect(a.currentTime == 0)
    shelf.seek(to: 45)
    #expect(a.currentTime < a.duration && a.currentTime > 34)
    shelf.seek(to: 8)
    shelf.seek(to: .nan)
    shelf.play(first)
    #expect(a.active && !shelf.paused && shelf.position == 8)
    shelf.play(next)
    #expect(!a.active && b.active && a.delegate == nil)
    shelf.forget(next)
    #expect(!b.active && shelf.playing == nil && shelf.length == 0)
    #expect(RecordingShelf(defaults: defaults).items == [first])
    a.canPlay = false
    shelf.play(first)
    #expect(shelf.playing == nil && shelf.failure != nil)
}

@Test @MainActor func onlyMatchingManagedRecordingsCanMoveToTrash() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: directory) }
    let file = directory.appendingPathComponent("demo.wav")
    let mockTrash = directory.appendingPathComponent("mock-trash.wav")
    try Data([1, 2]).write(to: file, options: .withoutOverwriting)
    let take = Take(url: file, duration: 1, model: .mini, demo: true)
    let shelf = RecordingShelf(defaults: defaults)
    shelf.rememberRecording(take, in: directory.deletingLastPathComponent())
    #expect(shelf.items.first?.managed == false)
    shelf.rememberRecording(take, in: directory)
    let restored = RecordingShelf(defaults: defaults)
    let saved = try #require(restored.items.first)
    #expect(saved.managed)
    try Data([3, 4, 5]).write(to: file, options: .atomic)
    restored.trash(saved, in: directory) { _ in Issue.record("Never trash a replacement file") }
    for _ in 0..<100 where restored.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(restored.failure != nil && restored.items == [saved])
    #expect(try Data(contentsOf: file) == Data([3, 4, 5]))
    restored.rememberRecording(take, in: directory)
    let replacement = try #require(restored.items.first)
    restored.trash(replacement, in: directory) { url in
        try FileManager.default.moveItem(at: url, to: mockTrash)
    }
    for _ in 0..<100 where restored.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(restored.failure == nil && restored.items.isEmpty)
    #expect(try Data(contentsOf: mockTrash) == Data([3, 4, 5]))
}

@Test @MainActor func missingLegacyFileIsRemovedButUnavailableFolderIsPreserved() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shelf = RecordingShelf(defaults: defaults)
    let folder = FileManager.default.temporaryDirectory
    let missing = Take(url: folder.appendingPathComponent(suite + ".wav"), duration: 3, model: nil, demo: false)
    let offline = Take(url: folder.appendingPathComponent(suite + "/take.wav"), duration: 4, model: nil, demo: false)
    shelf.remember(missing)
    shelf.remember(offline)
    await shelf.refreshFiles()
    #expect(RecordingShelf(defaults: defaults).items == [offline])
}
