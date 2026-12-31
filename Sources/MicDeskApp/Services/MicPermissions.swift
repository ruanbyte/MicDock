import AppKit
import AVFoundation
import CoreBluetooth

enum MicPermission: CaseIterable {
    case bluetooth, microphone, accessibility

    enum State { case pending, allowed, denied, restricted }

    func name(_ zh: Bool) -> String {
        switch self {
        case .bluetooth: zh ? "蓝牙" : "Bluetooth"
        case .microphone: zh ? "麦克风" : "Microphone"
        case .accessibility: zh ? "辅助功能" : "Accessibility"
        }
    }

    static func accessibilityPane(_ zh: Bool, os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        if os.majorVersion > 27 || (os.majorVersion == 27 && os.minorVersion >= 3) {
            return zh ? "系统与App保护覆盖" : "System & App Protection Override"
        }
        if os.majorVersion == 27 { return zh ? "设备控制和数据访问" : "Device Control and Data Access" }
        return accessibility.name(zh)
    }

    var settings: DiagnosticCheck.Settings {
        switch self {
        case .bluetooth: .bluetoothPrivacy
        case .microphone: .microphone
        case .accessibility: .accessibility
        }
    }
}

/// Bluetooth authorization already belongs to DeviceInventory. Read the two
/// remaining permissions without triggering a prompt or opening an input.
struct PermissionReadings: Equatable {
    let microphone: MicPermission.State
    let accessibility: Bool

    static func current() -> Self {
        let microphone: MicPermission.State = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .notDetermined: .pending
        case .restricted: .restricted
        default: .denied
        }
        // Posting a shortcut alone doesn't authorize checking another app's draft.
        return Self(microphone: microphone, accessibility: AXIsProcessTrusted())
    }
}

extension DeskController {
    func status(of permission: MicPermission) -> MicPermission.State {
        switch permission {
        case .bluetooth:
            switch inventory.access {
            case .allowedAlways: .allowed
            case .notDetermined: .pending
            case .restricted: .restricted
            default: .denied
            }
        case .microphone: permissions.microphone
        case .accessibility: permissions.accessibility ? .allowed : .denied
        }
    }

    func requires(_ permission: MicPermission) -> Bool {
        switch permission {
        case .bluetooth: bluetooth
        case .microphone: usesInput
        case .accessibility: usesDictation
        }
    }

    var missingPermissions: [MicPermission] {
        MicPermission.allCases.filter { requires($0) && status(of: $0) != .allowed }
    }

    /// Called only from an explicit user action. Returning from Settings never
    /// resumes a shortcut, starts a recording or changes the chosen source.
    func requestPermission(_ permission: MicPermission) async -> Bool {
        refreshPermissions()
        if permission == .bluetooth { inventory.refresh() }
        switch (permission, status(of: permission)) {
        case (.bluetooth, .pending):
            inventory.requestAccess()
        case (.microphone, .pending):
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refreshPermissions()
        case (.accessibility, .denied):
            // The SDK imports kAXTrustedCheckOptionPrompt as mutable global state.
            let prompt = "AXTrustedCheckOptionPrompt"
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            // The user may grant access with both windows open, without
            // activating MicDock again. Only watch after an explicit request.
            Task { [weak self] in
                for _ in 0..<60 {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { return }
                    self.refreshPermissions()
                    if self.permissions.accessibility { return }
                }
            }
            return permission.settings.open()
        default:
            return permission.settings.open()
        }
        return true
    }
}

enum SoundWarning: Equatable {
    case input, output, both

    init?(input: Bool, output: Bool) {
        switch (input, output) {
        case (true, true): self = .both
        case (true, false): self = .input
        case (false, true): self = .output
        default: return nil
        }
    }

    var hasInput: Bool { self != .output }
    var hasOutput: Bool { self != .input }
}
