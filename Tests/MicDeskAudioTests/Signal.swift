import CLc3
import Foundation
import MicDeskCore

/// The encoder is used only in tests. No recordings or device captures.
struct Tone {
    enum Failure: Error { case setup, encode }
    static func frames(_ count: Int, frequency: Double = 1_000) throws -> [[UInt8]] {
        let size = Int(lc3_encoder_size(5_000, 48_000))
        guard size > 0 else { throw Failure.setup }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { storage.deallocate() }
        guard let handle = lc3_setup_encoder(5_000, 48_000, 0, storage) else { throw Failure.setup }
        return try (0..<count).map { index in
            let input = (0..<240).map { i in
                Float(0.35 * sin(2 * Double.pi * frequency * Double(index * 240 + i) / 48_000))
            }
            var encoded = [UInt8](repeating: 0, count: 111)
            let status = input.withUnsafeBytes { pcm in
                encoded.withUnsafeMutableBytes { out in
                    lc3_encode(handle, LC3_PCM_FORMAT_FLOAT, pcm.baseAddress, 1, 111, out.baseAddress)
                }
            }
            guard status == 0 else { throw Failure.encode }
            return encoded
        }
    }

    static func packet(_ first: UInt8, _ frames: [[UInt8]], version: UInt8 = 0, extra: [UInt8] = []) -> Data {
        let word = (frames.count << 10) | extra.count
        var result = Data([0xaa, version << 6 | UInt8(word >> 8), UInt8(truncatingIfNeeded: word)])
        for (index, frame) in frames.enumerated() {
            var block = [UInt8](repeating: 0, count: 125)
            block[6...8] = [0x55, 0x77, 0x05]
            block[10] = 0x10
            block[11] = 0xaa
            block[12] = first &+ UInt8(index)
            block[13..<124] = frame[...]
            block[9] = 0x40 | UInt8(block[10...].map(Int.init).reduce(0, +) % 64)
            result.append(contentsOf: block)
        }
        result.append(contentsOf: extra)
        result.append(0xa5)
        return result
    }
}
