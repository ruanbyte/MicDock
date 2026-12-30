import AVFoundation
import ServiceManagement
import SwiftUI

struct PreferencesView: View {
    @Bindable var desk: DeskController
    @AppStorage("micdesk.appearance") private var theme = Appearance.system
    private var zh: Bool { desk.zh }

    var body: some View {
        TabView(selection: $desk.preferencesTab) {
            GeneralPreferences(desk: desk)
                .tabItem { Label(zh ? "通用" : "General", systemImage: "gearshape") }
                .tag(DeskController.PreferencesTab.general)
            ControlPreferences(options: desk.options, zh: zh)
                .tabItem { Label(zh ? "按键与提醒" : "Controls & Alerts", systemImage: "bell") }
                .tag(DeskController.PreferencesTab.controls)
            PermissionPreferences(desk: desk)
                .tabItem { Label(zh ? "权限" : "Permissions", systemImage: "hand.raised") }
                .tag(DeskController.PreferencesTab.permissions)
            MaintenancePreferences(desk: desk)
                .tabItem { Label(zh ? "应用与驱动" : "App & Driver", systemImage: "shippingbox") }
                .tag(DeskController.PreferencesTab.maintenance)
        }
        .formStyle(.grouped)
        .frame(width: 516, height: 414)
        .preferredColorScheme(theme.scheme)
        .environment(\.locale, Locale(identifier: zh ? "zh-Hans" : "en"))
        .task { await desk.options.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await desk.options.refresh() }
        }
    }
}

struct GeneralPreferences: View {
    @Bindable var desk: DeskController
    @AppStorage("micdesk.appearance") private var theme = Appearance.system
    @AppStorage("micdesk.showModel") private var showModel = true
    @AppStorage(DesktopOption.startHidden) private var startHidden = false
    @AppStorage(DesktopOption.showCharge) private var charge = false
    private var zh: Bool { desk.zh }

