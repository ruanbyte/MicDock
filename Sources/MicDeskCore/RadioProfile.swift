/// A supported wire format is not a verified device. Never infer a service
/// from a name or try a guessed channel if discovery was ambiguous.
public enum RadioProfile: CaseIterable, Sendable {
    case mic2, mini, mini2, trial3, trial2S

    public var experimental: Bool { self == .trial3 || self == .trial2S }

    public var model: MicModel {
        switch self {
        case .mic2: .second
        case .mini: .mini
        case .mini2: .mini2
        case .trial3: .third
        case .trial2S: .mini2S
        }
    }

    public var port: UInt8 { self == .mic2 ? 10 : 12 }

    public init?(model: MicModel, standardSerialPorts: [UInt8?], allowTrial: Bool = false) {
        guard let profile = Self.allCases.first(where: { $0.model == model }),
              (!profile.experimental || allowTrial), standardSerialPorts == [profile.port] else { return nil }
        self = profile
    }

    public struct Shape {
        public let blocks: Int
        public let extra: Int
        public var length: Int { 4 + blocks * 125 + extra }
    }

    public func shape(_ high: UInt8, _ low: UInt8) -> Shape? {
        let count = Int(high >> 2)
        let extra = Int(high & 3) << 8 | Int(low)
        switch self {
        case .mic2:
            guard high == 0x14 || high == 0,
                  extra >= 13 || (extra == 0 && count == 5) else { return nil }
        case .mini, .trial3, .trial2S:
            guard count <= 8 else { return nil }
        case .mini2:
            // Upper two bits carry the envelope version on the second Mini.
            return Shape(blocks: count & 15, extra: extra)
        }
        return Shape(blocks: count, extra: extra)
    }

    public enum BlockKind { case audio, status }

    public func classify(_ block: ArraySlice<UInt8>) -> BlockKind? {
        guard block.count == 125 else { return nil }
        let i = block.startIndex
        guard block[i + 6] == 0x55 else { return nil }
        switch self {
        case .mic2:
            guard block[i + 7] == 0x77, block[i + 8] == 5, block[i + 124] == 0 else { return nil }
            return .audio
        case .mini2:
            guard block[i + 7] == 0x77, block[i + 8] == 5, block[i + 9] >> 6 == 1,
                  block[(i + 10)...].reduce(UInt8(0), &+) & 63 == block[i + 9] & 63 else { return nil }
            if block[i + 10] == 0x10 && block[i + 124] != 0 { return nil }
            fallthrough
        case .mini, .trial3, .trial2S:
            switch block[i + 10] {
            case 0x10: return .audio
            case 0x20: return .status
            default: return nil
            }
        }
    }
}
