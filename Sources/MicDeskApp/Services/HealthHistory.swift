import Darwin
import Foundation
import MicDeskEngine
import Observation

// No device IDs, audio, file paths or session identifiers leave the live accumulator.
struct HealthCounters: Codable, Equatable, Sendable {
    var frames = 0
    var missing = 0
    var dropped = 0
    var sent = 0
    var disconnects = 0
    var gap = 0.0
    var queue = 0.0
}

struct HealthAccumulator {
    private var current: UUID?
    private var previous = HealthCounters()
    private var interval = HealthCounters()

    mutating func disconnect() { interval.disconnects += 1 }

    mutating func observe(session: UUID?, counters: HealthCounters) {
        // The engine clears its session ID on finish but keeps the final counters.
        guard session != nil || current != nil else { return }
        if let session, session != current { previous = HealthCounters() }
        func delta(_ n: Int, _ old: Int) -> Int { n < old ? n : n - old }
        interval.frames += delta(counters.frames, previous.frames)
        interval.sent += delta(counters.sent, previous.sent)
        interval.missing += delta(counters.missing, previous.missing)
        interval.dropped += delta(counters.dropped, previous.dropped)
        interval.queue = max(interval.queue, counters.queue)
        interval.gap = max(interval.gap, counters.gap)
        previous = counters
        current = session
    }

    mutating func take() -> HealthCounters {
        defer { interval = HealthCounters() }
        return interval
    }
}

struct HealthPoint: Codable, Identifiable, Sendable {
    let date: Date
    let cpu: Double?
    let memory: Double?
    let counters: HealthCounters
    var id: Int { Int(date.timeIntervalSince1970 / 60) }
}

// One fixed slot per minute. The file caps at 3.7 MiB even after months of use.
// A damaged or incomplete slot never prevents opening the rest of the history.
actor HealthStore {
    static let minutes = 7 * 24 * 60
    static let strideBytes = 384
    private let url: URL
    private var baseline: (time: Double, cpu: Double)?

    init(url: URL = URL.applicationSupportDirectory.appending(path: "MicDesk/Health-v1.dat")) {
        self.url = url
    }

    func measure(_ counters: HealthCounters) -> HealthPoint {
        let time = ProcessInfo.processInfo.systemUptime
        let cpu = Double(clock()) / Double(CLOCKS_PER_SEC)
        var percent: Double?
        if let baseline, time > baseline.time, cpu >= baseline.cpu {
            percent = (cpu - baseline.cpu) * 100 / (time - baseline.time)
        }
        baseline = (time, cpu)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let mib = result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : nil
        return HealthPoint(date: Date(), cpu: percent, memory: mib, counters: counters)
    }

    func save(_ point: HealthPoint) throws {
        var data = try JSONEncoder().encode(point)
        guard point.id >= 0, data.count <= Self.strideBytes else { throw CocoaError(.fileWriteUnknown) }
        data.append(Data(repeating: 32, count: Self.strideBytes - data.count))
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url, options: .withoutOverwriting)
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(point.id % Self.minutes * Self.strideBytes))
        try file.write(contentsOf: data)
    }

    func read(now: Date = Date()) throws -> [HealthPoint] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = Self.minutes * Self.strideBytes
        guard let data = try file.read(upToCount: limit) else { return [] }
        let decoder = JSONDecoder()
        var result: [HealthPoint] = []
        for index in 0..<(data.count / Self.strideBytes) {
            let start = index * Self.strideBytes
            guard data[start] == 123,
                  let point = try? decoder.decode(HealthPoint.self, from: data[start..<(start + Self.strideBytes)]),
                  (0..<Double(Self.minutes * 60)).contains(now.timeIntervalSince(point.date)),
                  point.id % Self.minutes == index else { continue }
            result.append(point)
        }
        return result.sorted { $0.date > $1.date }
    }
}

@MainActor @Observable
final class HealthHistory {
    let store = HealthStore()
    private(set) var latest: HealthPoint?
    private(set) var writeFailed = false
    @ObservationIgnored private var accumulator = HealthAccumulator()
    @ObservationIgnored private var timer: Task<Void, Never>?

    func observe(_ sample: DeskEngine.Snapshot, missing: Int) {
        guard timer != nil else { return }
        accumulator.observe(session: sample.session, counters: HealthCounters(
            frames: sample.frames, missing: missing, dropped: sample.dropped, sent: sample.sentBlocks,
            gap: sample.maxArrivalGapMilliseconds, queue: sample.maxQueueMilliseconds))
    }

    func disconnected() { accumulator.disconnect() }

    func start() {
        guard timer == nil else { return }
        timer = Task(priority: .utility) { [weak self, store] in
            let initial = await store.measure(HealthCounters())
            guard !Task.isCancelled else { return }
            self?.latest = initial
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60), tolerance: .seconds(1)) }
                catch { return }
                guard let self else { return }
                let point = await store.measure(self.accumulator.take())
                do {
                    try await store.save(point)
                    self.writeFailed = false
                } catch { self.writeFailed = true }
                self.latest = point
            }
        }
    }

    func stop() { timer?.cancel(); timer = nil }
}
