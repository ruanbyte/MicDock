import CoreAudio
import Synchronization
import Testing
@testable import MicDeskApp

private final class PCMSink: Sendable {
    let frames = Mutex<[[Float]]>([])
    func add(_ samples: [Float]) { frames.withLock { $0.append(samples) } }
}

private func pushPCM(_ pcm: EndpointPCM, samples: [Float], channels: UInt32) {
    samples.withUnsafeBytes { bytes in
        var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: channels, mDataByteSize: UInt32(bytes.count),
            mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress)))
        pcm.push(&input)
    }
}

@Test func endpointDownmixAndChunkAcrossHardwareBuffers() throws {
    let sink = PCMSink()
    let pcm = try #require(EndpointPCM(rate: 48_000, emit: sink.add))
    let samples = Array(repeating: [Float(0.25), Float(0.75)], count: 128).flatMap { $0 }
    for _ in 0..<15 { pushPCM(pcm, samples: samples, channels: 2) }
    let frames = sink.frames.withLock { $0 }
    #expect(frames.count == 8)
    #expect(frames.allSatisfy { $0.count == 240 && $0.allSatisfy { $0 == 0.5 } })
}

@Test func endpointRejectsInvalidAudio() throws {
    let sink = PCMSink()
    #expect(EndpointPCM(rate: 0, emit: sink.add) == nil)
    let pcm = try #require(EndpointPCM(rate: 48_000, emit: sink.add))
    pushPCM(pcm, samples: [.nan], channels: 1)
    pushPCM(pcm, samples: Array(repeating: 1, count: 240), channels: 1)
    let invalid = pcm.invalid.load(ordering: .relaxed)
    #expect(invalid)
    #expect(sink.frames.withLock { $0.isEmpty })
}

@Test(arguments: [16_000, 44_100, 96_000])
func endpointResamplesContinuousAudio(rate: Int) throws {
    let sink = PCMSink()
    let pcm = try #require(EndpointPCM(rate: Double(rate), emit: sink.add))
    for _ in 0..<100 { pushPCM(pcm, samples: Array(repeating: 0.25, count: rate / 100), channels: 1) }
    let frames = sink.frames.withLock { $0 }
    #expect((198...200).contains(frames.count))
    #expect(frames.allSatisfy { $0.count == 240 })
    #expect(frames.dropFirst().allSatisfy { $0.allSatisfy { abs($0 - 0.25) < 0.001 } })
}
