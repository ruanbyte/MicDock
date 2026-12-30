import Foundation
import MicDeskCore
import MicDeskRecorder
import MicDeskRoute
import Synchronization

// A test endpoint can exercise the actual client-change path without
// opening Core Audio or publishing synthetic input to another process.
protocol InputPublisher: Sendable {
    var hasClients: Bool { get }
    func keepAlive() -> Bool
    func write(_ samples: [Float]) -> Bool
    func close()
}

extension SystemInput: InputPublisher {}

/// Commands return immediately. Use poll() for UI updates and await drain()
/// before opening a just-finished file or allowing the application to quit.
public final class DeskEngine: Sendable {
    public enum Mode: Sendable {
        case demo(RadioProfile)
        case live(systemInput: Bool)
    }

    public struct Snapshot: Sendable {
        public fileprivate(set) var session: UUID?
        public fileprivate(set) var disconnected = false
        public fileprivate(set) var systemActive = false
        public fileprivate(set) var driverFailed = false
        public fileprivate(set) var hasClients = false
        public fileprivate(set) var frames = 0
        public fileprivate(set) var dropped = 0
        public fileprivate(set) var peak: Float = 0
        public fileprivate(set) var history = [Float](repeating: 0, count: 64)
        public fileprivate(set) var spectrum = [Float](repeating: 0, count: 16)
        public fileprivate(set) var recording = false
        public fileprivate(set) var awaitingSegment = false
        /// Requested destination only. A file exists once createdURL is set to this path.
        public fileprivate(set) var armedURL: URL?
        /// Counts in 5 ms PCM blocks. Successful sends are not proof of client playback.
        public fileprivate(set) var sentBlocks = 0
        public fileprivate(set) var clippedSamples = 0
        public fileprivate(set) var maxQueueMilliseconds: Double = 0
        public fileprivate(set) var maxArrivalGapMilliseconds: Double = 0
        public fileprivate(set) var paused = false
        public fileprivate(set) var recordedFrames = 0
        public fileprivate(set) var url: URL?
        /// Last file opened by this session, including a take closed before UI polling.
        public fileprivate(set) var createdURL: URL?
        public fileprivate(set) var error: String?
        public var running: Bool { session != nil }
        public var peakDB: Double { 20 * log10(max(0.000_001, Double(peak))) }
        public var duration: Double { Double(recordedFrames) / 48_000 }
        public init() {}

        fileprivate mutating func silence() {
            peak = 0
            history = Array(repeating: 0, count: 64)
            spectrum = Array(repeating: 0, count: 16)
        }
    }

    private struct Gate {
        var active: UUID?
        var acceptsPCM = false
        var pending = 0
        var dropped = 0
    }

    typealias PublisherFactory = @Sendable (DispatchQueue, @escaping @Sendable () -> Void) throws -> any InputPublisher
    private let worker: Worker
    public convenience init(computeSpectrum: Bool = true) {
        self.init(computeSpectrum: computeSpectrum) { try SystemInput(observingOn: $0, changed: $1) }
    }
    init(computeSpectrum: Bool = true, makePublisher: @escaping PublisherFactory) {
        worker = Worker(computeSpectrum: computeSpectrum, makePublisher: makePublisher)
    }

    deinit {
        worker.queue.async { [worker] in worker.stop(disconnected: false) }
    }

    @discardableResult
    public func start(_ mode: Mode, continuing previous: URL? = nil) -> UUID {
        let id = UUID()
        worker.gate.withLock { gate in
            gate.active = id
            gate.dropped = 0
            if case .live = mode { gate.acceptsPCM = true } else { gate.acceptsPCM = false }
            worker.queue.async { [worker] in worker.start(mode, id: id, continuing: previous) }
        }
        return id
    }

