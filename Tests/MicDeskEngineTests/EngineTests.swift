import AVFAudio
import Foundation
import MicDeskCore
@testable import MicDeskEngine
import Synchronization
import Testing

private func recordingURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("desk-" + UUID().uuidString + ".wav")
}

@Test(arguments: RadioProfile.allCases)
func demoPassesThroughCodecAndStopsOnDisconnect(_ profile: RadioProfile) async throws {
    let engine = DeskEngine()
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let token = engine.start(.demo(profile))
    // Even a valid session cannot inject external PCM into the demo.
    #expect(!engine.submit(Array(repeating: 1, count: 240), session: token))
    engine.beginRecording(to: url)
    let deadline = ContinuousClock.now + .seconds(4)
    while engine.poll().recordedFrames < 4800, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    let s = await engine.drain()
    #expect(s.error == nil && !s.systemActive && !s.hasClients)
    #expect(s.running && s.recording && s.session == token)
    #expect(s.frames >= 20 && s.frames % 5 == 0 && s.dropped == 0)
    #expect(s.peakDB > -30 && s.peakDB < 0)
    #expect(s.spectrum.count == 16 && s.spectrum[4] > 0.5)
    #expect(s.history.count == 64 && s.history.contains(where: { $0 > 0.05 }))
    engine.disconnect(session: token)
    let finished = await engine.drain()
    #expect(finished.disconnected && !finished.running && !finished.recording)
    #expect(finished.session == nil && finished.peak == 0 && finished.spectrum.allSatisfy { $0 == 0 })
    #expect(finished.recordedFrames >= 4800 && finished.url == url)
    let wav = try AVAudioFile(forReading: url)
    #expect(wav.length == Int64(finished.recordedFrames))
    #expect(wav.fileFormat.sampleRate == 48000 && wav.fileFormat.channelCount == 1)
    let output = try #require(AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: 4800))
    try wav.read(into: output)
    try #require(output.frameLength == 4800)
    let pcm = try #require(output.floatChannelData?[0])
    var real = 0.0, imaginary = 0.0
    for i in 0..<4800 {
        let angle = 2 * Double.pi * Double(i) / 48
        real += Double(pcm[i]) * cos(angle)
        imaginary += Double(pcm[i]) * sin(angle)
    }
    // The known 1 kHz component survives the entire synthetic radio and
    // virtual endpoint, not just the app's meter.
    #expect(hypot(real, imaginary) / 2400 > 0.025)
}

@Test func liveSessionBoundariesWithoutHAL() async throws {
    let engine = DeskEngine()
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let frame = [Float](repeating: 0.5, count: 240)
    let old = engine.start(.live(systemInput: false))
    engine.beginRecording(to: url)
    #expect(engine.submit(frame, session: old))
    engine.pause()
    #expect(engine.submit(frame, session: old))
    let paused = await engine.drain()
    #expect(paused.paused && paused.recording && paused.recordedFrames == 240)
    engine.resume()
    #expect(engine.submit(frame, session: old))
    let next = engine.start(.live(systemInput: false))
    #expect(!engine.submit(frame, session: old))
    engine.disconnect(session: old)
    #expect(engine.submit(frame, session: next))
    let after = await engine.drain()
    #expect(after.session == next && after.frames == 1 && !after.disconnected)
    #expect(after.url == url && !after.recording && !after.paused)
    #expect(after.duration == 0.01)
    #expect(try AVAudioFile(forReading: url).length == 480)
    engine.stop()
    #expect(!engine.submit(frame, session: next))
    let stopped = await engine.drain()
    #expect(!stopped.running && !stopped.systemActive && stopped.peak == 0)
}

@Test func badPCMStopsBeforeItCanBeWritten() async throws {
    let engine = DeskEngine()
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    engine.beginRecording(to: url)
    let idle = await engine.drain()
    #expect(idle.error == "source" && !FileManager.default.fileExists(atPath: url.path))
    let id = engine.start(.live(systemInput: false))
    engine.beginRecording(to: url)
    #expect(engine.submit(Array(repeating: 0.1, count: 240), session: id))
    #expect(!engine.submit(Array(repeating: Float.nan, count: 240), session: id))
    let s = await engine.drain()
    #expect(s.disconnected && s.error == "signal" && !s.running)
    #expect(try AVAudioFile(forReading: url).length == 240)
    engine.clearError()
    let cleared = await engine.drain()
    #expect(cleared.error == nil)
}

