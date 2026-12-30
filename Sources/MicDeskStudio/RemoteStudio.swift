import AppKit
import MicDeskCore
import SwiftUI

/// Recreate the editor when the transmitter changes, including its task,
/// calibration clock, selected button and per-model preferences key.
public struct RemoteStudio: View {
    let model: MicModel
    let chinese: Bool
    let paused: Bool

    public init(model: MicModel, chinese: Bool, paused: Bool) {
        self.model = model
        self.chinese = chinese
        self.paused = paused
    }

    public var body: some View {
        StudioEditor(model: model, zh: chinese, paused: paused).id(model)
    }
}

private struct StudioEditor: View {
    let model: MicModel
    let zh: Bool
    let paused: Bool
    let keys: [MicTwoKey]
    @Environment(\.colorScheme) private var scheme
    @AppStorage private var preferences: Data
    @State private var testPress = 0
    @State private var chosen: MicTwoKey?
    @State private var taps = Rehearsal()
    @State private var result: Press?
    @State private var waiting = false
    @State private var calibration: Int?
    @State private var calibrationMissed = false
    @State private var calibrationDone = false

    init(model: MicModel, zh: Bool, paused: Bool) {
        self.model = model
        self.zh = zh
        self.paused = paused
        keys = MicTwoKey.available(for: model)
        _preferences = AppStorage(wrappedValue: Data(), RemoteProfile.storage(model))
    }

