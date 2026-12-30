import AppKit
import SwiftUI

// Never take keyboard focus from the composer, even on a click.
private final class SendPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class SendHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum SendHint: String, CaseIterable {
    case capturing, dictationOnly, finishing, waiting
    case autoSend, systemUnavailable, chooseMethod, openProvider, openVoiceInk, setVoiceShortcut
    case busy, focus, changed, unavailable, preparing, noVoiceControl, stopManually, unconfirmed
    case inputUnknown, listening, noInput, interrupted, noText, accessibility, releaseModifiers

    static let progressKey = "micdock.showDictationHints"

    static func showsProgress(in preferences: UserDefaults) -> Bool {
        (preferences.object(forKey: progressKey) as? Bool) ?? true
    }

    func shouldPresent(in preferences: UserDefaults) -> Bool {
        switch self {
        case .capturing, .dictationOnly, .finishing, .waiting: Self.showsProgress(in: preferences)
        default: true
        }
    }

    var duration: TimeInterval {
        switch self {
        case .capturing, .dictationOnly: 2.5
        case .finishing, .waiting: 21
        default: 5
        }
    }

    // Only attributed audio can identify the listening app. A device-only
    // transition may be used by the existing gate, but is not an app label.
    static func progress(phase: ConfirmationGate.Phase, reading: Bool, attributed: Bool,
                         elapsed: Double) -> Self? {
        switch phase {
        case .listening where reading && attributed: .capturing
        case .transcribing where !reading: .waiting
        case .transcribing where elapsed >= 0.6: .finishing
        default: nil
        }
    }

    var symbol: String {
        switch self {
        case .capturing, .dictationOnly: "waveform"
        case .finishing: "mic.fill"
        case .waiting: "text.bubble"
        case .focus, .noText: "text.cursor"
        case .listening, .stopManually, .unconfirmed, .autoSend: "exclamationmark.triangle"
        case .changed: "square.and.pencil"
        case .releaseModifiers, .setVoiceShortcut, .systemUnavailable: "keyboard"
        case .noInput, .interrupted, .noVoiceControl, .inputUnknown: "mic.slash"
        case .busy, .unavailable: "doc.text"
        default: "info"
        }
    }

    func caption(_ zh: Bool, app: String) -> String {
        switch self {
        case .capturing, .dictationOnly: app + (zh ? " · 正在听写" : " · Listening")
        case .finishing, .waiting: app
        case .autoSend: zh ? "VoiceInk · 请选择粘贴" : "VoiceInk · Choose Paste"
        case .systemUnavailable: zh ? "系统听写不可用" : "macOS Dictation unavailable"
        case .chooseMethod: zh ? "未配置当前应用" : "No dictation method set"
        case .openProvider, .openVoiceInk: zh ? "听写工具未运行" : "Dictation tool unavailable"
        case .setVoiceShortcut: zh ? "需要 VoiceInk 快捷键" : "VoiceInk shortcut needed"
        case .focus: zh ? "无法确认当前聊天" : "Can’t verify this chat"
        case .changed: zh ? "草稿或焦点已变化" : "Draft or focus changed"
        case .busy, .unavailable: zh ? "无法确认发送按钮" : "Can’t verify the send button"
        case .preparing: zh ? "正在准备聊天框" : "Getting the chat ready"
        case .noVoiceControl: zh ? "找不到听写按钮" : "No dictation button found"
        case .stopManually: zh ? "未确认听写已停止" : "Can’t confirm dictation stopped"
        case .unconfirmed: zh ? "未确认是否已发送" : "Couldn’t confirm sending"
        case .inputUnknown: zh ? "无法确认收音状态" : "Can’t verify mic activity"
        case .listening: zh ? "应用正在收音" : "Mic still in use"
        case .noInput: zh ? "未检测到收音" : "No mic activity detected"
        case .interrupted: zh ? "听写意外结束" : "Dictation interrupted"
        case .noText: zh ? "未检测到新文字" : "No new text detected"
        case .accessibility: zh ? "需要辅助功能权限" : "Accessibility access required"
        case .releaseModifiers: zh ? "未能触发快捷键" : "Shortcut unavailable"
        }
    }

