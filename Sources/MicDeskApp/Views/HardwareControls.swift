import SwiftUI
import UniformTypeIdentifiers

struct HardwareControls: View {
    @Bindable var desk: DeskController
    @State private var allowed = DictationChord.allowed
    private var zh: Bool { desk.zh }

    private func mapping(_ label: String, _ value: Binding<LinkAction>) -> some View {
        LabeledContent(label) {
            Picker(label, selection: value) {
                ForEach(LinkAction.allCases, id: \.self) { Text($0.name(zh)).tag($0) }
            }.labelsHidden().frame(width: 228)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(desk.receiverControls ? (zh ? "接收器按键" : "Receiver button") :
                        (zh ? "配对键" : "Link button")).font(.title2.bold())
                Spacer()
                Text(desk.model.displayName).foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                mapping(zh ? "单击" : "Single press", $desk.singleAction)
                if desk.allowsMultiPress {
                    Divider()
                    mapping(zh ? "双击" : "Double press", $desk.doubleAction)
                    Divider()
                    mapping(zh ? "三击" : "Triple press", $desk.tripleAction)
                } else if desk.receiverControls {
                    ReceiverControls(desk: desk)
                }
                if let warning = desk.model.linkWarning(chinese: zh) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            if desk.usesDictation {
                DictationOptions(desk: desk)
                if desk.canConfigureSend {
                    Divider()
                    ReviewOptions(desk: desk)
                }
                if let notice = desk.dictationNotice, allowed {
                    Text(notice).foregroundStyle(.orange)
                }
                if !allowed {
                    HStack {
                        Label(zh ? "发送快捷键需要辅助功能权限" : "Allow shortcuts in Accessibility", systemImage: "lock")
                        Spacer()
                        Button(zh ? "允许…" : "Allow…") {
                            _ = CGRequestPostEventAccess()
                            allowed = DictationChord.allowed
                            if !allowed, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
            if desk.allowsMultiPress && (desk.doubleAction != .off || desk.tripleAction != .off) {
                Text(zh ? "启用连按后，较短的手势会等待约半秒。" : "Shorter gestures wait about half a second for another press.").foregroundStyle(.secondary)
            }
            if !desk.receiverControls && (!desk.ready || !desk.bluetooth) {
                Text(zh ? "开启蓝牙直连收音后即可使用实体键。" : "Turn on the virtual mic or record over direct Bluetooth to use the button.").foregroundStyle(.secondary)
            }
        }
        .task(id: desk.usesDictation) {
            guard desk.usesDictation else { return }
            while !Task.isCancelled {
                allowed = DictationChord.allowed
                if allowed { break }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            allowed = DictationChord.allowed
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 500, alignment: .leading).padding(24)
    }
}

private struct DictationOptions: View {
    @Bindable var desk: DeskController
    private var zh: Bool { desk.zh }
    private var automatic: Bool { desk.dictationTarget == .inApp }

    // Switching modes keeps both the app list and the last shared tool.
    private var byApp: Binding<Bool> {
        Binding(get: { automatic }, set: { useApps in
            guard useApps != automatic else { return }
            desk.dictationTarget = useApps ? .inApp : desk.sharedTarget
        })
    }

    private var tool: Binding<DictationFallback> {
        Binding(get: {
            switch desk.dictationTarget {
            case .inApp: desk.fallbackTarget
            case .system: .system
            case .voiceInk: .voiceInk
            case .global: .global
            }
        }, set: { value in
            if automatic {
                desk.fallbackTarget = value
            } else {
                switch value {
                case .system: desk.dictationTarget = .system
                case .voiceInk: desk.dictationTarget = .voiceInk
                case .global: desk.dictationTarget = .global
                case .off: break
                }
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(zh ? "听写" : "Dictation").font(.headline)
            Picker(zh ? "听写模式" : "Dictation mode", selection: byApp) {
                Text(zh ? "按应用自动切换" : "Automatic by app").tag(true)
                Text(zh ? "所有应用共用一个工具" : "One tool for all apps").tag(false)
            }.pickerStyle(.segmented).labelsHidden()

            HStack(spacing: 10) {
                Text(automatic ? (zh ? "未列出的应用" : "Unlisted apps") : (zh ? "听写工具" : "Dictation tool"))
                Spacer()
                if tool.wrappedValue == .voiceInk, let chord = desk.voiceShortcut {
                    Text(chord.display).monospaced().foregroundStyle(.secondary)
                }
                Picker(automatic ? (zh ? "未列出的应用" : "Unlisted apps") : (zh ? "听写工具" : "Dictation tool"),
                       selection: tool) {
                    if automatic { Text(zh ? "不启用" : "Off").tag(DictationFallback.off) }
                    Text(zh ? "系统听写" : "macOS Dictation").tag(DictationFallback.system)
                    Text("VoiceInk").tag(DictationFallback.voiceInk)
                    Text(zh ? "自定义快捷键" : "Custom shortcut").tag(DictationFallback.global)
                }.labelsHidden().fixedSize()
            }
            switch tool.wrappedValue {
            case .off: EmptyView()
            case .system:
                SystemDictationNote(desk: desk)
            case .voiceInk:
                VoiceInkNote(desk: desk, available: desk.voiceShortcut != nil)
            case .global:
                CustomDictationTool(desk: desk)
            }

            if automatic {
                Divider()
                AppShortcuts(desk: desk)
            }
        }
    }
}

private struct SystemDictationNote: View {
    let desk: DeskController
    private var zh: Bool { desk.zh }
    var body: some View {
        Text(zh ? "在「系统设置 → 键盘」中开启听写，选择 \(desk.inputName)。支持连按两次 Control 或应用菜单中的听写命令。" :
             "Enable Dictation in System Settings → Keyboard and select \(desk.inputName). Use the double-Control shortcut or an app with Dictation in its menu.")
            .font(.callout).foregroundStyle(.secondary)
    }
}

private struct VoiceInkNote: View {
    let desk: DeskController
    private var zh: Bool { desk.zh }
    let available: Bool
    var body: some View {
        if available {
            Text(zh ? "在 VoiceInk 中选择 \(desk.inputName) 作为输入，并关闭自动发送，以便先检查文字。" :
                 "Choose \(desk.inputName) as the input in VoiceInk. Turn off Auto Send there so you can review the text first.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Text(zh ? "请先在 VoiceInk 中为切换或混合模式设置自定义快捷键。" :
                 "Set a custom shortcut in VoiceInk using Toggle or Hybrid mode.")
                .font(.callout).foregroundStyle(.orange)
        }
    }
}

private struct CustomDictationTool: View {
    @Bindable var desk: DeskController
    @State private var invalidApp = false
    private var zh: Bool { desk.zh }

    private func chooseProvider() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.message = zh ? "选择接收此全局快捷键的听写工具。" : "Choose the dictation app that uses this global shortcut."
        guard panel.runModal() == .OK else { return }
        guard let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty,
              id != Bundle.main.bundleIdentifier, id != DictationChord.voiceID,
              !DictationApp.known.contains(id) else {
            invalidApp = true
            return
        }
        invalidApp = false
        desk.customProviderID = id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent(zh ? "全局快捷键" : "Global shortcut") {
                Picker(zh ? "全局快捷键" : "Global shortcut", selection: $desk.dictationLetter) {
                    ForEach(DictationChord.alphabet, id: \.self) { Text("⌃⌥" + $0).tag($0) }
                }.labelsHidden().fixedSize()
            }
            HStack(spacing: 8) {
                if let id = desk.customProviderID {
                    let provider = DictationApp(id: id)
                    AppBadge(app: provider)
                    Text(provider.name).lineLimit(1)
                    Button {
                        invalidApp = false
                        desk.customProviderID = nil
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel((zh ? "移除 " : "Remove ") + provider.name)
                } else {
                    Text(zh ? "听写应用（可选）" : "Dictation app (optional)")
                }
                Spacer(minLength: 8)
                Button(zh ? "选择应用…" : "Choose app…") { chooseProvider() }
            }
            if invalidApp {
                Text(zh ? "请选择独立的听写工具。使用 VoiceInk 时，请直接选择 VoiceInk。" : "Choose a dictation tool. For VoiceInk, select VoiceInk directly in the menu.")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text(zh ? "在 Typeless 等听写工具里设置相同的切换快捷键，选择 \(desk.inputName) 作为输入并关闭自动发送。" :
                 "Set the same toggle shortcut in a tool such as Typeless. Select \(desk.inputName) as its input and turn off auto-send.")
                .font(.callout).foregroundStyle(.secondary)
            Text(desk.customProviderID == nil ?
                (zh ? "未选择应用时只能听写。要使用「检查并发送」，请在上方选择听写应用。" :
                 "Dictation only. Choose an app above to use Review & Send.") :
                (zh ? "请保持听写应用运行。MicDock 需要确认该应用开始和停止收音才能显示小飞机。" :
                 "Keep the app running. Review & Send requires MicDock to detect when it starts and stops listening."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(14).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ReviewOptions: View {
    @Bindable var desk: DeskController
    private var zh: Bool { desk.zh }

    private var instructions: String {
        let choices = desk.reviewTiming.first == .review ?
            (zh ? "金色时短按检查整条消息，蓝色时短按续写。" : "Press on gold to review the entire message or blue to continue. ") :
            (zh ? "蓝色时短按续写，金色时短按检查整条消息。" : "Press on blue to continue or gold to review the entire message. ")
        let confirm = desk.receiverControls ?
            (zh ? "接收器无法区分发射器，发送时请点击 Mac 上的绿色按钮。" :
             "A receiver can’t identify the transmitter. Click the green button on your Mac to confirm.") :
            (zh ? "变绿后再按确认，超时保留草稿。" : "Press again on green to confirm. Wait to keep your draft.")
        return choices + confirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $desk.confirmSend) {
                Label(zh ? "检查并发送" : "Review & Send", systemImage: "paperplane")
                    .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch).controlSize(.small)
            Text(zh ? "小飞机只在可确认的聊天输入框中出现。Codex 回复时也可按提示插话或排队。" :
                 "The paper plane appears in recognized chats. During a Codex reply, look for Steer or Queue.")
                .font(.callout).foregroundStyle(.secondary)
            if desk.confirmSend {
                Text(instructions).font(.callout).foregroundStyle(.secondary)
                ReviewTimingEditor(timing: $desk.reviewTiming, zh: zh)
                if desk.appProfiles[DictationApp.weChat] != nil || desk.fallbackTarget != .off || desk.dictationTarget != .inApp {
                    Divider()
                    LabeledContent(zh ? "微信发送键" : "WeChat send key") {
                        Picker(zh ? "微信发送键" : "WeChat send key", selection: $desk.weChatSendKey) {
                            Text("Return").tag(WeChatSendKey.returnKey)
                            Text("⌘ Return").tag(WeChatSendKey.commandReturn)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    Text(zh ? "请与微信中的发送快捷键保持一致。" : "Match the send shortcut in WeChat.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ReceiverControls: View {
    let desk: DeskController
    private var zh: Bool { desk.zh }
    private var control: ReceiverButton { desk.receiverButton }

    private var instruction: String {
        switch control.state {
        case .off:
            if !desk.ready || !desk.systemInput || desk.endpoint?.usb != true {
                return zh ? "选择 USB 接收器并开启虚拟麦克风，再验证按键。" :
                    "Select a USB receiver and turn on the virtual mic before verifying its button."
            }
            return zh ? "只连接一套收发器。选择单击动作后验证按键，兼容性取决于接收器。" :
                "Connect one receiver with one transmitter. Choose a single press action, then verify button support."
        case .permission:
            return zh ? "请在系统设置的「隐私与安全性 → 输入监控」中允许 MicDock，然后重试。" :
                "Allow MicDock in Privacy & Security → Input Monitoring, then retry."
        case .unavailable:
            return zh ? "未找到唯一匹配的 USB 按键接口。仍可正常收音。" :
                "No unique, compatible USB button found. Audio is still available."
        case .testing:
            return zh ? "请在 20 秒内短按一次配对键并松开。这次不会触发操作。" :
                "Tap and release the link button within 20 seconds. This first press won’t trigger anything."
        case .ready:
            return zh ? "本次收音已验证。请保持只连接一枚发射器。" :
                "Verified for this session. Keep just one transmitter connected."
        case .changed:
            return zh ? "验证已失效。检查连接后重试。" : "Verification expired. Check the connection and retry."
        }
    }

    var body: some View {
        Divider()
        HStack(spacing: 12) {
            Text(instruction).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(control.connected ? (zh ? "停用" : "Disable") : (zh ? "验证按键" : "Verify button")) {
                desk.toggleReceiverButton()
            }
            .disabled(!control.connected && (desk.singleAction == .off || !desk.systemInput ||
                !desk.ready || desk.endpoint?.usb != true))
        }
    }
}

private struct AppShortcuts: View {
    let desk: DeskController
    @State private var editing: DictationApp?
    @State private var choices: [DictationApp] = []
    private var zh: Bool { desk.zh }

    private func discover() {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let ids = Set(running.compactMap(\.bundleIdentifier)).union(DictationApp.known)
        choices = ids.filter { $0 != Bundle.main.bundleIdentifier && $0 != DictationChord.voiceID }
            .map(DictationApp.init).filter { $0.url != nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var available: [DictationApp] { choices.filter { desk.appProfiles[$0.id] == nil } }

    private func removalHelp(for id: String) -> String {
        if id == DictationApp.chat, desk.appProfiles[DictationApp.codex] != nil {
            return zh ? "移除后，ChatGPT 将与 Codex 共用设置。" : "Remove this override to share the Codex settings."
        }
        return desk.fallbackTarget == .off ?
            (zh ? "移除后，此应用将不再响应麦克风按键。" : "Remove this app to turn off its mic shortcut.") :
            (zh ? "移除后，此应用将使用「未列出的应用」设置。" : "Remove this app to use the Unlisted apps setting.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(desk.appProfiles.keys.sorted(), id: \.self) { id in
                let app = DictationApp(id: id)
                let label = app.profileName(separateChat: desk.appProfiles[DictationApp.chat] != nil)
                HStack(spacing: 10) {
                    AppBadge(app: app)
                    Text(label).lineLimit(1)
                    Spacer()
                    Button { editing = app } label: {
                        HStack(spacing: 6) {
                            Text(desk.appProfiles[id]?.label(zh) ?? "")
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                    }.accessibilityLabel("\(label) · \(desk.appProfiles[id]?.label(zh) ?? "")")
                    Button { desk.setProfile(nil, for: id) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel((zh ? "移除 " : "Remove ") + label)
                        .help(removalHelp(for: id))
                }
            }
            Menu(zh ? "添加应用…" : "Add app…") {
                Section(zh ? "已安装的常用应用" : "Installed apps") {
                    ForEach(available.filter { DictationApp.known.contains($0.id) }) { app in
                        let label = app.recommended?.label(zh) ?? (desk.voiceShortcut != nil ? "VoiceInk" : (zh ? "自定义" : "Custom"))
                        Button(app.name + "   ·   " + label) { editing = app }
                    }
                }
                Section(zh ? "其他正在运行的应用" : "Other running apps") {
                    ForEach(available.filter { !DictationApp.known.contains($0.id) }) { app in
                        Button(app.name) { editing = app }
                    }
                }
                Divider()
                Button(zh ? "选择其他应用…" : "Choose another app…") {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(filePath: "/Applications")
                    panel.allowedContentTypes = [.applicationBundle]
                    if panel.runModal() == .OK, let url = panel.url,
                       let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier {
                        editing = DictationApp(id: id)
                    }
                }
            }.fixedSize()
        }
        .onAppear { discover() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in discover() }
        .sheet(item: $editing) { app in
            AppDictationEditor(app: app, desk: desk)
        }
    }
}

private struct AppBadge: View {
    let app: DictationApp
    var body: some View {
        if let url = app.url {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                .frame(width: 26, height: 26).accessibilityHidden(true)
        }
    }
}

struct AppDictationEditor: View {
    let app: DictationApp
    let desk: DeskController
    @Environment(\.dismiss) private var dismiss
    @State private var shortcut: DictationChord?
    private enum Method { case builtIn, shortcut, system, voiceInk }
    @State private var method: Method
    @State private var hold: Bool
    @State private var listening = false
    @State private var error = false
    private var zh: Bool { desk.zh }

    init(app: DictationApp, desk: DeskController) {
        self.app = app
        self.desk = desk
        let initial = desk.appProfiles[app.id] ?? app.recommended ?? (desk.voiceShortcut != nil ? .voiceInk : nil)
        switch initial {
        case .builtIn: _method = State(initialValue: .builtIn)
        case .system: _method = State(initialValue: .system)
        case .voiceInk: _method = State(initialValue: .voiceInk)
        default: _method = State(initialValue: .shortcut)
        }
        _shortcut = State(initialValue: initial?.chord ?? app.preset?.chord)
        if case .hold = (initial?.chord == nil ? app.preset : initial) { _hold = State(initialValue: true) }
        else { _hold = State(initialValue: false) }
    }

    private var value: AppDictation? {
        if method == .builtIn { return .builtIn }
        if method == .system { return .system }
        if method == .voiceInk { return desk.voiceShortcut == nil ? nil : .voiceInk }
        guard let shortcut else { return nil }
        return hold ? .hold(shortcut) : .toggle(shortcut)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                AppBadge(app: app)
                Text(app.profileName(separateChat: desk.appProfiles[DictationApp.chat] != nil)).font(.title2.bold())
                Spacer()
            }
            Picker(zh ? "听写方式" : "Method", selection: $method) {
                if app.hasVoiceButton { Text(zh ? "内置听写" : "Built-in").tag(Method.builtIn) }
                Text(zh ? "应用快捷键" : "App shortcut").tag(Method.shortcut)
                Text(zh ? "系统听写" : "macOS Dictation").tag(Method.system)
                Text("VoiceInk").tag(Method.voiceInk)
            }.pickerStyle(.segmented).labelsHidden().disabled(listening)
            if method == .builtIn {
                Text(app.id == DictationApp.build ?
                    (zh ? "在 Agents 窗口中，短按开始语音输入，再按结束。IDE 请改选应用快捷键 ⇧⌘空格。" :
                        "In the Agents Window, press once to dictate and again to stop. In the IDE, choose App shortcut and ⇧⌘Space.") :
                    (zh ? "点进 Claude 聊天框。短按开始听写，再按结束。" :
                        "Focus the Claude message field. Press once to dictate and again to stop."))
                    .foregroundStyle(.secondary)
            } else if method == .system {
                if app.id == DictationApp.telegram {
                    Text(zh ? "点进 Telegram 消息框，短按一次听写文字，再按一次停止。消息会留在输入框中供你检查。" :
                         "Focus the Telegram message field. Press once to dictate text and again to stop. The draft stays in the field for review.")
                }
                SystemDictationNote(desk: desk)
            } else if method == .voiceInk {
                if let key = desk.voiceShortcut {
                    LabeledContent("VoiceInk", value: key.display)
                }
                VoiceInkNote(desk: desk, available: desk.voiceShortcut != nil)
            } else {
                if let note = app.note(zh) { Text(note).foregroundStyle(.secondary) }
                HStack {
                    Text(zh ? "键盘快捷键" : "Keyboard shortcut")
                    Spacer()
                    Button(listening ? (zh ? "取消录入" : "Stop recording") :
                           (shortcut?.display ?? (zh ? "录入快捷键…" : "Record shortcut…"))) {
                        error = false
                        listening.toggle()
                    }
                    Menu {
                        if let preset = app.preset, preset.chord != nil {
                            Button((zh ? "使用预设 · " : "Use preset · ") + preset.label(zh)) {
                                shortcut = preset.chord
                                if case .hold = preset { hold = true } else { hold = false }
                            }
                        }
                        ForEach([63, 60, 56, 62, 59, 61, 58, 54, 55] as [UInt16], id: \.self) { code in
                            let key = DictationChord(code: code, flags: 0)
                            Button(key.display) { shortcut = key }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().disabled(listening)
                        .accessibilityLabel(zh ? "选择快捷键" : "Choose shortcut")
                }
                if listening {
                    Text(error ?
                         (zh ? "不支持此按键。试试右 Shift，或用 ⌘、⌥、⌃ 搭配字母或空格。" :
                            "Unsupported key. Try Right Shift, or ⌘, ⌥ or ⌃ with a letter or Space.") :
                         (zh ? "在键盘上按下并松开快捷键。Esc 取消。若系统拦截了按键，可从菜单选择。" :
                            "Press and release the keys on your keyboard. Esc cancels. Use the menu if another app intercepts the key."))
                        .font(.callout).foregroundStyle(error ? Color.orange : Color.secondary)
                        .background(ChordRecorder { result in
                            switch result {
                            case .captured(let chord): shortcut = chord; listening = false
                            case .cancel: listening = false
                            case .unsupported: error = true
                            case .pending: break
                            }
                        })
                }
                Picker(zh ? "应用识别方式" : "Shortcut behavior", selection: $hold) {
                    Text(zh ? "按一次切换" : "Toggle").tag(false)
                    Text(zh ? "按住说话" : "Hold to talk").tag(true)
                }.disabled(listening)
                Text(hold ?
                     (zh ? "麦克风按一次按住，再按一次松开。切换应用或达到 2 分钟会自动松开。" :
                        "Press the mic button to hold, then press again to release. Switching apps or reaching 2 minutes releases the key.") :
                     (zh ? "每次按麦克风按键都会触发一次快捷键。请与应用内的设置保持一致。" :
                        "Each mic press triggers the shortcut once. Match the shortcut configured in this app."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Spacer()
                Button(zh ? "取消" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(zh ? "保存" : "Save") {
                    guard let value else { return }
                    desk.setProfile(value, for: app.id)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(listening || value == nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 448)
    }
}

// Scoped to the editor sheet, removed immediately when recording ends.
struct ChordRecorder: NSViewRepresentable {
    let finish: (ChordInput.Result) -> Void
    @MainActor final class Capture: NSView {
        var finish: ((ChordInput.Result) -> Void)?
        private var input = ChordInput()
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window == nil || event.window === window else { return event }
                if event.type == .keyDown && event.isARepeat { return nil }
                let result = self.input.record(type: event.type, code: event.keyCode,
                                               flags: UInt64(event.modifierFlags.rawValue))
                if result != .pending { self.finish?(result) }
                return nil
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            input = ChordInput()
        }
    }
    func makeNSView(context: Context) -> Capture { Capture() }
    func updateNSView(_ view: Capture, context: Context) { view.finish = finish }
    static func dismantleNSView(_ view: Capture, coordinator: ()) { view.stop() }
}
