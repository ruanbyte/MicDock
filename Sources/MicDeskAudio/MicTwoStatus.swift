/// Mic 2 only. No configuration commands or key-test modes. One 05/06
/// battery read per two minutes, matched to this stream and transaction.
struct MicTwoStatus {
    private var sequence: UInt16 = 0
    private var requestedAt: Double?
    private var waiting = false
    private var last: (number: UInt16, time: Double, down: Bool)?

    mutating func batteryRequest(now: Double) -> [UInt8]? {
        guard now.isFinite, now - (requestedAt ?? -.infinity) >= 120 else { return nil }
        requestedAt = now
        waiting = true
        sequence = sequence == 0 ? UInt16.random(in: 1...UInt16.max) : sequence &+ 1
        var body: [UInt8] = [0x55, 13, 4]
        let header = AudioStream.checksum8(body[...])
        body += [header, 2, 0x3a, UInt8(truncatingIfNeeded: sequence), UInt8(sequence >> 8), 0x40, 5, 6]
        let sum = Self.crc16(body[...])
        return [0xaa, 0, 13] + body + [UInt8(truncatingIfNeeded: sum), UInt8(sum >> 8), 0xa5]
    }

    /// AudioStream verifies envelope framing, declared length and both CRCs.
    mutating func consume(_ verified: [UInt8], now: Double) -> (percent: Int?, press: Bool) {
        guard now.isFinite, verified.count >= 13, verified[4] == 0x3a, verified[5] == 2 else {
            return (nil, false)
        }
        let number = UInt16(verified[6]) | UInt16(verified[7]) << 8
        switch (verified.count, verified[8], verified[9], verified[10]) {
        case (53, 0x80, 5, 6):
            guard waiting, number == sequence, let requestedAt, (0...5).contains(now - requestedAt),
                  verified[11] <= 100 else { return (nil, false) }
            waiting = false
            return (Int(verified[11]), false)
        case (58, 0, 2, 0xff):
            // Only the rising link bit is actionable. Noise reduction and
            // onboard recording flags can change independently of a press.
            let down = verified[20] & 8 != 0
            if let previous = last, (0...3).contains(now - previous.time) {
                guard (1..<0x8000).contains(number &- previous.number) else { return (nil, false) }
                last = (number, now, down)
                return (nil, down && !previous.down)
            }
            last = (number, now, down)
            return (nil, false)
        default:
            return (nil, false)
        }
    }

    static func crc16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var sum: UInt16 = 0x3692
        for byte in bytes {
            sum ^= UInt16(byte)
            for _ in 0..<8 { sum = (sum >> 1) ^ (sum & 1 == 0 ? 0 : 0x8408) }
        }
        return sum
    }
}
