import AppKit
import AVFoundation
import CoreAudio
import MicDeskCore
import MicDeskRoute

/// An on-demand snapshot. Never opens an input, prompts for access, posts a key
/// or changes routing. Device names stay in memory while this page is open.
struct DiagnosticCheck {
    enum Settings: String, CaseIterable {
        case sound = "com.apple.Sound-Settings.extension"
        case keyboard = "com.apple.Keyboard-Settings.extension"
        case bluetooth = "com.apple.BluetoothSettings"
        case bluetoothPrivacy = "com.apple.preference.security?Privacy_Bluetooth"
        case microphone = "com.apple.preference.security?Privacy_Microphone"
        case accessibility = "com.apple.preference.security?Privacy_Accessibility"

        @MainActor @discardableResult
        func open() -> Bool {
            guard let url = URL(string: "x-apple.systempreferences:" + rawValue) else { return false }
            return NSWorkspace.shared.open(url)
        }

        func label(_ zh: Bool) -> String {
            switch self {
            case .sound: zh ? "声音设置" : "Sound"
            case .keyboard: zh ? "键盘设置" : "Keyboard"
            case .bluetooth: zh ? "蓝牙设置" : "Bluetooth"
            case .bluetoothPrivacy, .microphone: zh ? "隐私设置" : "Privacy"
            case .accessibility: MicPermission.accessibility.name(zh)
            }
        }
    }

    static func virtualInputName() -> String? {
        guard let device = try? AudioHardwareSystem.shared.device(forUID: VirtualInput.uid),
              let name = try? device.name, !name.isEmpty else { return nil }
        return name
    }

    struct Sound: Sendable {
        var driver: Bool
        var virtualName: String?
        var input: String?
        var output: String?
        var virtualDefault = false
        var outputIsMic = false

        static func inspect() -> Self {
            let system = AudioHardwareSystem.shared
            let input = try? system.defaultInputDevice
            let output = try? system.defaultOutputDevice
            func name(_ device: AudioHardwareDevice?) -> String? {
                guard let device, let name = try? device.name, !name.isEmpty else { return nil }
                guard let transport = try? device.transportType, let uid = try? device.uid else { return name }
                let endpoint = MicEndpoint(id: uid, deviceID: device.id, name: name, transport: transport)
                return MicModel.allCases.contains(where: endpoint.matches) ? endpoint.displayName : name
            }
            let outputIsMic: Bool
            if let output, let name = try? output.name, let transport = try? output.transportType {
                outputIsMic = DeviceInventory.isMic(name: name, transport: transport)
            } else { outputIsMic = false }
            return Self(driver: SystemInput.isInstalled, virtualName: virtualInputName(),
                        input: name(input), output: name(output),
                        virtualDefault: (try? input?.uid) == VirtualInput.uid, outputIsMic: outputIsMic)
        }
    }

    enum Source {
        case demo, needsBluetooth, deniedBluetooth, disconnected, notPaired, connecting, direct
        case missingEndpoint, chooseEndpoint, deniedMic, usb, system
    }
    enum Signal { case idle, starting, receiving, stalled }
    enum Virtual { case failed, off, starting, muted, ready, inUse }
    enum VoiceInk { case notRunning, unsafeMode, needsShortcut, running }
    enum Buttons { case unassigned, needsRoute, denied, needsVerification, configured }

    var model: MicModel
    var source: Source
    var signal: Signal
    var virtual: Virtual
    var sound: Sound
    var buttons: Buttons?
    var systemDictation = false
    var voiceInk: VoiceInk?

