import Foundation
import MicDeskCore

public struct AudioStats: Sendable, Equatable {
    public internal(set) var decoded = 0
    public internal(set) var duplicates = 0
    public internal(set) var gaps = 0
    public internal(set) var missing = 0
    public internal(set) var concealed = 0
    public internal(set) var corrupt = 0
    public internal(set) var resets = 0
    public internal(set) var rejected = 0
    public internal(set) var skippedBytes = 0
    public internal(set) var statusBlocks = 0
    public internal(set) var peak: Float = 0
    public internal(set) var rms: Float = 0
    public init() {}
}

/// One instance per channel. The sender's 8-bit sequence advances every 5 ms.
/// No control dispatch, device writes, file output, or unbounded input queues.
public final class AudioStream {
    private let profile: RadioProfile
    private var decoder: Decoder
    var micTwoStatus = MicTwoStatus()
    private var miniStatus = MiniStatus()
    private(set) var transmitter = TransmitterStatus()
    private var previous: UInt8?
    func batteryRequest(now: Double) -> [UInt8]? {
        profile == .mic2 ? micTwoStatus.batteryRequest(now: now) : nil
    }

    private func invalidateControls() {
        miniStatus = MiniStatus()
        micTwoStatus = MicTwoStatus()
        transmitter.reset()
    }
    private var input: [UInt8] = []
    private var concealRun = 0
    public private(set) var stats = AudioStats()
    public var pendingBytes: Int { input.count }

    public init(profile: RadioProfile) throws {
        self.profile = profile
        decoder = try Decoder()
    }

    /// Use size, not sentinel search, to delimit a candidate. A bad length or
    /// terminator loses sync. Resume at the next plausible start, even if the
    /// previous callback ended halfway through a header.
    public func receive(_ bytes: Data, now: Double = ProcessInfo.processInfo.systemUptime, output: ([Float]) -> Void) throws {
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = min(bytes.endIndex, start + 4096)
            input.append(contentsOf: bytes[start..<end])
            try drain(output, now: now)
            start = end
        }
    }

    private func drain(_ output: ([Float]) -> Void, now: Double) throws {
        var cursor = 0
        defer { input.removeFirst(cursor) }
        while cursor < input.count {
            guard input[cursor] == 0xaa else {
                invalidateControls()
                stats.skippedBytes += 1
                cursor += 1
                continue
            }
            guard cursor + 3 <= input.count else { return }
            guard let shape = profile.shape(input[cursor + 1], input[cursor + 2]) else {
                invalidateControls()
                stats.skippedBytes += 1
                cursor += 1
                continue
            }
            let end = cursor + shape.length
            guard end <= input.count else { return }
            guard input[end - 1] == 0xa5 else {
                stats.rejected += 1
                invalidateControls()
                stats.skippedBytes += 1
                cursor += 1
                continue
            }

            let offset = cursor + 3
            cursor = end
            // First-generation Mini trailers are opaque, not dispatched as
            // DUML. The other two profiles carry a single checked message.
            if (profile == .mic2 || profile == .mini2) && shape.extra > 0 &&
                !Self.validControl(input[(end - 1 - shape.extra)..<(end - 1)]) {
                invalidateControls()
                stats.rejected += 1
                continue
            }
            var frames: [ArraySlice<UInt8>] = []
            var valid = true
            for index in 0..<shape.blocks {
                let i = offset + 125 * index
                let block = input[i..<(i + 125)]
                switch profile.classify(block) {
                case .audio: frames.append(block)
                case .status: break
                case nil: valid = false
                }
            }
            // Validate the complete packet before releasing its first sample.
            guard valid else { invalidateControls(); stats.rejected += 1; continue }
            if profile == .mic2 {
                if shape.extra > 0 {
                    let control = Array(input[(end - 1 - shape.extra)..<(end - 1)])
                    if control.count == 58, control[4] == 0x3a, control[5] == 2,
                       control[8] == 0, control[9] == 2, control[10] == 0xff {
                        transmitter.report()
                    }
                    let reply = micTwoStatus.consume(control, now: now)
                    if let percent = reply.percent { transmitter.measure(percent...percent, at: now) }
                    if reply.press { transmitter.press(at: now) }
                }
            } else {
                for j in 0..<shape.blocks {
                    let i = offset + 125 * j
                    miniStatus.append(input[i..<(i + 125)], now: now, to: &transmitter)
                }
            }
            stats.statusBlocks += shape.blocks - frames.count
            for frame in frames {
                let i = frame.startIndex
                try emit(sequence: frame[i + 12], audio: frame[(i + 13)..<(i + 124)], output)
            }
        }
    }

    private func emit(sequence: UInt8, audio: ArraySlice<UInt8>, _ output: ([Float]) -> Void) throws {
        if let previous {
            let step = Int(sequence &- previous)
            // Up to one replayed envelope (15 frames) including a wrap.
            if step == 0 || step >= 242 { stats.duplicates += 1; return }
            if step > 1 {
                stats.gaps += 1
                if step < 128 { stats.missing += step - 1 }
                if step <= 5 && concealRun + step - 1 <= 4 {
                    for _ in 1..<step { try render(nil, output) }
                } else {
                    try resetPredictor()
                }
            }
        }
        previous = sequence
        try render(audio, output)
    }

    /// After a stall even an identical sequence may be a new frame. Never
    /// finish an old partial packet with bytes from the new audio segment.
    func interrupt() throws {
        stats.skippedBytes += input.count
        input.removeAll(keepingCapacity: true)
        invalidateControls()
        previous = nil
        stats.peak = 0
        stats.rms = 0
        try resetPredictor()
    }

    private func resetPredictor() throws {
        decoder = try Decoder()
        stats.resets += 1
        concealRun = 0
    }

    private func render(_ payload: ArraySlice<UInt8>?, _ output: ([Float]) -> Void) throws {
        let (samples, concealed) = try decoder.decode(payload)
        if concealed {
            if payload != nil { stats.corrupt += 1 }
            concealRun += 1
            if concealRun > 4 {
                try resetPredictor()
                return
            }
            stats.concealed += 1
        } else {
            concealRun = 0
            stats.decoded += 1
        }
        var sum: Float = 0, peak: Float = 0
        for x in samples { sum += x * x; peak = max(peak, abs(x)) }
        stats.rms = (sum / Float(samples.count)).squareRoot()
        stats.peak = peak
        output(samples)
    }

    static func checksum8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var head: UInt8 = 0x77
        for byte in bytes {
            head ^= byte
            for _ in 0..<8 { head = (head >> 1) ^ (head & 1 == 0 ? 0 : 0x8c) }
        }
        return head
    }

    static func validControl(_ bytes: ArraySlice<UInt8>) -> Bool {
        let b = Array(bytes)
        guard b.count >= 13, b[0] == 0x55, b[2] >> 2 == 1,
              Int(b[1]) + 256 * Int(b[2] & 3) == b.count else { return false }
        guard checksum8(b.prefix(3)) == b[3] else { return false }
        let check = MicTwoStatus.crc16(b.dropLast(2))
        return check == UInt16(b[b.count - 2]) | UInt16(b[b.count - 1]) << 8
    }
}