    /// Limit outstanding PCM to 100 ms; no unbounded dispatch backlog on a
    /// slow disk or HAL server. Old Bluetooth callbacks cannot cross sessions.
    @discardableResult
    public func submit(_ samples: [Float], session: UUID) -> Bool {
        worker.gate.withLock { gate in
            guard gate.active == session, gate.acceptsPCM else { return false }
            guard gate.pending < 20 else { gate.dropped += 1; return false }
            guard samples.count == 240, samples.allSatisfy({ $0.isFinite }) else {
                gate.dropped += 1
                gate.acceptsPCM = false
                worker.queue.async { [worker] in
                    if worker.state.session == session { worker.stop(disconnected: true, error: "signal") }
                }
                return false
            }
            let arrival = ProcessInfo.processInfo.systemUptime
            gate.pending += 1
            worker.queue.async { [worker] in
                defer { worker.gate.withLock { $0.pending -= 1 } }
                guard worker.state.session == session else { return }
                let now = ProcessInfo.processInfo.systemUptime
                worker.state.maxQueueMilliseconds = max(worker.state.maxQueueMilliseconds, (now - arrival) * 1000)
                if let last = worker.lastArrival {
                    worker.state.maxArrivalGapMilliseconds = max(worker.state.maxArrivalGapMilliseconds, (arrival - last) * 1000)
                }
                worker.lastArrival = arrival
                worker.receive(samples, id: session)
                worker.publish()
            }
            return true
        }
    }

    public func stop() { close(nil, disconnected: false) }
    public func stop(session: UUID) { close(session, disconnected: false) }
    public func disconnect() { close(nil, disconnected: true) }
    public func disconnect(session: UUID) { close(session, disconnected: true) }

    private func close(_ selected: UUID?, disconnected: Bool) {
        worker.gate.withLock { gate in
            if let selected, gate.active != selected { return }
            gate.active = nil
            gate.acceptsPCM = false
            worker.queue.async { [worker] in worker.stop(disconnected: disconnected) }
        }
    }

    /// Toggle the live publisher in place. The recorder, timer and PCM gate
    /// are shared by both destinations and stay intact across this operation.
    public func setMuted(_ muted: Bool, session: UUID) {
        worker.queue.async { [worker] in
            guard worker.state.session == session else { return }
            worker.muted = muted
        }
    }

    public func setSystemInput(_ enabled: Bool, session: UUID) {
        worker.queue.async { [worker] in
            worker.setSystemInput(enabled, id: session)
            worker.publish()
        }
    }

    /// Open a new WAV only when the source delivers its first valid block.
    public func armRecording(to url: URL, session: UUID) {
        worker.queue.async { [worker] in
            guard worker.state.session == session, !worker.state.recording,
                  !worker.state.awaitingSegment, worker.state.armedURL == nil else { return }
            worker.state.armedURL = url
            worker.publish()
        }
    }

    public func beginRecording(to url: URL) {
        worker.queue.async { [worker] in worker.beginRecording(to: url) }
    }

    public func pause() {
        worker.queue.async { [worker] in worker.changeRecording { try $0.pause() } }
    }

    public func resume() {
        worker.queue.async { [worker] in worker.changeRecording { try $0.resume(sourceID: $0.sourceID) } }
    }

    public func endRecording() {
        worker.queue.async { [worker] in
            worker.state.armedURL = nil
            worker.state.awaitingSegment = false
            worker.changeRecording { try $0.finish() }
            worker.publish()
        }
    }

    public func clearError() {
        worker.queue.async { [worker] in worker.state.error = nil; worker.publish() }
    }

    public func poll() -> Snapshot { worker.display.withLock { $0 } }

    public func drain() async -> Snapshot {
        await withCheckedContinuation { continuation in
            worker.queue.async { [worker] in continuation.resume(returning: worker.state) }
        }
    }

    /// All mutable members apart from the gate and display are confined to
    /// queue. Neither the producer nor the UI holds a lock during file or HAL I/O.
    private final class Worker: @unchecked Sendable {
        let queue = DispatchQueue(label: "local.micdesk.audio", qos: .userInitiated)
        let gate = Mutex(Gate())
        let display = Mutex(Snapshot())
        var state = Snapshot()
        private let computeSpectrum: Bool
        private let makePublisher: PublisherFactory
        private var system: (any InputPublisher)?
        init(computeSpectrum: Bool, makePublisher: @escaping PublisherFactory) {
            self.makePublisher = makePublisher
            self.computeSpectrum = computeSpectrum
        }
        private var recorder: WAVRecorder?
        private var demo: DemoSource?
        private var timer: DispatchSourceTimer?
        var lastArrival: TimeInterval?
        private var lastSend: TimeInterval = 0
        private var lastPCM: TimeInterval = 0
        private var blockPeak: Float = 0

