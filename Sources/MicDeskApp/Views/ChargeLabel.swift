import SwiftUI

enum BatteryBand {
    case low, medium, high

    init(_ range: ClosedRange<Int>) {
        // Range-only transmitters use the lowest confirmed level.
        switch range.lowerBound {
        case ..<20: self = .low
        case 20..<60: self = .medium
        default: self = .high
        }
    }

    func tint(dark: Bool) -> Color {
        switch self {
        case .low: dark ? .red : Color(red: 0.78, green: 0.13, blue: 0.16)
        case .medium: dark ? .yellow : Color(red: 0.57, green: 0.40, blue: 0)
        case .high: dark ? .green : Color(red: 0.02, green: 0.45, blue: 0.20)
        }
    }
}

struct ChargeLabel: View {
    let range: ClosedRange<Int>
    let zh: Bool
    @Environment(\.colorScheme) private var scheme

    static func text(_ range: ClosedRange<Int>) -> String {
        range.lowerBound == range.upperBound ? "\(range.lowerBound)%" : "\(range.lowerBound)–\(range.upperBound)%"
    }

    var body: some View {
        let text = Self.text(range)
        let icon = range.upperBound <= 10 ? 0 : range.upperBound <= 25 ? 25 : range.upperBound <= 60 ? 50 : range.upperBound <= 80 ? 75 : 100
        HStack(spacing: 5) {
            Image(systemName: "battery.\(icon)percent").symbolRenderingMode(.monochrome)
            Text(text).monospacedDigit()
        }
        .font(.system(size: 13, weight: .medium)).fixedSize()
        .foregroundStyle(BatteryBand(range).tint(dark: scheme == .dark))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((zh ? "发射器电量 " : "Transmitter battery ") + text)
        .help(zh ? "收音时读取发射器电量" : "Transmitter battery, updated during capture")
    }
}
