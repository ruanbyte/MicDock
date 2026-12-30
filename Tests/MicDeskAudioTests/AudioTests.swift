import CLc3
import Foundation
import MicDeskCore
import Testing
@testable import MicDeskAudio

@Test func supportedDevicesAreSelectedOnlyByUniqueService() {
    for model in MicModel.allCases {
        for port: UInt8 in [10, 11, 12] {
            let profile = RadioProfile(model: model, standardSerialPorts: [port])
            switch (model, port) {
            case (.second, 10): #expect(profile == .mic2)
            case (.mini, 12): #expect(profile == .mini)
            case (.mini2, 12): #expect(profile == .mini2)
            default: #expect(profile == nil)
            }
            #expect(RadioProfile(model: model, standardSerialPorts: [port, nil]) == nil)
            #expect(RadioProfile(model: model, standardSerialPorts: [port, port]) == nil)
        }
    }
}

@Test func shortFrameSizeAndBounds() throws {
    #expect(lc3_frame_samples(5_000, 48_000) == 240)
    let decoder = try Decoder()
    for n in [0, 110, 112] {
        #expect(throws: DecoderError.length) { try decoder.decode([UInt8](repeating: 0, count: n)[...]) }
    }
    let loss = try decoder.decode(nil)
    #expect(loss.concealed)
    #expect(loss.pcm.count == 240)
    #expect(loss.pcm.allSatisfy { $0.isFinite })
}

private let trailer37: [UInt8] = [85, 37, 4, 132, 58, 2, 1, 0, 0, 2, 255]
    + [UInt8](repeating: 0, count: 24) + [17, 136]
private let trailer38: [UInt8] = [85, 38, 4, 209, 58, 2, 1, 0, 0, 2, 255]
    + [UInt8](repeating: 0, count: 25) + [145, 224]

