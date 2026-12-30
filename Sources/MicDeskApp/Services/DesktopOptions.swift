import AppKit
import Carbon.HIToolbox
import MicDeskCore
import Observation
import ServiceManagement
import UserNotifications

enum DesktopOption {
    static let setupComplete = "micdock.setupComplete"
    static let startHidden = "micdock.startHidden"
    static let showCharge = "micdock.menuCharge"
    static let muteKey = "micdock.muteKey"
    static let lowCharge = "micdock.lowCharge"
    static let lostConnection = "micdock.lostConnection"

    /// The first run and explicit navigation must always have a window.
    static func startInMenu(_ defaults: UserDefaults, recordings: Bool) -> Bool {
        !recordings && defaults.bool(forKey: setupComplete) && defaults.bool(forKey: startHidden)
    }
}

/// Latch low battery until a genuine recharge or a new capture. Missing reports,
/// including a transport reconnect, do not rearm the notification.
struct DeviceAlerts {
    private var low = false
    private var lost = false

    mutating func lowCharge(_ value: ClosedRange<Int>?) -> Bool {
        guard let value else { return false }
        if value.lowerBound >= 25 { low = false }
        guard !low, value.upperBound <= 20 else { return false }
        low = true
        return true
    }

    mutating func disconnected(wasLive: Bool, intentional: Bool) -> Bool {
        guard !lost, wasLive, !intentional else { return false }
        lost = true
        return true
    }

    mutating func recovered() { lost = false }
}

@MainActor @Observable
final class DesktopOptions: NSObject, UNUserNotificationCenterDelegate {
    private let preferences: UserDefaults
    private let hotKey = MuteHotKey()
    @ObservationIgnored var mute: (() -> Void)?
    @ObservationIgnored private var captureEnabled = false
    private(set) var keyConflict = false
    var muteKey: Bool {
        didSet {
            preferences.set(muteKey, forKey: DesktopOption.muteKey)
            syncHotKey(virtualMic: captureEnabled)
        }
    }
    private(set) var login = SMAppService.Status.notRegistered
    private(set) var changingLogin = false
    private(set) var loginError = false
    private(set) var noticeDenied = false
    private(set) var changingNotices = false
    private(set) var lowCharge: Bool
    private(set) var lostConnection: Bool
    @ObservationIgnored private var alerts = DeviceAlerts()

    init(_ defaults: UserDefaults) {
        preferences = defaults
        muteKey = defaults.bool(forKey: DesktopOption.muteKey)
        lowCharge = defaults.bool(forKey: DesktopOption.lowCharge)
        lostConnection = defaults.bool(forKey: DesktopOption.lostConnection)
        super.init()
    }

    func refresh() async {
        login = SMAppService.mainApp.status
        if lowCharge || lostConnection || noticeDenied {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            noticeDenied = settings.authorizationStatus == .denied
        }
    }

    func setLogin(_ enabled: Bool) async {
        guard !changingLogin else { return }
        changingLogin = true
        defer { changingLogin = false }
        loginError = false
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() }
            else { try await service.unregister() }
        } catch { loginError = true }
        login = service.status
    }

    enum Notice: String { case battery, connection }

    func setNotice(_ notice: Notice, enabled: Bool) async {
        guard !changingNotices else { return }
        changingNotices = true
        defer { changingNotices = false }
        if enabled {
            let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            noticeDenied = allowed != true
            guard !noticeDenied else { return }
        }
        switch notice {
        case .battery:
            lowCharge = enabled
            preferences.set(enabled, forKey: DesktopOption.lowCharge)
        case .connection:
            lostConnection = enabled
            preferences.set(enabled, forKey: DesktopOption.lostConnection)
        }
        if !enabled {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notice.rawValue])
        }
    }

    func beginCapture() { alerts = DeviceAlerts() }
    func recovered() { alerts.recovered() }

    func battery(_ range: ClosedRange<Int>?, model: MicModel, zh: Bool) {
        guard lowCharge, alerts.lowCharge(range) else { return }
        notify(.battery, title: model.displayName, body: zh ? "电量已降至 20% 或以下，请及时充电。" : "Battery at 20% or less. Charge your mic soon.")
    }

    func disconnected(_ model: MicModel, wasLive: Bool, intentional: Bool, retrying: Bool, zh: Bool) {
        guard lostConnection, alerts.disconnected(wasLive: wasLive, intentional: intentional) else { return }
        let message = retrying
            ? (zh ? "连接中断。正在等待原麦克风重新连接。" : "Connection lost. Waiting for the same microphone to reconnect.")
            : (zh ? "音频输入中断，请检查设备连接。" : "Audio input stopped. Check your connection.")
        notify(.connection, title: model.displayName, body: message)
    }

    private func notify(_ notice: Notice, title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // No notification sound over a meeting or recording.
        center.add(UNNotificationRequest(identifier: notice.rawValue, content: content, trigger: nil)) { _ in }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }

    func syncHotKey(virtualMic: Bool) {
        captureEnabled = virtualMic
        if muteKey && virtualMic {
            keyConflict = !hotKey.start { [weak self] in self?.mute?() }
        } else {
            hotKey.stop()
            keyConflict = false
        }
    }
}

/// Register one system shortcut, never monitor the keyboard. The handler and
/// registration are scoped to an enabled virtual input and removed on shutdown.
@MainActor
private final class MuteHotKey {
    private static let signature: OSType = 0x4D44434B // MDCK
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?

    func start(_ action: @escaping () -> Void) -> Bool {
        guard key == nil else { return true }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let installed = InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            return MainActor.assumeIsolated {
                guard status == noErr, id.signature == MuteHotKey.signature, id.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                Unmanaged<MuteHotKey>.fromOpaque(context).takeUnretainedValue().action?()
                return noErr
            }
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return false }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey | cmdKey),
                                        id, target, 0, &key)
        guard result == noErr else { stop(); return false }
        self.action = action
        return true
    }

    func stop() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
        action = nil
    }
    isolated deinit { stop() }
}
