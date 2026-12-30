import Foundation
import Testing
@testable import MicDeskApp

@Test func healthCountsResetSessionsAndLostLinks() {
    var sample = HealthAccumulator()
    let first = UUID()
    sample.observe(session: first, counters: HealthCounters(frames: 10, missing: 1, dropped: 2, sent: 4, gap: 90, queue: 20))
    #expect(sample.take() == HealthCounters(frames: 10, missing: 1, dropped: 2, sent: 4, gap: 90, queue: 20))
    sample.observe(session: first, counters: HealthCounters(frames: 17, missing: 2, dropped: 2, sent: 9, gap: 90, queue: 21))
    sample.disconnect()
    let final = HealthCounters(frames: 18, missing: 2, dropped: 2, sent: 9, gap: 90, queue: 21)
    sample.observe(session: nil, counters: final)
    sample.observe(session: nil, counters: final)
    sample.observe(session: UUID(), counters: HealthCounters(frames: 31, missing: 2, dropped: 1, sent: 3, gap: 6, queue: 3))
    #expect(sample.take() == HealthCounters(frames: 39, missing: 3, dropped: 1, sent: 8, disconnects: 1, gap: 90, queue: 21))
    #expect(sample.take() == HealthCounters())
}

@Test func healthRingRetainsOneWeekAndSurvivesPartialWrites() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("metrics")
    let store = HealthStore(url: path)
    let slots = HealthStore.minutes
    func point(_ minute: Int) -> HealthPoint {
        HealthPoint(date: Date(timeIntervalSince1970: Double(minute * 60)), cpu: 25.5, memory: 115,
                    counters: HealthCounters(frames: 12000, missing: 1, dropped: 0, sent: 3500))
    }
    let now = point(2 * slots + 4).date
    let empty = try await store.read(now: now)
    #expect(empty.isEmpty)
    for minute in [slots + 1, slots + 4, 2 * slots - 1, 2 * slots, 2 * slots + 4] {
        try await store.save(point(minute))
    }
    let restored = try await HealthStore(url: path).read(now: now)
    #expect(restored.map(\.id) == [2 * slots + 4, 2 * slots, 2 * slots - 1])
    let file = try FileHandle(forWritingTo: path)
    #expect(try file.seekToEnd() == UInt64(slots * HealthStore.strideBytes))
    try file.truncate(atOffset: UInt64(slots * HealthStore.strideBytes - 100))
    try file.close()
    let partial = try await store.read(now: now)
    #expect(partial.map(\.id) == [2 * slots + 4, 2 * slots])
}