@Test func fileCollisionDoesNotEndStream() async throws {
    let engine = DeskEngine()
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let token = engine.start(.live(systemInput: false))
    engine.beginRecording(to: url)
    #expect(engine.submit(Array(repeating: 0.3, count: 240), session: token))
    engine.endRecording()
    let finished = await engine.drain()
    #expect(finished.running && !finished.recording && finished.duration == 0.005)
    engine.beginRecording(to: url)
    let s = await engine.drain()
    #expect(s.error == "exists" && !s.recording && s.session == token)
    #expect(try AVAudioFile(forReading: url).length == 240)
    engine.stop()
    _ = await engine.drain()
}

@Test func liveContinuationWaitsForFirstValidBlockAndPreservesBothEdges() async throws {
    let engine = DeskEngine()
    let first = recordingURL()
    defer { try? FileManager.default.removeItem(at: first) }
    let old = engine.start(.live(systemInput: false))
    engine.beginRecording(to: first)
    let pulse: [Float] = [0.5] + Array(repeating: 0, count: 238) + [-0.5]
    #expect(engine.submit(pulse, session: old))
    engine.disconnect(session: old)
    _ = await engine.drain()
    #expect(engine.poll().createdURL == first)
    let original = try Data(contentsOf: first)
    let live = engine.start(.live(systemInput: false), continuing: first)
    #expect(!engine.submit(pulse, session: old))
    let ready = await engine.drain()
    #expect(ready.awaitingSegment && !ready.recording && ready.url == first && ready.createdURL == nil)
    #expect(engine.submit(pulse, session: live))
    #expect(engine.submit(pulse, session: live))
    let active = await engine.drain()
    #expect(!active.awaitingSegment && active.recording && active.recordedFrames == 480)
    #expect(active.sentBlocks == 0 && active.clippedSamples == 0)
    let second = try #require(active.url)
    try #require(second != first)
    defer { try? FileManager.default.removeItem(at: second) }
    engine.stop()
    _ = await engine.drain()
    #expect(engine.poll().createdURL == second)
    #expect(try Data(contentsOf: first) == original)
    let wav = try AVAudioFile(forReading: second)
    let output = try #require(AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: 480))
    try wav.read(into: output)
    try #require(output.frameLength == 480)
    let samples = try #require(output.floatChannelData?[0])
    #expect(Array(UnsafeBufferPointer(start: samples, count: 480)) == pulse + pulse)
}

@Test func cancelContinuationDoesNotCreateOrWriteFile() async {
    let engine = DeskEngine()
    let previous = recordingURL()
    let live = engine.start(.live(systemInput: false), continuing: previous)
    engine.endRecording()
    #expect(engine.submit([Float](repeating: 1.25, count: 240), session: live))
    let state = await engine.drain()
    #expect(!state.awaitingSegment && !state.recording && state.url == previous)
    #expect(state.clippedSamples == 240 && state.peak == 1)
    #expect(!FileManager.default.fileExists(atPath: previous.path))
    engine.stop()
    _ = await engine.drain()
}

@Test func failedContinuationDoesNotRetryOnNextBlock() async {
    let engine = DeskEngine()
    let previous = recordingURL().appendingPathComponent("missing.wav")
    let live = engine.start(.live(systemInput: false), continuing: previous)
    let frame = [Float](repeating: 0, count: 240)
    #expect(engine.submit(frame, session: live))
    let failed = await engine.drain()
    #expect(failed.error == "storage" && !failed.awaitingSegment && !failed.recording)
    engine.clearError()
    #expect(engine.submit(frame, session: live))
    let state = await engine.drain()
    #expect(state.error == nil && !state.recording && state.frames == 2)
    engine.stop()
    _ = await engine.drain()
}