    @MainActor
    static func read(_ desk: DeskController, inspectSound: @escaping @Sendable () -> Sound = Sound.inspect) async -> Self? {
        desk.diagnosticReads += 1
        defer { desk.diagnosticReads -= 1 }
        if desk.live { desk.inventory.refresh() }
        let start = (session: desk.sample.session, frames: desk.sample.frames)
        let streaming = desk.ready && desk.live
        let audio = Task.detached(priority: .utility) { inspectSound() }
        // Seeing a previous frame is not evidence that the stream is advancing.
        if streaming { try? await Task.sleep(for: .milliseconds(400)) }
        let sound = await audio.value
        guard !Task.isCancelled else { return nil }
        let source: Source
        switch desk.source {
        case .demo: source = .demo
        case .direct:
            if desk.needsAccess {
                source = desk.inventory.access == .notDetermined ? .needsBluetooth : .deniedBluetooth
            } else if desk.reconnecting || desk.changingLink != nil { source = .connecting }
            // Inventory already excludes failed attempts. A failed disconnect
            // can leave a working device attached.
            else if desk.ready || desk.inventory.connected.contains(desk.model) { source = .direct }
            else { source = desk.inventory.paired.contains(desk.model) ? .disconnected : .notPaired }
        case .input:
            let access = AVCaptureDevice.authorizationStatus(for: .audio)
            if desk.missingInput { source = desk.availableInputs.isEmpty ? .missingEndpoint : .chooseEndpoint }
            else if access == .denied || access == .restricted { source = .deniedMic }
            else { source = desk.endpoint?.usb == true ? .usb : .system }
        }
        let signal: Signal
        if !desk.active || !desk.live { signal = .idle }
        else if !streaming || !desk.ready || start.session != desk.sample.session { signal = .starting }
        else { signal = desk.sample.frames > start.frames ? .receiving : .stalled }
        let virtual: Virtual
        if desk.sample.driverFailed { virtual = .failed }
        else if !desk.systemInput { virtual = .off }
        else if desk.muted { virtual = .muted }
        else if !desk.sample.systemActive || !desk.ready { virtual = .starting }
        else { virtual = desk.hasReader ? .inUse : .ready }

        var result = Self(model: desk.model, source: source, signal: signal, virtual: virtual, sound: sound)
        guard !desk.previewKeysOnly else { return result }
        guard desk.usesDictation else { result.buttons = .unassigned; return result }
        if desk.dictationTarget == .inApp && desk.fallbackTarget == .off && desk.appProfiles.isEmpty {
            result.buttons = .needsRoute
        } else if !AXIsProcessTrusted() { result.buttons = .denied }
        else if desk.receiverControls && desk.receiverButton.state != .ready { result.buttons = .needsVerification }
        else { result.buttons = .configured }
        result.systemDictation = desk.dictationTarget == .system || (desk.dictationTarget == .inApp &&
            (desk.fallbackTarget == .system || desk.appProfiles.values.contains(.system)))
        let usesVoiceInk = desk.dictationTarget == .voiceInk || (desk.dictationTarget == .inApp &&
            (desk.fallbackTarget == .voiceInk || desk.appProfiles.values.contains(.voiceInk)))
        if usesVoiceInk {
            let settings = UserDefaults(suiteName: DictationChord.voiceID)
            if DictationChord.voiceInkMaySend(settings) { result.voiceInk = .unsafeMode }
            else if NSRunningApplication.runningApplications(withBundleIdentifier: DictationChord.voiceID).isEmpty {
                result.voiceInk = .notRunning
            } else if desk.voiceShortcut == nil { result.voiceInk = .needsShortcut }
            else { result.voiceInk = .running }
        }
        return result
    }

    enum Action: Equatable { case input, buttons, driver, settings(Settings) }
    struct Row: Identifiable {
        enum Topic { case connection, signal, virtual, sound, buttons, dictation, voiceInk }
        enum State { case verified, info, attention }
        let id: Topic
        let state: State
        let title: String
        let detail: String
        let action: Action?
    }

