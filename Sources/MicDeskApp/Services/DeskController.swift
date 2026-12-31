import AppKit
import MicDeskCore
import MicDeskEngine
import MicDeskRadio
import MicDeskStudio
import Observation

@MainActor protocol CaptureRadio: AnyObject {
    var selected: RadioProfile { get set }
    var output: (@Sendable ([Float]) -> Void)? { get set }
    var lostLink: (@MainActor () -> Void)? { get set }
    var interrupted: (@MainActor () -> Void)? { get set }
    var awaitingReset: Bool { get set }
    var running: Bool { get }
    var holdingConnection: Bool { get }
    var streaming: Bool { get }
    var message: String { get }
    func start()
    func stop(allowStandby: Bool)
    func releaseConnection()
}
extension LabController: CaptureRadio {}

@MainActor protocol InputCapture: AnyObject {
    var output: (@Sendable ([Float]) -> Void)? { get set }
    var interrupted: (@MainActor () -> Void)? { get set }
    var streaming: Bool { get }
    var message: String { get }
    func start()
    func stop()
}
extension EndpointCapture: InputCapture {}

enum DeskPage: Hashable {
    case device(MicModel), recordings, remote, health, setup, diagnostics, buttonPreview
}

enum DeskLanguage: String, CaseIterable {
    case system, zh, en
    func name(_ chinese: Bool) -> String {
        switch self {
        case .system: chinese ? "跟随系统" : "System"
        case .zh: "简体中文"
        case .en: "English"
        }
    }
}

@MainActor @Observable
final class DeskController {
    static let models: [MicModel] = [.second, .mini, .mini2, .mini2S, .third, .original]
    let shelf: RecordingShelf
    let options: DesktopOptions
    var language: DeskLanguage {
        didSet { preferences.set(language.rawValue, forKey: "micdesk.language") }
    }
    var zh: Bool {
        language == .system ? Locale.preferredLanguages.first?.hasPrefix("zh") == true : language == .zh
    }
    private(set) var model: MicModel
    private(set) var page: DeskPage
    let driver = DriverMaintenance()
    let updates = MicDockUpdates()
    private let readPermissions: @MainActor () -> PermissionReadings
    private(set) var permissions: PermissionReadings

    func refreshPermissions() {
        let current = readPermissions()
        guard permissions != current else { return }
        let changed = permissions.accessibility != current.accessibility
        permissions = current
        if changed {
            composerAccess?.configure([])
            refreshAppAccess()
        }
    }

    var soundWarning: SoundWarning? {
        guard live else { return nil }
        return SoundWarning(input: inventory.inputIsMic, output: inventory.outputIsMic)
    }
    enum PreferencesTab: Hashable { case general, controls, permissions, maintenance }
    var preferencesTab = PreferencesTab.general
    var inputName: String { driver.snapshot?.liveName ?? "MicDock" }
    var maintenanceLocked: Bool { driver.opening || updates.isBusy }
    var diagnosticReads = 0
    var busyForMaintenance: Bool {
        diagnosticReads > 0 || active || systemInput || recording || wantsRecording || endingRecording || finishing ||
        reconnecting || sleeping || idleStop || changingLink != nil || receiverButton.state == .testing ||
        shelf.busy || shelf.playing != nil || sending != nil || heldDictation.active
    }

