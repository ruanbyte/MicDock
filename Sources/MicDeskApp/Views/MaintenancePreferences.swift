import SwiftUI

struct UpdateButton: View {
    let updates: MicDockUpdates
    let zh: Bool
    var body: some View {
        Button(updates.pendingVersion.map { zh ? "查看 \($0) 更新…" : "Review Update \($0)…" }
               ?? (zh ? "检查更新…" : "Check for Updates…")) { updates.check() }
            .disabled(!updates.canCheck)
    }
}

struct UpdateOffer: View {
    let version: String
    let zh: Bool
    let enabled: Bool
    let review: () -> Void

    var body: some View {
        Button(action: review) {
            Label(zh ? "更新" : "Update", systemImage: "arrow.down.circle.fill")
                .font(.callout.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .disabled(!enabled)
        .accessibilityLabel(zh ? "查看 MicDock \(version) 更新" : "Review MicDock \(version) update")
        .help(enabled ? (zh ? "查看 \(version) 更新…" : "Review update \(version)…")
                      : (zh ? "请先结束当前任务再更新。" : "Finish the current task before updating."))
    }
}

struct MaintenancePreferences: View {
    let desk: DeskController
    var body: some View {
        MaintenanceForm(desk: desk, snapshot: desk.driver.snapshot,
                        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
            .onAppear { desk.driver.refresh() }
    }
}

struct MaintenanceForm: View {
    let desk: DeskController
    let snapshot: DriverSnapshot?
    let version: String
    private var zh: Bool { desk.zh }
    private var blocked: Bool { desk.busyForMaintenance || desk.maintenanceLocked }
    private typealias Operation = DriverSnapshot.Operation
    private struct Request {
        let action: Operation
        let expected: DriverSnapshot
    }
    @State private var request: Request?
    @State private var showConfirmation = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Label("MicDock \(version)", systemImage: "app")
                    Spacer()
                    if desk.updates.available { UpdateButton(updates: desk.updates, zh: zh) }
                }
                if desk.updates.available {
                    Toggle(zh ? "自动检查更新" : "Automatically check for updates",
                           isOn: Bindable(desk.updates).automatic)
                }
            } footer: {
                if desk.updates.available {
                    Text(zh ? "自动检查开启时，MicDock 会在启动时及每 4 小时向 GitHub 检查更新。有新版时，主窗口会显示「更新」按钮。确认后才会下载和安装。"
                            : "When enabled, MicDock checks GitHub at launch and every 4 hours. An Update button appears in the main window. Downloads and installation require your approval.")
                } else if desk.updates.failedToStart {
                    Text(zh ? "更新服务未能启动，请重新打开 MicDock。" : "The update service couldn’t start. Reopen MicDock.")
                } else {
                    Text(zh ? "本机版。打开新版 MicDock 安装包即可更新。" : "Update this local build by opening a newer MicDock installer.")
                }
            }
            Section {
                if let snapshot { driverRow(snapshot) }
                else { ProgressView().controlSize(.small) }
            } header: {
                Text(zh ? "虚拟麦克风" : "Virtual microphone")
            } footer: {
                if blocked {
                    Text(zh ? "请先结束收音、录音和播放，待当前操作完成后再维护驱动。" :
                         "Finish capture, recording or playback and wait for current tasks to finish before making changes.")
                } else if let snapshot {
                    Text(note(snapshot)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .alert(title, isPresented: $showConfirmation, presenting: request) { item in
            if item.action == .remove && item.expected.defaultInput != false {
                Button(zh ? "声音设置…" : "Sound Settings…") { DiagnosticCheck.Settings.sound.open() }
            } else {
                Button(zh ? "打开安装器并退出" : "Open Installer & Quit") {
                    Task {
                        await desk.driver.open(item.action, expected: item.expected, busy: {
                            desk.busyForMaintenance || desk.updates.isBusy
                        })
                    }
                }
            }
            Button(zh ? "取消" : "Cancel", role: .cancel) {}
        } message: { item in
            Text(confirm(item))
        }
        .alert(zh ? "未开始维护" : "Driver maintenance paused",
               isPresented: Binding(get: { desk.driver.failure != nil }, set: { if !$0 { desk.driver.failure = nil } }),
               presenting: desk.driver.failure) { _ in
            Button(zh ? "好" : "OK") { desk.driver.refresh() }
        } message: { problem in
            switch problem {
            case .busy: Text(zh ? "请先结束收音并关闭正在使用虚拟麦克风的应用，再重试。" :
                            "Finish capture and close apps using the virtual mic, then try again.")
            case .changed: Text(zh ? "驱动或系统输入状态已改变，请检查后重试。" : "The driver or default input changed. Review the status and try again.")
            case .unavailable: Text(zh ? "无法验证或打开安装包，请使用完整的 MicDock 安装包。" :
                                    "Couldn’t verify or open the package. Use the full MicDock installer.")
            }
        }
    }

    private func ask(_ operation: Operation, _ snapshot: DriverSnapshot) {
        request = Request(action: operation, expected: snapshot)
        showConfirmation = true
    }

    private func driverRow(_ state: DriverSnapshot) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "microphone.and.signal.meter").font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("MicDock Input" + (state.release.map { "  " + $0.version } ?? ""))
                Text(status(state)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if state.included != nil && state.status != .unknown {
                if state.status != .newer {
                    Button(actionLabel(state) + "…") { ask(.install, state) }
                        .disabled(blocked)
                }
                if state.release != nil {
                    Menu {
                        if state.status != .newer {
                            Button(zh ? "恢复备份…" : "Restore Backup…") { ask(.restore, state) }
                            Divider()
                        }
                        Button(zh ? "移除驱动…" : "Remove Driver…", role: .destructive) { ask(.remove, state) }
                    } label: {
                        Label(zh ? "更多驱动选项" : "More driver options", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(zh ? "更多驱动选项" : "More driver options")
                    .help(zh ? "更多驱动选项" : "More driver options")
                    .disabled(blocked)
                }
            }
        }
    }

    private func actionLabel(_ state: DriverSnapshot) -> String {
        switch state.status {
        case .missing, .removed: zh ? "安装" : "Install"
        case .upgrade: zh ? "更新" : "Update"
        default: zh ? "修复" : "Repair"
        }
    }

    private func status(_ state: DriverSnapshot) -> String {
        switch state.status {
        case .missing: zh ? "未安装" : "Not installed"
        case .ready: zh ? "可用" : "Ready"
        case .upgrade: zh ? "有可用更新" : "Update available"
        case .removed, .restart: zh ? "等待重新载入" : "Reload pending"
        case .newer: zh ? "已安装较新版本" : "Newer version installed"
        case .unknown: zh ? "无法验证驱动" : "Driver not recognized"
        case .damaged: zh ? "需要修复" : "Repair needed"
        }
    }

    private func note(_ state: DriverSnapshot) -> String {
        switch state.status {
        case .removed, .restart:
            return zh ? "请在方便时重启 Mac，让更改生效。若仍不可用，再尝试修复。" :
                "Restart your Mac when convenient to finish applying changes. If the driver still isn’t available, try Repair."
        case .unknown:
            return zh ? "为保护现有音频设备，MicDock 不会覆盖无法识别的驱动。" :
                "MicDock won’t overwrite an unrecognized audio driver."
        case .missing:
            return zh ? "在其他应用中使用 MicDock 需要安装驱动。本地录音无需安装。" :
                "Install the driver to use MicDock in other apps. Local recording works without it."
        default:
            return zh ? "维护时会打开 macOS 安装器。MicDock 不会自动重启音频服务。" :
                "Driver changes use the macOS Installer. MicDock won’t automatically restart audio services."
        }
    }

    private var title: String {
        guard let item = request else { return "" }
        switch item.action {
        case .install: return zh ? "\(actionLabel(item.expected))虚拟麦克风驱动？" : "\(actionLabel(item.expected)) the virtual mic driver?"
        case .restore: return zh ? "恢复驱动备份？" : "Restore the driver backup?"
        case .remove:
            if item.expected.defaultInput != false {
                return zh ? "请先选择其他系统输入" : "Choose another system input first"
            }
            return zh ? "移除虚拟麦克风驱动？" : "Remove the virtual mic driver?"
        }
    }

    private func confirm(_ item: Request) -> String {
        if item.action == .remove && item.expected.defaultInput != false {
            return zh ? "请确认系统输入已切换到其他麦克风，再移除驱动。也请检查听写和会议应用的麦克风设置。" :
                "Set another microphone as your system input before removing the driver. Check Dictation and call settings, too."
        }
        let detail: String
        switch item.action {
        case .install: detail = zh ? "系统输入和输出设置会保留。" : "Your input and output settings will be preserved."
        case .restore: detail = zh ? "安装器只会恢复有效的驱动备份。" : "Installer can only restore a valid driver backup."
        case .remove: detail = zh ? "其他应用将无法选用 MicDock。已有录音会保留。" : "Other apps will lose access to the virtual mic. Your recordings will be kept."
        }
        return detail + (zh ? " 安装器会请求管理员授权。可能需要稍后重启 Mac。" : " Installer requires administrator approval. You may need to restart your Mac later.")
    }
}
