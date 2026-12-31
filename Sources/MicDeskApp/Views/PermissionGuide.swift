import SwiftUI

struct PermissionRow: View {
    let desk: DeskController
    let permission: MicPermission
    var manage = false
    @State private var opening = false
    @State private var failed = false
    private var zh: Bool { desk.zh }
    private var state: MicPermission.State { desk.status(of: permission) }
    private var icon: String {
        switch permission {
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .microphone: "mic"
        case .accessibility: "accessibility"
        }
    }

    private var note: String {
        if state == .restricted {
            return zh ? "此 Mac 限制了访问，请联系管理员。" : "Access is restricted on this Mac. Contact your administrator."
        }
        switch permission {
        case .bluetooth:
            return zh ? "蓝牙直连时查找和连接麦克风。" : "Find and connect your mic over Bluetooth."
        case .microphone:
            return zh ? "仅 USB 接收器和系统音频输入需要。" : "Only for USB receivers and macOS audio inputs."
        case .accessibility:
            let purpose = zh ? "按键听写和核对发送目标。只录音可跳过。" : "For dictation shortcuts and checking the chat before sending. Skip for recording only."
            guard state != .allowed else { return purpose }
            return purpose + (zh ? "在「\(MicPermission.accessibilityPane(zh))」中开启 MicDock。" :
                                " Enable MicDock in \(MicPermission.accessibilityPane(zh)).")
        }
    }

    private var label: String {
        switch state {
        case .allowed: zh ? "已允许" : "Allowed"
        case .restricted: zh ? "受限" : "Restricted"
        case .pending: desk.requires(permission) ? (zh ? "待授权" : "Needs access") : (zh ? "可选" : "Optional")
        case .denied:
            permission == .accessibility && !desk.requires(permission) ? (zh ? "可选" : "Optional") : (zh ? "未允许" : "Not allowed")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(permission.name(zh)).font(.headline)
                    if state == .allowed {
                        Label(label, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Text(label).foregroundStyle(desk.requires(permission) ? Color.primary : .secondary)
                    }
                }
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if manage || state != .allowed {
                Button(state == .allowed ? (zh ? "管理…" : "Manage…") :
                        state == .pending ? (zh ? "允许…" : "Allow…") : (zh ? "去设置…" : "Set Up…")) {
                    opening = true
                    Task {
                        failed = !(await desk.requestPermission(permission))
                        opening = false
                    }
                }
                .fixedSize()
                .disabled(opening || state == .restricted)
                .accessibilityHint(permission.name(zh))
            }
        }
        .alert(zh ? "无法打开系统设置" : "Couldn’t open System Settings", isPresented: $failed) {
            Button(zh ? "好" : "OK") {}
        } message: {
            Text(zh ? "请前往系统设置 → 隐私与安全性。" : "Go to System Settings → Privacy & Security.")
        }
    }
}

struct PermissionList: View {
    let desk: DeskController
    var manage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            ForEach(MicPermission.allCases, id: \.self) { permission in
                if permission != .bluetooth { Divider() }
                PermissionRow(desk: desk, permission: permission, manage: manage)
            }
        }
        .onAppear { desk.refreshPermissions() }
    }
}

struct PermissionReminder: View {
    let desk: DeskController
    var dismissMenu: (() -> Void)?
    @Environment(\.openSettings) private var settings
    private var zh: Bool { desk.zh }

    var body: some View {
        // Bluetooth already has a dedicated primary action in AudioControls.
        let missing = desk.missingPermissions.filter { $0 != .bluetooth }
        if !missing.isEmpty {
            HStack(spacing: 9) {
                Image(systemName: "lock").foregroundStyle(.orange).accessibilityHidden(true)
                Text(missing.count > 1 ? (zh ? "麦克风和听写权限待设置" : "Mic and dictation access needed") :
                    missing.first == .accessibility ? (zh ? "按键听写需要辅助功能权限" : "Dictation needs Accessibility access") :
                    (zh ? "此来源需要麦克风权限" : "This input needs microphone access"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(zh ? "设置权限…" : "Permissions…") {
                    desk.preferencesTab = .permissions
                    dismissMenu?()
                    settings()
                    NSApp.activate()
                }.fixedSize().controlSize(.small)
            }
        }
    }
}

struct SoundReminder: View {
    let desk: DeskController
    private var zh: Bool { desk.zh }

    var body: some View {
        if let warning = desk.soundWarning {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: warning.hasOutput ? "speaker.slash.fill" : "info.circle")
                    .foregroundStyle(warning.hasOutput ? Color.orange : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    if warning.hasOutput {
                        Text(zh ? "声音正输出到麦克风，可能听不到。请改用耳机或扬声器。" :
                                "Sound is going to the mic. Switch to headphones or speakers to hear your Mac.")
                            .fontWeight(.medium)
                    }
                    if warning.hasInput {
                        Text(zh ? "系统默认输入是实体麦克风。要让静音生效，请在相应 App 里单独选择 \(desk.inputName)。" :
                                "Your Mac defaults to the physical mic. Choose \(desk.inputName) in each app to use its mute control.")
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(zh ? "声音设置…" : "Sound…") { DiagnosticCheck.Settings.sound.open() }
                    .controlSize(.small).fixedSize()
            }
            .font(.callout)
        }
    }
}
