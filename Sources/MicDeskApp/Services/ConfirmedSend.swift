import AppKit
import ApplicationServices
import OSLog

let sendLog = Logger(subsystem: "local.micdesk.desktop", category: "Confirmation")

// React may reuse a single control for Stop, Steer, Queue and Send.
// Both the element and its exact operation are immutable during review.
struct BoundSubmission: Equatable {
    let button: AXUIElement
    let submission: Submission

    static func == (lhs: Self, rhs: Self) -> Bool {
        CFEqual(lhs.button, rhs.button) && lhs.submission == rhs.submission
    }
}

// Only the focused composer is inspected. Never search a window for a fallback
// button. Hold the draft and WeChat recipient in memory only for review.
@MainActor
final class ChatComposer: NativeVoiceOwner {
    private let application: NSRunningApplication
    private let root: AXUIElement
    private let window: AXUIElement
    private var editor: AXUIElement
    private let body: AXUIElement
    private var pinned: BoundSubmission?
    private let id: String
    private let key: WeChatSendKey
    private let recipient: Recipient?
    private let telegram: TelegramComposer?
    private var openAI: Bool { application.bundleIdentifier == DictationApp.codex }
    var pid: pid_t { application.processIdentifier }
    var name: String { DictationApp(id: id).name }
    var action: ReviewAction? { pinned?.submission.action }
    private var voiceGroup: AXUIElement?
    private var startedVoiceAt: Double?
    private var monitor: AXObserver?
    private var changed = false

    // Observe the target app during review so switching away and back between
    // two polls cannot revive an earlier confirmation.
    func watchFocus() -> Bool {
        var observer: AXObserver?
        let status = AXObserverCreate(application.processIdentifier, { _, element, event, context in
            guard let context else { return }
            let target = Unmanaged<ChatComposer>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                // Electron can re-announce the current focus after a render.
                // Compare the event target, not just the focus at delivery.
                let expected = event as String == kAXFocusedWindowChangedNotification ? target.window : target.editor
                if !CFEqual(element, expected) { target.changed = true }
            }
        }, &observer)
        guard status == .success, let observer else { return false }
        for event in [kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification] {
            guard AXObserverAddNotification(observer, root, event as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else { return false }
        }
        monitor = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return true
    }

