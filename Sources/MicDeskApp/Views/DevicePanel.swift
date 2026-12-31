import MicDeskCore
import MicDeskRoute
import MicDeskStudio
import SwiftUI

struct DevicePanel: View {
    @Bindable var desk: DeskController
    @AppStorage("micdesk.showModel") private var showModel = true
    @Environment(\.colorScheme) private var scheme
    private var zh: Bool { desk.zh }
    private var dark: Bool { scheme == .dark }

    var body: some View {
        HStack(spacing: 0) {
            if showModel {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 9) {
                        DeviceChoice(desk: desk)
                        LiveStatus(desk: desk)
                    }.padding(.horizontal, 32).padding(.top, 32)
                    DeviceStage(model: desk.model, chinese: zh, state: desk.lamp)
                        .id(desk.model).padding(.horizontal, 10).padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background((dark ? Color.graphite : .porcelain).ignoresSafeArea())
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: desk.updates.pendingVersion == nil ? 16 : 10) {
                    MicDockTitle().fixedSize()
                    Spacer(minLength: 0)
                    if let version = desk.updates.pendingVersion {
                        UpdateOffer(version: version, zh: zh, enabled: desk.updates.canCheck, review: desk.updates.check)
                    }
                    Button { desk.select(.recordings) } label: {
                        ViewThatFits(in: .horizontal) {
                            Label(zh ? "录音库" : "Recordings", systemImage: "waveform").fixedSize()
                            Image(systemName: "waveform")
                        }
                        .font(.system(size: 14, weight: .medium))
                    }.buttonStyle(.plain).keyboardShortcut("l", modifiers: .command)
                        .accessibilityLabel(zh ? "录音库" : "Recordings")
                        .help(zh ? "录音库" : "Recordings")
                    PreferencesMenu(desk: desk)
                }
                if !showModel {
                    VStack(alignment: .leading, spacing: 6) {
                        DeviceChoice(desk: desk, compact: true)
                        LiveStatus(desk: desk)
                    }
                        .padding(.top, 22)
                }
                ViewThatFits(in: .vertical) {
                    controls
                    ScrollView { controls }
                }
                AudioControls(desk: desk, compact: false).padding(.top, 14)
            }
            .padding(.horizontal, 32).padding(.vertical, 30)
            .frame(minWidth: 438, idealWidth: 478, maxWidth: showModel ? 560 : 680, maxHeight: .infinity)
            .frame(maxWidth: .infinity)
        }
        .onAppear { desk.refreshPermissions() }
    }

    private var tight: Bool { desk.soundWarning != nil || !desk.missingPermissions.isEmpty }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: tight ? 8 : 14)
            if desk.soundWarning != nil {
                SoundReminder(desk: desk).padding(.bottom, 8)
            }
            PermissionReminder(desk: desk).padding(.bottom, tight ? 8 : 0)
            SourceRow(desk: desk)
            Divider().padding(.vertical, tight ? 9 : 17)
            RouteToggle(desk: desk, compact: false)
            if !desk.live || !desk.previewKeysOnly {
                Divider().padding(.vertical, tight ? 9 : 17)
                Button { desk.select(.remote) } label: {
                    HStack(spacing: 14) {
                        RowIcon(name: "keyboard")
                        Text(desk.previewKeysOnly ? (zh ? "试按按键" : "Preview buttons") : (zh ? "按键与快捷键" : "Button shortcuts")).font(.system(size: 15, weight: .semibold))
                        Spacer()
                        if desk.usesDictation {
                            Text(zh ? "听写" : "Dictation").foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer(minLength: tight ? 8 : 26)
            HStack {
                Text(zh ? "输入电平" : "Input level").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(desk.usesInput ? (zh ? "输出 48 kHz  ·  单声道" : "Output 48 kHz  ·  Mono") : (zh ? "48 kHz  ·  单声道" : "48 kHz  ·  Mono"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            AudioMeter(desk: desk, compact: false).padding(.top, tight ? 7 : 13)
            Spacer(minLength: tight ? 8 : 17)
            Text(desk.detail)
                .font(.callout).foregroundStyle(desk.message == nil ? Color.secondary : .orange)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: tight ? 16 : 34, alignment: .bottomLeading)
        }
    }
}

private struct RowIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name).font(.system(size: 18, weight: .medium))
            .frame(width: 26).accessibilityHidden(true)
    }
}