@Test(arguments: RadioProfile.allCases)
func toneSurvivesTransport(_ profile: RadioProfile) throws {
    let frames = try Tone.frames(200)
    var bytes = Data()
    for i in stride(from: 0, to: 200, by: 5) {
        let extra = i % 10 == 0 ? trailer37 : trailer38
        let packet = Tone.packet(UInt8(truncatingIfNeeded: 245 + i), Array(frames[i..<(i + 5)]),
                                 version: profile == .mini2 ? 2 : 0, extra: extra)
        #expect(packet.count == (i % 10 == 0 ? 666 : 667))
        bytes.append(packet)
    }
    var reference: [Float]?
    for width in [1, 125, 666, 667, 4_125, bytes.count] {
        let stream = try AudioStream(profile: profile)
        var samples: [Float] = []
        for i in stride(from: 0, to: bytes.count, by: width) {
            try stream.receive(bytes[i..<min(bytes.count, i + width)]) { samples += $0 }
        }
        #expect(stream.pendingBytes == 0)
        #expect(stream.stats.decoded == 200)
        #expect(stream.stats.gaps == 0 && stream.stats.concealed == 0 && stream.stats.rejected == 0)
        try #require(samples.count == 48_000)
        if let reference { #expect(samples.elementsEqual(reference)) }
        else { reference = samples }
    }
    let pcm = try #require(reference)
    let delay = Int(lc3_delay_samples(5_000, 48_000))
    let stable = pcm[2400...]
    var signal = 0.0, error = 0.0, crossings = 0
    for i in stable.indices {
        let expected = 0.35 * sin(2 * Double.pi * 1000 * Double(i - delay) / 48_000)
        let difference = Double(pcm[i]) - expected
        signal += expected * expected
        error += difference * difference
        if pcm[i - 1] <= 0 && pcm[i] > 0 { crossings += 1 }
    }
    let hz = Double(crossings) * 48_000 / Double(stable.count)
    let snr = 10 * log10(signal / error)
    #expect(abs(hz - 1_000) < 2)
    #expect(snr > 25)
    print("tone \(profile) samples=\(pcm.count) Hz=\(hz) delay=\(delay) SNR=\(snr)")
}

@Test func miniSequenceReplayLossAndStatus() throws {
    let frames = try Tone.frames(5)
    let stream = try AudioStream(profile: .mini)
    let packet = Tone.packet(254, frames)
    var count = 0
    func send(_ data: Data) throws { try stream.receive(data) { count += $0.count } }
    try send(packet)
    try send(packet)
    var status = Tone.packet(3, [frames[0]])
    status[13] = 0x20
    try send(status)
    try send(Tone.packet(7, [frames[0]]))
    #expect(stream.stats.statusBlocks == 1)
    #expect(stream.stats.decoded == 6 && stream.stats.duplicates == 5)
    #expect(stream.stats.concealed == 4)
    #expect(count == 2400)
    try send(Tone.packet(15, [frames[1]]))
    #expect(stream.stats.resets == 1)
    #expect(stream.stats.missing == 11 && stream.stats.gaps == 2)
    #expect(count == 2640)
}

@Test func badControlsAndBlocksAreAtomic() throws {
    let frames = try Tone.frames(5)
    for profile in [RadioProfile.mic2, .mini2] {
        let stream = try AudioStream(profile: profile)
        let good = Tone.packet(0, frames, extra: trailer38)
        for index in [3 + 4 * 125 + 6, 628 + 3, 628 + 21, 628 + 37] {
            var broken = good
            broken[index] ^= 1
            try stream.receive(broken) { _ in Issue.record("Partial output from a bad envelope") }
        }
        #expect(stream.stats.rejected == 4)
        #expect(stream.stats.decoded == 0)
        try stream.receive(good) { _ in }
        #expect(stream.stats.decoded == 5)
    }
    var damaged = Tone.packet(0, frames)
    damaged[3 + 13] ^= 1
    let secondMini = try AudioStream(profile: .mini2)
    try secondMini.receive(damaged) { _ in Issue.record("Invalid checksum") }
    #expect(secondMini.stats.rejected == 1)
}

@Test func truncationNoiseAndBadTerminatorResynchronize() throws {
    let frames = try Tone.frames(5)
    for profile in RadioProfile.allCases {
        let stream = try AudioStream(profile: profile)
        let good = Tone.packet(0, frames)
        try stream.receive(Data(repeating: 0x42, count: 100_000) + good.dropLast()) { _ in
            Issue.record("Truncated audio escaped")
        }
        #expect(stream.pendingBytes == good.count - 1)
        try stream.receive(Data([0x00]) + good + Tone.packet(5, frames) + Tone.packet(10, frames)
                           + Tone.packet(15, frames) + Tone.packet(20, frames) + Tone.packet(25, frames)) { _ in }
        #expect(stream.stats.rejected >= 1)
        #expect(stream.stats.decoded == 30)
        #expect(stream.pendingBytes == 0)
        #expect(stream.stats.skippedBytes >= 100_000)
    }
}

@Test func sessionIsolationAndMeter() throws {
    let frames = try Tone.frames(5)
    for enabled in [false, true] {
        let capture = try Capture(profile: .mic2, preview: enabled)
        for i in 0...80 {
            capture.receive(Tone.packet(UInt8(truncatingIfNeeded: 5 * i), frames), at: Double(i) / 40)
        }
        let report = capture.poll()
        #expect(report.fps == 200)
        #expect(report.level > 0.2)
        #expect(capture.poll().level == 0)
        capture.receive(Tone.packet(149, frames), at: 4)
        #expect(capture.poll().interruptions == 1)
        let clip = capture.finish(keepPreview: true)
        #expect(clip.count == (enabled ? 82 * 5 * 240 : 0))
        capture.receive(Tone.packet(154, frames), at: 4.025)
        #expect(capture.poll().stats.decoded == 410)
        #expect(capture.finish(keepPreview: true).isEmpty)
    }
    let new = try Capture(profile: .mini, preview: true)
    new.receive(Tone.packet(12, frames), at: 0)
    #expect(new.poll().stats.gaps == 0)
    #expect(new.finish(keepPreview: false).isEmpty)
    #expect(new.finish(keepPreview: true).isEmpty)
}

@Test func previewOverwritesOldestFrame() {
    var buffer = PreviewBuffer()
    for i in 0..<1605 { buffer.append([Float](repeating: Float(i), count: 240)) }
    let samples = buffer.samples
    #expect(samples.count == 8 * 48_000)
    #expect(samples.first == 5 && samples.last == 1604)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_SOAK"] == "1"),
      arguments: RadioProfile.allCases)
func acceleratedThirtyMinutes(_ profile: RadioProfile) throws {
    // Reuse encoded steady-state test signal. Exercise the real callback-to-
    // meter path for 1,800 seconds of samples without sleeping or touching I/O.
    let frames = Array(try Tone.frames(20).suffix(5))
    let packets = (0..<256).map { Tone.packet(UInt8($0), frames) }
    let capture = try Capture(profile: profile, preview: true)
    var last = Capture.Snapshot()
    for i in 0..<72_000 {
        capture.receive(packets[(i * 5) % 256], at: Double(i) / 40)
        if i % 40 == 39 {
            last = capture.poll()
            try #require(last.stats.decoded == 5 * (i + 1) && last.level > 0.1 && last.level < 0.7)
        }
    }
    #expect(last.stats.decoded == 360_000)
    #expect(last.stats.gaps == 0 && last.stats.corrupt == 0 && last.stats.duplicates == 0)
    #expect(last.stats.rejected == 0 && last.stats.concealed == 0 && last.interruptions == 0)
    #expect(last.stats.skippedBytes == 0 && last.stats.resets == 0 && !last.failed)
    #expect(capture.finish(keepPreview: true).count == 384_000)
    print("soak \(profile) frames=\(last.stats.decoded) samples=\(last.stats.decoded * 240)")
}

@Test(arguments: RadioProfile.allCases)
func stalledFragmentCannotCompleteLaterPacket(_ profile: RadioProfile) throws {
    let frames = try Tone.frames(5)
    let capture = try Capture(profile: profile, preview: false)
    let packet = Tone.packet(254, frames)
    capture.receive(packet, at: 0)
    capture.receive(packet.prefix(321), at: 0.025)
    // 256 frames later: same sequence, different segment.
    capture.receive(packet, at: 1.28)
    let report = capture.poll()
    #expect(report.interruptions == 1 && report.stats.resets == 1)
    #expect(report.stats.skippedBytes == 321)
    #expect(report.stats.decoded == 10 && report.stats.duplicates == 0)
    #expect(report.stats.gaps == 0 && report.stats.concealed == 0)
    #expect(report.fps == nil)
}