    func unwatch() {
        pinned = nil
        if let monitor {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(monitor), .commonModes)
            self.monitor = nil
        }
    }

    private static func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, key as CFString, &result) == .success else { return nil }
        return result
    }
    private static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let result = value(e,key), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    // Snapshot the whole message before posting the dictation shortcut.
    static func prepare(_ app: NSRunningApplication, mode: OpenAIMode, key: WeChatSendKey,
                        issue: inout SendHint) -> (target: ChatComposer, baseline: String)? {
        issue = .focus
        guard let target = ChatComposer(app, mode: mode, key: key), let baseline = target.draft() else { return nil }
        // A running turn can expose only Stop until the first words appear.
        // Bind the actual action later, after transcription has settled.
        if target.openAI {
            guard let controls = target.controls(in: target.body, starting: true), controls.idle else {
                issue = .busy
                return nil
            }
        }
        guard target.draft() == baseline else { issue = .changed; return nil }
        return (target, baseline)
    }

    private struct Recipient {
        let header: AXUIElement
        let title: String
        func matches(_ other: Recipient?) -> Bool {
            guard let other else { return false }
            return CFEqual(header, other.header) && title == other.title
        }
    }

    private static func recipient(_ group: AXUIElement) -> Recipient? {
        guard value(group, "AXRole") as? String == "AXSplitGroup",
              let nodes = value(group, "AXChildren") as? [AXUIElement],
              nodes.contains(where: { value($0, "AXIdentifier") as? String == "chat_message_list" }),
              let wrapper = element(group, "AXParent"),
              let children = value(wrapper, "AXChildren") as? [AXUIElement] else { return nil }
        let headers = children.filter { value($0, "AXRole") as? String == "AXStaticText" }
        guard headers.count == 1, let header = headers.first, let title = value(header, "AXValue") as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Recipient(header: header, title: title)
    }

    private init?(_ app: NSRunningApplication, mode: OpenAIMode, key: WeChatSendKey) {
        guard let bundle = app.bundleIdentifier, app.isActive, AXIsProcessTrusted(),
              let id = OpenAIMode.key(bundle: bundle, mode: mode, separateChat: true),
              DictationApp.known.contains(id), DictationApp(id: id).bundle == bundle else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let window = Self.element(root,"AXFocusedWindow"),
              let field = Self.element(root,"AXFocusedUIElement"),
              Self.value(field,"AXRole") as? String == "AXTextArea",
              Self.value(field,"AXSubrole") as? String != "AXSecureTextField",
              let parent = Self.element(field,"AXParent") else { return nil }
        if [DictationApp.codex, DictationApp.claude, DictationApp.build, DictationApp.bot].contains(bundle) {
            guard (Self.value(field,"AXDOMClassList") as? [String])?.contains("ProseMirror") == true else { return nil }
        }
        if id == DictationApp.telegram {
            guard CFEqual(parent, window), let binding = TelegramComposer(window: window, editor: field) else { return nil }
            telegram = binding
        } else { telegram = nil }
        if id == DictationApp.weChat {
            guard Self.value(field, "AXIdentifier") as? String == "chat_input_field",
                  let recipient = Self.recipient(parent) else { return nil }
            self.recipient = recipient
        } else { self.recipient = nil }
        self.id = id
        self.key = key
        self.root = root
        self.application = app
        self.window = window
        self.editor = field
        self.body = parent
    }

    private func modeMatches() -> Bool {
        !openAI || OpenAIMode.key(bundle: DictationApp.codex, mode: .read(application), separateChat: true) == id
    }

    var isTelegram: Bool { telegram != nil }

    // Never follow a replacement editor. Only tolerate a partial layout if
    // the original field, window, chat and focus can still be proven.
    func refreshingTelegramLayout() -> Bool {
        guard let telegram, !changed, monitor == nil, application.isActive, !application.isTerminated,
              let live = Self.element(root, "AXFocusedWindow"), CFEqual(window, live),
              let focused = Self.element(root, "AXFocusedUIElement"), CFEqual(editor, focused),
              let parent = Self.element(editor, "AXParent"), CFEqual(parent, window) else { return false }
        return telegram.anchorsIntact()
    }

    func sameWindow() -> Bool {
        guard !changed, application.isActive, !application.isTerminated,
              let w = Self.element(root,"AXFocusedWindow") else { return false }
        guard CFEqual(w, window) else { return false }
        if let telegram { return telegram.current() }
        return recipient?.matches(Self.recipient(body)) ?? true
    }

    // Codex can focus its recording overlay while it owns the microphone.
    // A different editor or window still invalidates the transaction.
    func trackingVoice() -> Bool {
        guard sameWindow() else { return false }
        guard let f = Self.element(root,"AXFocusedUIElement") else { return true }
        if CFEqual(f, editor) { return true }
        let role = Self.value(f,"AXRole") as? String ?? ""
        if role == "AXTextArea" {
            // Codex remounts ProseMirror during dictation. Never follow a new
            // composer, and freeze the editor again before showing choices.
            guard openAI, let parent = Self.element(f, "AXParent"),
                  Self.canRebind(sameBody: CFEqual(parent, body),
                                 classes: Self.value(f, "AXDOMClassList") as? [String],
                                 watching: monitor != nil) else { return false }
            editor = f
            return true
        }
        return !["AXTextField","AXComboBox"].contains(role)
    }

    nonisolated static func canRebind(sameBody: Bool, classes: [String]?, watching: Bool) -> Bool {
        sameBody && !watching && classes?.contains("ProseMirror") == true
    }

    func focused() -> Bool {
        guard sameWindow(),
              let f = Self.element(root,"AXFocusedUIElement"), CFEqual(f,editor),
              let p = Self.element(editor,"AXParent"), CFEqual(p,body) else { return false }
        return true
    }

    func draft() -> String? {
        guard focused(), let text = Self.value(editor,"AXValue") as? String else { return nil }
        let blank = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.init(charactersIn: "\u{fffc}"))
        return text.trimmingCharacters(in: blank).isEmpty ? "" : text
    }

    private struct Controls {
        var idle = false
        var candidate: BoundSubmission?
        var voice: (action: VoiceControl, button: AXUIElement, group: AXUIElement)?
        var geminiMicrophone = false
    }

    // Inspect one compact composer at a time, never a chat list or window.
    private func controls(in group: AXUIElement, starting: Bool = false, stopOnly: Bool = false) -> Controls? {
        guard let children = Self.value(group,"AXChildren") as? [AXUIElement], children.count <= 32 else { return nil }
        var controls = Controls()
        var nodes = children
        var budget = 70
        var sawEditor = false
        while let node = nodes.popLast() {
            budget -= 1
            guard budget >= 0, let role = Self.value(node,"AXRole") as? String else { return nil }
            switch role {
            case "AXTextArea":
                // A recording overlay can temporarily replace the editor.
                // Only the already-bound stop operation may ignore that change.
                guard !sawEditor, stopOnly || CFEqual(node, editor) else { return nil }
                sawEditor = true
            case "AXGroup", "AXScrollArea":
                guard let sub = Self.value(node,"AXChildren") as? [AXUIElement], sub.count <= 32 else { return nil }
                nodes += sub
            case "AXButton":
                let labels = Self.labels(node)
                let enabled = Self.value(node,"AXEnabled") as? Bool == true
                if enabled && labels.contains(where: { ["Dictate","听写","聽寫","Start dictation","开始听写"].contains($0) }) {
                    controls.idle = true
                }
                if id == DictationApp.gemini && labels.contains("Use microphone (⌘D)") {
                    controls.geminiMicrophone = true
                }
                if let voice = VoiceControl.match(labels, app: id) {
                    guard controls.voice == nil else { return nil }
                    if enabled { controls.voice = (voice, node, group) }
                }
                guard !starting, ReviewAction.resolve(labels, app: id) != nil ||
                      labels.contains(where: { ReviewAction.resolve([$0], app: id) != nil }) else { continue }
                var actions: CFArray?
                guard controls.candidate == nil, enabled,
                      AXUIElementCopyActionNames(node, &actions) == .success, let names = actions as? [String],
                      let submission = Submission.resolve(app: id, labels: labels, actions: names, key: key) else { return nil }
                controls.candidate = BoundSubmission(button: node, submission: submission)
            default: continue
            }
        }
        return sawEditor || stopOnly ? controls : nil
    }

    private func toolbar(voiceOnly: Bool) -> Controls? {
        var group = body
        // Native text views may be wrapped in a scroll area and a stack.
        let depth = openAI || recipient != nil ? 1 : 4
        for _ in 0..<depth {
            guard let role = Self.value(group, "AXRole") as? String,
                  ["AXGroup", "AXScrollArea"].contains(role) || (recipient != nil && role == "AXSplitGroup"),
                  let result = controls(in: group, starting: voiceOnly) else { return nil }
            if openAI && !result.idle { return nil }
            if voiceOnly, result.voice != nil { return result }
            if !voiceOnly, result.candidate != nil {
                // "Submit" alone might be a form elsewhere in Gemini.
                if id == DictationApp.gemini && !result.geminiMicrophone { return nil }
                return result
            }
            guard let parent = Self.element(group, "AXParent") else { return nil }
            group = parent
        }
        return nil
    }

    private func candidate() -> BoundSubmission? {
        if let telegram { return telegram.candidate() }
        return toolbar(voiceOnly: false)?.candidate
    }

    // Stop can only reach the group pinned at start, even if the app loses
    // focus. Never search another editor or use a generic Stop command.
    private func belongsToVoiceWindow(_ element: AXUIElement) -> Bool {
        guard !application.isTerminated else { return false }
        if let owner = Self.element(element, "AXWindow") { return CFEqual(owner, window) }
        var node = element
        for _ in 0..<32 {
            guard let parent = Self.element(node, "AXParent") else { break }
            if CFEqual(parent, window) { return true }
            node = parent
        }
        return false
    }

    private func ownedControls() -> Controls? {
        guard let group = voiceGroup, belongsToVoiceWindow(group) else { return nil }
        return controls(in: group, starting: true, stopOnly: true)
    }

    var voiceHasEnded: Bool {
        if application.isTerminated { return true }
        guard let start = startedVoiceAt, ProcessInfo.processInfo.systemUptime - start >= 1,
              DictationReader(app: application, route: .builtIn, deviceBusy: false).active() == false else {
            return false
        }
        // A closed window plus a stopped reader ends ownership too.
        if let group = voiceGroup, !belongsToVoiceWindow(group) { return true }
        return ownedControls()?.voice?.action == .start
    }

    func stopVoice(restoreFocus: Bool) -> Bool {
        guard pressVoice(.stop) else { return false }
        if restoreFocus { restoreEditorFocus() }
        return true
    }

    func pressVoice(_ expected: VoiceControl) -> Bool {
        let controls: Controls?
        if expected == .start {
            guard voiceGroup == nil, focused() else { return false }
            controls = toolbar(voiceOnly: true)
        } else {
            controls = ownedControls()
        }
        guard let voice = controls?.voice, voice.action == expected else { return false }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(voice.button, &actions) == .success,
              (actions as? [String])?.contains(kAXPressAction) == true,
              expected == .start ? focused() : belongsToVoiceWindow(voice.button),
              expected.matchesCurrent(Self.labels(voice.button), app: id,
                                      enabled: Self.value(voice.button, "AXEnabled") as? Bool == true),
              AXUIElementPerformAction(voice.button, kAXPressAction as CFString) == .success else { return false }
        voiceGroup = expected == .start ? voice.group : nil
        startedVoiceAt = expected == .start ? ProcessInfo.processInfo.systemUptime : nil
        return true
    }

    private static func labels(_ element: AXUIElement) -> [String] {
        ["AXTitle", "AXDescription", "AXHelp"].compactMap { value(element, $0) as? String }
    }

    // An AX press in Claude can leave its Dictate button focused. Return
    // focus only from that exact composer control, never from a different field.
    func restoreEditorFocus() {
        guard sameWindow(), let focused = Self.element(root, "AXFocusedUIElement"),
              Self.value(focused, "AXRole") as? String == "AXButton",
              let voice = toolbar(voiceOnly: true)?.voice, CFEqual(focused, voice.button),
              let parent = Self.element(editor, "AXParent"), CFEqual(parent, body),
              sameWindow() else { return }
        AXUIElementSetAttributeValue(editor, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    func pinButton(checkMode: Bool = true) -> Bool {
        guard (!checkMode || modeMatches()), let current = candidate() else { return false }
        if let pinned { return pinned == current }
        pinned = current
        return true
    }

    func canSubmit(_ expected: String, before deadline: Double) -> Bool {
        guard !expected.isEmpty, let pinned, modeMatches(), draft() == expected,
              candidate() == pinned, focused(), application.isActive,
              Self.value(pinned.button, "AXEnabled") as? Bool == true,
              ReviewAction.resolve(Self.labels(pinned.button), app: id) == pinned.submission.action,
              Self.value(editor, "AXValue") as? String == expected,
              application.isActive, ProcessInfo.processInfo.systemUptime < deadline else { return false }
        return true
    }

    func submit(_ expected: String, before deadline: Double) -> Bool {
        guard let pinned, canSubmit(expected, before: deadline) else { return false }
        self.pinned = nil
        switch pinned.submission {
        case .press:
            return AXUIElementPerformAction(pinned.button,kAXPressAction as CFString) == .success
        case .weChat(let key):
            // WeChat's Qt control exposes AXRaise only. No global Return,
            // alternate key, or retry if delivery cannot be verified.
            guard id == DictationApp.weChat, recipient != nil, DictationChord.allowed,
                  let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false),
                  CGEventSource.flagsState(.hidSystemState).intersection(
                    [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty,
                  Self.value(editor,"AXIdentifier") as? String == "chat_input_field",
                  draft() == expected, application.isActive, ProcessInfo.processInfo.systemUptime < deadline else { return false }
            down.flags = key.flags
            up.flags = key.flags
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        }
    }
}

// A receiver identifies the USB interface, not which transmitter sent a
// report. Only a local click may authorize the final step for that session.
enum ConfirmationMethod: CaseIterable { case button, onScreen }

struct ConfirmationGate {
    enum Source { case standard, telegram, telegramSystem }
    let source: Source
    private var refreshBegan: Double?
    private var lastAudio: Double?
    private(set) var waitingForLayout = false
    private(set) var waitingForAudio = false
    enum Phase: Equatable { case starting, listening, transcribing, review, confirming, ended }
    enum Action: Equatable { case ignore, stop, resume, show, send, cancel }
    private(set) var phase = Phase.starting
    private(set) var since: Double
    private(set) var text = ""
    private var stableSince: Double?
    let timing: ReviewTiming
    private let baseline: String
    let confirmation: ConfirmationMethod
    init(now: Double, baseline: String = "", confirmation: ConfirmationMethod = .button,
         timing: ReviewTiming = ReviewTiming(), source: Source = .standard) {
        self.source = source
        self.timing = timing.validated
        self.confirmation = confirmation
        since = now
        self.baseline = baseline
    }

    mutating func audioUnavailable() {
        if source != .standard && phase == .transcribing { stableSince = nil }
    }

    // A deletion or a formatting-only change must not arm an existing message.
    // Compare the changed span so dictation at the cursor also works mid-draft.
    private func hasNewText(_ draft: String) -> Bool {
        guard !draft.isEmpty, draft != baseline else { return false }
        if baseline.isEmpty { return true }
        let prefix = zip(baseline, draft).prefix(while: { $0 == $1 }).count
        let old = baseline.dropFirst(prefix)
        let new = draft.dropFirst(prefix)
        let suffix = zip(old.reversed(), new.reversed()).prefix(while: { $0 == $1 }).count
        return new.dropLast(suffix).contains { !$0.isWhitespace && $0 != "\u{fffc}" }
    }

    mutating func update(now: Double, reader: Bool, draft: String?, press: Double? = nil,
                         via method: ConfirmationMethod = .button, refreshing: Bool = false, canOffer: () -> Bool = { true }) -> Action {
        if method == .onScreen && (phase != .confirming || confirmation != .onScreen || press == nil) {
            return cancel()
        }
        guard phase != .ended, now >= since else { return cancel() }
        if let press, (press < since || press > now || now - press > 0.35) { return cancel() }
        waitingForAudio = false
        waitingForLayout = false
        if source != .standard && (phase == .starting || phase == .listening || phase == .transcribing) {
            // A missing wrapper is not a blank draft. Drop all accumulated
            // stability and require a new, complete read before review.
            if let began = refreshBegan, now - began > 0.8 { return cancel() }
            if refreshing {
                guard draft == nil else { return cancel() }
                if refreshBegan == nil { refreshBegan = now }
                stableSince = nil
                waitingForLayout = true
                if phase == .transcribing {
                    guard now - since < 20 else { return cancel() }
                    return .ignore
                }
            } else {
                refreshBegan = nil
            }
            guard draft != nil || refreshing else { return cancel() }
            if reader { lastAudio = now }
            if source == .telegramSystem, phase == .listening, !reader,
               let lastAudio, now - lastAudio <= 0.38, now - since < 600 {
                // CoreSpeech may close one polling tick before the stop
                // press. Never infer a press from silence or start a toggle.
                if press == nil { waitingForAudio = true; return .ignore }
                phase = .transcribing
                since = now
                return .stop
            }
        }
        guard draft != nil || waitingForLayout else { return cancel() }
        let draft = draft ?? ""
        switch phase {
        case .starting:
            if now - since > 6 { return cancel() }
            if reader { phase = .listening }
            if press != nil {
                if reader && source != .standard {
                    phase = .transcribing
                    since = now
                } else { phase = .ended }
                return .stop
            }
        case .listening:
            guard reader, now - since < 600 else { return cancel() }
            if press != nil { phase = .transcribing; since = now; return .stop }
        case .transcribing:
            guard now - since < 20 else { return cancel() }
            if reader { stableSince = nil; return .ignore }
            if stableSince == nil || draft != text {
                guard hasNewText(draft) else { stableSince = nil; return .ignore }
                stableSince = now
                text = draft
            }
            guard let stableSince, now - stableSince >= 0.45 else { return .ignore }
            // The editable text can settle before the toolbar does.
            guard canOffer() else { return .ignore }
            phase = .review
            since = now
        case .review:
            guard !reader, text == draft, now - since < timing.choiceDuration else { return cancel() }
            if let press {
                // Attribute a delayed report to the visible choice at press time.
                // If the next choice is already visible, discard the event.
                guard let choice = timing.choice(at: press - since) else { return cancel() }
                if let visible = timing.choice(at: now - since), visible != choice { return cancel() }
                if choice == .resume {
                    self = ConfirmationGate(now: now, baseline: draft, confirmation: confirmation, timing: timing, source: source)
                    return .resume
                }
                phase = .confirming
                since = now
                return .show
            }
        case .confirming:
            guard !reader, text == draft, now - since < timing.confirmationDuration else { return cancel() }
            if let press {
                guard method == confirmation else { return .ignore }
                guard press - since >= timing.confirmationDelay else { return cancel() }
                phase = .ended
                return .send
            }
        case .ended: return .cancel
        }
        return .ignore
    }
    mutating func presented(at time: Double) { if phase == .confirming || phase == .review { since = time } }
    private mutating func cancel() -> Action { phase = .ended; return .cancel }
}

@MainActor
final class SendSession {
    let target: ChatComposer
    let route: AppDictation
    var reader: DictationReader
    var gap = AudioSampleGap()
    var gate: ConfirmationGate
    let hud = SendHUD()
    var progress: SendHint?
    var checked: Double
    var invalid = false
    var toolbarPending: Double?
    var reportedWait = false
    private var observer: NSObjectProtocol?

    init(target: ChatComposer, baseline: String, now: Double, route: AppDictation, reader: DictationReader,
         confirmation: ConfirmationMethod, timing: ReviewTiming = ReviewTiming()) {
        self.route = route
        self.reader = reader
        let pid = target.pid
        self.target = target
        let source: ConfirmationGate.Source = target.isTelegram ? (route == .system ? .telegramSystem : .telegram) : .standard
        gate = ConfirmationGate(now: now, baseline: baseline, confirmation: confirmation, timing: timing, source: source)
        checked = now
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == pid else { return }
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        invalid = true
        target.unwatch()
        hud.hide()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }
}