    func label(_ zh: Bool) -> String {
        switch self {
        case .capturing: zh ? "再短按一次停止" : "Press again to stop"
        case .dictationOnly: zh ? "此应用仅支持听写" : "Dictation only in this app"
        case .finishing: zh ? "正在结束听写…" : "Finishing dictation…"
        case .waiting: zh ? "正在等待听写结果…" : "Waiting for transcript…"
        case .autoSend: zh ? "请关闭自动发送" : "Turn off Auto Send"
        case .systemUnavailable: zh ? "请检查「键盘」的听写设置" : "Check Keyboard settings"
        case .chooseMethod: zh ? "在 MicDock 选择听写方式" : "Choose a dictation tool"
        case .openProvider: zh ? "请打开所选听写工具" : "Open your dictation app"
        case .openVoiceInk: zh ? "请先打开 VoiceInk" : "Open VoiceInk"
        case .setVoiceShortcut: zh ? "请设置切换听写快捷键" : "Set a toggle shortcut"
        case .focus: zh ? "请点进聊天输入框" : "Focus the message field"
        case .changed: zh ? "已取消发送，请检查草稿" : "Check your draft"
        case .busy, .unavailable: zh ? "请检查草稿并手动发送" : "Review and send manually"
        case .preparing: zh ? "请稍后再按" : "Try again in a moment"
        case .noVoiceControl: zh ? "请检查应用内的听写设置" : "Check in-app dictation"
        case .listening, .stopManually: zh ? "请在原应用中结束听写" : "Stop dictation in the app"
        case .unconfirmed: zh ? "重试前请先检查聊天记录" : "Check the chat first"
        case .inputUnknown: zh ? "请检查听写工具的麦克风" : "Check the dictation input"
        case .noInput: zh ? "请检查麦克风权限" : "Check microphone access"
        case .interrupted, .noText: zh ? "请检查输入框中的文字" : "Check your draft"
        case .accessibility: zh ? "请允许 MicDock 访问" : "Allow access for MicDock"
        case .releaseModifiers: zh ? "请松开键盘修饰键" : "Release modifier keys"
        }
    }
}

@MainActor
final class SendHUD {
    private var panel: NSPanel?
    private var expiry: Task<Void, Never>?
    private var observation: Task<Void, Never>?
    var visible: Bool { panel?.isVisible == true }

    // For an ordinary shortcut there is no review session and no reason to
    // read an editor. Observe only the selected provider for a short window.
    // A second press, cancellation or any other HUD replaces this task.
    func observeStart(_ reader: DictationReader, in app: NSRunningApplication,
                      name: String, manualSend: Bool, zh: Bool) {
        hide()
        observation = Task { @MainActor [weak self] in
            for delay in [180, 320, 500, 650, 800, 950] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard !Task.isCancelled, !app.isTerminated, app.isActive, self != nil else { return }
                if reader.active() == true {
                    self?.observation = nil
                    self?.show(zh: zh, start: ProcessInfo.processInfo.systemUptime,
                               hint: manualSend ? .dictationOnly : .capturing, app: name) {}
                    return
                }
            }
        }
    }

    func show(zh: Bool, start: Double, timing: ReviewTiming = ReviewTiming(),
              choosing: Bool = false, hint: SendHint? = nil,
              intent: ReviewAction = .send, app: String = "Codex", confirm: (@MainActor () -> Void)? = nil,
              cancel: @escaping @MainActor () -> Void) {
        hide()
        let now = ProcessInfo.processInfo.systemUptime
        let duration = hint?.duration ?? (choosing ? timing.choiceDuration : timing.confirmationDuration)
        guard start <= now, now < start + duration, let screen = Self.destinationScreen() else {
            cancel()
            return
        }

        let bounds = screen.visibleFrame
        let size = SendPrompt.size
        let window = SendPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.setFrameOrigin(NSPoint(x: (bounds.midX - size.width / 2).rounded(), y: bounds.minY + 34))

        // A delayed click or timeout must not cancel a subsequent confirmation.
        let dismiss: @MainActor () -> Void = { [weak self, weak window] in
            guard let self, let window, panel === window else { return }
            hide()
            cancel()
        }
        var local: (@MainActor () -> Void)?
        if let confirm {
            local = { [weak self, weak window] in
                guard let self, let window, panel === window, window.isVisible else { return }
                confirm()
            }
        }
        window.contentView = SendHost(rootView: Countdown(zh: zh, start: start, timing: timing, choosing: choosing, hint: hint,
                                                          intent: intent, app: app, confirm: local, cancel: dismiss))
        panel = window
        window.orderFrontRegardless()
        let remaining = max(0, start + duration - ProcessInfo.processInfo.systemUptime)
        expiry = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            dismiss()
        }
    }

    func hide() {
        observation?.cancel()
        observation = nil
        expiry?.cancel()
        expiry = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    // Only window geometry is needed to place the prompt on a second display.
    private static func destinationScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard screens.count > 1, let primary = screens.first,
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]]
        else { return NSScreen.main }
        for window in windows where window[kCGWindowOwnerPID as String] as? Int32 == pid &&
            window[kCGWindowLayer as String] as? Int == 0 {
            guard let values = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: values), rect.width >= 200, rect.height >= 150
            else { continue }
            let center = NSPoint(x: rect.midX, y: primary.frame.maxY - rect.midY)
            if let screen = screens.first(where: { $0.frame.contains(center) }) { return screen }
        }
        return NSScreen.main
    }
}

