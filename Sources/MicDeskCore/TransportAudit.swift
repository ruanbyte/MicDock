/// Offline diagnostics for the supported radio models only. Never opens a channel,
/// forwards controls, stores complete streams, or interprets audio as PCM.
public struct TransportAudit {
    public typealias Profile = RadioProfile

    public enum Failure: Error, Equatable {
        case invalidHeader, invalidTerminator, invalidBlock, incompletePacket, alreadyFailed
    }

    private let profile: Profile
    private var buffer: [UInt8] = []
    private var expectedLength = 0
    private var last: UInt8?
    private var failed = false
    public private(set) var candidateBlocks = 0
    public private(set) var discontinuities = 0
    public private(set) var duplicates = 0

    public init(_ profile: Profile) { self.profile = profile }

    /// Reads the length prefix before buffering a body. The largest accepted
    /// envelope is 3 + 15 * 125 + 1023 + 1 bytes, regardless of callback size.
    public mutating func accept(_ bytes: some Sequence<UInt8>) throws {
        guard !failed else { throw Failure.alreadyFailed }
        do {
            for byte in bytes {
                buffer.append(byte)
                if buffer.count == 3 {
                    guard buffer[0] == 0xaa else { throw Failure.invalidHeader }
                    guard let shape = profile.shape(buffer[1], buffer[2]) else {
                        throw Failure.invalidHeader
                    }
                    expectedLength = shape.length
                }
                if buffer.count == expectedLength {
                    guard byte == 0xa5 else { throw Failure.invalidTerminator }
                    try inspectBody()
                    buffer.removeAll(keepingCapacity: true)
                    expectedLength = 0
                }
            }
        } catch {
            failed = true
            buffer.removeAll()
            throw error
        }
    }

    public func checkEnd() throws {
        guard !failed else { throw Failure.alreadyFailed }
        guard buffer.isEmpty else { throw Failure.incompletePacket }
    }

    private mutating func inspectBody() throws {
        // Never treat trailer bytes as controls. Only count candidate sequences
        // after the entire envelope passed the shape checks for its model.
        var numbers: [UInt8] = []
        guard let shape = profile.shape(buffer[1], buffer[2]) else { throw Failure.invalidHeader }
        for block in 0..<shape.blocks {
            let base = 3 + block * 125
            guard let kind = profile.classify(buffer[base..<(base + 125)]) else { throw Failure.invalidBlock }
            if kind == .status { continue }
            numbers.append(buffer[base + 12])
        }
        for sequence in numbers {
            if let last {
                if last == sequence { duplicates += 1; continue }
                if sequence != last &+ 1 { discontinuities += 1 }
            }
            last = sequence
            candidateBlocks += 1
        }
    }
}
