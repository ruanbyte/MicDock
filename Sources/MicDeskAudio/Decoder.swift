import CLc3

enum DecoderError: Error { case configuration, length, invalidPCM }

/// Own the predictor for exactly one continuous 48 kHz mono stream.
/// No implicit fallbacks to an unrelated system input or codec.
final class Decoder {
    private let memory: UnsafeMutableRawPointer
    private let handle: lc3_decoder_t

    init() throws {
        let size = Int(lc3_decoder_size(5_000, 48_000))
        guard size > 0, lc3_frame_samples(5_000, 48_000) == 240 else {
            throw DecoderError.configuration
        }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        guard let decoder = lc3_setup_decoder(5_000, 48_000, 0, storage) else {
            storage.deallocate()
            throw DecoderError.configuration
        }
        memory = storage
        handle = decoder
    }

    deinit { memory.deallocate() }

    /// nil requests one frame of packet loss concealment. A corrupt payload can
    /// also trigger concealment inside liblc3. Neither counts as good audio.
    func decode(_ bytes: ArraySlice<UInt8>?) throws -> (pcm: [Float], concealed: Bool) {
        if let bytes, bytes.count != 111 { throw DecoderError.length }
        var samples = [Float](repeating: 0, count: 240)
        let result = samples.withUnsafeMutableBytes { output -> Int32 in
            if let bytes {
                return bytes.withUnsafeBytes {
                    lc3_decode(handle, $0.baseAddress, 111, LC3_PCM_FORMAT_FLOAT, output.baseAddress, 1)
                }
            }
            return lc3_decode(handle, nil, 111, LC3_PCM_FORMAT_FLOAT, output.baseAddress, 1)
        }
        guard result == 0 || result == 1, samples.allSatisfy({ $0.isFinite }) else {
            throw DecoderError.invalidPCM
        }
        return (samples, result == 1 || bytes == nil)
    }
}