    private var selected: MicTwoKey? { chosen ?? keys.first }
    private var profile: RemoteProfile { RemoteProfile.restore(preferences) }
    private var time: Int { Int(ProcessInfo.processInfo.systemUptime * 1_000) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.displayName).font(.system(size: 22, weight: .bold)).padding(.horizontal, 14)
                TransmitterPreview(model: model, chinese: zh, highlighted: selected, testPress: testPress, onPress: simulate)
            }
            .padding(14)
            .frame(maxWidth: 430, maxHeight: .infinity)
            .background(scheme == .dark ? Color(red:0.105,green:0.112,blue:0.126) : Color(red:0.932,green:0.928,blue:0.918))
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text(zh ? "按键与快捷键" : "Button shortcuts").font(.title2.bold())
                        Spacer()
                        Text(zh ? "离线试用" : "Preview").foregroundStyle(.secondary)
                    }
                    if let selected {
                        controls(selected)
                        mappings(selected)
                        if allowsRepeats(selected) { timing }
                        Divider()
                        feedback(selected)
                    } else {
                        Text(zh ? "此机型暂时只能预览外观。" : "Only the model preview is available for this transmitter.")
                            .foregroundStyle(.secondary)
                    }
                }.padding(26)
            }.frame(minWidth: 488, maxWidth: .infinity)
        }
        .onChange(of: paused) { cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in cancel() }
        .onDisappear { cancel() }
        .task(id: taps.revision) {
            guard waiting, !paused else { return }
            let token = taps.revision
            do { try await Task.sleep(for: .milliseconds(profile.interval)) }
            catch { return }
            guard !Task.isCancelled, !paused, let press = taps.expire(token, at: time) else { return }
            result = press
            waiting = false
        }
        .task(id: calibration) {
            guard let started = calibration else { return }
            do { try await Task.sleep(for: .milliseconds(700)) }
            catch { return }
            if calibration == started {
                calibration = nil
                calibrationMissed = true
            }
        }
    }

    private func allowsRepeats(_ key: MicTwoKey) -> Bool {
        key == .link && model.linkKeyPolicy == .multiPress
    }

    private func controls(_ selected: MicTwoKey) -> some View {
        HStack(spacing: 14) {
            if keys.count > 1 {
                Picker(zh ? "模拟按键" : "Button", selection: Binding(
                    get: { selected },
                    set: { next in cancel(); chosen = next }
                )) {
                    ForEach(keys, id: \.rawValue) { key in Text(key.controlName(zh)).tag(key) }
                }.labelsHidden().pickerStyle(.segmented)
            } else {
                Text(selected.controlName(zh)).font(.headline)
                Spacer()
            }
            Button {
                testPress &+= 1
                simulate(selected)
            } label: {
                Label(zh ? "试按" : "Test press", systemImage: "hand.tap.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(paused)
            .accessibilityHint(zh ? "试按仅预览动作。" : "Preview the assigned action.")
        }
    }

    private func feedback(_ key: MicTwoKey) -> some View {
        HStack(spacing: 8) {
            Image(systemName: paused ? "pause.circle" : "keyboard")
            if paused {
                Text(zh ? "遥控已暂停，仍可编辑快捷键。" : "Remote paused. You can still edit shortcuts.")
            } else if waiting {
                Text(zh ? "等待下一次按下…" : "Waiting for another press…")
            } else if let result {
                let chord = profile[key, result]
                Text("\(key.controlName(zh))  ·  \(result.label(zh))")
                Image(systemName: "arrow.right")
                Text(chord.action.label(zh)).bold()
                if chord.action != .off { Text(chord.display(zh)).monospaced() }
            } else {
                Text(zh ? "点模型上的按键或「试按」预览动作，不会发送快捷键。"
                        : "Click a model button or Test press. No keystrokes are sent.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func mappings(_ key: MicTwoKey) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(allowsRepeats(key) ? Press.allCases : [.single], id: \.rawValue) { press in
                if press != .single { Divider() }
                ShortcutRow(zh: zh, press: press, binding: Binding(
                    get: { profile[key, press] },
                    set: { value in change { $0[key, press] = value } }
                ))
            }
            Divider()
            if key == .link, let warning = model.linkWarning(chinese: zh) {
                Text(warning)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text(zh ? "按机型保存试用设置。不会更改发射器或向其他应用发送按键。"
                    : "Saved per model. This preview never sends keystrokes or changes your transmitter.")
                .font(.caption).foregroundStyle(.secondary)
        }

    }

    private var timing: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(zh ? "连按间隔" : "Multi-press window").font(.headline)
                Spacer()
                Text("\(profile.interval) ms").monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Slider(value: Binding(
                    get: { Double(profile.interval) },
                    set: { value in change { $0.interval = Int(value) } }
                ), in: 180...650, step: 10)
                .accessibilityLabel(zh ? "连按间隔，单位为毫秒" : "Multi-press interval in milliseconds")
                Button(action: calibrate) {
                    Text(calibration == nil ? (zh ? "点两下校准" : "Tap twice to calibrate")
                                            : (zh ? "再点一次" : "Tap again"))
                        .frame(width: zh ? 88 : 145)
                }.disabled(paused)
            }
            if calibrationMissed {
                Text(zh ? "请以平常的双击速度再试一次。" : "Try again at your usual double-click speed.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if calibrationDone {
                Text(zh ? "连按间隔已按你的节奏调整。" : "Timing adjusted to your taps.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func change(_ mutate: (inout RemoteProfile) -> Void) {
        cancel()
        var copy = profile
        mutate(&copy)
        if let data = try? JSONEncoder().encode(copy) { preferences = data }
    }

    private func cancel() {
        taps.cancel()
        waiting = false
        result = nil
        calibration = nil
        calibrationMissed = false
        calibrationDone = false
    }

    private func simulate(_ key: MicTwoKey) {
        guard keys.contains(key) else { return }
        if key != selected || calibration != nil { cancel() }
        chosen = key
        guard !paused else { return }
        let triple = allowsRepeats(key) && profile[key, .triple].action != .off
        let window = allowsRepeats(key) && (triple || profile[key, .double].action != .off) ? profile.interval : 0
        result = taps.tap(key, at: time, interval: window, triple: triple)
        waiting = result == nil
    }

    private func calibrate() {
        guard !paused else { return }
        let now = time
        guard let started = calibration else {
            cancel()
            calibration = now
            return
        }
        cancel()
        guard let interval = RemoteProfile.calibrated(now - started) else {
            calibrationMissed = true
            return
        }
        change { $0.interval = interval }
        calibrationDone = true
    }
}

private struct ShortcutRow: View {
    let zh: Bool
    let press: Press
    @Binding var binding: RemoteShortcut
    @State private var editing = false

    var body: some View {
        HStack(spacing: 10) {
            Text(press.label(zh)).font(.body.weight(.medium)).frame(width: zh ? 34 : 52, alignment: .leading)
            Picker(press.label(zh), selection: Binding(
                get: { binding.action },
                set: { action in
                    if action != binding.action { binding = RemoteShortcut(action) }
                }
            )) {
                ForEach(RemoteAction.allCases, id: \.rawValue) { item in Text(item.label(zh)).tag(item) }
            }
            .labelsHidden().frame(width: zh ? 96 : 140)
            Spacer(minLength: 0)
            if binding.action != .off {
                Button { editing.toggle() } label: {
                    HStack {
                        Text(binding.display(zh)).font(.system(size: 14, weight: .semibold))
                        Image(systemName: "chevron.down").font(.caption)
                    }.frame(minWidth: 80, minHeight: 24)
                }
                .accessibilityLabel(zh ? "编辑组合键" : "Edit shortcut")
                .popover(isPresented: $editing) {
                  HStack(spacing: 10) {
                    HStack(spacing: 2) {
                    ForEach(RemoteShortcut.modifiers, id: \.self) { symbol in
                        Toggle(symbol, isOn: Binding(
                            get: { binding.modifiers.contains(symbol) },
                            set: { enabled in
                                if enabled { binding.modifiers.insert(symbol) }
                                else { binding.modifiers.remove(symbol) }
                            }
                        ))
                        .toggleStyle(.button)
                        .help(modifierName(symbol))
                        .accessibilityLabel(modifierName(symbol))
                    }
                }
                Picker(zh ? "按键" : "Key", selection: $binding.key) {
                    ForEach(RemoteShortcut.keys, id: \.self) { key in
                        Text(key == "Space" && zh ? "空格" : key).tag(key)
                    }
                }
                .labelsHidden().frame(width: 80)
                  }.padding(14)
                }
            }
        }
    }

    private func modifierName(_ key: String) -> String {
        switch key {
        case "⌃": "Control"
        case "⌥": "Option"
        case "⇧": "Shift"
        default: "Command"
        }
    }
}
