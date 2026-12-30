import Foundation
import MicDeskCore
import Synchronization

/// The Bluetooth delegate delivers fragments from an unspecified thread.
/// Decode synchronously under a per-attempt lock. The UI only pulls snapshots.
public final class Capture: Sendable {
    public struct Snapshot: Sendable {
        package fileprivate(set) var transmitter = TransmitterStatus()
        public fileprivate(set) var stats = AudioStats()
        public fileprivate(set) var firstAudio: Double?
        public fileprivate(set) var lastAudio: Double?
        public fileprivate(set) var fps: Double?
        public fileprivate(set) var level: Float = 0
        public fileprivate(set) var interruptions = 0
        public fileprivate(set) var failed = false
        public init() {}
    }

    private struct State {
        let stream: AudioStream
        var clip: PreviewBuffer?
        let output: (@Sendable ([Float]) -> Void)?
        var snapshot = Snapshot()
        var active = true
        var lastFragment: Double?
        var periodStart: Double?
        var periodFrames = 0
        var high: Float = 0

        mutating func accept(_ bytes: Data, at now: Double) {
            guard active else { return }
            guard !bytes.isEmpty, bytes.count <= 65_535 else { fail(); return }
            do {
                if let last = lastFragment, now - last > 0.5 {
                    try stream.interrupt()
                    high = 0
                }
                lastFragment = now
                try stream.receive(bytes, now: now) { frame in
                    output?(frame)
                    clip?.append(frame)
                    high = max(high, stream.stats.peak)
                }
            } catch { fail(); return }
            let delta = stream.stats.decoded - snapshot.stats.decoded
            snapshot.transmitter = stream.transmitter
            snapshot.stats = stream.stats
            guard delta > 0 else { return }
            if snapshot.firstAudio == nil { snapshot.firstAudio = now }
            if let last = snapshot.lastAudio, now - last > 0.5 {
                snapshot.interruptions += 1
                periodStart = nil
                snapshot.fps = nil
            }
            snapshot.lastAudio = now
            if let start = periodStart, now - start >= 2 {
                snapshot.fps = Double(stream.stats.decoded - periodFrames) / (now - start)
                periodStart = nil
            }
            if periodStart == nil {
                periodStart = now
                periodFrames = stream.stats.decoded
            }
        }

        mutating func fail() {
            snapshot.failed = true
            clip = nil
            active = false
        }
    }

    private let state: Mutex<State>

    public init(profile: RadioProfile, preview: Bool, output: (@Sendable ([Float]) -> Void)? = nil) throws {
        let stream = try AudioStream(profile: profile)
        state = Mutex(State(stream: stream, clip: preview ? PreviewBuffer() : nil, output: output))
    }

    public func receive(_ bytes: Data, at now: Double) {
        state.withLock { $0.accept(bytes, at: now) }
    }

    package func batteryRequest(now: Double) -> [UInt8]? {
        state.withLock { $0.active ? $0.stream.batteryRequest(now: now) : nil }
    }

    public func poll() -> Snapshot {
        state.withLock { s in
            s.snapshot.level = s.high
            s.high = 0
            return s.snapshot
        }
    }

    /// Data is handed out only on a user stop with preview already enabled.
    public func finish(keepPreview: Bool) -> [Float] {
        state.withLock { s in
            s.active = false
            defer { s.clip = nil }
            return keepPreview ? (s.clip?.samples ?? []) : []
        }
    }
}

struct PreviewBuffer {
    private var frames = [[Float]](repeating: [], count: 8 * 200)
    private var position = 0

    mutating func append(_ frame: [Float]) {
        frames[position] = frame
        position = (position + 1) % frames.count
    }

    var samples: [Float] {
        (frames[position...] + frames[..<position]).flatMap { $0 }
    }
}