    var body: some View {
        let options = desk.options
        Form {
            Section {
                Toggle(zh ? "登录时启动 MicDock" : "Open MicDock at login", isOn: Binding(
                    get: { options.login == .enabled || options.login == .requiresApproval },
                    set: { enabled in Task { await options.setLogin(enabled) } }
                )).disabled(options.changingLogin)
                if options.login == .requiresApproval || options.loginError {
                    HStack {
                        Text(options.loginError
                             ? (zh ? "无法更新登录项，请检查应用位置和系统设置。" : "Check the app location and Login Items.")
                             : (zh ? "需要在登录项中允许 MicDock。" : "Allow MicDock in Login Items."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(zh ? "登录项…" : "Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Toggle(zh ? "启动时只显示菜单栏图标" : "Start in the menu bar only", isOn: $startHidden)
            } footer: {
                Text(zh ? "启动或唤醒时只识别设备，不自动收音。" : "MicDock detects devices at launch and wake. Audio stays off.")
            }
            Section {
                Picker(zh ? "外观" : "Appearance", selection: $theme) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.name(zh)).tag($0) }
                }
                Picker(zh ? "语言" : "Language", selection: $desk.language) {
                    ForEach(DeskLanguage.allCases, id: \.self) { Text($0.name(zh)).tag($0) }
                }
                Toggle(zh ? "显示 3D 模型" : "Show 3D model", isOn: $showModel)
                Toggle(zh ? "在菜单栏显示麦克风电量" : "Show mic battery in the menu bar", isOn: $charge)
            }
            Section {
                Toggle(zh ? "连接麦克风时保留系统输入和输出" : "Keep audio devices when connecting a mic",
                       isOn: Bindable(desk.routeGuard).enabled)
            } footer: {
                Text(zh ? "防止蓝牙连接时切走原来的麦克风、扬声器和提示音。" :
                        "Keep the current input, output and sound effects when Bluetooth connects.")
            }
        }.formStyle(.grouped)
    }
}

struct ControlPreferences: View {
    @Bindable var options: DesktopOptions
    let zh: Bool
    @AppStorage(SendHint.progressKey) private var showProgress = true

    private func notice(_ kind: DesktopOptions.Notice, _ on: Bool) -> Binding<Bool> {
        Binding(get: { on }, set: { enabled in Task { await options.setNotice(kind, enabled: enabled) } })
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $options.muteKey) {
                    HStack {
                        Text(zh ? "全局切换虚拟麦克风静音" : "Mute or unmute the virtual mic")
                        Spacer()
                        Text("⌃⌥⌘M").monospaced().foregroundStyle(.secondary)
                            .accessibilityLabel("Control Option Command M")
                    }
                }
                if options.keyConflict {
                    Text(zh ? "快捷键已被占用，请释放后重新开启。" : "Shortcut unavailable. Free it, then turn this setting on again.")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text(zh ? "快捷键" : "Shortcut")
            } footer: {
                Text(zh ? "仅在虚拟麦克风开启时生效。本地录音不受影响。" :
                        "Only active while the virtual mic is on. Local recording continues normally.")
            }
            Section {
                Toggle(zh ? "显示听写和转写进度" : "Show dictation and transcription progress", isOn: $showProgress)
            } footer: {
                Text(zh ? "关闭进度提示后，仍会显示发送确认和安全提醒。" :
                        "Review, confirmation and safety prompts stay visible even when progress is hidden.")
            }
            Section {
                Toggle(zh ? "麦克风电量降至 20%" : "Mic battery at 20% or less",
                       isOn: notice(.battery, options.lowCharge))
                Toggle(zh ? "收音时意外断开" : "Connection lost during capture",
                       isOn: notice(.connection, options.lostConnection))
                if options.noticeDenied {
                    HStack {
                        Text(zh ? "请在系统通知中允许 MicDock。" : "Allow MicDock in Notifications.").foregroundStyle(.secondary)
                        Spacer()
                        Button(zh ? "通知设置…" : "Notifications…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } header: {
                Text(zh ? "通知" : "Notifications")
            } footer: {
                Text(zh ? "收音时静默提醒。仅部分机型提供电量。" :
                        "Silent alerts during capture. Battery reporting depends on the transmitter.")
            }.disabled(options.changingNotices)
        }.formStyle(.grouped)
    }
}

struct PermissionPreferences: View {
    let desk: DeskController
    @State private var audio = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibility = DictationChord.allowed
    private var zh: Bool { desk.zh }

    var body: some View {
        Form {
            permission(zh ? "蓝牙" : "Bluetooth", enabled: desk.inventory.access == .allowedAlways,
                       note: zh ? "查看、连接蓝牙麦克风。不需要时可使用 USB 接收器。" :
                            "Find and connect Bluetooth mics. USB receivers work without it.") {
                if desk.inventory.access == .notDetermined { desk.inventory.requestAccess() }
                else { DiagnosticCheck.Settings.bluetoothPrivacy.open() }
            }
            permission(zh ? "麦克风" : "Microphone", enabled: audio == .authorized,
                       note: zh ? "通过 USB 或系统音频输入收音时使用。蓝牙直连不需要此权限。" :
                            "For USB and macOS audio inputs. Direct Bluetooth works without it.") {
                if audio == .notDetermined {
                    Task {
                        _ = await AVCaptureDevice.requestAccess(for: .audio)
                        audio = AVCaptureDevice.authorizationStatus(for: .audio)
                    }
                } else { DiagnosticCheck.Settings.microphone.open() }
            }
            permission(zh ? "辅助功能" : "Accessibility", enabled: accessibility,
                       note: zh ? "使用听写快捷键和核对发送目标。仅录音无需开启。" :
                            "For dictation shortcuts and checking where a message would go. Optional for recording.") {
                if !accessibility { _ = CGRequestPostEventAccess() }
                if accessibility || !DictationChord.allowed { DiagnosticCheck.Settings.accessibility.open() }
                accessibility = DictationChord.allowed
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            audio = AVCaptureDevice.authorizationStatus(for: .audio)
            accessibility = DictationChord.allowed
        }
    }

    private func permission(_ title: String, enabled: Bool, note: String, action: @escaping () -> Void) -> some View {
        Section {
            HStack {
                Text(title)
                Spacer()
                if enabled {
                    Label(zh ? "已允许" : "Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                Button(enabled ? (zh ? "管理…" : "Manage…") : (zh ? "设置…" : "Set up…"), action: action)
            }
        } footer: { Text(note).fixedSize(horizontal: false, vertical: true) }
    }
}
