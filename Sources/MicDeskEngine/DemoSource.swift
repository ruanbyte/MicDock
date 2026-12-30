import CLc3
import Foundation
import MicDeskAudio
import MicDeskCore

/// A reproducible test signal. Five 5 ms frames travel through the same
/// byte-oriented decoder as the radio. There is no playback or HAL writer.
final class DemoSource {
    enum Failure: Error { case encoder, frame }
    private let storage: UnsafeMutableRawPointer
    private let encoder: lc3_encoder_t
    private let stream: AudioStream
    private let version: UInt8
    private var sequence: UInt8 = 0
    private var sampleIndex = 0
    private var random: UInt32 = 42
    private var noise = 0.0

    init(profile: RadioProfile) throws {
        stream = try AudioStream(profile: profile)
        version = profile == .mini2 ? 0x80 : 0
        let size = Int(lc3_encoder_size(5_000, 48_000))
        guard size > 0, lc3_frame_samples(5_000, 48_000) == 240 else { throw Failure.encoder }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        guard let handle = lc3_setup_encoder(5_000, 48_000, 0, memory) else {
            memory.deallocate()
            throw Failure.encoder
        }
        storage = memory
        encoder = handle
    }

    deinit { storage.deallocate() }

    private func testSignal() -> [Float] {
        var pcm = [Float](repeating: 0, count: 240)
        for i in pcm.indices {
            // Amplitude-modulated calibration tone plus filtered noise.
            let phase = 2 * Double.pi * Double(sampleIndex) / 48_000
            random = random &* 1_664_525 &+ 1_013_904_223
            noise = 0.7 * noise + 0.3 * (Double(random) / Double(UInt32.max) * 2 - 1)
            let amplitude = 0.33 + 0.17 * sin(phase * 0.6) + 0.1 * sin(phase * 2)
            pcm[i] = Float(amplitude * (0.6 * sin(phase * 1_000) + 0.4 * noise))
            sampleIndex = (sampleIndex + 1) % 240_000
        }
        return pcm
    }

    func next() throws -> [[Float]] {
        var packet = Data([0xaa, version | 0x14, 0])
        for _ in 0..<5 {
            var block = [UInt8](repeating: 0, count: 125)
            block[6...8] = [0x55, 0x77, 0x05]
            block[10] = 0x10
            block[12] = sequence
            sequence &+= 1
            let pcm = testSignal()
            let result = pcm.withUnsafeBytes { input in
                block.withUnsafeMutableBytes { output in
                    lc3_encode(encoder, LC3_PCM_FORMAT_FLOAT, input.baseAddress, 1, 111, output.baseAddress! + 13)
                }
            }
            guard result == 0 else { throw Failure.encoder }
            block[9] = 0x40 | (block[10...].reduce(UInt8(0), &+) & 63)
            packet.append(contentsOf: block)
        }
        packet.append(0xa5)
        var output: [[Float]] = []
        try stream.receive(packet) { output.append($0) }
        guard output.count == 5, stream.stats.concealed == 0 else { throw Failure.frame }
        return output
    }
}
