// Standalone test host. Only its own Sparkle buttons are invoked.
import AppKit
import Sparkle

extension MicDockUpdates {
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        guard CommandLine.arguments.contains("--tampered-feed") else { return }
        let failure = error as NSError
        print("Tampered feed: \(failure.domain) \(failure.code) \(failure.localizedDescription)")
        // Sparkle 2.11 reports signed feed rejection as SUAppcastParseError.
        guard failure.domain == SUSparkleErrorDomain, failure.code == 1000,
              failure.localizedDescription.contains("improperly signed"), pendingVersion == nil else { exit(18) }
        let result = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("rejected")
        do {
            try Data().write(to: result)
            exit(0)
        } catch { exit(19) }
    }
}

@main @MainActor
final class UpdateProbe: NSObject, NSApplicationDelegate {
    private let updates = MicDockUpdates()
    private var recording = true

    static func main() {
        let app = NSApplication.shared
        let delegate = UpdateProbe()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = Bundle.main
        guard host.bundleIdentifier?.hasPrefix("local.micdesk.rehearsal.") == true,
              host.bundleURL.lastPathComponent == "UpdateProbe.app",
              let version = host.infoDictionary?["CFBundleShortVersionString"] as? String else { exit(10) }
        if version == "0.9.6" {
            let result = host.bundleURL.deletingLastPathComponent().appendingPathComponent("restarted")
            do {
                try version.write(to: result, atomically: true, encoding: .utf8)
                exit(0)
            } catch { exit(11) }
        }
        updates.start { [weak self] in self?.recording ?? true }
        guard updates.available, updates.automatic else { exit(12) }
        Task { await exercise() }
    }

    private func allButtons(_ view: NSView) -> [NSButton] {
        if view.isHidden { return [] }
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap { allButtons($0) }
    }

    private func exercise() async {
        let steps = ["Remind Me Later", "Install Update", "Install and Relaunch"]
        var index = 0
        var opened = false
        var previous = ""
        for _ in 0..<400 {
            try? await Task.sleep(for: .milliseconds(100))
            let buttons = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { allButtons($0) }
            let state = "pending=\(updates.pendingVersion ?? "none") ready=\(updates.canCheck) busy=\(updates.isBusy) buttons=\(buttons.map(\.title))"
            if previous != state { print(state); previous = state }
            if !opened {
                guard updates.pendingVersion != nil else { continue }
                guard !CommandLine.arguments.contains("--tampered-feed"), updates.pendingVersion == "0.9.6" else { exit(20) }
                guard !buttons.contains(where: { $0.title == steps[1] }) else { exit(13) }
                updates.check()
                guard !updates.canCheck, !updates.mayRelaunch, !updates.isBusy else { exit(14) }
                recording = false
                guard updates.canCheck, updates.mayRelaunch else { exit(15) }
                updates.check()
                opened = true
            } else if index == 1 && !updates.isBusy && updates.canCheck && buttons.isEmpty {
                guard updates.pendingVersion == nil else { exit(16) }
                updates.check()
            } else if index < steps.count,
                      let button = buttons.first(where: { $0.title == steps[index] && $0.isEnabled }) {
                print("Clicking \(steps[index])")
                index += 1
                button.performClick(nil)
            }
        }
        exit(17)
    }
}