    func rows(_ zh: Bool) -> [Row] {
        var items = [Row]()
        func add(_ id: Row.Topic, _ state: Row.State, _ title: String, _ detail: String, _ action: Action? = nil) {
            items.append(Row(id: id, state: state, title: title, detail: detail, action: action))
        }
        let name = model.displayName
        switch source {
        case .demo: add(.connection, .info, name, zh ? "模拟音频不会传给其他应用。" : "Demo audio stays in MicDock.", .input)
        case .needsBluetooth: add(.connection, .attention, name, zh ? "请先在收音台允许蓝牙访问。" : "Allow Bluetooth access on the Input screen.", .input)
        case .deniedBluetooth: add(.connection, .attention, name, zh ? "请在隐私设置中允许 MicDock 访问蓝牙。" : "Allow Bluetooth access for MicDock in Privacy & Security.", .settings(.bluetoothPrivacy))
        case .disconnected: add(.connection, .attention, name, zh ? "蓝牙未连接。请开机后在收音台重试。" : "Disconnected. Turn the mic on and reconnect from Input.", .input)
        case .notPaired: add(.connection, .attention, name, zh ? "请在蓝牙设置中配对麦克风。" : "Pair your mic in Bluetooth settings.", .settings(.bluetooth))
        case .connecting: add(.connection, .info, name, zh ? "正在更新蓝牙连接，请稍后重新检查。" : "Bluetooth connection changing. Check again shortly.")
        case .direct: add(.connection, .verified, name, zh ? "蓝牙已连接。" : "Connected via Bluetooth.")
        case .missingEndpoint: add(.connection, .attention, name, zh ? "连接接收器并在收音台选择音频来源。" : "Connect the receiver and choose a source in Input.", .input)
        case .chooseEndpoint: add(.connection, .attention, name, zh ? "请在收音台选择可用的音频来源。" : "Choose an available audio source in Input.", .input)
        case .deniedMic: add(.connection, .attention, name, zh ? "请允许 MicDock 使用麦克风。" : "Allow microphone access for MicDock.", .settings(.microphone))
        case .usb: add(.connection, .info, name, zh ? "已选择 USB 接收器。请确认发射器已配对。" : "USB receiver selected. Check transmitter pairing.")
        case .system: add(.connection, .info, name, zh ? "已选择系统蓝牙输入。" : "Bluetooth audio input selected.")
        }

        if source != .demo {
            let audio = zh ? "收音" : "Audio stream"
            switch signal {
            case .idle: add(.signal, .info, audio, zh ? "待机中。开启虚拟麦克风或录音后再检查。" : "Idle. Turn on the virtual mic or record, then check again.")
            case .starting: add(.signal, .info, audio, zh ? "等待音频，请稍后重新检查。" : "Waiting for audio. Check again shortly.")
            case .receiving: add(.signal, .verified, audio, zh ? "正在接收音频。" : "Receiving audio.")
            case .stalled: add(.signal, .attention, audio, zh ? "未收到新音频，请检查连接。" : "No new audio. Check the connection.", .input)
            }
        }

        let mic = zh ? "虚拟麦克风" : "Virtual mic"
        let device = sound.virtualName ?? "MicDock"
        if !sound.driver {
            add(.virtual, .attention, mic, zh ? "未检测到输入驱动。仍可使用本地录音。" : "Input driver unavailable. Local recording still works.", .driver)
        } else {
            switch virtual {
            case .failed: add(.virtual, .attention, mic, zh ? "驱动未响应，请检查驱动状态。" : "The driver isn’t responding. Check its status.", .driver)
            case .off: add(.virtual, .info, mic, zh ? "已关闭，需要向其他应用提供声音时再开启。" : "Off. Turn it on to use the mic in other apps.", .input)
            case .starting: add(.virtual, .info, mic, zh ? "等待音频输入。" : "Waiting for input.")
            case .muted: add(.virtual, .info, mic, zh ? "已静音，不影响本地录音。" : "Muted. Local recordings are unaffected.", .input)
            case .ready: add(.virtual, .verified, mic, zh ? "已开启，请在目标应用中选择「\(device)」。" : "On. Select \(device) in your app.")
            case .inUse: add(.virtual, .verified, mic, zh ? "有应用正在使用「\(device)」。" : "An app is using \(device).")
            }
        }

        let unknown = zh ? "未知" : "Unknown"
        let input = sound.input ?? unknown
        let output = sound.output ?? unknown
        var detail = zh ? "输入 · \(input)    输出 · \(output)" : "Input · \(input)    Output · \(output)"
        if sound.outputIsMic {
            detail += zh ? "\n请选择耳机或扬声器输出。" : "\nChoose headphones or speakers for output."
        } else if sound.virtualDefault && (!sound.driver || virtual == .off || virtual == .muted || virtual == .failed) {
            detail += zh ? "\n使用默认输入的应用将收到静音。" : "\nApps using the default input will receive silence."
        }
        add(.sound, sound.outputIsMic ? .attention : .info, zh ? "系统声音" : "System sound", detail, .settings(.sound))

        let keys = zh ? "按键听写" : "Button dictation"
        switch buttons {
        case .none: break
        case .unassigned: add(.buttons, .info, keys, zh ? "未分配听写按键。" : "No button assigned to dictation.", .buttons)
        case .needsRoute: add(.buttons, .attention, keys, zh ? "添加听写应用或选择备用听写工具。" : "Add an app or choose a fallback dictation tool.", .buttons)
        case .denied: add(.buttons, .attention, keys, zh ? "请在「\(MicPermission.accessibilityPane(zh))」中允许 MicDock。" : "Enable MicDock in \(MicPermission.accessibilityPane(zh)).", .settings(.accessibility))
        case .needsVerification: add(.buttons, .info, keys, zh ? "请先验证接收器按键。" : "Verify the receiver button before use.", .buttons)
        case .configured: add(.buttons, .verified, keys, zh ? "已配置按键，辅助功能已授权。" : "Button assigned. Accessibility access granted.", .buttons)
        }
        if systemDictation {
            let instruction = sound.driver
                ? (zh ? "麦克风来源独立于系统输入，请在键盘设置中确认已选「\(device)」。" : "Dictation has its own mic setting. Check that \(device) is selected in Keyboard.")
                : (zh ? "请在键盘设置中检查听写的麦克风来源。" : "Check the dictation microphone in Keyboard settings.")
            add(.dictation, .info, zh ? "系统听写" : "macOS Dictation", instruction, .settings(.keyboard))
        }
        switch voiceInk {
        case .none: break
        case .notRunning: add(.voiceInk, .attention, "VoiceInk", zh ? "请先打开 VoiceInk，或更换听写工具。" : "Open VoiceInk or choose another tool.", .buttons)
        case .unsafeMode: add(.voiceInk, .attention, "VoiceInk", zh ? "请在 VoiceInk 模式中选择粘贴并关闭自动发送。" : "Choose Paste and turn off Auto Send in VoiceInk modes.")
        case .needsShortcut: add(.voiceInk, .attention, "VoiceInk", zh ? "请在 VoiceInk 中设置切换听写的快捷键。" : "Set a toggle shortcut in VoiceInk.")
        case .running: add(.voiceInk, .verified, "VoiceInk", zh ? "正在运行，已识别快捷键。" : "Running. Shortcut recognized.")
        }
        return items.filter { $0.state == .attention } + items.filter { $0.state != .attention }
    }
}
