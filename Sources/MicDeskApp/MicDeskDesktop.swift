import AppKit
import SwiftUI

// Only the two single-instance scenes count. Menu bar popovers, the
// dictation HUD and sheets must never promote a background session.
struct DockPresence {
    enum Window { case desktop, settings }
    private var openWindows: Set<Window> = []

    mutating func setOpen(_ window: Window, _ open: Bool) -> NSApplication.ActivationPolicy {
        if open { openWindows.insert(window) } else { openWindows.remove(window) }
        return openWindows.isEmpty ? .accessory : .regular
    }
}

@MainActor
final class DesktopDelegate: NSObject, NSApplicationDelegate {
    let desk = DeskController()
    private var dock = DockPresence()

    func setOpen(_ window: DockPresence.Window, _ open: Bool) {
        let policy = dock.setOpen(window, open)
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(prepareApp), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(prepareApp), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(appExited), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        desk.enableAppAccess()
        desk.history.start()
        desk.routeGuard.start()
        desk.inventory.start()
        desk.driver.start()
        desk.updates.start { [weak desk] in
            guard let desk else { return true }
            return desk.busyForMaintenance || desk.driver.opening
        }
        desk.launch(recordings: CommandLine.arguments.contains("--recordings"))
    }

    @objc private func prepareApp(_ note: Notification) {
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            desk.prepareApplication(app)
        }
    }

    @objc private func appExited(_ note: Notification) {
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            desk.applicationExited(app)
        }
    }

    @objc private func sleeping(_ notification: Notification) { desk.prepareForSleep() }
    @objc private func waking(_ notification: Notification) { desk.wake() }

    func applicationDidBecomeActive(_ notification: Notification) {
        desk.inventory.refresh()
        desk.refreshPermissions()
        desk.driver.refresh()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        desk.endAppAccess()
        desk.options.syncHotKey(virtualMic: false)
        desk.history.stop()
        desk.routeGuard.stop()
        desk.inventory.stop()
        desk.driver.stop()
        desk.releaseConnection()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if desk.shelf.busy { return .terminateCancel }
        guard desk.active || desk.finishing || desk.startingFile else { return .terminateNow }
        Task {
            await desk.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct MicDockDesktop: App {
    @NSApplicationDelegateAdaptor(DesktopDelegate.self) private var delegate

    private let hideOnOpen = DesktopOption.startInMenu(.standard, recordings: CommandLine.arguments.contains("--recordings"))

    var body: some Scene {
        Window("MicDock", id: "desktop") {
            DesktopWindow(desk: delegate.desk)
                .onAppear { delegate.setOpen(.desktop, true) }
                .onDisappear { delegate.setOpen(.desktop, false) }
        }
        .defaultSize(width: 980, height: 680)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        .defaultLaunchBehavior(hideOnOpen ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands { CommandGroup(replacing: .newItem) {} }

        Settings {
            PreferencesView(desk: delegate.desk)
                .onAppear { delegate.setOpen(.settings, true) }
                .onDisappear { delegate.setOpen(.settings, false) }
        }

        MenuBarExtra {
            DeskMenu(desk: delegate.desk)
        } label: {
            MenuBadge(desk: delegate.desk)
        }
        .menuBarExtraStyle(.window)
    }
}