        func publish() {
            gate.withLock { gate in
                if state.session == gate.active { state.dropped = gate.dropped }
            }
            display.withLock { $0 = state }
        }

        var muted = false
        private static let quiet = [Float](repeating: 0, count: 240)
        func start(_ mode: Mode, id: UUID, continuing segment: URL?) {
            if state.running { stop(disconnected: false) }
            muted = false
            let previous = state
            state = Snapshot()
            state.url = previous.url
            state.recordedFrames = previous.recordedFrames
            if previous.error == "storage" { state.error = previous.error }
            state.session = id
            blockPeak = 0
            lastPCM = 0
            lastArrival = nil
            lastSend = ProcessInfo.processInfo.systemUptime
            let period: Int
            switch mode {
            case .demo(let profile):
                do { demo = try DemoSource(profile: profile) }
                catch { stop(disconnected: true, error: "codec"); return }
                period = 25
            case .live(let enabled):
                if let segment, previous.error != "storage" {
                    state.url = segment
                    state.awaitingSegment = true
                }
                setSystemInput(enabled, id: id)
                period = 100
            }
            let next = DispatchSource.makeTimerSource(queue: queue)
            next.schedule(deadline: .now(), repeating: .milliseconds(period), leeway: .milliseconds(2))
            next.setEventHandler { [weak self] in self?.tick(id) }
            timer = next
            next.resume()
            publish()
        }

        func setSystemInput(_ enabled: Bool, id: UUID) {
            guard state.session == id, demo == nil else { return }
            state.driverFailed = false
            if state.error == "driver" { state.error = nil }
            if enabled {
                guard system == nil, gate.withLock({ $0.active == id }) else { return }
                do {
                    system = try makePublisher(queue) { [weak self] in self?.tick(id) }
                    state.systemActive = true
                    state.hasClients = system?.hasClients ?? false
                    lastSend = ProcessInfo.processInfo.systemUptime
                } catch {
                    state.driverFailed = true
                    if state.error == nil { state.error = "driver" }
                }
            } else {
                closeInput()
            }
        }

        private func tick(_ id: UUID) {
            guard state.session == id, gate.withLock({ $0.active == id }) else { return }
            if let demo {
                do {
                    for frame in try demo.next() { receive(frame, id: id) }
                } catch { stop(disconnected: true, error: "codec"); return }
            } else {
                state.hasClients = system?.hasClients ?? false
                if let system, ProcessInfo.processInfo.systemUptime - lastSend >= 1 {
                    if !system.keepAlive() { closeInput(failed: true) }
                    lastSend = ProcessInfo.processInfo.systemUptime
                }
                if state.peak > 0, ProcessInfo.processInfo.systemUptime - lastPCM > 0.15 {
                    state.silence()
                    blockPeak = 0
                }
            }
            publish()
        }

        private func closeInput(failed: Bool = false) {
            system?.close()
            system = nil
            state.systemActive = false
            state.hasClients = false
            if failed { state.driverFailed = true }
            if failed && state.error == nil { state.error = "driver" }
        }

