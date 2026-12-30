import AppKit

/// Manual integration test. No dictation shortcut, Return or send action.
/// Run only on an empty, attachment-free test chat. A tested app may sync drafts.
@main @MainActor
struct CheckChat {
    private static let apps: [String: String] = [
        "telegram": DictationApp.telegram, "codex": DictationApp.codex, "chatgpt": DictationApp.chat, "wechat": DictationApp.weChat,
        "grok-bot": DictationApp.bot, "grok-build": DictationApp.build,
        "claude": DictationApp.claude, "gemini": DictationApp.gemini
    ]

    static func main() {
        var names = Array(CommandLine.arguments.dropFirst())
        let exercise = names.first == "--exercise-empty"
        if exercise { names.removeFirst() }
        guard !names.isEmpty, names.allSatisfy({ apps[$0] != nil }), AXIsProcessTrusted() else {
            print("Requires Accessibility. Usage: check_chat.sh [--exercise-empty] \(apps.keys.sorted().joined(separator: "|")) ...")
            exit(2)
        }
        let previous = NSWorkspace.shared.frontmostApplication
        let access = ComposerAccess()
        let profiles = names.compactMap { apps[$0] }.reduce(into: [String: AppDictation]()) {
            $0[$1] = DictationApp(id: $1).recommended
        }
        access.configure(ComposerAccess.required(for: profiles, review: true))
        var passed = true
        for name in names {
            guard let id = apps[name] else { exit(2) }
            let app = DictationApp(id: id)
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundle)
            guard running.count == 1, let client = running.first, client.activate() else {
                print("\(name) SKIP — expected one running desktop app")
                passed = false
                continue
            }
            wait(0.45)
            let mode = OpenAIMode.read(client)
            guard OpenAIMode.key(bundle: app.bundle, mode: mode, separateChat: true) == id else {
                print("\(name) SKIP — choose the correct mode first")
                passed = false
                continue
            }
            var issue = SendHint.focus
            var prepared: (target: ChatComposer, baseline: String)?
            for _ in 0..<45 where client.isActive {
                prepared = ChatComposer.prepare(client, mode: mode, key: .returnKey, issue: &issue)
                if prepared != nil { break }
                wait(0.1)
            }
            guard let prepared else {
                print("\(name) FAIL — \(issue.rawValue)")
                passed = false
                continue
            }
            if exercise && !prepared.baseline.isEmpty {
                print("\(name) SKIP — existing draft untouched")
                passed = false
                continue
            }
            let ok = exercise
                ? exerciseEmpty(prepared.target)
                : prepared.target.focused()
            print("\(name) \(ok ? "PASS" : "FAIL") — \(exercise ? "draft, review, preflight, cancel, cleanup" : "composer only")")
            passed = passed && ok
        }
        access.configure([])
        previous?.activate()
        if !passed { exit(1) }
    }

    static func wait(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private static func exerciseEmpty(_ composer: ChatComposer) -> Bool {
        let root = AXUIElementCreateApplication(composer.pid)
        var field: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &field) == .success,
              let field, CFGetTypeID(field) == AXUIElementGetTypeID() else { return false }
        let editor = field as! AXUIElement
        let key = kAXValueAttribute as CFString
        func raw() -> String? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(editor, key, &result) == .success else { return nil }
            return result as? String
        }
        let marker = "MicDeskCheck" + UUID().uuidString.prefix(8)
        var writable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(editor, key, &writable) == .success, writable.boolValue,
              composer.focused(), let original = raw(), original == "" || original == "\n",
              AXUIElementSetAttributeValue(editor, key, marker as CFString) == .success else { return false }
        wait(0.65)
        guard let text = raw(), text == marker || text == marker + "\n" else {
            print("Unexpected editor value. Check the test window manually.")
            return false
        }
        let result = verify(composer, text: text)
        composer.unwatch()
        // Never erase a user's additional typing or follow focus to another field.
        guard raw() == text,
              AXUIElementSetAttributeValue(editor, key, "" as CFString) == .success else {
            print("Draft changed. No cleanup attempted on another field.")
            return false
        }
        wait(0.4)
        guard let final = raw(), final == "" || final == "\n" else { return false }
        return result
    }

    private static func verify(_ composer: ChatComposer, text: String) -> Bool {
        var gate = ConfirmationGate(now: 0)
        _ = gate.update(now: 0.2, reader: true, draft: "")
        guard gate.update(now: 1, reader: true, draft: "", press: 1) == .stop else { return false }
        _ = gate.update(now: 2, reader: false, draft: composer.draft())
        _ = gate.update(now: 2.6, reader: false, draft: composer.draft()) { composer.pinButton() }
        guard gate.phase == .review, gate.text == text, composer.watchFocus() else { return false }
        wait(0.25)
        guard composer.pinButton(), gate.update(now: 5, reader: false, draft: composer.draft(), press: 5) == .show,
              composer.canSubmit(text, before: ProcessInfo.processInfo.systemUptime + 1),
              !composer.canSubmit(text + "x", before: ProcessInfo.processInfo.systemUptime + 1),
              !composer.canSubmit(text, before: 0) else { return false }
        print("  verified \(composer.action?.rawValue ?? "unknown") without submitting")
        return gate.update(now: 11, reader: false, draft: composer.draft()) == .cancel
    }
}