    static func libraryDirectory(in music: URL) -> URL {
        let legacy = music.appending(path: "MicDesk", directoryHint: .isDirectory)
        // Files in the existing managed folder retain their recovery and Trash protections.
        if (try? legacy.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({
            $0.isDirectory == true && $0.isSymbolicLink != true
        }) == true { return legacy }
        return music.appending(path: "MicDock", directoryHint: .isDirectory)
    }

    // Only the meter and diagnostics observe every snapshot. In particular
    // the menu bar icon must not redraw its replicas for every PCM update.
    private(set) var recording = false
    private(set) var recordingPaused = false
    private(set) var recordedSeconds = 0
    private(set) var hasReader = false
    private(set) var hasFrames = false
    let history = HealthHistory()
    private(set) var sample = DeskEngine.Snapshot() {
        didSet {
            if recording != sample.recording { recording = sample.recording }
            if recordingPaused != sample.paused { recordingPaused = sample.paused }
            let seconds = sample.recordedFrames / 48_000
            if recordedSeconds != seconds { recordedSeconds = seconds }
            let reading = sample.hasClients && sample.systemActive
            if hasReader != reading { hasReader = reading }
            if hasFrames != (sample.frames > 0) {
                hasFrames = sample.frames > 0
                if hasFrames && usesInput && permissions.microphone != .allowed { refreshPermissions() }
            }
        }
    }
    private(set) var active = false
    private(set) var message: String?
    private(set) var finishing = false
    var canPlayRecording: Bool { !maintenanceLocked && !wantsRecording && !recording && !endingRecording && !shelf.busy }
    var startingFile: Bool { wantsRecording && !recording && !reconnecting }
    var remotePaused = false
    private(set) var battery: ClosedRange<Int>?
    private(set) var muted = false
    @ObservationIgnored private var gestures = LinkGestures()
    var singleAction = LinkAction.off { didSet { saveAction(singleAction, "single") } }
    var doubleAction = LinkAction.off { didSet { saveAction(doubleAction, "double") } }

    var tripleAction = LinkAction.off { didSet { saveAction(tripleAction, "triple") } }
    var dictationTarget: DictationTarget {
        didSet {
            resetButtonBinding()
            dictationNotice = nil
            if dictationTarget != .inApp {
                sharedTarget = dictationTarget
                preferences.set(sharedTarget.rawValue, forKey: "dictation.shared")
            }
            preferences.set(dictationTarget.rawValue, forKey: "dictation.target")
            refreshAppAccess()
        }
    }
    private(set) var sharedTarget: DictationTarget
    var fallbackTarget: DictationFallback {
        didSet {
            resetButtonBinding()
            dictationNotice = nil
            preferences.set(fallbackTarget.rawValue, forKey: "dictation.fallback")
            refreshAppAccess()
        }
    }
    var customProviderID: String? {
        didSet {
            resetButtonBinding()
            dictationNotice = nil
            preferences.set(customProviderID, forKey: "dictation.customProvider")
            refreshAppAccess()
        }
    }
    var reviewTiming: ReviewTiming {
        didSet {
            resetButtonBinding()
            reviewTiming.save(to: preferences)
        }
    }
    var dictationLetter: String {
        didSet { resetButtonBinding(); preferences.set(dictationLetter, forKey: "dictation.key") }
    }
    private(set) var appProfiles: [String: AppDictation]
    var appBindings: [String: DictationChord] { appProfiles.compactMapValues(\.chord) }
    @ObservationIgnored let heldDictation = HeldDictation()
    var dictationNotice: String?

    func setAppShortcut(_ shortcut: DictationChord?, for bundle: String) {
        setProfile(shortcut.map(AppDictation.toggle), for: bundle)
    }

    func setProfile(_ profile: AppDictation?, for bundle: String) {
        guard !bundle.isEmpty, profile?.valid(for: bundle) != false else { return }
        resetButtonBinding()
        appProfiles[bundle] = profile
        refreshAppAccess()
        preferences.set(try? JSONEncoder().encode(appProfiles), forKey: "dictation.apps.v1")
        dictationNotice = nil
    }

    func profile(for bundle: String?, mode: OpenAIMode = .unknown) -> AppDictation? {
        guard let bundle, let key = OpenAIMode.key(bundle: bundle, mode: mode,
            separateChat: appProfiles[DictationApp.chat] != nil) else { return nil }
        return appProfiles[key]
    }

    func effectiveRoute(for bundle: String?, mode: OpenAIMode = .unknown) -> AppDictation? {
        switch dictationTarget {
        case .system: return .system
        case .voiceInk: return .voiceInk
        case .global: return .external
        case .inApp:
            guard let bundle, bundle != Bundle.main.bundleIdentifier, bundle != DictationChord.voiceID,
                  bundle != customProviderID else { return nil }
            if bundle == DictationApp.codex, appProfiles[DictationApp.chat] != nil, mode == .unknown { return nil }
            return profile(for: bundle, mode: mode) ?? fallbackTarget.route
        }
    }

    var voiceShortcut: DictationChord? { .voiceInk(UserDefaults(suiteName: DictationChord.voiceID)) }

    let receiverButton = ReceiverButton()
    var receiverControls: Bool {
        if case let .input(selected) = source { return selected?.usb ?? true }
        return false
    }
    private var buttonAvailable: Bool { bluetooth || (receiverControls && receiverButton.state == .ready) }
    var allowsMultiPress: Bool { bluetooth && model.linkKeyPolicy == .multiPress }
    var usesDictation: Bool {
        (bluetooth || receiverControls) && (singleAction == .dictate || (allowsMultiPress && (doubleAction == .dictate || tripleAction == .dictate)))
    }
    var dictationChord: DictationChord? {
        switch dictationTarget {
        case .system: nil
        case .inApp: .resolve(appBindings, front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        case .global: .global(dictationLetter)
        case .voiceInk: .voiceInk(UserDefaults(suiteName: DictationChord.voiceID))
        }
    }
    private let postChord: @MainActor (DictationChord) -> Bool
    @ObservationIgnored private var sending: SendSession?
    var confirmSend: Bool {
        didSet {
            resetButtonBinding()
            refreshAppAccess()
            preferences.set(confirmSend, forKey: "confirmSend." + model.rawValue)
        }
    }
    var weChatSendKey: WeChatSendKey {
        didSet {
            resetButtonBinding()
            preferences.set(weChatSendKey.rawValue, forKey: "dictation.weChatSendKey")
        }
    }
    var canConfigureSend: Bool {
        guard (bluetooth || receiverControls), singleAction == .dictate,
              !allowsMultiPress || (doubleAction == .off && tripleAction == .off) else { return false }
        switch dictationTarget {
        case .global: return customProviderID != nil
        case .inApp: return appProfiles.keys.contains(where: DictationApp.known.contains) ||
            (fallbackTarget != .off && (fallbackTarget != .global || customProviderID != nil))
        case .system, .voiceInk: return true
        }
    }

    @ObservationIgnored private let sendHint = SendHUD()
    @ObservationIgnored private var builtInVoice = NativeVoiceSession()
    @ObservationIgnored private var globalSession: (guardState: GlobalDictationGuard, reader: DictationReader)?
    @ObservationIgnored private var composerAccess: ComposerAccess?

    func enableAppAccess() {
        composerAccess = ComposerAccess()
        refreshAppAccess()
    }

    func prepareApplication(_ app: NSRunningApplication) { composerAccess?.prepare(app) }
    func applicationExited(_ app: NSRunningApplication) { composerAccess?.terminated(app) }

    private func refreshAppAccess() {
        guard let composerAccess else { return }
        let enabled = active && buttonAvailable && !finishing && !sleeping && !muted && !reconnecting &&
            usesDictation
        let profiles = [DictationApp.claude, DictationApp.build, DictationApp.bot].reduce(into: [String: AppDictation]()) {
            $0[$1] = effectiveRoute(for: $1)
        }
        composerAccess.configure(enabled ? ComposerAccess.required(
            for: profiles, review: systemInput && canConfigureSend && confirmSend
        ) : [])
    }

    func endAppAccess() {
        receiverButton.stop()
        receiverWasReady = false
        cancelSend()
        composerAccess?.configure([])
    }

    private func hint(_ reason: SendHint) {
        guard reason.shouldPresent(in: preferences), !builtInVoice.needsManualStop || reason == .stopManually else { return }
        sendLog.notice("Unavailable: \(reason.rawValue, privacy: .public)")
        // Setup errors also matter in apps without a supported chat composer.
        // Avoid carrying old chat-specific warnings into unrelated apps.
        switch reason {
        case .focus, .changed, .busy, .unavailable, .preparing, .noText, .interrupted:
            guard let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                  DictationApp.known.contains(bundle) else { return }
        default: break
        }
        sendHint.show(zh: zh, start: ProcessInfo.processInfo.systemUptime, hint: reason) {}
    }

    private func cancelSend(releaseHold: Bool = true, reason: StaticString = "session closed") {
        if let flow = sending, flow.target.isTelegram {
            sendLog.notice("Telegram closed: \(String(describing: reason), privacy: .public), phase=\(String(describing: flow.gate.phase), privacy: .public)")
        }
        if !builtInVoice.needsManualStop { sendHint.hide() }
        sending?.close()
        sending = nil
        if releaseHold {
            if heldDictation.active { heldDictation.stop() }
            if !builtInVoice.needsManualStop && !builtInVoice.stop(userPressed: false) { hint(.stopManually) }
        }
    }

    // True consumes the key. Only stopping or resuming may pass through to dictation.
    private func checkSend(press: Double? = nil, via method: ConfirmationMethod = .button) -> Bool {
        guard let flow = sending else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard confirmSend, canConfigureSend, systemInput, ready, !muted, !finishing, buttonAvailable,
              flow.gate.confirmation == (receiverControls ? .onScreen : .button),
              !sleeping, !flow.invalid, now - flow.checked < 0.85 else {
            cancelSend(reason: flow.invalid ? "application changed" : now - flow.checked >= 0.85 ? "poll expired" : "input unavailable")
            return true
        }
        if press == nil && now - flow.checked < 0.12 { return true }
        flow.checked = now
        let field = flow.target
        let text: String?
        if flow.gate.phase == .starting || flow.gate.phase == .listening {
            text = field.trackingVoice() ? "" : nil
        } else if flow.gate.phase == .transcribing && !field.focused() {
            if flow.route == .builtIn && now - flow.gate.since < 0.8 { field.restoreEditorFocus() }
            text = field.trackingVoice() ? "" : nil
        } else { text = field.draft() }
        let prior = flow.gate.phase
        let preReview = prior == .starting || prior == .listening || prior == .transcribing
        let refreshing = field.isTelegram && preReview && text == nil && field.refreshingTelegramLayout()
        guard let reading = flow.reader.sample(deviceBusy: hasReader) else {
            flow.gate.audioUnavailable()
            if text != nil, (prior != .review && prior != .confirming || text == flow.gate.text),
               flow.gap.canWait(now: now, press: press) { return true }
            cancelSend(releaseHold: press != nil || text == nil, reason: text == nil ? "focus lost" : "reader unavailable")
            hint(text == nil ? .focus : .inputUnknown)
            return true
        }
        flow.gap.reset()
        if (prior == .review || prior == .confirming) && !field.pinButton(checkMode: press != nil) {
            cancelSend(reason: "focus or toolbar changed"); hint(.changed); return true
        }
        var toolbarPending = false
        let wasWaiting = flow.gate.waitingForLayout || flow.gate.waitingForAudio
        let action = flow.gate.update(now: now, reader: reading, draft: text, press: press, via: method,
                                      refreshing: refreshing) {
            toolbarPending = !field.pinButton()
            return !toolbarPending
        }
        if field.isTelegram {
            if !wasWaiting && (flow.gate.waitingForLayout || flow.gate.waitingForAudio) {
                sendLog.notice("Telegram waiting: \(flow.gate.waitingForLayout ? "layout" : "audio", privacy: .public)")
            }
            if prior == .transcribing, flow.gate.phase == .transcribing, !flow.reportedWait,
               now - flow.gate.since >= 1.5 {
                flow.reportedWait = true
                let delay = reading ? "audio" : refreshing ? "layout" : toolbarPending ? "button" : "new stable text"
                sendLog.notice("Telegram awaiting: \(delay, privacy: .public)")
            }
            if prior == .transcribing, flow.gate.phase == .transcribing, reading,
               flow.route == .system || flow.route == .voiceInk, now - flow.gate.since >= 3 {
                cancelSend(reason: "stop unconfirmed")
                hint(.stopManually)
                return true
            }
        }
        if toolbarPending {
            if let pending = flow.toolbarPending, now - pending > (field.isTelegram ? 4 : 2) {
                cancelSend(reason: "toolbar unavailable"); hint(.busy); return true
            }
            if flow.toolbarPending == nil { flow.toolbarPending = now }
        } else {
            flow.toolbarPending = nil
        }
        if prior != flow.gate.phase {
            sendLog.notice("Phase: \(String(describing: prior), privacy: .public) -> \(String(describing: flow.gate.phase), privacy: .public)")
        }
        if flow.gate.phase == .listening || flow.gate.phase == .transcribing {
            let next = SendHint.progress(phase: flow.gate.phase, reading: reading,
                                         attributed: flow.reader.attributed, elapsed: now - flow.gate.since)
            if next != flow.progress {
                flow.progress = next
                if let next, next.shouldPresent(in: preferences) {
                    flow.hud.show(zh: zh, start: now, hint: next, app: field.name) { [weak self, weak flow] in
                        // Hiding the initial listening tip must never stop a live mic.
                        guard next != .capturing, let self, let flow, self.sending === flow else { return }
                        self.cancelSend(reason: "prompt dismissed")
                    }
                } else {
                    flow.hud.hide()
                }
            }
        }
        if prior == .transcribing && flow.gate.phase == .review {
            guard let intent = field.action, field.watchFocus(), field.focused(), !flow.invalid,
                  !field.isTelegram || field.draft() == flow.gate.text else {
                cancelSend(reason: "focus or toolbar changed"); hint(.changed); return true
            }
            let shown = ProcessInfo.processInfo.systemUptime
            flow.gate.presented(at: shown)
            flow.hud.show(zh: zh, start: shown, timing: flow.gate.timing, choosing: true, intent: intent, app: field.name) { [weak self, weak flow] in
                if let self, let flow, self.sending === flow { self.cancelSend(reason: "prompt dismissed") }
            }
            return true
        }
        switch action {
        case .ignore: break
        case .resume:
            flow.progress = nil
            flow.reportedWait = false
            guard flow.hud.visible, field.focused(), !flow.invalid else { cancelSend(); return true }
            field.unwatch()
            flow.hud.hide()
            return false
        case .stop:
            if flow.gate.phase == .ended {
                cancelSend()
                hint(.noInput)
            }
            return false
        case .cancel:
            // Losing audio proof must not release a held dictation key mid-sentence.
            if field.isTelegram {
                sendLog.notice("Telegram rejected: phase=\(String(describing: prior), privacy: .public) reader=\(reading, privacy: .public) field=\(text != nil, privacy: .public) press=\(press != nil, privacy: .public)")
            }
            cancelSend(releaseHold: press != nil || text == nil, reason: "gate rejected")
            if prior == .starting || prior == .listening {
                hint(text == nil ? .focus : prior == .starting ? .noInput : .interrupted)
                return true
            }
            if prior == .transcribing {
                hint(reading ? .listening : text == nil ? .focus : .noText)
            } else if text != flow.gate.text {
                hint(.changed)
            } else if reading {
                hint(.listening)
            }
        case .show:
            guard flow.hud.visible, let intent = field.action, field.draft() == flow.gate.text, !flow.invalid else {
                cancelSend(); hint(.unavailable); return true
            }
            let shown = ProcessInfo.processInfo.systemUptime
            flow.gate.presented(at: shown)
            var local: (@MainActor () -> Void)?
            if flow.gate.confirmation == .onScreen {
                local = { [weak self, weak flow] in
                    guard let self, let flow, self.sending === flow, !flow.invalid else { return }
                    let stamp = ProcessInfo.processInfo.systemUptime
                    guard self.receiverButton.stillBound(to: self.endpoint, model: self.model) else {
                        self.endAppAccess()
                        return
                    }
                    _ = self.checkSend(press: stamp, via: .onScreen)
                }
            }
            flow.hud.show(zh: zh, start: shown, timing: flow.gate.timing, intent: intent, app: field.name, confirm: local) { [weak self, weak flow] in
                if let self, let flow, self.sending === flow { self.cancelSend(reason: "prompt dismissed") }
            }
        case .send:
            let deadline = flow.gate.since + flow.gate.timing.confirmationDuration
            let ok = !flow.invalid && flow.hud.visible && flow.reader.sample(deviceBusy: engine.poll().hasClients) == false &&
                field.submit(flow.gate.text, before: deadline)
            cancelSend(reason: ok ? "button pressed" : "submission not confirmed")
            if !ok {
                hint(.unconfirmed)
                dictationNotice = zh ? "无法确认是否已发送，重试前请先检查聊天记录。" : "Couldn’t confirm sending. Check the chat before retrying."
            }
        }
        return true
    }

    private func dictate(stamp: Double?) {
        sendHint.hide()
        let current = sending
        let continuing = current != nil
        let wasHeld = heldDictation.active
        if !continuing { builtInVoice.discardIfEnded() }
        let wasBuiltIn = builtInVoice.active
        if continuing {
            guard let stamp else { cancelSend(); return }
            if checkSend(press: stamp) { return }
        }
        if wasHeld { heldDictation.stop(); return }
        if wasBuiltIn {
            if let current, current.gate.source == .telegramSystem, current.gate.phase == .transcribing,
               current.reader.active() == false {
                // The OS stopped first. Never post another toggle into an idle input.
                builtInVoice.discardIfEnded()
                if builtInVoice.active {
                    cancelSend(releaseHold: false, reason: "stop not yet verifiable")
                    hint(.stopManually)
                }
                return
            }
            if !builtInVoice.stop(userPressed: true) {
                cancelSend(reason: "stop command unavailable")
                hint(.stopManually)
            }
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        if let current {
            // A PID may host several chats. Do not replay a toggle into a
            // new composer after switching windows or losing the original.
            guard front?.processIdentifier == current.target.pid, current.target.trackingVoice() else {
                cancelSend()
                return
            }
        }
        let bundle = front?.bundleIdentifier
        let mode: OpenAIMode
        if bundle == DictationApp.codex, let front, !continuing {
            mode = OpenAIMode.read(front)
        } else { mode = .unknown }
        let route = current?.route ?? effectiveRoute(for: bundle, mode: mode)
        guard let route else {
            hint(.chooseMethod)
            dictationNotice = zh ? "请先为当前应用选择听写方式。" : "Choose a dictation method for the active app."
            return
        }
        let local = route != .voiceInk && route != .external
        let providerID = route == .voiceInk ? DictationChord.voiceID : route == .external ? customProviderID : nil
        if !continuing, let session = globalSession {
            let active = session.reader.active()
            if session.guardState.blocks(target: front?.processIdentifier, route: route, providerID: providerID, active: active) {
                hint(.stopManually)
                dictationNotice = zh ? "请先在原应用结束听写。" : "Stop dictation in the original app first."
                return
            }
            if active == false { globalSession = nil }
        }
        if route == .external, let customProviderID {
            guard !DictationApp.known.contains(customProviderID), customProviderID != DictationChord.voiceID,
                  customProviderID != Bundle.main.bundleIdentifier,
                  NSRunningApplication.runningApplications(withBundleIdentifier: customProviderID).count == 1 else {
                hint(.openProvider)
                dictationNotice = zh ? "请打开选定的听写工具。" : "Open the selected dictation tool."
                return
            }
        }
        if route == .voiceInk, !continuing,
           DictationChord.voiceInkMaySend(UserDefaults(suiteName: DictationChord.voiceID)) {
            dictationNotice = zh ? "请在 VoiceInk 的模式中关闭自动发送，并选择粘贴文本。" : "Turn off Auto Send and choose Paste in VoiceInk modes."
            hint(.autoSend)
            return
        }
        if route == .voiceInk && NSRunningApplication.runningApplications(withBundleIdentifier: DictationChord.voiceID).isEmpty {
            hint(.openVoiceInk)
            dictationNotice = zh ? "请先打开 VoiceInk。" : "Open VoiceInk before dictating."
            return
        }
        let chord = route == .voiceInk ? voiceShortcut : route == .external ? .global(dictationLetter) : route.chord
        if route == .voiceInk && chord == nil {
            hint(.setVoiceShortcut)
            dictationNotice = zh ? "请在 VoiceInk 中设置切换听写的快捷键。" : "Set a toggle shortcut in VoiceInk."
            return
        }
        if route != .external && front?.isActive != true { return }
        var composer: (target: ChatComposer, baseline: String)?
        var reader: DictationReader?
        let wantsReview = (route != .external || customProviderID != nil) && confirmSend && canConfigureSend && systemInput && !muted &&
            stamp.map { ProcessInfo.processInfo.systemUptime - $0 < 0.35 } == true
        if !continuing, wantsReview || route == .builtIn,
           let front, let bundle, DictationApp.known.contains(bundle) {
            composerAccess?.prepare(front)
            let probe = DictationReader(app: front, route: route, deviceBusy: hasReader, customID: customProviderID)
            switch ReviewStart.evaluate(input: probe.active(), route: route) {
            case .prepare:
                var issue = SendHint.focus
                composer = ChatComposer.prepare(front, mode: mode, key: weChatSendKey, issue: &issue)
                if composer == nil {
                    let warming = composerAccess?.warming(front) == true
                    // Never tell the user to retry while also firing a toggle.
                    if warming && route != .voiceInk { hint(.preparing); return }
                    hint(issue)
                    if route == .builtIn || route == .system || bundle == DictationApp.telegram { return }
                } else if wantsReview { reader = probe }
            case .stopOnly: break
            case .busy: hint(.listening); return
            case .uncertain:
                hint(.inputUnknown)
                if route == .builtIn || route == .system || bundle == DictationApp.telegram { return }
            }
        }
        // When a shortcut has no review session, a short status tip is safe
        // only after a verified idle-to-active transition for that provider.
        let untracked: DictationReader? = {
            guard !continuing, let front, front.isActive,
                  !wantsReview || !DictationApp.known.contains(bundle ?? ""),
                  route != .external || customProviderID != nil,
                  SendHint.showsProgress(in: preferences) else { return nil }
            let provider = DictationReader(app: front, route: route, deviceBusy: hasReader, customID: customProviderID)
            // System and built-in routes already check for idle before starting.
            if route == .system || route == .builtIn { return provider }
            return provider.active() == false ? provider : nil
        }()
        if route != .external && front?.isActive != true { cancelSend(); return }
        let sent: Bool
        if route == .system {
            guard let front, DictationReader(app: front, route: route, deviceBusy: hasReader).active() == false,
                  let voice = SystemDictation(app: front) else {
                cancelSend()
                hint(.systemUnavailable)
                dictationNotice = zh ? "系统听写不可用，请检查「系统设置 → 键盘」中的听写设置。" : "Check Dictation in System Settings → Keyboard."
                return
            }
            builtInVoice.begin(voice)
            sent = true
        } else if route == .builtIn {
            guard let target = current?.target ?? composer?.target, target.pressVoice(.start) else {
                cancelSend()
                hint(.noVoiceControl)
                return
            }
            builtInVoice.begin(target)
            sent = true
        } else if case .hold(let hold) = route, let front {
            sent = heldDictation.start(hold, app: front)
        } else if route == .voiceInk, let current, current.gate.phase == .transcribing {
            guard current.reader.active() == true, current.target.trackingVoice() else {
                cancelSend()
                hint(.stopManually)
                return
            }
            if let stopped = VoiceInkStop.press(reader: current.reader, target: current.target) {
                sent = stopped
            } else {
                sent = current.reader.active() == true && current.target.trackingVoice() && chord.map(postChord) == true
            }
        } else if let chord {
            sent = local ? chord.post(to: front) : postChord(chord)
        } else { sent = false }
        if !sent {
            cancelSend()
            if !local && continuing { hint(.stopManually) }
            else { hint(DictationChord.allowed ? .releaseModifiers : .accessibility) }
        }
        if sent, let providerID, let front {
            globalSession = (GlobalDictationGuard(target: front.processIdentifier, route: route, providerID: providerID),
                             DictationReader(app: front, route: route, deviceBusy: hasReader, customID: customProviderID))
        }
        if sent, let composer, let reader {
            sendLog.notice("Tracking dictation")
            sending = SendSession(target: composer.target, baseline: composer.baseline,
                                  now: ProcessInfo.processInfo.systemUptime, route: route, reader: reader,
                                  confirmation: receiverControls ? .onScreen : .button, timing: reviewTiming)
        } else if sent, let untracked, let front {
            let name = composer?.target.name ?? front.localizedName ?? (zh ? "听写" : "Dictation")
            sendHint.observeStart(untracked, in: front, name: name, manualSend: wantsReview, zh: zh)
        }
        if sent { dictationNotice = nil }
        else if !DictationChord.allowed {
            dictationNotice = nil
            refreshPermissions()
        } else {
            dictationNotice = zh ? "请松开修饰键，在目标应用中重试。" : "Release modifier keys and try again in the target app."
        }
    }

    private func resetButtonBinding() {
        gestures.cancel()
        // A press begun under the old action must never run the new one.
        if receiverButton.connected {
            receiverButton.stop(.changed)
            receiverWasReady = false
            refreshAppAccess()
        }
        cancelSend()
    }

    private func saveAction(_ action: LinkAction, _ key: String) {
        resetButtonBinding()
        dictationNotice = nil
        refreshAppAccess()
        preferences.set(action.rawValue, forKey: "link." + model.rawValue + "." + key)
    }
    func toggleMute() {
        guard let session, systemInput, ready, !finishing else { return }
        cancelSend()
        muted.toggle()
        refreshAppAccess()
        engine.setMuted(muted, session: session)
    }

    func toggleReceiverButton() {
        if receiverButton.connected {
            endAppAccess()
            return
        }
        guard receiverControls, let endpoint, endpoint.usb, page == .remote,
              ready, systemInput, !sleeping, !finishing, singleAction != .off else { return }
        receiverButton.verify(input: endpoint, model: model)
    }

    private func readReceiverButton() {
        guard ready, systemInput, !finishing, !idleStop, singleAction != .off else {
            if receiverButton.connected { endAppAccess() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let event = receiverButton.poll(input: endpoint, model: model, now: now)
        guard receiverButton.state == .ready else {
            // Unplug, permissions loss, a second device, or invalid HID timing.
            if receiverWasReady {
                cancelSend()
                refreshAppAccess()
            }
            receiverWasReady = false
            return
        }
        if !receiverWasReady { receiverWasReady = true; refreshAppAccess() }
        if let event {
            guard ProcessInfo.processInfo.systemUptime - event < 0.35 else { cancelSend(); return }
            perform(.single, stamp: event)
        } else if sending != nil { _ = checkSend() }
    }

    @ObservationIgnored private var receiverWasReady = false

    private func readControls() {
        if receiverControls { readReceiverButton(); return }
        guard ready, bluetooth, !sleeping, !finishing, let lab = radio as? LabController else {
            gestures.cancel(); cancelSend()
            if battery != nil { battery = nil }
            return
        }
        let data = lab.snapshot.transmitter
        let now = ProcessInfo.processInfo.systemUptime
        let fresh = now - (data.measuredAt ?? -.infinity) < (model == .second ? 150 : 4)
        let level = fresh ? data.battery : nil
        if level != battery {
            battery = level
            options.battery(level, model: model, zh: zh)
        }
        handleLinkPresses(data.presses, revision: data.revision, now: now)
    }

    func handleLinkPresses(_ presses: [Double], revision: Int, now: Double) {
        guard ready, bluetooth, !sleeping, !finishing, !idleStop else { gestures.cancel(); cancelSend(); return }
        let events = gestures.poll(presses, revision: revision, now: now,
                                   doubleEnabled: doubleAction != .off, tripleEnabled: tripleAction != .off,
                                   policy: model.linkKeyPolicy)
        if events.count > 1 && (heldDictation.active || builtInVoice.active || sending != nil || (confirmSend && canConfigureSend)) { cancelSend(); return }
        if events.isEmpty && sending != nil { _ = checkSend() }
        for press in events { perform(press, stamp: press == .single ? presses.last : nil) }
    }

    private func perform(_ press: LinkPress, stamp: Double?) {
        guard buttonAvailable else { return }
        let action = switch press {
        case .single: singleAction
        case .double: doubleAction
        case .triple: tripleAction
        }
        switch action {
        case .dictate: dictate(stamp: stamp)
        case .off: break
        case .mute: toggleMute()
        case .record:
            if wantsRecording { endRecording() }
            else if systemInput && canRecord { startRecording() }
        case .pause: togglePause()
        }
    }
    enum Source: Equatable {
        case direct, input(MicEndpoint?), demo
        static func initial(_ model: MicModel) -> Self {
            RadioProfile.allCases.contains { $0.model == model && !$0.experimental } ? .direct : .input(nil)
        }
    }
    private(set) var source: Source
    private var capture: (any InputCapture)?
    private let makeInput: @MainActor (MicEndpoint) -> any InputCapture
    var live: Bool { source != .demo }
    var bluetooth: Bool {
        get { source == .direct }
        set { choose(newValue ? .direct : .demo) }
    }
    var usesInput: Bool { if case .input = source { return true }; return false }
    var availableInputs: [MicEndpoint] { inventory.inputs.filter { $0.matches(model) } }
    var endpoint: MicEndpoint? {
        guard case let .input(selected?) = source, availableInputs.contains(selected) else { return nil }
        return selected
    }
    var missingInput: Bool { usesInput && endpoint == nil }
    var awaitingTrialLink: Bool { trial && bluetooth && !active && !inventory.connected.contains(model) }
    var supportsDirect: Bool { model != .original }
    var trial: Bool { model == .third || model == .mini2S }
    func choose(_ next: Source) {
        guard canChangeSource, !sleeping, next != source else { return }
        switch next {
        case .direct, .demo: guard supportsDirect else { return }
        case .input(let input?): guard availableInputs.contains(input) else { return }
        case .input(nil): break
        }
        releaseConnection()
        endAppAccess()
        source = next
        failedLink = nil
        message = nil
        lastSaved = nil
        systemInput = false
        battery = nil
        sample = .init()
    }
    private(set) var systemInput = false {
        didSet {
            guard oldValue != systemInput else { return }
            options.syncHotKey(virtualMic: systemInput)
            refreshAppAccess()
        }
    }
    let recordingsDirectory: URL
    private(set) var lastSaved: URL?
    private(set) var endingRecording = false
    private var pendingURL: URL?
    private var idleStop = false

    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let engine: DeskEngine
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var indexedRecording: URL?
    private var radio: (any CaptureRadio)?
    private let makeRadio: @MainActor () -> any CaptureRadio
    let inventory: DeviceInventory
    let routeGuard = AudioRouteGuard()
    private let changeLink: @Sendable (BluetoothPeer) async -> Bool
    private(set) var changingLink: BluetoothPeer?
    private var failedLink: BluetoothPeer?
    var linkTargets: [BluetoothPeer] {
        let matches = inventory.peers.filter { $0.model == model }
        return matches.contains(where: { $0.connected }) ? matches.filter { $0.connected } : matches
    }
    var linkFailed: Bool {
        guard let failedLink else { return false }
        return linkTargets.contains(failedLink)
    }
    var linkTitle: String {
        if let peer = changingLink {
            return peer.connected ? (zh ? "正在断开…" : "Disconnecting…") : (zh ? "正在连接…" : "Connecting…")
        }
        if linkFailed { return zh ? "重试" : "Retry" }
        if inventory.connected.contains(model) { return zh ? "断开连接" : "Disconnect" }
        return inventory.paired.contains(model) ? (zh ? "连接" : "Connect") : (zh ? "配对" : "Pair")
    }

    func toggleLink(_ peer: BluetoothPeer) async {
        guard canChangeSource, bluetooth, !sleeping, !needsAccess else { return }
        inventory.refresh()
        guard !needsAccess, linkTargets.contains(peer) else { return }
        changingLink = peer
        failedLink = nil
        message = nil
        defer { changingLink = nil }
        if peer.connected { releaseConnection() }
        let accepted = await changeLink(peer)
        guard !sleeping, !Task.isCancelled else { return }
        if !peer.connected {
            if accepted { inventory.allowRetry(peer.id) }
            else {
                inventory.refresh()
                inventory.rejectConnection(peer.id)
                failedLink = peer
                return
            }
        }
        // Confirm the requested transmitter, never a sibling of the same model.
        // A single positive sample during Bluetooth negotiation is provisional.
        var consecutive = 0
        for attempt in 0...14 {
            guard !sleeping, !Task.isCancelled else { return }
            inventory.refresh()
            let changed = inventory.peers.contains {
                $0.id == peer.id && $0.model == peer.model && $0.connected != peer.connected
            }
            consecutive = changed ? consecutive + 1 : 0
            if consecutive >= (peer.connected ? 1 : 5) { return }
            if !accepted || attempt == 14 { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if !peer.connected { inventory.rejectConnection(peer.id) }
        failedLink = peer
    }

    private(set) var reconnecting = false
    private(set) var wantsRecording = false
    private var pausedByUser = false
    var pendingSegment: Bool { reconnecting && wantsRecording && !pausedByUser }
    private var sleeping = false


    init(preferences: UserDefaults = .standard,
         inventory: DeviceInventory = DeviceInventory(),
         readPermissions: @escaping @MainActor () -> PermissionReadings = PermissionReadings.current,
         engine: DeskEngine = DeskEngine(computeSpectrum: false),
         changeLink: @escaping @Sendable (BluetoothPeer) async -> Bool = BluetoothLink.change,
         recordingsDirectory: URL = DeskController.libraryDirectory(in: .musicDirectory),
         postChord: @escaping @MainActor (DictationChord) -> Bool = { $0.post() },
         makeInput: @escaping @MainActor (MicEndpoint) -> any InputCapture = { EndpointCapture(endpoint: $0) },
         makeRadio: @escaping @MainActor () -> any CaptureRadio = { LabController() }) {
        self.readPermissions = readPermissions
        permissions = readPermissions()
        self.changeLink = changeLink
        self.engine = engine
        self.recordingsDirectory = recordingsDirectory
        self.inventory = inventory
        self.postChord = postChord
        weChatSendKey = preferences.string(forKey: "dictation.weChatSendKey").flatMap(WeChatSendKey.init) ?? .returnKey
        if let data = preferences.data(forKey: "dictation.apps.v1") {
            appProfiles = ((try? JSONDecoder().decode([String: AppDictation].self, from: data)) ?? [:])
                .filter { $0.value.valid(for: $0.key) }
        } else {
            let previous = preferences.data(forKey: "dictation.bindings").flatMap {
                try? JSONDecoder().decode([String: DictationChord].self, from: $0)
            } ?? [DictationApp.codex: .codex]
            appProfiles = previous.filter { $0.value.isAppShortcut }.mapValues(AppDictation.toggle)
        }
        let selectedTarget = preferences.string(forKey: "dictation.target").flatMap(DictationTarget.init) ?? .inApp
        dictationTarget = selectedTarget
        let previousTool = preferences.string(forKey: "dictation.shared").flatMap(DictationTarget.init) ?? .system
        sharedTarget = selectedTarget != .inApp ? selectedTarget : previousTool == .inApp ? .system : previousTool
        fallbackTarget = preferences.string(forKey: "dictation.fallback").flatMap(DictationFallback.init) ?? .off
        customProviderID = preferences.string(forKey: "dictation.customProvider")
        reviewTiming = ReviewTiming.load(from: preferences)
        dictationLetter = preferences.string(forKey: "dictation.key") ?? "D"
        self.makeInput = makeInput
        self.makeRadio = makeRadio
        self.preferences = preferences
        options = DesktopOptions(preferences)
        shelf = RecordingShelf(defaults: preferences)
        let current = MicModel(rawValue: preferences.string(forKey: "micdesk.model") ?? "") ?? .second
        source = .initial(current)
        confirmSend = preferences.bool(forKey: "confirmSend." + current.rawValue)
        model = current
        page = .device(current)
        singleAction = LinkAction(rawValue: preferences.string(forKey: "link." + current.rawValue + ".single") ?? "") ?? .off
        doubleAction = LinkAction(rawValue: preferences.string(forKey: "link." + current.rawValue + ".double") ?? "") ?? .off
        tripleAction = LinkAction(rawValue: preferences.string(forKey: "link." + current.rawValue + ".triple") ?? "") ?? .off
        language = DeskLanguage(rawValue: preferences.string(forKey: "micdesk.language") ?? "") ?? .system
        options.mute = { [weak self] in self?.toggleMute() }
    }

    var needsSetup: Bool { !preferences.bool(forKey: DesktopOption.setupComplete) }

    func launch(recordings: Bool) {
        if recordings { select(.recordings) }
        else if needsSetup {
            select(.setup)
            suggestConnectedDevice()
        }
    }

    // A single connected device is a helpful first choice. Never override a
    // manual choice or a returning user's transmitter, and never start audio.
    func suggestConnectedDevice() {
        guard page == .setup, needsSetup, canChangeSource,
              preferences.object(forKey: "micdesk.model") == nil,
              inventory.connected.count == 1, let only = inventory.connected.first else { return }
        chooseSetupModel(only)
    }

    func chooseSetupModel(_ choice: MicModel) {
        guard page == .setup, canChangeSource else { return }
        if choice == model { preferences.set(choice.rawValue, forKey: "micdesk.model") }
        else {
            select(.device(choice))
            select(.setup)
        }
    }

    func finishSetup(buttons: Bool = false) {
        guard !finishing else { return }
        preferences.set(true, forKey: DesktopOption.setupComplete)
        select(buttons && !previewKeysOnly ? .remote : .device(model))
    }

    var canChangeSource: Bool { !maintenanceLocked && changingLink == nil && !active && !finishing && !startingFile }
    var onDevice: Bool { if case .device = page { return true }; return false }
    var previewKeysOnly: Bool { !bluetooth && !receiverControls }
    var ambiguousBluetooth: Bool {
        bluetooth && !active && inventory.peers.filter { $0.model == model && $0.connected }.count > 1
    }
    var canRecord: Bool {
        !maintenanceLocked && changingLink == nil && !ambiguousBluetooth && !missingInput && !awaitingTrialLink && !sleeping && !needsAccess && !reconnecting && !startingFile &&
        !finishing && !endingRecording && !idleStop && !wantsRecording && !recording && !shelf.busy
    }
    var profile: RadioProfile? { usesInput ? nil : RadioProfile.allCases.first { $0.model == model } }
    var holdingConnection: Bool { !active && inventory.connected.contains(model) && radio?.holdingConnection == true }
    func releaseConnection() {
        guard !active else { return }
        radio?.releaseConnection()
        radio = nil
    }
    var ready: Bool { active && !reconnecting && !sleeping && hasFrames && (!live || radio?.streaming == true || capture?.streaming == true) }
    var lamp: LampState {
        if recording { return recordingPaused ? .paused : .recording }
        return ready ? .connected : .idle
    }

    var reports: Int { (radio as? LabController)?.snapshot.transmitter.reports ?? 0 }

    var diagnostics: String {
        let stats = (radio as? LabController)?.snapshot.stats
        let frames = stats?.decoded ?? sample.frames
        let missing = stats?.missing ?? 0
        let wait = String(format: "%.1f", sample.maxQueueMilliseconds)
        let gap = String(format: "%.1f", sample.maxArrivalGapMilliseconds)
        if zh {
            return "设备状态包 \(reports)\n解码帧 \(frames)　缺帧 \(missing)　应用丢帧 \(sample.dropped)\n虚拟输入已发送 \(sample.sentBlocks) 帧　削波样本 \(sample.clippedSamples)\n最大到达间隔 \(gap) ms　最长排队 \(wait) ms"
        }
        return "Status reports \(reports)\nDecoded \(frames) · Missing \(missing) · Dropped \(sample.dropped)\nSent \(sample.sentBlocks) · Clipped samples \(sample.clippedSamples)\nMax arrival gap \(gap) ms · Max queue wait \(wait) ms"
    }

    var needsAccess: Bool {
        bluetooth && !active && inventory.access != .allowedAlways
    }
    var accessAction: String {
        inventory.access == .notDetermined
            ? (zh ? "允许蓝牙访问" : "Allow Bluetooth access")
            : (zh ? "打开隐私设置" : "Open Privacy Settings")
    }
    func connectionLabel(for device: MicModel) -> String {
        if changingLink?.model == device { return linkTitle }
        if device == model && reconnecting { return status }
        if device == model && bluetooth && linkFailed && failedLink?.connected == false {
            return zh ? "连接失败" : "Connection failed"
        }
        if device == model && ambiguousBluetooth {
            return zh ? "请只保留一支" : "Keep one connected"
        }
        let connected = inventory.connected.contains(device)
        return connected ? (zh ? "已连接" : "Connected") : (zh ? "未连接" : "Not connected")
    }

    var status: String {
        if needsAccess {
            switch inventory.access {
            case .notDetermined: return zh ? "待授权" : "Access needed"
            case .restricted: return zh ? "访问受限" : "Restricted"
            default: return zh ? "未授权" : "Access denied"
            }
        }
        if changingLink != nil { return linkTitle }
        if reconnecting { return zh ? "等待重连" : "Reconnecting" }
        if finishing { return zh ? "正在停止" : "Stopping" }
        if endingRecording { return zh ? "正在保存" : "Saving" }
        if recording {
            return recordingPaused ? (zh ? "录音暂停" : "Paused") : (zh ? "录音中" : "Recording")
        }
        if active {
            if !ready { return zh ? "准备中" : "Starting" }
            if muted { return zh ? "已静音" : "Muted" }
            return live ? (zh ? "虚拟麦克风已开" : "Mic on") : (zh ? "模拟中" : "Demo")
        }
        if ambiguousBluetooth { return zh ? "已连接多支麦克风" : "Multiple mics connected" }
        if holdingConnection { return zh ? "蓝牙待机" : "Standby" }
        if !bluetooth && profile != nil { return zh ? "模拟待机" : "Demo ready" }
        if usesInput {
            if let endpoint { return endpoint.usb ? (zh ? "已选 USB 输入" : "USB input selected") : (zh ? "已选蓝牙输入" : "Bluetooth input selected") }
            return availableInputs.isEmpty ? (zh ? "等待音频输入" : "Waiting for input") : (zh ? "请选择输入" : "Select input")
        }
        return connectionLabel(for: model)
    }

    var detail: String {
        if needsAccess {
            switch inventory.access {
            case .notDetermined:
                return zh ? "允许 MicDock 查看已连接的蓝牙麦克风。授权不会开始收音。" : "Allow MicDock to see connected Bluetooth mics. This won’t start capture."
            case .restricted:
                return zh ? "此 Mac 限制了蓝牙访问，请检查系统限制或联系管理员。" : "Bluetooth access is restricted on this Mac. Check restrictions or contact your administrator."
            default:
                return zh ? "请在「隐私与安全性」的「蓝牙」中允许 MicDock 访问。" : "Enable MicDock under Privacy & Security → Bluetooth."
            }
        }
        if reconnecting {
            if pendingSegment {
                return zh ? "等待原麦克风重连，恢复后将另存新片段。" : "Waiting for the same mic. Recording will resume in a new file."
            }
            return zh ? "仅等待原麦克风，60 秒内重连可恢复收音。" : "Waiting up to 60 seconds for the same mic."
        }
        if changingLink != nil { return linkTitle }
        if ambiguousBluetooth {
            return zh ? "已连接多支 \(model.displayName)。请在「断开连接」菜单中断开其他设备。"
                      : "Multiple \(model.displayName) mics connected. Use Disconnect to leave only the one you want."
        }
        if !active && bluetooth && linkFailed {
            if failedLink?.connected == true {
                return zh ? "未能断开，请重试或打开蓝牙设置。" : "Couldn’t disconnect. Retry or open Bluetooth settings."
            }
            return zh ? "连接失败。请确认麦克风已开机、在附近且未连接其他设备。" : "Couldn’t connect. Check power, range and connections to other devices."
        }
        if let message { return message }
        if ready, let dictationNotice { return dictationNotice }
        if lastSaved != nil && !wantsRecording {
            return zh ? "录音已保存到录音库。" : "Saved to Recordings."
        }
        if !active || startingFile || recordingPaused { return captureDetail }
        return captureDetail
    }

    private var captureDetail: String {
        if usesInput && !active {
            if let endpoint {
                return endpoint.usb ? (zh ? "请确认发射器已与接收器对频。" : "Pair the transmitter with this receiver.")
                    : (zh ? "蓝牙音质取决于 macOS 提供的输入格式。" : "Bluetooth quality depends on the format macOS provides.")
            }
            if !availableInputs.isEmpty { return zh ? "请选择与你的麦克风对应的音频输入。" : "Select the audio input for your microphone." }
            return trial ? (zh ? "连接 USB 接收器，或在输入菜单试用蓝牙直连。" : "Connect a USB receiver or try direct Bluetooth in the input menu.")
                : (zh ? "将接收器通过 USB 连接到 Mac，再选择输入。" : "Connect the receiver to your Mac via USB, then select its input.")
        }
        if bluetooth && trial && !active {
            return zh ? "蓝牙直连仍在试验中。连接后请检查输入电平，若无声音请改用 USB 接收器。" : "Experimental Bluetooth. Check the input level after connecting. If silent, use a USB receiver."
        }
        if !live { return zh ? "只录制模拟信号，不使用麦克风。" : "Demo records a test signal without using the microphone." }
        if !active && !holdingConnection && !inventory.connected.contains(model) {
            return zh ? "请连接发射器。" : "Connect your transmitter to get started."
        }
        if wantsRecording && !recording {
            return zh ? "正在连接麦克风，连接后开始录音。" : "Recording will start when the mic connects."
        }
        if active && !ready && usesInput { return zh ? "等待输入音频…" : "Waiting for input audio…" }
        if active && !ready { return zh ? (radio?.message ?? "等待发射器…") : "Waiting for the transmitter…" }
        if recording && recordingPaused && systemInput {
            return zh ? "本地录音已暂停，虚拟麦克风仍开启。" : "Recording paused. The virtual microphone is still on."
        }
        if systemInput && !wantsRecording {
            return zh ? "虚拟麦克风已开启，未录制本地文件。" : "Virtual microphone on. Nothing is being recorded locally."
        }
        if recording {
            return zh ? "停止录音后自动保存到录音库。" : "Your recording will be saved when you stop."
        }
        return zh ? "录音停止后会自动保存到录音库。" : "Recordings are saved automatically to your library."
    }

    func select(_ destination: DeskPage) {
        guard !finishing else { return }
        if case .device(let next) = destination, next != model {
            // Browsing a model must never end an active capture.
            guard canChangeSource else { return }
            releaseConnection()
            lastSaved = nil
            failedLink = nil
            endAppAccess()
            model = next
            confirmSend = preferences.bool(forKey: "confirmSend." + next.rawValue)
            singleAction = LinkAction(rawValue: preferences.string(forKey: "link." + next.rawValue + ".single") ?? "") ?? .off
            doubleAction = LinkAction(rawValue: preferences.string(forKey: "link." + next.rawValue + ".double") ?? "") ?? .off
            tripleAction = LinkAction(rawValue: preferences.string(forKey: "link." + next.rawValue + ".triple") ?? "") ?? .off
            battery = nil
            preferences.set(next.rawValue, forKey: "micdesk.model")
            source = .initial(next)
            systemInput = false
            sample = .init()
            message = nil
        }
        if destination != .remote && receiverButton.state == .testing { receiverButton.stop() }
        if destination == .recordings { lastSaved = nil }
        page = destination
    }

    func setVirtualMic(_ enabled: Bool) {
        guard !enabled || !maintenanceLocked, changingLink == nil, enabled != systemInput, live, (!enabled || (!missingInput && !awaitingTrialLink)), !sleeping, !idleStop, !finishing else { return }
        if enabled {
            guard !needsAccess, !reconnecting, !ambiguousBluetooth else { return }
            message = nil
            lastSaved = nil
        }
        if !enabled { muted = false; gestures.cancel(); endAppAccess() }
        systemInput = enabled
        if let session {
            if enabled { engine.clearError() }
            engine.setSystemInput(enabled, session: session)
            if !enabled { engine.setMuted(false, session: session) }
        } else if enabled {
            start()
            if !active { systemInput = false }
        }
        stopIfUnused()
    }

    // Closing the final destination retires the producer gate immediately.
    // Radio cleanup and WAV finalization can then complete asynchronously.
    private func stopIfUnused() {
        guard let id = session, !systemInput, !wantsRecording, !finishing, !idleStop else { return }
        idleStop = true
        engine.stop(session: id)
        Task {
            if session == id { await stop() }
            idleStop = false
        }
    }

    private func start() {
        guard !sleeping, !active, !finishing else { return }
        if live {
            inventory.refresh()
            guard !needsAccess, !missingInput, !awaitingTrialLink, !ambiguousBluetooth else { return }
        }
        message = nil
        sample = .init()
        options.beginCapture()
        active = true
        lastSaved = nil
        engine.clearError()
        if let endpoint {
            let input = makeInput(endpoint)
            capture = input
            beginStream(.live(systemInput: systemInput), continuing: nil)
            input.start()
            return
        }
        guard let profile else { active = false; return }
        if bluetooth {
            let source = radio ?? makeRadio()
            (source as? LabController)?.readsBattery = true
            source.selected = profile
            radio = source
        }
        beginStream(bluetooth ? .live(systemInput: systemInput) : .demo(profile), continuing: nil)
        radio?.start()
    }

    private func beginStream(_ mode: DeskEngine.Mode, continuing previous: URL?) {
        refreshAppAccess()
        let id = engine.start(mode, continuing: previous)
        session = id
        if muted { engine.setMuted(true, session: id) }
        gestures = LinkGestures()
        if wantsRecording, let pendingURL, previous == nil {
            engine.armRecording(to: pendingURL, session: id)
        }
        if let input = capture {
            input.output = { [engine] frame in _ = engine.submit(frame, session: id) }
            input.interrupted = { [weak self] in
                guard let self, self.session == id else { return }
                self.engine.disconnect(session: id)
                Task { @MainActor in
                    guard self.session == id else { return }
                    await self.stop(interrupted: true)
                }
            }
        }
        if let source = radio {
            source.output = { [engine] frame in _ = engine.submit(frame, session: id) }
            source.lostLink = { [weak self] in self?.linkLost(id) }
            source.interrupted = { [weak self] in
                guard let self, self.session == id else { return }
                self.engine.disconnect(session: id)
                Task { @MainActor in
                    guard self.session == id else { return }
                    await self.stop(interrupted: true)
                }
            }
            source.awaitingReset = false
        }
        monitor = Task { [weak self, engine] in
            var next = await engine.drain()
            while !Task.isCancelled, let self, self.session == id {
                self.update(next)
                self.readControls()
                if !next.running && !self.idleStop {
                    await self.stop(interrupted: true)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                next = engine.poll()
            }
        }
    }

    // Retire the old PCM gate synchronously. Keep the radio's address pin
    // and original deadline while the previous WAV header is finalized.
    private func linkLost(_ id: UUID) {
        guard session == id, !finishing, let source = radio, !source.awaitingReset else { return }
        endAppAccess()
        history.disconnected()
        options.disconnected(model, wasLive: hasFrames && live, intentional: sleeping || idleStop, retrying: true, zh: zh)
        reconnecting = true
        source.awaitingReset = true
        monitor?.cancel()
        source.output = nil
        engine.disconnect(session: id)
        Task {
            let final = await engine.drain()
            guard session == id, !finishing, source.running, !sleeping, profile != nil else { return }
            update(final)
            endingRecording = false
            if pausedByUser { wantsRecording = false }
            if !wantsRecording && !systemInput { await stop(); return }
            let previous = pendingSegment && pendingURL == nil ? final.url : nil
            beginStream(.live(systemInput: systemInput), continuing: previous)
        }
    }

    func prepareForSleep() {
        endAppAccess()
        sleeping = true
        inventory.stop()
        wantsRecording = false
        guard let id = session else { releaseConnection(); return }
        radio?.lostLink = nil
        radio?.interrupted = nil
        capture?.stop()
        radio?.stop(allowStandby: false)
        engine.stop(session: id)
        Task {
            guard session == id else { return }
            await stop()
        }
    }

    func wake() {
        sleeping = false
        inventory.start()
    }

    func stop(interrupted: Bool = false) async {
        guard let id = session, !finishing else { return }
        endAppAccess()
        finishing = true
        if interrupted {
            options.disconnected(model, wasLive: hasFrames && live, intentional: sleeping || idleStop, retrying: false, zh: zh)
        }
        systemInput = false
        pendingURL = nil
        endingRecording = false
        reconnecting = false
        wantsRecording = false
        pausedByUser = false
        radio?.lostLink = nil
        monitor?.cancel()
        if capture != nil && permissions.microphone == .pending { refreshPermissions() }
        let inputFailure = capture?.message
        capture?.interrupted = nil
        capture?.stop()
        capture = nil
        let reason = radio?.running == false ? radio?.message : nil
        radio?.interrupted = nil
        radio?.output = nil
        radio?.stop(allowStandby: !interrupted)
        if interrupted { radio?.releaseConnection() }
        if radio?.holdingConnection != true { radio = nil }
        if interrupted { engine.disconnect(session: id) }
        else { engine.stop(session: id) }
        let final = await engine.drain()
        update(final)
        if interrupted, final.error == nil {
            if let inputFailure {
                message = zh ? "无法继续收音，请检查所选设备、音频格式和麦克风权限。" : inputFailure
            } else if trial {
                message = zh ? "未能通过蓝牙直连收音。请检查连接或改用 USB 接收器。" : "Direct Bluetooth audio unavailable. Check the connection or use a USB receiver."
            } else {
                message = zh ? (reason ?? "连接已中断，收音已停止。") : "Capture stopped. Check the Bluetooth connection and permissions."
            }
        }
        idleStop = false
        session = nil
        active = false
        dictationNotice = nil
        muted = false
        battery = nil
        gestures.cancel(); cancelSend()
        finishing = false
    }

    func shutDown() async {
        inventory.stop()
        shelf.silence()
        await stop()
        releaseConnection()
        update(await engine.drain())
    }

    func startRecording() {
        guard canRecord else { return }
        do {
            try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            message = zh ? "无法创建录音文件夹，请检查「音乐」目录权限。" : "Can’t create the recording folder. Check access to Music."
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let stamp = formatter.string(from: Date())
        let prefix = live ? model.displayName : "MicDock Demo"
        let name = prefix + " " + stamp + ".wav"
        record(to: recordingsDirectory.appendingPathComponent(name))
    }

    func record(to url: URL) {
        guard canRecord else { return }
        shelf.silence()
        message = nil
        lastSaved = nil
        wantsRecording = true
        pausedByUser = false
        pendingURL = url
        if let session {
            engine.clearError()
            engine.armRecording(to: url, session: session)
        } else {
            start()
            if !active { wantsRecording = false; pendingURL = nil }
        }
    }

    func togglePause() {
        guard wantsRecording, recording, !endingRecording, !finishing else { return }
        pausedByUser = !recordingPaused
        if recordingPaused { engine.resume() } else { engine.pause() }
    }

    func endRecording() {
        guard let id = session, wantsRecording, !endingRecording else { return }
        endingRecording = true
        wantsRecording = false
        pausedByUser = false
        pendingURL = nil
        engine.endRecording()
        stopIfUnused()
        Task {
            let final = await engine.drain()
            guard session == id, !finishing else { return }
            update(final)
            endingRecording = false
        }
    }

    func sync() async { update(await engine.drain()) }

    private func update(_ value: DeskEngine.Snapshot) {
        sample = value
        if live { history.observe(value, missing: (radio as? LabController)?.snapshot.stats.missing ?? 0) }
        if reconnecting && value.running && value.frames > 0 {
            reconnecting = false
            options.recovered()
            refreshAppAccess()
            message = nil
        }
        if value.createdURL == pendingURL { pendingURL = nil }
        if value.driverFailed { systemInput = false; muted = false }
        if let failure = value.error {
            if failure == "driver" { systemInput = false }
            else if !value.recording { wantsRecording = false; pendingURL = nil }
        }
        // A whole segment can begin and finish between two UI polls.
        // Only the worker can tell whether this session actually created it.
        if !value.recording, let file = value.createdURL, file != indexedRecording {
            indexedRecording = file
            message = nil
            shelf.rememberRecording(Take(url: file, duration: value.duration, model: model, demo: !live), in: recordingsDirectory)
            if value.error == nil || value.error == "driver" { lastSaved = file }
        }
        if let error = value.error {
            switch error {
            case "driver" where !value.running:
                message = zh ? "收音已停止，虚拟输入不可用。" : "Capture stopped. Virtual input unavailable."
            case "driver": message = zh ? "虚拟麦克风不可用，请检查驱动。" : "Virtual microphone unavailable. Check the driver."
            case "exists": message = zh ? "文件重名，未覆盖原录音。请重试。" : "Recording already exists. Please try again."
            case "storage": message = zh ? "请检查文件夹权限和可用空间。" : "Check folder permissions and available space."
            case "limit": message = zh ? "已达到 WAV 长度上限，请开始新录音。" : "WAV size limit reached. Start a new recording."
            default: message = zh ? "音频流中断，请重试。" : "Audio interrupted. Please try again."
            }
        }
        if value.running && (value.driverFailed || value.error != nil) { stopIfUnused() }
    }
}

// Only a deliberate menu choice may ask to end a virtual input. Ordinary
// navigation and automatic discovery still go through canChangeSource.
extension DeskController {
    struct MicSwitchRequest: Equatable {
        let target: MicModel
        fileprivate let session: UUID
    }

    enum MicSwitchNotice: Equatable {
        case confirm(MicSwitchRequest), recording, dictation, verifying, busy
    }

    func micMenuName(_ device: MicModel) -> String {
        let name = device.displayName
        let connected = inventory.peers.filter { $0.model == device && $0.connected }.count
        if connected > 1 {
            return name + (zh ? " · 已连接 \(connected) 支" : " · \(connected) connected")
        }
        if changingLink?.model == device || (device == model && (linkFailed || reconnecting)) ||
           inventory.connected.contains(device) {
            return name + " · " + connectionLabel(for: device)
        }
        if inventory.paired.contains(device) {
            return name + (zh ? " · 已配对，未连接" : " · Paired, not connected")
        }
        return name
    }

    private func micSwitchBlock() -> MicSwitchNotice? {
        if maintenanceLocked { return .busy }
        if wantsRecording || recording || endingRecording { return .recording }
        if receiverButton.state == .testing { return .verifying }
        if sleeping || idleStop || finishing || changingLink != nil { return .busy }
        if sending != nil || heldDictation.active { return .dictation }
        if active {
            builtInVoice.discardIfEnded()
            if builtInVoice.active || globalSession?.reader.active() == true { return .dictation }
        }
        return nil
    }

    private func selectMic(_ target: MicModel) {
        if page == .setup { chooseSetupModel(target) }
        else { select(.device(target)) }
    }

    func requestMicSwitch(to target: MicModel) -> MicSwitchNotice? {
        if target == model {
            if page == .setup { chooseSetupModel(target) }
            return nil
        }
        if let block = micSwitchBlock() { return block }
        if canChangeSource { selectMic(target); return nil }
        guard active, systemInput, let session else { return .busy }
        return .confirm(MicSwitchRequest(target: target, session: session))
    }

    func confirmMicSwitch(_ request: MicSwitchRequest) async -> MicSwitchNotice? {
        // A button, sleep or reconnect can change the session while the
        // dialog is open. Consent is only for the originally displayed one.
        guard request.session == session, active, systemInput, request.target != model,
              !Task.isCancelled else { return .busy }
        if let block = micSwitchBlock() { return block }
        await stop()
        guard canChangeSource, !sleeping, !Task.isCancelled else { return .busy }
        // Do not connect, arm a second mic or change the system audio route.
        selectMic(request.target)
        return nil
    }
}
