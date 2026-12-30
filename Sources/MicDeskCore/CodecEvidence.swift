import Foundation

public enum CodecEvidence {
    public static func fourCC(_ id: UInt32) -> String {
        let bytes = withUnsafeBytes(of: id.bigEndian) { Array($0) }
        if bytes.allSatisfy({ (32...126).contains($0) }) {
            return String(decoding: bytes, as: UTF8.self)
        }
        return String(format: "0x%08X", id)
    }

    // Public registry strings are a discovery aid only. Even a match says
    // nothing about 5 ms framing, fidelity, or rights to redistribute a codec.
    public static func suggestsLC3(_ label: String) -> Bool {
        let key = label.uppercased().filter { $0.isLetter || $0.isNumber }
        return key.contains("LC3") || key.contains("LOWCOMPLEXITYCOMMUNICATIONCODEC")
    }
}