        func receive(_ samples: [Float], id: UUID) {
            // One validated 5 ms block in, one block out. The HAL retains its
            // own synchronized ring. Avoid a second write/read and allocation
            // on the serial worker when every sample already fits in range.
            var pcm = samples
            var peak: Float = 0
            for i in samples.indices {
                let magnitude = abs(samples[i])
                if magnitude > 1 {
                    pcm[i] = samples[i] < 0 ? -1 : 1
                    state.clippedSamples += 1
                }
                peak = max(peak, magnitude)
            }
            peak = min(peak, 1)
            if let system, state.hasClients, gate.withLock({ $0.active == id }) {
                if system.write(muted ? Self.quiet : pcm) {
                    state.sentBlocks += 1
                    lastSend = ProcessInfo.processInfo.systemUptime
                } else { closeInput(failed: true) }
            }
            state.frames += 1
            lastPCM = ProcessInfo.processInfo.systemUptime
            state.peak = max(peak, state.peak * 0.96)
            blockPeak = max(blockPeak, peak)
            if state.frames % 5 == 0 {
                state.history.removeFirst()
                state.history.append(blockPeak)
                blockPeak = 0
                if computeSpectrum { state.spectrum = Self.bands(pcm) }
            }
            // Only the first validated block may create a file.
            // Never retry file creation on later callbacks after a disk error.
            // submit validated this session before enqueuing. The serial
            // queue must preserve audio accepted before Finish/Stop even
            // when the producer gate has already closed to new blocks.
            if let url = state.armedURL {
                state.armedURL = nil
                openRecording(to: url, id: id)
            } else if state.awaitingSegment, let url = state.url {
                state.awaitingSegment = false
                do {
                    let writer = try WAVRecorder.nextSegment(after: url, sourceID: id.uuidString)
                    recorder = writer
                    state.url = writer.url
                    state.createdURL = writer.url
                } catch { state.error = Self.message(error) }
            }
            if let recorder, !recorder.isPaused {
                do { try recorder.append(pcm, sourceID: id.uuidString) }
                catch { state.error = Self.message(error) }
                updateRecording(recorder)
            }
        }

        // A 5 ms Hann window, evaluated at 16 representative bin centres.
        private static let window = (0..<240).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / 240) }
        private static let coefficients = [1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 19, 24, 30, 40, 55, 80]
            .map { 2 * cos(2 * .pi * Double($0) / 240) }

        private static func bands(_ pcm: [Float]) -> [Float] {
            coefficients.map { c in
                var a = 0.0, b = 0.0
                for i in pcm.indices {
                    let v = Double(pcm[i]) * window[i] + c * a - b
                    b = a
                    a = v
                }
                let magnitude = sqrt(max(0, a * a + b * b - c * a * b)) / 60
                return Float(min(1, max(0, 1 + log10(max(0.001, magnitude)) / 3)))
            }
        }

        func beginRecording(to url: URL) {
            guard let id = state.session else { state.error = "source"; publish(); return }
            guard recorder == nil, !state.awaitingSegment, state.armedURL == nil else { return }
            openRecording(to: url, id: id)
            publish()
        }

        private func openRecording(to url: URL, id: UUID) {
            do {
                let writer = try WAVRecorder(url: url, sourceID: id.uuidString)
                recorder = writer
                state.url = url
                state.createdURL = writer.url
                updateRecording(writer)
            } catch { state.error = Self.message(error) }
        }

        func changeRecording(_ change: (WAVRecorder) throws -> Void) {
            guard let recorder else { return }
            do { try change(recorder) } catch { state.error = Self.message(error) }
            updateRecording(recorder)
            publish()
        }

        private func updateRecording(_ writer: WAVRecorder) {
            state.recordedFrames = writer.frameCount
            state.recording = !writer.isFinished
            state.paused = writer.isPaused
            if writer.isFinished { recorder = nil }
        }

        private static func message(_ error: Error) -> String {
            switch error as? WAVRecorder.Failure {
            case .alreadyExists: "exists"
            case .limit: "limit"
            case .invalidSamples: "signal"
            case .sourceChanged: "source"
            default: "storage"
            }
        }

        func stop(disconnected: Bool, error: String? = nil) {
            timer?.cancel()
            timer = nil
            demo = nil
            closeInput()
            state.armedURL = nil
            state.silence()
            state.awaitingSegment = false
            state.disconnected = disconnected
            if let error { state.error = error }
            gate.withLock { gate in
                if gate.active == state.session {
                    gate.active = nil
                    gate.acceptsPCM = false
                }
            }
            state.session = nil
            changeRecording { try $0.finish() }
            publish()
        }
    }
}
