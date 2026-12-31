import MicDeskCore
import MicDeskStudio
import SwiftUI

extension MicModel {
    var symbol: String {
        switch self {
        case .mini, .mini2, .mini2S: "square.circle"
        default: "mic"
        }
    }
}

enum Appearance: String, CaseIterable {
    case system, light, dark
    var scheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
    func name(_ zh: Bool) -> String {
        switch self {
        case .system: zh ? "跟随系统" : "System"
        case .light: zh ? "浅色" : "Light"
        case .dark: zh ? "深色" : "Dark"
        }
    }
}

extension Color {
    static let graphite = Color(red: 0.105, green: 0.112, blue: 0.126)
    static let porcelain = Color(red: 0.932, green: 0.928, blue: 0.918)
    static let ice = Color(red: 0.46, green: 0.79, blue: 1)
}

struct DesktopWindow: View {
    let desk: DeskController
    @AppStorage("micdesk.appearance") private var theme = Appearance.system
    @Environment(\.colorScheme) private var scheme
    private var zh: Bool { desk.zh }

    var body: some View {
        Group {
            switch desk.page {
            case .device: DevicePanel(desk: desk)
            case .health: secondary { HealthView(history: desk.history, zh: desk.zh) }
            case .recordings: secondary { RecordingsView(desk: desk) }
            case .setup: SetupView(desk: desk)
            case .diagnostics: secondary {
                TroubleshootView(desk: desk, showPerformance: { desk.select(.health) }, showButtons: { desk.select(.remote) })
            }
            case .remote, .buttonPreview: secondary {
                if desk.previewKeysOnly || desk.page == .buttonPreview {
                    RemoteStudio(model: desk.model, chinese: zh, paused: desk.remotePaused)
                } else {
                    ScrollView { HardwareControls(desk: desk).frame(maxWidth: .infinity) }
                }
            }
            }
        }
        .frame(minWidth: 852, minHeight: 562)
        .background(scheme == .dark ? Color(white: 0.078) : Color(nsColor: .textBackgroundColor))
        .preferredColorScheme(theme.scheme)
        .tint(scheme == .dark ? Color.ice : .accentColor)
        .environment(\.locale, Locale(identifier: zh ? "zh-Hans" : "en"))
    }

    private func secondary<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                let back: DeskPage = desk.page == .buttonPreview ? .remote : desk.page == .health ? .diagnostics : .device(desk.model)
                Button { desk.select(back) } label: {
                    Label(back == .remote ? (zh ? "按键设置" : "Button controls") :
                        back == .diagnostics ? (zh ? "自查" : "Troubleshoot") : (zh ? "返回收音台" : "Back to input"),
                          systemImage: "chevron.left")
                        .font(.headline)
                }.buttonStyle(.plain).keyboardShortcut(.escape, modifiers: [])
                Spacer()
                if desk.active {
                    LiveStatus(desk: desk)
                    if desk.page == .remote {
                        Button(zh ? "管理音频" : "Audio controls") { desk.select(.device(desk.model)) }
                    }
                }
                if desk.page == .diagnostics {
                    Text(zh ? "自查" : "Troubleshoot").font(.headline)
                }
                if desk.page == .remote && !desk.previewKeysOnly {
                    Menu {
                        Button(zh ? "离线试按…" : "Preview buttons offline…", systemImage: "hand.tap") { desk.select(.buttonPreview) }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .accessibilityLabel(zh ? "更多选项" : "More options")
                }
                if desk.page == .buttonPreview || (desk.page == .remote && desk.previewKeysOnly) {
                    Toggle(zh ? "暂停试按" : "Pause preview", isOn: Bindable(desk).remotePaused)
                        .toggleStyle(.switch).controlSize(.small)
                }
            }.padding(.horizontal, 26).frame(height: 52)
            Divider()
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct DeviceChoice: View {
    let desk: DeskController
    var compact = false
    @State private var notice: DeskController.MicSwitchNotice?
    private var zh: Bool { desk.zh }

    var body: some View {
        Menu {
            ForEach(DeskController.models, id: \.self) { device in
                Button {
                    notice = desk.requestMicSwitch(to: device)
                } label: {
                    Label(desk.micMenuName(device), systemImage: device == desk.model ? "checkmark" : device.symbol)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(desk.model.displayName)
                    .font(.system(size: compact ? 17 : 29, weight: .bold))
                    .tracking(compact ? -0.25 : -0.85)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: compact ? 10 : 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: compact ? 18 : 23, height: compact ? 18 : 23)
                    .background(.quaternary.opacity(0.65), in: Circle())
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(zh ? "切换麦克风" : "Switch microphone")
        .accessibilityHint(zh ? "选择其他麦克风" : "Choose another microphone")
        .alert(title, isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }),
               presenting: notice) { item in
            if case let .confirm(request) = item {
                Button(zh ? "关闭并切换" : "Turn Off & Switch", role: .destructive) {
                    Task { notice = await desk.confirmMicSwitch(request) }
                }
                Button(zh ? "取消" : "Cancel", role: .cancel) {}
            } else {
                Button(zh ? "好" : "OK", role: .cancel) {}
            }
        } message: { item in
            Text(message(for: item))
        }
    }

    private var title: String {
        if case let .confirm(request) = notice {
            return zh ? "切换到 \(request.target.displayName)？" : "Switch to \(request.target.displayName)?"
        }
        return zh ? "暂时无法切换麦克风" : "Can’t switch mics right now"
    }

    private func message(for item: DeskController.MicSwitchNotice) -> String {
        switch item {
        case .confirm:
            zh ? "虚拟麦克风会关闭，其他应用将收不到声音。切换后请手动开启。"
               : "This turns off the virtual mic. Apps using it will hear silence until you turn it back on."
        case .recording:
            zh ? "请先停止并保存录音，再切换麦克风。" : "Stop and save your recording before switching mics."
        case .dictation:
            zh ? "请先结束听写或退出发送确认。" : "Finish dictation or dismiss Review & Send first."
        case .verifying:
            zh ? "请先完成或取消接收器按键验证。" : "Finish or cancel the receiver button test first."
        case .busy:
            zh ? "麦克风状态已改变。请稍后重新选择。" : "The mic status changed. Choose a mic again in a moment."
        }
    }
}

struct LiveStatus: View {
    let desk: DeskController
    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(desk.status).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
            if let range = desk.battery, desk.ready && desk.bluetooth {
                ChargeLabel(range: range, zh: desk.zh)
            } else if !desk.active && desk.bluetooth && !desk.ambiguousBluetooth && !desk.previewKeysOnly && desk.changingLink == nil && desk.inventory.connected.contains(desk.model) {
                Image(systemName: "battery.0percent").overlay { Text("?").font(.system(size: 9, weight: .bold)) }
                    .foregroundStyle(.secondary)
                    .help(desk.zh ? "开启虚拟麦克风或录音后读取电量" : "Battery available when the virtual mic or recording is on")
                    .accessibilityLabel(desk.zh ? "待机时未读取电量" : "Battery unavailable in standby")
            }
        }
    }
    private var color: Color {
        if desk.linkFailed && !desk.active { return .red }
        if desk.ambiguousBluetooth || desk.reconnecting || desk.recordingPaused || (desk.active && !desk.ready) { return .orange }
        if desk.recording { return .red }
        if desk.ready { return desk.live ? .green : .purple }
        if desk.bluetooth && desk.changingLink == nil && desk.inventory.connected.contains(desk.model) { return .green }
        return .secondary
    }
}

