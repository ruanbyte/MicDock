import AppKit
import CoreAudio
import MicDeskCore
import SwiftUI
import Testing
@testable import MicDeskApp

private func readyCheck() -> DiagnosticCheck {
    .init(model: .second, source: .direct, signal: .receiving, virtual: .inUse,
          sound: .init(driver: true, virtualName: "MicDesk", input: "MicDesk", output: "External Headphones",
                       virtualDefault: true),
          buttons: .configured, systemDictation: true)
}

@Test @MainActor func diagnosticReadNeverStartsCaptureOrRetriesARejectedConnection() async throws {
    let suite = "local.micdock.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let receiver = MicEndpoint(id: "test", deviceID: 9, name: "DJI Mic Mini RX", transport: kAudioDeviceTransportTypeUSB)
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inputs: { [receiver] }, inspect: {
        var snapshot = DeviceInventory.Snapshot()
        snapshot.addPaired(name: MicModel.second.rawValue, connected: true, address: "test")
        return snapshot
    })
    let desk = DeskController(preferences: defaults, inventory: inventory, changeLink: { _ in
        Issue.record("Self-check tried to change the Bluetooth connection")
        return false
    })
    let sound = readyCheck().sound
    let direct = await DiagnosticCheck.read(desk) { sound }
    #expect(direct?.source == .direct && direct?.signal == .idle && direct?.buttons == .unassigned)
    inventory.rejectConnection("test")
    desk.singleAction = .dictate
    desk.setProfile(nil, for: DictationApp.codex)
    let rejected = await DiagnosticCheck.read(desk) { sound }
    #expect(rejected?.source == .disconnected && rejected?.buttons == .needsRoute)
    #expect(rejected?.voiceInk == nil && rejected?.systemDictation == false)
    desk.choose(.input(nil))
    let choice = await DiagnosticCheck.read(desk) { sound }
    #expect(choice?.source == .chooseEndpoint)
    #expect(!desk.active && !desk.systemInput && !desk.recording && desk.endpoint == nil)
    for model in MicModel.allCases {
        desk.select(.device(model))
        let report = await DiagnosticCheck.read(desk) { sound }
        #expect(report?.rows(false).first { $0.id == .connection }?.title == model.displayName)
        #expect(!desk.active && !desk.systemInput && !desk.recording)
    }
}

@Test func diagnosticDefaultInputDoesNotProveDictationSource() throws {
    var check = readyCheck()
    for zh in [true, false] {
        let rows = check.rows(zh)
        let dictation = try #require(rows.first { $0.id == .dictation })
        #expect(dictation.state == .info)
        #expect(dictation.detail.contains("MicDesk"))
        #expect(dictation.action == .settings(.keyboard))
        #expect(rows.allSatisfy { $0.id != .voiceInk && $0.state != .attention })
    }
    check.sound.input = "Studio Display"
    check.sound.virtualDefault = false
    check.sound.virtualName = "MicDock"
    let alternative = check.rows(false)
    #expect(alternative.allSatisfy { $0.state != .attention && !$0.detail.contains("MicDesk") })
    #expect(alternative.contains { $0.id == .sound && $0.detail.contains("Studio Display") })
}

@Test func diagnosticChecksDistinguishIdleMutedAndStalled() {
    var check = readyCheck()
    check.virtual = .muted
    let muted = check.rows(false)
    #expect(muted.contains { $0.id == .virtual && $0.state == .info && $0.action == .input })
    #expect(muted.contains { $0.id == .sound && $0.detail.contains("silence") })
    #expect(muted.contains { $0.id == .signal && $0.state == .verified })
    check.signal = .idle
    #expect(!check.rows(false).contains { $0.id == .signal && $0.state != .info })
    check.signal = .stalled
    #expect(check.rows(false).first?.id == .signal)
    check.source = .usb
    #expect(check.rows(false).contains { $0.id == .connection && $0.state == .info })
    check.source = .demo
    #expect(!check.rows(false).contains { $0.id == .signal })
}

@Test func diagnosticChecksPrioritizeActionableIssuesAndNeverGuessPermissions() {
    var check = readyCheck()
    check.source = .deniedBluetooth
    check.sound.driver = false
    check.sound.outputIsMic = true
    check.buttons = .denied
    check.voiceInk = .unsafeMode
    let rows = check.rows(true)
    #expect(rows.prefix { $0.state == .attention }.map(\.id) == [.connection, .virtual, .sound, .buttons, .voiceInk])
    #expect(rows.first?.action == .settings(.bluetoothPrivacy))
    #expect(rows.first { $0.id == .buttons }?.action == .settings(.accessibility))
    #expect(rows.first { $0.id == .sound }?.action == .settings(.sound))
    #expect(rows.first { $0.id == .virtual }?.state == .attention)
    #expect(rows.first { $0.id == .virtual }?.action == .driver)
    #expect(rows.first { $0.id == .voiceInk }?.detail.contains("自动发送") == true)
    check.source = .needsBluetooth
    #expect(check.rows(true).first?.action == .input)
    check.source = .deniedMic
    #expect(check.rows(true).first?.action == .settings(.microphone))
}

@Test @MainActor func renderDiagnosticReport() throws {
    guard let dir = ProcessInfo.processInfo.environment["MICDESK_DESKTOP_RENDER"] else { return }
    for dark in [false, true] {
        var check = readyCheck()
        if dark {
            check.model = .mini
            check.source = .disconnected
            check.signal = .idle
            check.virtual = .off
            check.buttons = .denied
            check.voiceInk = .unsafeMode
        }
        let root = DiagnosticReportView(result: check, checking: false, zh: dark,
                                        recheck: {}, showPerformance: {}, perform: { _ in })
            .frame(width: 852, height: 510)
            .background(dark ? Color(white: 0.078) : Color(nsColor: .textBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(dark ? "diagnostics-dark.png" : "diagnostics-light.png"))
    }
}