struct ConnectionRow: View {
    let desk: DeskController
    private var zh: Bool { desk.zh }
    var body: some View {
        HStack(spacing: 14) {
            RowIcon(name: "antenna.radiowaves.left.and.right")
            VStack(alignment: .leading, spacing: 4) {
                Text(zh ? "蓝牙连接" : "Bluetooth").font(.system(size: 15, weight: .semibold))
                Text(desk.needsAccess ? (zh ? "尚无法查看设备" : "Device status unavailable")
                     : desk.reconnecting || desk.changingLink != nil ? desk.status : desk.connectionLabel(for: desk.model))
                    .foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            if !desk.needsAccess {
                if desk.linkFailed {
                    Button(zh ? "设置" : "Settings") { settings() }
                }
                if desk.changingLink != nil {
                    ProgressView().controlSize(.small)
                } else {
                    action.disabled(!desk.canChangeSource)
                        .help(desk.canChangeSource ? desk.linkTitle :
                            (zh ? "先停止录音并关闭虚拟麦克风" : "Stop recording and turn off the virtual microphone first"))
                }
            }
        }
    }

    @ViewBuilder private var action: some View {
        let targets = desk.linkTargets
        if targets.count > 1 {
            Menu(desk.linkTitle) {
                ForEach(targets) { peer in
                    Button(peer.model.displayName + " · " + String(peer.id.suffix(5))) { Task { await desk.toggleLink(peer) } }
                }
            }.fixedSize()
        } else if let peer = targets.first {
            Button(desk.linkTitle) { Task { await desk.toggleLink(peer) } }
        } else {
            Button(desk.inventory.paired.contains(desk.model) ? (zh ? "设置" : "Settings") : desk.linkTitle) { settings() }
        }
    }

    private func settings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct RestoreBluetooth: View {
    let desk: DeskController
    var body: some View {
        HStack {
            Label(desk.zh ? "模拟音频" : "Demo audio", systemImage: "waveform")
            Spacer()
            Button(desk.zh ? "返回蓝牙" : "Use Bluetooth") { desk.bluetooth = true }
                .disabled(!desk.canChangeSource)
        }
    }
}

struct RouteToggle: View {
    @Bindable var desk: DeskController
    let compact: Bool
    var dismissMenu: (() -> Void)? = nil
    @Environment(\.openSettings) private var settings
    private var installed: Bool? { desk.driver.snapshot?.live }
    private var zh: Bool { desk.zh }
    private var hint: String {
        if !desk.live { return zh ? "模拟音频不发送到其他应用" : "Unavailable in demo mode" }
        if desk.ambiguousBluetooth && !desk.systemInput { return desk.detail }
        if installed == false { return zh ? "未检测到虚拟输入驱动" : "Input driver unavailable" }
        if desk.muted { return zh ? "虚拟麦克风已静音" : "Virtual mic muted" }
        if desk.hasReader && desk.ready {
            return zh ? "应用正在读取 \(desk.inputName)" : "An app is using \(desk.inputName)"
        }
        if desk.systemInput && desk.reconnecting { return zh ? "正在重连" : "Reconnecting" }
        if desk.systemInput && !desk.ready { return zh ? "正在连接麦克风…" : "Connecting to microphone…" }
        if desk.systemInput { return zh ? "在目标应用中选择 \(desk.inputName)" : "Select \(desk.inputName) in your app" }
        return zh ? "在听写或会议应用中使用 \(desk.inputName)" : "Use \(desk.inputName) for dictation and calls"
    }
    var body: some View {
        HStack(spacing: 14) {
            RowIcon(name: "microphone.and.signal.meter")
            VStack(alignment: .leading, spacing: 4) {
                Text(zh ? "虚拟麦克风" : "Virtual microphone").font(.system(size: 15, weight: .semibold))
                if !compact || installed == false || desk.systemInput {
                    Text(hint).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if desk.systemInput && desk.ready {
                Button { desk.toggleMute() } label: {
                    Image(systemName: desk.muted ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(desk.muted ? Color.orange : Color.secondary)
                }.buttonStyle(.plain)
                    .accessibilityLabel(desk.muted ? (zh ? "取消静音" : "Unmute") : (zh ? "静音" : "Mute"))
                    .help(zh ? "仅切换虚拟麦克风静音，不影响本地录音" : "Mute the virtual mic only. Local recording is unaffected.")
            }
            if installed == false && !desk.systemInput {
                Button(zh ? "驱动设置…" : "Driver Settings…") {
                    desk.preferencesTab = .maintenance
                    dismissMenu?()
                    settings()
                    NSApp.activate()
                }
            } else {
                Toggle(zh ? "虚拟麦克风" : "Virtual microphone", isOn: Binding(get: { desk.systemInput }, set: { desk.setVirtualMic($0) }))
                .labelsHidden().toggleStyle(.switch)
                .disabled(desk.maintenanceLocked || desk.changingLink != nil || desk.finishing || !desk.live || ((desk.ambiguousBluetooth || desk.missingInput || desk.awaitingTrialLink) && !desk.systemInput) || desk.needsAccess || ((installed == false || desk.reconnecting) && !desk.systemInput))
                .help(hint)
            }
        }
    }
}

struct AudioMeter: View {
    let desk: DeskController
    let compact: Bool

    static func fraction(_ peak: Float) -> CGFloat {
        guard peak.isFinite && peak > 0 else { return 0 }
        return min(1, max(0, CGFloat(1 + log10(Double(peak)) / 3)))
    }
    var body: some View {
        let peak = desk.sample.peak
        let db = peak > 0 ? String(format: "%.1f dBFS", desk.sample.peakDB) : "— dBFS"
        VStack(spacing: 8) {
            if !compact {
                HStack(spacing: 16) {
                    let history = desk.sample.history
                    Canvas { ctx, size in
                        let step = size.width / CGFloat(history.count)
                        for (i, x) in history.enumerated() {
                            let height = max(2, size.height * Self.fraction(x))
                            let rect = CGRect(x: CGFloat(i)*step, y: (size.height-height)/2, width: step*0.62, height: height)
                            ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(x > 0 ? .accentColor : .secondary.opacity(0.45)))
                        }
                    }.frame(height: 38)
                    Text(db).font(.system(size: 14, weight: .medium, design: .monospaced))
                        .frame(width: 94, alignment: .trailing)
                }
            }
            let level = Self.fraction(peak)
            Canvas { ctx, size in
                let count = compact ? 36 : 54
                let step = size.width / CGFloat(count)
                for i in 0..<count {
                    let t = CGFloat(i) / CGFloat(count)
                    let tint: Color = t >= 0.9 ? .red : t >= 0.8 ? .orange : .green
                    let rect = CGRect(x: step*CGFloat(i), y: 0, width: step-2, height: size.height)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(t < level ? tint : (t >= 0.8 ? tint.opacity(0.18) : Color.secondary.opacity(0.17))))
                }
            }.frame(height: compact ? 12 : 15)
            HStack(spacing: 0) {
                ForEach(0..<7) { i in
                    if i > 0 { Spacer(minLength: 0) }
                    Text(i == 0 ? "−60" : String(i*10-60))
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(desk.zh ? "输入峰值" : "Input peak").accessibilityValue(db)
    }
}

struct AudioControls: View {
    let desk: DeskController
    let compact: Bool
    private var zh: Bool { desk.zh }
    var body: some View {
        HStack(spacing: 12) {
            if desk.needsAccess {
                Button { desk.inventory.requestAccess() } label: {
                    Label(desk.accessAction, systemImage: "lock.shield")
                        .frame(maxWidth: .infinity, minHeight: compact ? 34 : 44)
                }.buttonStyle(TransportStyle(red: false))
            } else if desk.endingRecording || desk.finishing {
                Text(desk.zh ? "正在结束…" : "Finishing…").frame(maxWidth: .infinity, minHeight: height)
            } else if desk.wantsRecording && (desk.reconnecting || !desk.recording) {
                Button { desk.endRecording() } label: {
                    Label(desk.reconnecting ? (zh ? "取消续录" : "Cancel resume") : (zh ? "取消录音" : "Cancel recording"), systemImage: "xmark")
                        .frame(maxWidth: .infinity, minHeight: height)
                }.buttonStyle(TransportStyle(red: false))
            } else if desk.recording {
                Text(Take.clock(Double(desk.recordedSeconds))).font(.body.monospacedDigit().bold())
                    .foregroundStyle(desk.recordingPaused ? Color.secondary : Color.red)
                Button { desk.togglePause() } label: {
                    Image(systemName: desk.recordingPaused ? "play.fill" : "pause.fill")
                        .frame(minWidth: 24, minHeight: 22)
                }.accessibilityLabel(desk.recordingPaused ? (zh ? "继续录音" : "Resume") : (zh ? "暂停录音" : "Pause"))
                Button { desk.endRecording() } label: {
                    Label(zh ? "停止录音" : "Stop recording", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity, minHeight: height)
                }.buttonStyle(TransportStyle(red: true))
            } else {
                Button { desk.startRecording() } label: {
                    HStack(spacing: 8) {
                        Circle().fill(Color(red: 1, green: 0.23, blue: 0.2)).frame(width: 12, height: 12)
                        Text(desk.live ? (zh ? "录音" : "Record") : (zh ? "录制模拟音频" : "Record demo"))
                    }.frame(maxWidth: .infinity, minHeight: height)
                }.buttonStyle(TransportStyle(red: false))
                    .disabled(!desk.canRecord)
                    .opacity(desk.canRecord ? 1 : 0.45)
                    .help(zh ? "直接录音，停止后自动保存到录音库" : "Record now and save automatically when stopped")
            }
        }
    }
    private var height: CGFloat { compact ? 36 : 44 }
}

private struct TransportStyle: ButtonStyle {
    let red: Bool
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .foregroundStyle(red || scheme == .light ? Color.white : Color.black)
            .background(red ? Color(red: 0.83, green: 0.16, blue: 0.14) : scheme == .dark ? .white : Color(white: 0.12),
                        in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct SourceRow: View {
    let desk: DeskController
    private var zh: Bool { desk.zh }

    @ViewBuilder var body: some View {
        if !desk.live {
            RestoreBluetooth(desk: desk)
        } else {
            let inputs = desk.availableInputs
            let showChoice = desk.usesInput || !inputs.isEmpty || desk.trial
            VStack(alignment: .leading, spacing: 17) {
                if showChoice {
                    HStack(spacing: 14) {
                        RowIcon(name: "waveform")
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(zh ? "音频来源" : "Source").font(.system(size: 15, weight: .semibold))
                                Spacer(minLength: 4)
                                selection(inputs)
                            }
                            Text(explanation).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if desk.bluetooth { Divider() }
                }
                if desk.bluetooth { ConnectionRow(desk: desk) }
            }
        }
    }

    private var explanation: String {
        if desk.bluetooth {
            if desk.trial { return zh ? "实验性直连，建议优先使用 USB 接收器。" : "Experimental. USB is recommended." }
            return zh ? "直连发射器，支持电量和配对键。" : "Direct audio with battery and button controls."
        }
        if let input = desk.endpoint {
            if input.usb { return zh ? "通过 USB 接收器收音。按键需单独验证。" : "USB receiver audio. Verify its button separately." }
            return zh ? "由 macOS 提供音频，不支持电量和按键。" : "Audio only. No battery or button controls."
        }
        if !desk.availableInputs.isEmpty { return zh ? "选择麦克风或 USB 接收器。" : "Choose a mic or USB receiver." }
        if desk.trial { return zh ? "连接 USB 接收器，或试用蓝牙直连。" : "Connect a USB receiver or try direct Bluetooth." }
        return zh ? "请将 USB 接收器连接到 Mac。" : "Connect a USB receiver to your Mac."
    }

    private func selection(_ inputs: [MicEndpoint]) -> some View {
        let direct = zh ? "蓝牙直连" : "Direct Bluetooth"
        let title = desk.bluetooth ? direct : desk.endpoint?.sourceName(zh, among: inputs)
            ?? (zh ? "选择输入…" : "Select input…")
        return Menu {
            if desk.supportsDirect {
                let note = desk.trial ? (zh ? "实验性" : "Experimental") : (zh ? "音频与按键" : "Audio + controls")
                option(direct + " · " + note, .direct)
            }
            ForEach(inputs) { input in
                let suffix = input.usb ? "" : (zh ? " · 仅音频" : " · Audio only")
                option(input.sourceName(zh, among: inputs) + suffix, .input(input))
            }
            if inputs.isEmpty && desk.supportsDirect {
                option(zh ? "等待 USB 接收器" : "Wait for USB receiver", .input(nil))
            }
            if !inputs.isEmpty || desk.supportsDirect { Divider() }
            Button(zh ? "刷新输入" : "Refresh inputs") { desk.inventory.refresh() }
        } label: { Text(title).lineLimit(1) }
        .fixedSize().disabled(!desk.canChangeSource)
        .accessibilityLabel((zh ? "音频来源，" : "Source, ") + title)
        .help(desk.canChangeSource ? explanation : (zh ? "请先停止录音并关闭虚拟麦克风。" :
                                                    "Stop recording and turn off the virtual mic to change source."))
    }

    private func option(_ label: String, _ choice: DeskController.Source) -> some View {
        Toggle(label, isOn: Binding(get: { desk.source == choice }, set: { if $0 { desk.choose(choice) } }))
    }
}
