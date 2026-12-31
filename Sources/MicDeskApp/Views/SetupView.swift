import MicDeskCore
import MicDeskStudio
import SwiftUI

struct SetupView: View {
    enum Step: Int, CaseIterable { case permissions, connect, audio, buttons }
    let desk: DeskController
    @State private var step: Step
    @State private var failedToOpen = false
    @AppStorage("micdesk.showModel") private var showModel = true
    @Environment(\.colorScheme) private var scheme
    private var zh: Bool { desk.zh }

    init(desk: DeskController, startingAt step: Step = .permissions) {
        self.desk = desk
        _step = State(initialValue: step)
    }

    private var title: String {
        switch step {
        case .permissions: zh ? "设置访问权限" : "Set up permissions"
        case .connect: zh ? "连接麦克风" : "Connect your mic"
        case .audio: zh ? "声音与听写" : "Sound and Dictation"
        case .buttons: zh ? "用按键开始听写" : "Dictate with a button"
        }
    }

    private var device: some View {
        VStack(alignment: .leading, spacing: 9) {
            DeviceChoice(desk: desk, compact: !showModel)
            LiveStatus(desk: desk)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if showModel {
                VStack(alignment: .leading, spacing: 0) {
                    device.padding(.horizontal, 32).padding(.top, 32)
                    DeviceStage(model: desk.model, chinese: zh, state: desk.lamp)
                        .padding(.horizontal, 10).padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background((scheme == .dark ? Color.graphite : Color.porcelain).ignoresSafeArea())
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    MicDockTitle()
                    Spacer()
                    Text("\(step.rawValue + 1) / \(Step.allCases.count)")
                        .monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel(zh ? "第 \(step.rawValue + 1) 步，共\(Step.allCases.count) 步" : "Step \(step.rawValue + 1) of \(Step.allCases.count)")
                }
                if !showModel { device.padding(.top, 18) }
                if desk.soundWarning != nil {
                    SoundReminder(desk: desk)
                        .padding(.vertical, 12)
                    Divider()
                }
                Spacer(minLength: 16)
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView { content }
                }
                Spacer(minLength: 16)
                navigation
            }
            .padding(.horizontal, 32).padding(.vertical, 30)
            .frame(minWidth: 464, idealWidth: 500, maxWidth: showModel ? 534 : 640, maxHeight: .infinity)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: desk.inventory.connected) { _, _ in
            if step == .connect || step == .permissions { desk.suggestConnectedDevice() }
        }
        .alert(zh ? "无法打开系统设置" : "Couldn’t open System Settings", isPresented: $failedToOpen) {
            Button(zh ? "好" : "OK") {}
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text(title).font(.system(size: 26, weight: .semibold)).tracking(-0.55)
                .accessibilityAddTraits(.isHeader)
            switch step {
            case .permissions:
                note(zh ? "只开启你要用的功能。授权不会开始收音，稍后也能在「设置 → 权限」中更改。" :
                          "Choose the features you need. Granting access won’t turn on your mic. You can make changes in Settings → Permissions.")
                PermissionList(desk: desk)
            case .connect: connect
            case .audio: audio
            case .buttons: buttons
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var connect: some View {
        if desk.needsAccess {
            note(zh ? "用麦克风开会、听写或录音。允许蓝牙访问后可查看设备，收音由你手动开启。" :
                      "Use your mic for calls, dictation or recording. Allow Bluetooth to find it. You decide when audio starts.")
            if desk.inventory.access != .notDetermined { note(desk.detail) }
            Button(desk.accessAction) { desk.inventory.requestAccess() }.controlSize(.large)
            if !desk.availableInputs.isEmpty {
                Divider()
                SourceRow(desk: desk)
            }
        } else {
            if desk.usesInput && desk.permissions.microphone != .allowed {
                PermissionRow(desk: desk, permission: .microphone)
                Divider()
            }
            if desk.bluetooth && !desk.inventory.paired.contains(desk.model) {
                note(zh ? "选择你的型号。首次连接请先在 Mac 的蓝牙设置中配对。" :
                            "Choose your model. For the first connection, pair it in Bluetooth settings.")
            }
            SourceRow(desk: desk)
            if desk.linkFailed || desk.message != nil {
                Text(desk.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            RouteToggle(desk: desk, compact: false)
            if desk.systemInput {
                AudioMeter(desk: desk, compact: true)
                if desk.recording {
                    note(desk.detail)
                } else {
                    note(zh ? "说句话检查电平。离开引导后仍会收音，不会保存文件。" :
                         "Speak to check the level. The mic stays on when you leave. No file is saved.")
                }
            } else if desk.wantsRecording || desk.recording {
                note(desk.detail)
            } else {
                note(zh ? "只需本地录音？直接点「跳过」，无需开启虚拟麦克风。" :
                         "Only recording a file? Choose Skip. You can leave the virtual mic off.")
            }
        }
    }

    @ViewBuilder private var audio: some View {
        note(zh ? "蓝牙连接后，Mac 可能把输入和输出都切到麦克风。请分别检查这两项。" :
                  "Connecting a Bluetooth mic can change both input and output. Check each setting separately.")
        setting("mic", zh ? "声音 → 输入" : "Sound → Input",
                zh ? "系统输入只是默认值。可以只在某个 App 里选 \(desk.inputName)。直接用实体麦克风的 App 不受 \(desk.inputName) 静音控制。" :
                    "Each app can override the Mac default. Select \(desk.inputName) in the app you want to mute. Apps using the physical mic bypass \(desk.inputName) mute.",
                .sound)
        setting("speaker.wave.2", zh ? "声音 → 输出" : "Sound → Output",
                zh ? "保留耳机或扬声器。选到发射器可能听不见声音。" :
                    "Keep your headphones or speakers selected. Audio may be inaudible through the transmitter.", .sound)
        setting("keyboard", zh ? "键盘 → 听写 → 麦克风来源" : "Keyboard → Dictation → Microphone source",
                zh ? "系统听写单独选麦。指定 \(desk.inputName) 可固定来源，关闭时听写也会静音。自动选择可能用到其他麦克风。" :
                    "Dictation has its own input. Choose \(desk.inputName) to lock it in, and keep it on. Automatic may use another mic.", .keyboard)
    }

    @ViewBuilder private var buttons: some View {
        if desk.previewKeysOnly {
            note(zh ? "当前来源只传输音频。要使用配对键，请在音频来源中选择蓝牙直连。" :
                      "This source carries audio only. Choose Direct Bluetooth to use the Link button.")
        } else {
            note(desk.receiverControls
                ? (zh ? "使用 USB 接收器时，先在按键设置中验证按键。仅录音可以跳过。" :
                        "Using a USB receiver? Verify its button in Button controls first. Skip this for recording only.")
                : (zh ? "可将配对键设为听写。收音时按一下开始，再按一下停止。也可以改为静音或录音。" :
                        "Assign the Link button to dictation. While the mic is on, press once to start and again to stop. You can also choose mute or record."))
            if let warning = desk.model.linkWarning(chinese: zh) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            PermissionRow(desk: desk, permission: .accessibility)
            note(zh ? "使用「检查并发送」时，发送前会请你确认整个输入框的内容。" :
                     "Review & Send asks you to confirm the entire draft before sending.")
            Button(zh ? "设置按键…" : "Set up buttons…") { desk.finishSetup(buttons: true) }
        }
        note(zh ? "以后可在齿轮菜单重新打开引导或运行自查。" :
                 "You can reopen this guide or troubleshoot from the gear menu.")
    }

    private func setting(_ icon: String, _ name: String, _ description: String,
                         _ page: DiagnosticCheck.Settings) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { failedToOpen = !page.open() } label: {
                HStack(spacing: 8) {
                    Image(systemName: icon).frame(width: 18)
                    Text(name).font(.headline)
                    Image(systemName: "arrow.up.forward").font(.caption.bold()).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain).help(zh ? "打开系统设置" : "Open System Settings")
            note(description).padding(.leading, 26)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    private var navigation: some View {
        HStack(spacing: 16) {
            if step != .permissions {
                Button(zh ? "上一步" : "Back") { step = Step(rawValue: step.rawValue - 1) ?? .permissions }
                    .buttonStyle(.plain)
            }
            Spacer()
            if step != .buttons {
                Button(zh ? "跳过" : "Skip") { desk.finishSetup() }.buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Button {
                switch step {
                case .permissions: step = .connect
                case .connect: step = .audio
                case .audio: step = .buttons
                case .buttons: desk.finishSetup()
                }
            } label: {
                Text(step == .buttons ? (zh ? "完成" : "Done") : (zh ? "继续" : "Continue"))
                    .frame(minWidth: 84)
            }.controlSize(.large).keyboardShortcut(.defaultAction)
        }.disabled(desk.finishing)
    }
}