struct PreferencesMenu: View {
    @Bindable var desk: DeskController
    private var zh: Bool { desk.zh }
    var body: some View {
        Menu {
            SettingsLink { Label(zh ? "设置…" : "Settings…", systemImage: "gearshape") }
                .keyboardShortcut(",", modifiers: .command)
            Button(zh ? "使用引导…" : "Setup guide…", systemImage: "book") { desk.select(.setup) }
            Button(zh ? "自查…" : "Troubleshoot…", systemImage: "stethoscope") { desk.select(.diagnostics) }
            if CommandLine.arguments.contains("--developer") {
                Divider()
                Button(zh ? "模拟音频" : "Demo audio") { desk.bluetooth = false }
                    .disabled(!desk.canChangeSource || !desk.bluetooth)
            }
            Divider()
            if desk.updates.available {
                UpdateButton(updates: desk.updates, zh: zh)
            }
            Button(zh ? "关于 MicDock" : "About MicDock") { NSApp.orderFrontStandardAboutPanel(nil) }
            Button(zh ? "退出 MicDock" : "Quit MicDock") { NSApp.terminate(nil) }.disabled(desk.shelf.busy)
        } label: {
            Image(systemName: "gearshape").font(.system(size: 16, weight: .medium))
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .accessibilityLabel(zh ? "设置" : "Settings")
    }
}

struct DeskMenu: View {
    @Bindable var desk: DeskController
    @Environment(\.openWindow) private var open
    @Environment(\.openSettings) private var settings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("micdesk.appearance") private var theme = Appearance.system
    private var zh: Bool { desk.zh }
    private func reveal(_ page: DeskPage) {
        desk.select(page)
        dismiss()
        open(id: "desktop")
        NSApp.activate()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    DeviceChoice(desk: desk, compact: true)
                    LiveStatus(desk: desk)
                }
                if let version = desk.updates.pendingVersion {
                    Spacer(minLength: 0)
                    UpdateOffer(version: version, zh: zh, enabled: desk.updates.canCheck) {
                        dismiss()
                        NSApp.activate()
                        desk.updates.check()
                    }
                }
            }
            SourceRow(desk: desk)
            if desk.live {
                Divider()
                RouteToggle(desk: desk, compact: true, dismissMenu: { dismiss() })
            }
            SoundReminder(desk: desk)
            PermissionReminder(desk: desk, dismissMenu: { dismiss() })
            AudioMeter(desk: desk, compact: true)
            if desk.usesInput || desk.trial || desk.linkFailed || desk.needsAccess || desk.message != nil || desk.dictationNotice != nil || desk.lastSaved != nil || desk.reconnecting || (desk.active && !desk.ready) {
                Text(desk.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AudioControls(desk: desk, compact: true)
            Divider()
            HStack(spacing: 18) {
                Button(zh ? "打开 MicDock" : "Open MicDock") { reveal(desk.needsSetup ? .setup : .device(desk.model)) }
                Spacer()
                Button { reveal(.diagnostics) } label: { Image(systemName: "stethoscope") }
                    .accessibilityLabel(zh ? "自查" : "Troubleshoot")
                    .help(zh ? "自查" : "Troubleshoot")
                Button { reveal(.recordings) } label: { Image(systemName: "waveform") }
                    .accessibilityLabel(zh ? "录音库" : "Recordings")
                    .help(zh ? "录音库" : "Recordings")
                Button {
                    dismiss()
                    settings()
                    NSApp.activate()
                } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel(zh ? "设置" : "Settings")
                    .help(zh ? "设置" : "Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .accessibilityLabel(zh ? "退出" : "Quit")
                    .help(zh ? "退出" : "Quit")
                    .keyboardShortcut("q").disabled(desk.shelf.busy)
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .onAppear { desk.refreshPermissions() }
        .frame(width: 306)
        .padding(18)
        .preferredColorScheme(theme.scheme)
        .environment(\.locale, Locale(identifier: zh ? "zh-Hans" : "en"))
    }
}