private final class FakePublisher: InputPublisher {
    let clients = Mutex(false)
    let sent = Mutex<[Float]>([])
    let signal = Mutex<(@Sendable () -> Void)?>(nil)
    var hasClients: Bool { clients.withLock { $0 } }
    func keepAlive() -> Bool { true }
    func write(_ samples: [Float]) -> Bool { sent.withLock { $0 += samples }; return true }
    func close() {}
    func setClients(_ value: Bool) {
        clients.withLock { $0 = value }
        let notify = signal.withLock { $0 }
        notify?()
    }
}

@Test func newReaderReceivesFirstPostNotificationBlockOnly() async {
    let sink = FakePublisher()
    let engine = DeskEngine { queue, changed in
        sink.signal.withLock { $0 = { queue.async(execute: changed) } }
        return sink
    }
    let live = engine.start(.live(systemInput: true))
    let quiet = [Float](repeating: 0, count: 240)
    #expect(engine.submit(quiet, session: live))
    let idle = await engine.drain()
    #expect(idle.systemActive && !idle.hasClients && idle.sentBlocks == 0)
    let pulse: [Float] = [0.5] + Array(repeating: 0, count: 238) + [-0.5]
    sink.setClients(true)
    #expect(engine.submit(pulse, session: live))
    // Keep the simulated reader open through its first read. Closing before
    // delivery intentionally discards audio, as the actual driver does.
    let opened = await engine.drain()
    #expect(opened.hasClients && opened.sentBlocks == 1)
    sink.setClients(false)
    #expect(engine.submit(quiet, session: live))
    let ended = await engine.drain()
    #expect(!ended.hasClients && ended.sentBlocks == 1)
    #expect(sink.sent.withLock { $0 } == pulse)
    engine.stop()
    _ = await engine.drain()
}

@Test func independentVirtualAndLocalDestinations() async throws {
    let sink = FakePublisher()
    sink.setClients(true)
    let engine = DeskEngine { _, _ in sink }
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let id = engine.start(.live(systemInput: false))
    engine.armRecording(to: url, session: id)
    let waiting = await engine.drain()
    #expect(waiting.armedURL == url && !waiting.recording && waiting.createdURL == nil)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    let first = [Float](repeating: 0.25, count: 240)
    let second = [Float](repeating: 0.5, count: 240)
    let third = [Float](repeating: 0.75, count: 240)
    #expect(engine.submit(first, session: id))
    engine.setSystemInput(true, session: id)
    #expect(engine.submit(second, session: id))
    engine.setSystemInput(false, session: id)
    #expect(engine.submit(third, session: id))
    let recording = await engine.drain()
    #expect(!recording.systemActive && !recording.hasClients && recording.sentBlocks == 1)
    #expect(recording.recording && recording.armedURL == nil && recording.createdURL == url)
    engine.setSystemInput(true, session: id)
    engine.endRecording()
    #expect(engine.submit(first, session: id))
    let live = await engine.drain()
    #expect(live.session == id && live.systemActive && !live.recording && live.sentBlocks == 2)
    #expect(sink.sent.withLock { $0 } == second + first)
    let file = try AVAudioFile(forReading: url)
    try #require(file.length == 720)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 720))
    try file.read(into: buffer)
    try #require(buffer.frameLength == 720)
    let pcm = try #require(buffer.floatChannelData?[0])
    #expect(Array(UnsafeBufferPointer(start: pcm, count: 720)) == first + second + third)
    engine.stop()
    _ = await engine.drain()
}

