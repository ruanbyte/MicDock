import CoreAudio
import Foundation
import MicDeskCore

/// The receiver is an audio source. Its UID never identifies a transmitter.
struct MicEndpoint: Identifiable, Equatable, Sendable {
    let id: String
    let deviceID: AudioDeviceID
    let name: String
    let transport: UInt32

    var usb: Bool { transport == kAudioDeviceTransportTypeUSB }

    var displayName: String {
        if let model = MicModel.bluetoothCandidate(name) { return model.displayName }
        let short = name.replacingOccurrences(of: "DJI ", with: "", options: [.anchored, .caseInsensitive])
        return short.replacingOccurrences(of: "Mic Mini", with: "Mini", options: [.anchored, .caseInsensitive])
    }

    /// Show the route instead of a second copy of the same transmitter name.
    /// A short suffix is useful only when two endpoints share that route.
    func sourceName(_ zh: Bool, among inputs: [Self]) -> String {
        let title = usb ? (zh ? "USB 接收器" : "USB receiver") : (zh ? "系统蓝牙输入" : "macOS Bluetooth")
        let siblings = inputs.filter { $0.usb == usb }
        guard siblings.count > 1, let index = siblings.firstIndex(of: self) else { return title }
        let suffix = String(name.suffix(4))
        if !usb, suffix.count == 4, siblings.filter({ $0.name.hasSuffix(suffix) }).count == 1 {
            return title + " · " + suffix
        }
        return title + " \(index + 1)"
    }

    func matches(_ model: MicModel) -> Bool {
        if usb {
            let compact = name.uppercased().filter { $0.isLetter || $0.isNumber }
            return EndpointHint.classify(name: name, bluetooth: false, usb: true) == .usbReceiver ||
                compact.hasPrefix("DJIMIC") || compact.hasPrefix("DJIWIRELESSMIC") ||
                compact.hasPrefix("WIRELESSMICRX") || compact.hasPrefix("WIRELESSMICROPHONERX")
        }
        return DeviceInventory.isMic(name: name, transport: transport) && MicModel.bluetoothCandidate(name) == model
    }

    static func available() -> [Self] {
        ((try? AudioHardwareSystem.shared.devices) ?? []).compactMap { device in
            guard let kind = try? device.transportType,
                  [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(kind),
                  let name = try? device.name, let uid = try? device.uid, !uid.isEmpty else { return nil }
            let endpoint = Self(id: uid, deviceID: device.id, name: name, transport: kind)
            guard MicModel.allCases.contains(where: endpoint.matches), (try? device.isAlive) == true,
                  (try? device.streams.contains { try $0.direction == .input }) == true else { return nil }
            return endpoint
        }
    }
}
