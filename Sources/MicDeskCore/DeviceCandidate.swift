import Foundation

/// Display hints only. A Bluetooth name or shared receiver ID cannot grant control.
public enum MicModel: String, Codable, CaseIterable, Sendable {
    case original = "DJI Mic"
    case second = "DJI Mic 2"
    case third = "DJI Mic 3"
    case mini = "DJI Mic Mini"
    case mini2 = "DJI Mic Mini 2"
    case mini2S = "DJI Mic Mini 2S"

    /// Keep raw values stable for device matching, saved takes and existing preferences.
    public var displayName: String {
        switch self {
        case .original: "Mic"
        case .second: "Mic 2"
        case .third: "Mic 3"
        case .mini: "Mini"
        case .mini2: "Mini 2"
        case .mini2S: "Mini 2S"
        }
    }

    /// Transmitter link key only. The receiver has its own, unrelated controls.
    public enum LinkKeyPolicy: Sendable {
        case unavailable, singleOnly, multiPress
    }

    public var linkKeyPolicy: LinkKeyPolicy {
        switch self {
        case .original: .unavailable
        case .third, .mini2, .mini2S: .singleOnly
        case .second, .mini: .multiPress
        }
    }

    public func linkWarning(chinese: Bool) -> String? {
        guard linkKeyPolicy == .singleOnly else { return nil }
        return chinese ? "\(displayName) 双击配对键可能切换无线模式并断开蓝牙。请单次短按。"
                       : "Double-pressing the \(displayName) Link button can switch modes and disconnect Bluetooth. Press once."
    }

    public static func bluetoothCandidate(_ label: String) -> Self? {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Normalize separators only inside the model. Never concatenate a
        // transmitter ID with a generation number (e.g. Mini - 2ABCDE).
        func identify(_ part: Substring) -> Self? {
            let compact = part.filter { !" -_".contains($0) }
            return allCases.first {
                $0 != .original && $0.rawValue.uppercased().filter { $0 != " " } == compact
            }
        }
        if let direct = identify(name[...]) { return direct }
        let stem = name.hasSuffix(")") ? name.dropLast() : name[...]
        if let split = stem.lastIndex(where: { "-_(".contains($0) }) {
            let suffix = stem[stem.index(after: split)...].trimmingCharacters(in: .whitespaces)
            guard (stem[split] == "(") == name.hasSuffix(")"),
                  suffix.utf8.count == 6,
                  suffix.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }) else { return nil }
            return identify(stem[..<split])
        }
        return nil
    }
}

public enum EndpointHint: Equatable, Sendable {
    case bluetooth(MicModel), usbReceiver, unknownDJI

    public var label: String {
        switch self {
        case .bluetooth(let model): model.rawValue
        case .usbReceiver: "USB receiver candidate (transmitter unknown)"
        case .unknownDJI: "Unclassified DJI endpoint"
        }
    }

    public static func classify(name: String, bluetooth: Bool, usb: Bool) -> Self? {
        if bluetooth, let model = MicModel.bluetoothCandidate(name) { return .bluetooth(model) }
        let compact = name.uppercased().filter { $0.isLetter || $0.isNumber }
        if usb && (["WIRELESSMICRX", "WIRELESSMICROPHONERX"].contains(compact) ||
                   compact.hasPrefix("DJIMIC") && compact.contains("RX")) {
            return .usbReceiver
        }
        return compact.hasPrefix("DJIMIC") ? .unknownDJI : nil
    }
}