@Test func cancellationStaleCommandsAndDemoIsolation() async throws {
    let sink = FakePublisher()
    let engine = DeskEngine { _, _ in sink }
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let old = engine.start(.live(systemInput: false))
    engine.armRecording(to: url, session: old)
    engine.endRecording()
    #expect(engine.submit([Float](repeating: 0, count: 240), session: old))
    let next = engine.start(.live(systemInput: false))
    engine.setSystemInput(true, session: old)
    engine.armRecording(to: url, session: old)
    #expect(engine.submit([Float](repeating: 0, count: 240), session: next))
    let state = await engine.drain()
    #expect(!state.systemActive && !state.recording && state.armedURL == nil)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    let demo = engine.start(.demo(.mic2))
    engine.setSystemInput(true, session: demo)
    engine.armRecording(to: url, session: demo)
    let deadline = ContinuousClock.now + .seconds(2)
    while !engine.poll().recording && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    let local = await engine.drain()
    #expect(local.recording && local.recordedFrames > 0 && !local.systemActive)
    engine.stop()
    _ = await engine.drain()
}

@Test func failedDestinationsDoNotStopTheOther() async throws {
    let sink = FakePublisher()
    sink.setClients(true)
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let engine = DeskEngine { _, _ in throw CocoaError(.fileNoSuchFile) }
    let id = engine.start(.live(systemInput: false))
    engine.armRecording(to: url, session: id)
    let frame = [Float](repeating: 0.25, count: 240)
    #expect(engine.submit(frame, session: id))
    engine.setSystemInput(true, session: id)
    #expect(engine.submit(frame, session: id))
    let failed = await engine.drain()
    #expect(failed.error == "driver" && !failed.systemActive && failed.recording)
    engine.stop()
    _ = await engine.drain()
    let original = try Data(contentsOf: url)
    let other = DeskEngine { _, _ in sink }
    let live = other.start(.live(systemInput: true))
    other.armRecording(to: url, session: live)
    #expect(other.submit(frame, session: live))
    let conflict = await other.drain()
    #expect(conflict.error == "exists" && !conflict.recording && conflict.armedURL == nil)
    other.clearError()
    #expect(other.submit(frame, session: live))
    let after = await other.drain()
    #expect(after.error == nil && after.systemActive && after.sentBlocks == 2)
    #expect(try Data(contentsOf: url) == original)
    other.stop()
    _ = await other.drain()
}

@Test func muteKeepsLocalAudioAndOnlySilencesVirtualOutput() async throws {
    let sink = FakePublisher()
    sink.setClients(true)
    let engine = DeskEngine { _, _ in sink }
    let url = recordingURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let session = engine.start(.live(systemInput: true))
    engine.beginRecording(to: url)
    engine.setMuted(true, session: session)
    let block = [Float](repeating: 0.4, count: 240)
    #expect(engine.submit(block, session: session))
    engine.setMuted(false, session: session)
    #expect(engine.submit(block, session: session))
    _ = await engine.drain()
    engine.stop(session: session)
    _ = await engine.drain()
    let sent = sink.sent.withLock { $0 }
    #expect(sent.count == 480 && sent.prefix(240).allSatisfy { $0 == 0 } && Array(sent.suffix(240)) == block)
    let wav = try AVAudioFile(forReading: url)
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: 480))
    try wav.read(into: pcm)
    #expect(pcm.frameLength == 480 && (pcm.floatChannelData?[0][0] ?? 0) > 0.39)
}

@Test func desktopFastPathPreservesFirstAndEverySample() async throws {
    let sink = FakePublisher()
    sink.setClients(true)
    let engine = DeskEngine(computeSpectrum: false) { _, _ in sink }
    let session = engine.start(.live(systemInput: true))
    var expected = [Float]()
    for frame in 0..<40 {
        var samples = (0..<240).map { Float(sin(Double(frame * 240 + $0) * 0.13)) }
        if frame == 0 { samples[0] = 0.75 }
        if frame == 19 { samples[1] = 1.125; samples[238] = -1.25 }
        expected += samples.map { min(1, max(-1, $0)) }
        try #require(engine.submit(samples, session: session))
        let state = await engine.drain()
        #expect(state.sentBlocks == frame + 1 && state.dropped == 0)
        #expect(state.clippedSamples == (frame >= 19 ? 2 : 0))
        #expect(state.spectrum.allSatisfy { $0 == 0 })
    }
    #expect(sink.sent.withLock { $0 } == expected)
    engine.stop(session: session)
    _ = await engine.drain()
}