private struct Countdown: View {
    let zh: Bool
    let start: Double
    let timing: ReviewTiming
    let choosing: Bool
    let hint: SendHint?
    let intent: ReviewAction
    let app: String
    let confirm: (@MainActor () -> Void)?
    let cancel: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(minimumInterval: reduced ? 0.2 : 1.0 / 24, paused: hint != nil)) { _ in
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            SendPrompt(zh: zh, elapsed: elapsed, timing: timing, choosing: choosing, hint: hint,
                       intent: intent, app: app, confirm: confirm, cancel: cancel)
        }
    }
}

struct SendPrompt: View {
    static let size = CGSize(width: 352, height: 72)
    let zh: Bool
    let elapsed: Double
    var timing = ReviewTiming()
    var choosing = false
    var hint: SendHint? = nil
    var intent: ReviewAction = .send
    var app = "Codex"
    var confirm: (@MainActor () -> Void)? = nil
    let cancel: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false

    var resuming: Bool { choosing && timing.choice(at: elapsed) == .resume }
    var transitioning: Bool {
        choosing && elapsed >= timing.duration(of: timing.first) && elapsed < timing.secondStart
    }
    private var duration: Double {
        guard choosing else { return timing.confirmationDuration }
        return timing.duration(of: timing.choice(at: elapsed) ?? timing.first.other)
    }
    var remaining: Double {
        let offset = choosing && elapsed >= timing.duration(of: timing.first) ? timing.secondStart : 0
        return max(0, min(duration, offset + duration - elapsed))
    }
    var ready: Bool {
        hint == nil && !choosing && elapsed >= timing.confirmationDelay && elapsed < timing.confirmationDuration
    }
    var seconds: Int { Int(ceil(remaining)) }
    private var accent: Color {
        if let hint {
            switch hint {
            case .capturing, .dictationOnly: return Color(red: 0.58, green: 0.85, blue: 1)
            case .finishing, .waiting: return Color(red: 0.78, green: 0.77, blue: 1)
            case .stopManually, .listening, .unconfirmed, .autoSend: return Color(red: 1, green: 0.71, blue: 0.46)
            default: return .white.opacity(0.84)
            }
        }
        if resuming || (transitioning && timing.first == .review) { return Color(red: 0.62, green: 0.8, blue: 1) }
        return ready ? Color(red: 0.49, green: 0.89, blue: 0.78) : Color(red: 0.92, green: 0.82, blue: 0.61)
    }
    var caption: String {
        if let hint { return hint.caption(zh, app: app) }
        if choosing && timing.first == .review && (resuming || transitioning) {
            return app + (zh ? " · 当前草稿" : " · Current draft")
        }
        if resuming { return app + " · " + (zh ? "接下来可" : "Next: ") + intent.title(zh) }
        return app + (zh ? " · 整条消息" : " · Entire message")
    }
    var instruction: String {
        if let hint { return hint.label(zh) }
        if remaining <= 0 { return zh ? "已取消" : "Canceled" }
        if resuming { return zh ? "短按继续听写" : "Press to keep dictating" }
        let review = (zh ? "检查并" : "Review & ") + intent.title(zh)
        if transitioning {
            return timing.first == .resume ? review : (zh ? "接下来可续写" : "Continue dictating")
        }
        if choosing { return (zh ? "短按" : "Click to ") + review }
        if !ready { return zh ? "请先确认消息内容" : "Review your message" }
        if confirm != nil { return zh ? "在 Mac 上点击" + intent.title(true) : "Click here to " + intent.rawValue }
        return zh ? "再短按一次" + intent.title(true) : "Click again to " + intent.rawValue
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(accent.opacity(0.10))
                Circle().strokeBorder(.white.opacity(0.12), lineWidth: 2.5)
                if hint == nil {
                    Circle().inset(by: 1.25)
                        .trim(from: 0, to: CGFloat(reduced ? min(duration, Double(seconds)) : remaining) / CGFloat(duration))
                        .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: hint?.symbol ?? (resuming ? "waveform" : transitioning ? "lock.fill" :
                                                choosing ? "paperplane" : ready ? "paperplane.fill" : "lock.fill"))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(accent)
            }.frame(width: 44, height: 44).accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(caption).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if hint == nil {
                        Circle().fill(.white.opacity(0.42)).frame(width: 3, height: 3)
                        Text(zh ? "\(seconds) 秒" : "\(seconds)s").monospacedDigit().fixedSize()
                    }
                }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.74))
                if ready, let confirm {
                    Button(action: confirm) {
                        Text(instruction).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(white: 0.10)).lineLimit(1)
                            .padding(.horizontal, 12).frame(height: 27)
                            .background(accent, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain)
                } else {
                    Text(instruction).font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.87)
                }
            }.accessibilityElement(children: ready && confirm != nil ? .contain : .combine)

            Spacer(minLength: 0)
            Button(action: cancel) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(hovering ? 0.20 : 0.09), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(zh ? "关闭提示" : "Dismiss")
            .accessibilityLabel(zh ? "关闭提示" : "Dismiss")
        }
        .padding(.leading, 14).padding(.trailing, 19)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(LinearGradient(colors: [Color(white: 0.19), Color(white: 0.106)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
    }
}
