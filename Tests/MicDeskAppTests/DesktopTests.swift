import AppKit
import AVFoundation
import CoreAudio
import MicDeskRecorder
import MicDeskCore
import MicDeskStudio
import SwiftUI
import Testing
import Synchronization
@testable import MicDeskEngine
@testable import MicDeskApp

private func temporaryWave() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("DeskTest-\(UUID().uuidString).wav")
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(15))
    }
    try #require(condition(), "Timed out waiting for desktop state")
}

@Test @MainActor func appStartsWithoutCaptureAndKeepsModelChoice() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults)
    #expect(!desk.active && desk.bluetooth && !desk.systemInput)
    #expect(desk.lamp == .idle && desk.shelf.items.isEmpty)
    #expect(Set(DeskController.models) == Set(MicModel.allCases))
    desk.language = .en
    #expect(!desk.zh)
    for model in [MicModel.original, .third, .mini2S] {
        desk.select(.device(model))
        desk.setVirtualMic(true)
        #expect(!desk.active && desk.profile == nil)
    }
    desk.select(.device(.mini))
    desk.select(.remote)
    let next = DeskController(preferences: defaults)
    #expect(!next.zh && next.page == .device(.mini))
    #expect(!next.active && next.bluetooth && !next.systemInput)
}

@Test @MainActor func demoToWavThroughDesktop() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults)
    let url = temporaryWave()
    desk.bluetooth = false
    #expect(desk.lamp == .idle && !desk.sample.systemActive)
    desk.record(to: url)
    try await waitUntil { desk.sample.recording && desk.sample.duration > 0.05 }
    #expect(desk.lamp == .recording)
    desk.select(.device(.mini))
    #expect(desk.model == .second)
    desk.togglePause()
    try await waitUntil { desk.lamp == .paused }
    let paused = desk.sample.duration
    try await Task.sleep(for: .milliseconds(100))
    await desk.sync()
    #expect(desk.sample.duration == paused)
    desk.togglePause()
    try await waitUntil { desk.sample.duration > paused }
    desk.endRecording()
    try await waitUntil { desk.shelf.items.count == 1 && !desk.active }
    let saved = try #require(desk.shelf.items.first)
    #expect(saved.demo && saved.url == url && saved.model == .second)
    let file = try AVAudioFile(forReading: url)
    #expect(file.fileFormat.sampleRate == 48_000 && file.fileFormat.channelCount == 1)
    #expect(Int(file.length) == Int((saved.duration * 48_000).rounded()))
    let interrupted = temporaryWave()
    desk.record(to: interrupted)
    try await waitUntil { desk.sample.recording && desk.sample.duration > 0.05 }
    await desk.stop(interrupted: true)
    #expect(!desk.active && !desk.sample.recording && desk.lamp == .idle)
    #expect(desk.shelf.items.first?.url == interrupted)
    #expect(desk.shelf.items.count == 2)
    desk.select(.device(.mini))
    #expect(desk.model == .mini && !desk.active)
    let recent = RecordingShelf(defaults: defaults)
    #expect(recent.items == desk.shelf.items)
    recent.forget(saved)
    #expect(FileManager.default.fileExists(atPath: url.path) && recent.items.count == 1)
}

@Test @MainActor func stopOnQuitAndAvoidOverwrite() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults)
    let path = temporaryWave()
    desk.bluetooth = false
    try Data([3, 1, 4]).write(to: path, options: .withoutOverwriting)
    desk.record(to: path)
    try await waitUntil { desk.sample.error == "exists" && !desk.active }
    #expect(!desk.sample.recording && desk.shelf.items.isEmpty)
    #expect(try Data(contentsOf: path) == Data([3, 1, 4]))
    let next = temporaryWave()
    desk.record(to: next)
    try await waitUntil { desk.sample.recording && desk.sample.duration > 0.05 }
    await desk.shutDown()
    #expect(!desk.active && desk.shelf.items.count == 1)
    let audio = try AVAudioFile(forReading: next)
    #expect(audio.length > 0)
}

@Test @MainActor func recordingListBoundAndClock() throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shelf = RecordingShelf(defaults: defaults)
    for i in 0...53 {
        shelf.remember(Take(url: temporaryWave(), duration: Double(i), model: .mini2, demo: true))
    }
    #expect(shelf.items.count == 50 && shelf.items.last?.duration == 4)
    #expect(Take.clock(-2) == "00:00:00")
    #expect(Take.clock(3661.8) == "01:01:01")
    #expect(Take.clock(.infinity) == "00:00:00")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_DESKTOP_RENDER"] != nil))
@MainActor func renderDesktop() async throws {
    _ = NSApplication.shared
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let dir = try #require(ProcessInfo.processInfo.environment["MICDESK_DESKTOP_RENDER"])
    let radio = TestRadio()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: folder) }
    let desk = DeskController(preferences: defaults, inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: "DJI Mic Mini-ABC123", connected: true, address: "test")
        return state
    }), engine: DeskEngine { _, _ in TestSink() }, recordingsDirectory: folder, makeRadio: { radio })
    desk.inventory.refresh()
    func render(_ content: some View, width: CGFloat, height: CGFloat, filename: String, dark: Bool = false) throws {
        let root = content.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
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
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(filename))
    }
    for dark in [true, false] {
        try render(HStack(spacing: 16) {
            ChargeLabel(range: 19...19, zh: false)
            ChargeLabel(range: 41...60, zh: true)
            ChargeLabel(range: 61...80, zh: true)
            ChargeLabel(range: 80...80, zh: false)
        }, width: 400, height: 48, filename: dark ? "charge-dark.png" : "charge-light.png", dark: dark)
    }
    let audioDevice = MicEndpoint(id: "offline", deviceID: 8, name: "DJI-MIC2-000001", transport: kAudioDeviceTransportTypeBluetooth)
    let warnings = DeskController(preferences: defaults, inventory: DeviceInventory(authorization: { .allowedAlways }, inputs: { [audioDevice] }, inspect: {
        var snapshot = DeviceInventory.Snapshot()
        snapshot.addPaired(name: audioDevice.name, connected: true, address: "offline")
        snapshot.inputIsMic = true
        snapshot.outputIsMic = true
        return snapshot
    }), readPermissions: { .init(microphone: .pending, accessibility: false) })
    warnings.inventory.refresh()
    warnings.singleAction = .dictate
    for dark in [false, true] {
        let lang = dark ? "en" : "zh"
        warnings.language = dark ? .en : .zh
        try render(SetupView(desk: warnings), width: 852, height: 562, filename: "guide-\(lang).png", dark: dark)
        try render(DesktopWindow(desk: warnings), width: 852, height: 562, filename: "warnings-\(lang).png", dark: dark)
        try render(DeskMenu(desk: warnings), width: 342, height: 590, filename: "warnings-menu-\(lang).png", dark: dark)
    }
    warnings.singleAction = .off
    let ready = DeskController(preferences: defaults, inventory: DeviceInventory(authorization: { .allowedAlways }, inputs: { [audioDevice] }, inspect: {
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: audioDevice.name, connected: true, address: "offline")
        return state
    }), engine: DeskEngine { _, _ in TestSink() }, recordingsDirectory: folder, makeRadio: { radio })
    ready.inventory.refresh()
    ready.select(.device(.second))
    for dark in [false, true] {
        let suffix = dark ? "dark" : "light"
        ready.language = dark ? .en : .zh
        try render(DesktopWindow(desk: ready), width: dark ? 980 : 852, height: dark ? 680 : 562,
                   filename: "source-\(suffix).png", dark: dark)
        try render(DeskMenu(desk: ready), width: 342, height: 414, filename: "source-menu-\(suffix).png", dark: dark)
        for step in SetupView.Step.allCases {
            let guide = SetupView(desk: ready, startingAt: step)
                .environment(\.locale, Locale(identifier: dark ? "en" : "zh-Hans"))
            try render(guide, width: 852, height: 562, filename: "setup-\(step.rawValue)-\(suffix).png", dark: dark)
        }
        try render(GeneralPreferences(desk: ready), width: 516, height: 414, filename: "general-\(suffix).png", dark: dark)
        try render(ControlPreferences(options: ready.options, zh: ready.zh), width: 516, height: 414, filename: "controls-\(suffix).png", dark: dark)
        try render(PermissionPreferences(desk: ready), width: 516, height: 414, filename: "permissions-\(suffix).png", dark: dark)
        let release = try #require(DriverSnapshot.Release("0.3.1", "3"))
        let current = DriverSnapshot(disk: .installed(release), included: release, live: true,
                                     liveName: "MicDock", defaultInput: true, inUse: false)
        let missing = DriverSnapshot(disk: .absent, included: release, live: false,
                                     liveName: nil, defaultInput: false, inUse: false)
        for driver in [current, missing] {
            try render(MaintenanceForm(desk: ready, snapshot: driver, version: "0.9.6"), width: 516, height: 380,
                       filename: "driver-\(driver.status)-\(suffix).png", dark: dark)
        }
    }
    // Public documentation uses the real desktop with an isolated radio,
    // a synthetic level envelope and an in-memory sink. No hardware or drafts.
    ready.setVirtualMic(true)
    for index in 0..<320 {
        let phase = Double(index) * 0.067
        let level = (sin(phase) + 1.05) * (cos(phase * 2.7) + 1.12)
        radio.frame(Float(0.012 + 0.079 * level))
        if index % 8 == 7 { await ready.sync() }
    }
    await ready.sync()
    try #require(ready.active && ready.systemInput && !ready.sample.recording)
    for dark in [true, false] {
        ready.language = dark ? .en : .zh
        try render(DesktopWindow(desk: ready), width: 980, height: 650,
                   filename: dark ? "desktop-en.png" : "desktop-zh.png", dark: dark)
    }
    ready.setVirtualMic(false)
    try await waitUntil { !ready.active }
    ready.choose(.input(audioDevice))
    try render(DesktopWindow(desk: ready), width: 852, height: 562, filename: "source-system.png", dark: true)
    ready.select(.device(.mini2))
    ready.select(.remote)
    try render(DesktopWindow(desk: ready), width: 852, height: 562, filename: "hardware-warning.png", dark: true)
    let denied = DeskController(preferences: defaults, inventory: DeviceInventory(authorization: { .notDetermined }, inspect: { .init() }))
    denied.language = .en
    denied.launch(recordings: false)
    try render(DesktopWindow(desk: denied), width: 852, height: 562, filename: "setup-permission.png")
    desk.language = .zh
    try render(DesktopWindow(desk: desk), width: 980, height: 680, filename: "desktop.png")
    desk.select(.device(.original))
    try render(DesktopWindow(desk: desk), width: 852, height: 562, filename: "receiver.png")
    desk.select(.device(.third))
    desk.choose(.direct)
    desk.language = .en
    try render(DeskMenu(desk: desk), width: 342, height: 414, filename: "trialMenu.png")
    desk.language = .zh
    desk.select(.device(.mini))
    try render(DesktopWindow(desk: desk), width: 940, height: 600, filename: "dark.png", dark: true)
    desk.language = .en
    desk.startRecording()
    try render(DeskMenu(desk: desk), width: 342, height: 342, filename: "waiting.png")
    desk.setVirtualMic(true)
    for index in 0..<300 {
        radio.frame(Float(index % 50 + 1) / 85)
        if index % 10 == 0 { await desk.sync() }
    }
    await desk.sync()
    try render(DesktopWindow(desk: desk), width: 852, height: 562, filename: "live.png", dark: true)
    desk.togglePause()
    await desk.sync()
    try render(DeskMenu(desk: desk), width: 342, height: 312, filename: "paused.png", dark: true)
    desk.endRecording()
    try await waitUntil { !desk.endingRecording }
    desk.setVirtualMic(false)
    try await waitUntil { !desk.active }
    try render(DeskMenu(desk: desk), width: 342, height: 342, filename: "saved.png")
    desk.language = .zh
    desk.select(.recordings)
    for name in ["Morning notes", "MicDesk Demo", "Meeting"] {
        desk.shelf.remember(Take(url: URL(fileURLWithPath: "/tmp/" + name + ".wav"),
                                 duration: 86, model: .mini, demo: name.contains("Demo")))
    }
    try render(DesktopWindow(desk: desk), width: 940, height: 600, filename: "library.png")
    desk.select(.health)
    try render(DesktopWindow(desk: desk), width: 852, height: 562, filename: "health.png", dark: true)
    desk.select(.remote)
    desk.singleAction = .dictate
    desk.dictationTarget = .inApp
    desk.confirmSend = true
    desk.setProfile(.hold(.rightShift), for: DictationApp.weChat)
    try render(DesktopWindow(desk: desk), width: 940, height: 600, filename: "remote.png", dark: true)
    desk.language = .en
    for id in [DictationApp.bot, DictationApp.build, DictationApp.claude, DictationApp.gemini, DictationApp.telegram] {
        desk.setProfile(DictationApp(id: id).recommended, for: id)
    }
    try render(AppDictationEditor(app: DictationApp(id: DictationApp.telegram), desk: desk), width: 448, height: 350, filename: "telegram90.png")
    desk.fallbackTarget = .system
    try render(DesktopWindow(desk: desk), width: 940, height: 1150, filename: "auto90.png", dark: true)
    desk.dictationTarget = .global
    try render(DesktopWindow(desk: desk), width: 940, height: 920, filename: "shared90.png")
    desk.dictationTarget = .inApp
    desk.fallbackTarget = .off
    try render(AppDictationEditor(app: DictationApp(id: DictationApp.claude), desk: desk), width: 448, height: 350, filename: "builtin.png")
    desk.select(.device(.original))
    desk.select(.remote)
    desk.singleAction = .dictate
    desk.confirmSend = true
    try render(DesktopWindow(desk: desk), width: 940, height: 600, filename: "usb-remote.png")
    try render(AppDictationEditor(app: DictationApp(id: DictationApp.weChat), desk: desk), width: 448, height: 350, filename: "wechat80.png")
    desk.select(.device(.mini2))
    desk.singleAction = .dictate
    desk.select(.remote)
    try render(DesktopWindow(desk: desk), width: 852, height: 562, filename: "single-only.png")
    desk.select(.device(.mini2))
    try render(DesktopWindow(desk: desk), width: 852, height: 562, filename: "small.png")
    try render(DeskMenu(desk: desk), width: 342, height: 292, filename: "panel.png")
}

@Test @MainActor func rapidQuitAfterSaveKeepsClip() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults)
    let url = temporaryWave()
    desk.bluetooth = false
    desk.record(to: url)
    try await waitUntil { desk.sample.recording }
    await desk.shutDown()
    #expect(!desk.active && desk.shelf.items.first?.url == url)
    #expect(desk.shelf.items.count == 1)
}

@Test @MainActor func renameAndExportThroughList() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults)
    desk.bluetooth = false
    let url = temporaryWave()
    desk.record(to: url)
    try await waitUntil { desk.sample.duration >= 0.04 }
    await desk.stop()
    let take = try #require(desk.shelf.items.first)
    let next = temporaryWave().lastPathComponent
    desk.shelf.rename(take, to: next)
    try await waitUntil { !desk.shelf.busy }
    let renamed = try #require(desk.shelf.items.first)
    #expect(renamed.url.lastPathComponent == next)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    let exported = temporaryWave()
    desk.shelf.export(renamed, to: exported)
    try await waitUntil { !desk.shelf.busy }
    #expect(try Data(contentsOf: exported) == Data(contentsOf: renamed.url))
    #expect(desk.shelf.items.count == 1 && desk.shelf.failure == nil)
}

@MainActor private final class TestRadio: CaptureRadio {
    var selected = RadioProfile.mic2
    var output: (@Sendable ([Float]) -> Void)?
    var lostLink: (@MainActor () -> Void)?
    var interrupted: (@MainActor () -> Void)?
    var awaitingReset = false
    var running = false
    var holdingConnection = false
    var streaming = false
    var message = "Offline"
    func start() { running = true }
    func stop(allowStandby: Bool) {
        running = false
        streaming = false
    }
    func releaseConnection() {}
    func lose() { streaming = false; lostLink?() }
    func frame(_ value: Float = 0.2) {
        streaming = true
        output?(Array(repeating: value, count: 240))
    }
}

private final class TestSink: InputPublisher {
    let blocks = Mutex(0)
    var hasClients: Bool { true }
    func write(_ samples: [Float]) -> Bool { blocks.withLock { $0 += 1 }; return true }
    func keepAlive() -> Bool { true }
    func close() {}
}

@Test @MainActor func micSwitchKeepsAudioUntilExplicitConsent() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    desk.select(.setup)
    desk.singleAction = .dictate
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    desk.toggleMute()
    #expect(desk.ready && desk.muted)
    #expect(desk.busyForMaintenance)
    #expect(desk.requestMicSwitch(to: .second) == nil)
    for model in MicModel.allCases where model != .second {
        guard case let .confirm(request) = desk.requestMicSwitch(to: model) else {
            Issue.record("An active input needs confirmation")
            continue
        }
        #expect(request.target == model)
        // Dismissing the prompt makes no call to confirmMicSwitch.
        #expect(desk.active && desk.systemInput && desk.muted && radio.running)
        #expect(desk.model == .second && desk.page == .setup)
    }
    desk.select(.device(.mini))
    #expect(desk.model == .second && desk.systemInput)
    guard case let .confirm(request) = desk.requestMicSwitch(to: .mini) else {
        Issue.record("Missing switch confirmation"); return
    }
    let result = await desk.confirmMicSwitch(request)
    #expect(result == nil && desk.model == .mini && desk.page == .setup)
    #expect(!desk.systemInput && !desk.active && !radio.running)
    #expect(!desk.busyForMaintenance)
    #expect(desk.singleAction == .off && desk.source == .direct)
    #expect(desk.requestMicSwitch(to: .original) == nil)
    #expect(desk.model == .original && desk.source == .input(nil))
    desk.finishSetup()
    #expect(desk.requestMicSwitch(to: .second) == nil)
    #expect(desk.page == .device(.second) && desk.singleAction == .dictate)
    #expect(!desk.active && desk.shelf.items.isEmpty)
}

@Test @MainActor func micSwitchGuardRejectsStaleConfirmationAndProtectsRecording() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let url = temporaryWave()
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: url)
    }
    let radio = TestRadio()
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    guard case let .confirm(stale) = desk.requestMicSwitch(to: .mini) else {
        Issue.record("Missing switch confirmation"); return
    }
    await desk.stop()
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    let invalid = await desk.confirmMicSwitch(stale)
    #expect(invalid == .busy && desk.ready && desk.model == .second)
    desk.heldDictation.arm(pid: NSRunningApplication.current.processIdentifier) {}
    #expect(desk.requestMicSwitch(to: .third) == .dictation)
    #expect(desk.heldDictation.active && desk.ready)
    desk.heldDictation.stop()
    desk.receiverButton.stop(.testing)
    #expect(desk.requestMicSwitch(to: .third) == .verifying)
    desk.receiverButton.stop()
    guard case let .confirm(beforeRecording) = desk.requestMicSwitch(to: .mini) else {
        Issue.record("Missing switch confirmation"); return
    }
    desk.record(to: url)
    #expect(desk.requestMicSwitch(to: .mini) == .recording)
    radio.frame()
    await desk.sync()
    let blocked = await desk.confirmMicSwitch(beforeRecording)
    #expect(blocked == .recording && desk.recording && desk.systemInput)
    desk.togglePause()
    await desk.sync()
    #expect(desk.recordingPaused && desk.requestMicSwitch(to: .third) == .recording)
    #expect(desk.ready && desk.model == .second)
    await desk.stop()
    #expect(desk.shelf.items.count == 1)
    #expect(try AVAudioFile(forReading: url).length == 240)
}

@Test @MainActor func micSwitchNamesAndAmbiguousBluetoothNeverAutoSelect() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: "DJI Mic 2-ABCDEF", connected: false, address: "offline")
        state.addPaired(name: "DJI Mic Mini-123456", connected: true, address: "first")
        state.addPaired(name: "DJI Mic Mini-654321", connected: true, address: "second")
        state.addPaired(name: "DJI Mic Mini 2-000000", connected: true, address: "one")
        return state
    })
    inventory.refresh()
    let desk = DeskController(preferences: defaults, inventory: inventory,
        engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    desk.language = .en
    #expect(desk.micMenuName(.second) == "Mic 2 · Paired, not connected")
    #expect(desk.micMenuName(.mini) == "Mini · 2 connected")
    #expect(desk.micMenuName(.mini2) == "Mini 2 · Connected")
    #expect(desk.micMenuName(.original) == "Mic")
    #expect(desk.requestMicSwitch(to: .mini) == nil)
    #expect(desk.linkTargets.count == 2 && desk.ambiguousBluetooth && !desk.canRecord)
    #expect(desk.connectionLabel(for: .mini) == "Keep one connected")
    #expect(desk.status == "Multiple mics connected")
    desk.setVirtualMic(true)
    #expect(!desk.active && !desk.systemInput && !radio.running)
    #expect(desk.detail.contains("Disconnect"))
    desk.language = .zh
    #expect(desk.micMenuName(.mini).contains("2 支"))
    #expect(desk.micMenuName(.second).contains("未连接"))
    #expect(desk.requestMicSwitch(to: .mini2) == nil)
    #expect(!desk.active && desk.model == .mini2 && desk.canRecord)
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    #expect(desk.ready)
    await desk.stop()
}

private enum RecoveryAction: CaseIterable { case resume, rapidStop, cancelFile, stop, sleep, pause, expire, captureOnly, secondLoss }

@Test(arguments: RecoveryAction.allCases)
@MainActor private func interruptedDesktop(_ action: RecoveryAction) async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    let desk = DeskController(preferences: defaults, inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }), engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("Voice.wav")
    desk.bluetooth = true
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    #expect(desk.ready)
    if action != .captureOnly {
        desk.record(to: url)
        radio.frame()
        try await waitUntil { desk.sample.recording && !desk.startingFile }
        await desk.sync()
        if action == .pause { desk.togglePause(); await desk.sync() }
    }
    let retired = radio.output
    let oldLoss = radio.lostLink
    radio.lose()
    #expect(desk.reconnecting)
    if action == .cancelFile { desk.endRecording() }
    if action == .stop { await desk.stop() }
    if action == .sleep { desk.prepareForSleep() }
    if action == .expire { radio.running = false; radio.interrupted?() }
    let resumes = [.resume, .rapidStop, .secondLoss].contains(action)
    if [.sleep, .stop, .expire].contains(action) {
        try await waitUntil { !desk.active }
        oldLoss?()
        #expect(!desk.reconnecting && !radio.running)
    } else {
        try await waitUntil { !radio.awaitingReset }
        oldLoss?()
        retired?(Array(repeating: 0.9, count: 240))
        await desk.sync()
        #expect(desk.sample.frames == 0 && !desk.sample.recording && desk.sample.systemActive)
        #expect(desk.sample.awaitingSegment == resumes)
        if action == .secondLoss {
            radio.lose()
            try await waitUntil { !radio.awaitingReset }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == (action == .captureOnly ? 0 : 1))
        radio.frame()
        if action == .rapidStop {
            desk.endRecording()
        } else {
            await desk.sync()
            #expect(desk.ready && !desk.reconnecting && desk.sample.frames == 1)
            #expect(desk.sample.recording == resumes)
        }
        await desk.stop()
    }
    let count = resumes ? 2 : (action == .captureOnly ? 0 : 1)
    #expect(desk.shelf.items.count == count)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == count)
    for item in desk.shelf.items {
        #expect(try AVAudioFile(forReading: item.url).length == 240)
    }
}

@Test @MainActor func meterScale() {
    #expect(AudioMeter.fraction(0) == 0)
    #expect(AudioMeter.fraction(1) == 1)
    #expect(AudioMeter.fraction(2) == 1)
    #expect(abs(AudioMeter.fraction(0.01) - 1.0/3) < 0.0001)
}

@Test @MainActor func sourceSwitchCannotStopCapture() async throws {
    let suite = "local.micdesk.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    let desk = DeskController(preferences: defaults, inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }), engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    desk.select(.device(.mini))
    try await Task.sleep(for: .milliseconds(30))
    #expect(desk.ready && desk.model == .second)
    desk.select(.recordings)
    #expect(desk.page == .recordings && desk.active)
    await desk.stop()
    desk.select(.device(.mini))
    #expect(desk.bluetooth && !desk.active && !desk.systemInput && desk.model == .mini)
}

private enum Flow: CaseIterable { case virtualOnly, recordOnly, virtualFirst, recordFirst, cancel, failedDriver, pausedLoss, cancelResume, rapidQuit, failedDisk }

@Test(arguments: Flow.allCases)
@MainActor private func independentDestinations(_ flow: Flow) async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    let radio = TestRadio()
    let sink = TestSink()
    let engine = DeskEngine { _, _ in
        if flow == .failedDriver { throw CocoaError(.fileNoSuchFile) }
        return sink
    }
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: engine, recordingsDirectory: folder, makeRadio: { radio })
    if flow == .virtualOnly || flow == .virtualFirst || flow == .failedDisk {
        desk.setVirtualMic(true)
        radio.frame()
        await desk.sync()
        #expect(desk.systemInput && desk.sample.systemActive && !desk.sample.recording)
        #expect(sink.blocks.withLock { $0 } == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        if flow == .virtualOnly {
            desk.setVirtualMic(false)
            try await waitUntil { !desk.active }
            #expect(desk.shelf.items.isEmpty && !radio.running)
            return
        }
        if flow == .failedDisk {
            desk.record(to: folder.appendingPathComponent("missing/take.wav"))
            radio.frame()
            await desk.sync()
            #expect(!desk.wantsRecording && desk.sample.error == "storage")
            #expect(desk.systemInput && desk.sample.systemActive && radio.running)
            desk.setVirtualMic(false)
            try await waitUntil { !desk.active }
            return
        }
    }
    desk.startRecording()
    #expect(desk.wantsRecording && radio.running)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    if flow == .cancel {
        desk.endRecording()
        try await waitUntil { !desk.active }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        return
    }
    radio.frame()
    if flow == .rapidQuit {
        await desk.shutDown()
    } else {
        await desk.sync()
        #expect(desk.sample.recording && desk.sample.recordedFrames == 240)
        let session = desk.sample.session
        if flow == .recordFirst || flow == .failedDriver {
            desk.setVirtualMic(true)
            radio.frame()
            await desk.sync()
            #expect(desk.sample.session == session && desk.sample.recordedFrames == 480)
            #expect(desk.systemInput == (flow == .recordFirst))
            #expect(sink.blocks.withLock { $0 } == (flow == .recordFirst ? 1 : 0))
            desk.setVirtualMic(false)
            radio.frame()
            await desk.sync()
            #expect(desk.sample.recordedFrames == 720 && !desk.sample.systemActive)
        }
        if flow == .pausedLoss { desk.togglePause(); await desk.sync() }
        if flow == .pausedLoss || flow == .cancelResume {
            radio.lose()
            if flow == .cancelResume { desk.endRecording() }
        } else {
            desk.endRecording()
        }
        if flow == .virtualFirst {
            try await waitUntil { !desk.endingRecording }
            radio.frame()
            await desk.sync()
            #expect(desk.systemInput && !desk.sample.recording && desk.sample.session == session)
            #expect(sink.blocks.withLock { $0 } == 3)
            desk.setVirtualMic(false)
        }
    }
    try await waitUntil { !desk.active }
    let saved = try #require(desk.shelf.items.first)
    #expect(desk.shelf.items.count == 1 && saved.managed)
    #expect(try AVAudioFile(forReading: saved.url).length == ([Flow.recordFirst, .failedDriver].contains(flow) ? 720 : 240))
    #expect(!radio.running && !desk.systemInput && !desk.wantsRecording)
}


@Test @MainActor func consecutiveRecordingsDoNotInterruptTheSameVirtualSession() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    let radio = TestRadio()
    let sink = TestSink()
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in sink }, recordingsDirectory: folder, makeRadio: { radio })
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    let session = desk.sample.session
    for index in 1...2 {
        desk.startRecording()
        radio.frame()
        await desk.sync()
        desk.togglePause()
        await desk.sync()
        radio.frame()
        await desk.sync()
        #expect(desk.sample.recordedFrames == 240 && desk.sample.paused)
        desk.togglePause()
        radio.frame()
        await desk.sync()
        desk.endRecording()
        try await waitUntil { !desk.endingRecording }
        #expect(desk.shelf.items.count == index && desk.sample.session == session)
        let file = try #require(desk.lastSaved)
        #expect(try AVAudioFile(forReading: file).length == 480)
    }
    #expect(sink.blocks.withLock { $0 } == 7)
    desk.setVirtualMic(false)
    try await waitUntil { !desk.active }
}

@Test @MainActor func listenWithVirtualMicAndDeleteInFinder() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    let radio = TestRadio()
    let sink = TestSink()
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in sink }, recordingsDirectory: folder, makeRadio: { radio })
    let file = folder.appendingPathComponent("silence.wav")
    let recorder = try WAVRecorder(url: file, sourceID: suite)
    try recorder.append([Float](repeating: 0, count: 144_000), sourceID: suite)
    _ = try recorder.finish()
    desk.shelf.rememberRecording(Take(url: file, duration: 3, model: .mini, demo: false), in: folder)
    let take = try #require(desk.shelf.items.first)
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    desk.select(.recordings)
    #expect(desk.active && desk.systemInput && desk.canPlayRecording)
    desk.shelf.play(take)
    try #require(desk.shelf.playing == file && desk.shelf.failure == nil)
    try await waitUntil { desk.shelf.position > 0 }
    desk.shelf.play(take)
    #expect(desk.shelf.paused)
    desk.shelf.seek(to: 1)
    desk.shelf.play(take)
    try await waitUntil { desk.shelf.position > 1 }
    try FileManager.default.removeItem(at: file)
    await desk.shelf.refreshFiles()
    #expect(desk.shelf.playing == nil && desk.shelf.items.isEmpty)
    #expect(RecordingShelf(defaults: defaults).items.isEmpty)
    #expect(desk.systemInput && radio.running)
    desk.startRecording()
    #expect(!desk.canPlayRecording)
    await desk.shutDown()
}

@Test @MainActor func linkButtonControlsLiveSessionOnly() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    let radio = TestRadio()
    let sink = TestSink()
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in sink }, recordingsDirectory: folder, makeRadio: { radio })
    func press(_ stamp: Double) { desk.handleLinkPresses([stamp], revision: 0, now: stamp) }
    desk.singleAction = .record
    press(1)
    #expect(!desk.active && !desk.wantsRecording)
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    press(2)
    radio.frame()
    await desk.sync()
    #expect(desk.sample.recording && desk.wantsRecording)
    desk.singleAction = .pause
    press(3)
    await desk.sync()
    #expect(desk.sample.paused)
    press(4)
    await desk.sync()
    #expect(!desk.sample.paused)
    desk.singleAction = .record
    desk.doubleAction = .mute
    press(5)
    press(5.25)
    #expect(desk.muted && desk.wantsRecording)
    desk.doubleAction = .off
    press(6)
    try await waitUntil { !desk.endingRecording }
    #expect(!desk.wantsRecording && desk.shelf.items.count == 1 && desk.muted)
    await desk.shutDown()
    #expect(!desk.muted)
    desk.select(.device(.mini))
    #expect(desk.singleAction == .off && desk.doubleAction == .off)
    desk.select(.device(.second))
    #expect(desk.singleAction == .record)
}

@Test func batteryColorBoundariesAndReportedBands() {
    #expect(BatteryBand(19...19) == .low)
    #expect(BatteryBand(20...20) == .medium)
    #expect(BatteryBand(59...59) == .medium)
    #expect(BatteryBand(60...60) == .high)
    #expect(BatteryBand(11...20) == .low)
    #expect(BatteryBand(41...60) == .medium)
    #expect(BatteryBand(61...80) == .high)
}

@Test @MainActor func meterChangesDoNotRefreshStatusItem() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    let desk = DeskController(preferences: defaults,
        inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    let changed = Mutex(false)
    withObservationTracking {
        _ = desk.active
        _ = desk.reconnecting
        _ = desk.recording
        _ = desk.status
        _ = desk.canRecord
        _ = desk.canPlayRecording
    } onChange: { changed.withLock { $0 = true } }
    radio.frame(0.6)
    await desk.sync()
    #expect(desk.sample.peak == 0.6 && !changed.withLock { $0 })
    desk.setVirtualMic(false)
    try await waitUntil { !desk.active }
    #expect(changed.withLock { $0 })
}

@MainActor private final class TestInput: InputCapture {
    var output: (@Sendable ([Float]) -> Void)?
    var interrupted: (@MainActor () -> Void)?
    var streaming = false
    var message = "Disconnected"
    func start() { streaming = true }
    func stop() { streaming = false }
}

@Test(arguments: MicModel.allCases)
@MainActor func receiverCaptureIsExplicitAndPinned(_ model: MicModel) async throws {
    @MainActor final class Inputs { var items: [MicEndpoint] = [] }
    let devices = Inputs()
    let rx = MicEndpoint(id: "source", deviceID: 2, name: "Wireless Microphone RX", transport: kAudioDeviceTransportTypeUSB)
    let other = MicEndpoint(id: "other", deviceID: 2, name: rx.name, transport: rx.transport)
    let unrelated = MicEndpoint(id: "other2", deviceID: 3, name: "Brio 500", transport: rx.transport)
    let bt = MicEndpoint(id: "bt", deviceID: 4, name: "DJI Mic 3-ABC123", transport: kAudioDeviceTransportTypeBluetooth)
    devices.items = [rx, unrelated, bt]
    let inventory = DeviceInventory(authorization: { .denied }, inputs: { devices.items }, inspect: { .init() })
    inventory.refresh()
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
    let input = TestInput()
    let desk = DeskController(preferences: defaults, inventory: inventory, engine: DeskEngine { _, _ in TestSink() },
                              recordingsDirectory: folder, makeInput: { selected in
        #expect(selected == rx)
        return input
    }, makeRadio: { fatalError("Receiver opened radio") })
    desk.select(.device(model))
    #expect(desk.availableInputs == (model == .third ? [rx, bt] : [rx]))
    desk.choose(.input(unrelated))
    #expect(desk.endpoint == nil)
    desk.choose(.input(rx))
    #expect(!desk.active && !desk.needsAccess && desk.canRecord)
    desk.setVirtualMic(true)
    desk.startRecording()
    desk.choose(.direct)
    #expect(desk.endpoint == rx)
    for _ in 0..<50 { input.output?(Array(repeating: 0.25, count: 240)) }
    try await waitUntil { desk.ready && desk.recording && desk.systemInput }
    devices.items = [other]
    inventory.refresh()
    input.interrupted?()
    try await waitUntil { !desk.active }
    #expect(!desk.systemInput && !input.streaming && desk.endpoint == nil && !desk.canRecord)
    let take = try #require(desk.shelf.items.first)
    #expect(!take.demo && take.model == model)
    let file = try AVAudioFile(forReading: take.url)
    #expect(file.length > 0 && file.processingFormat.sampleRate == 48_000)
}

@Test @MainActor func experimentalDirectRequiresSelectionAndLink() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    @MainActor final class State { var online = false }
    let state = State()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var data = DeviceInventory.Snapshot()
        data.addPaired(name: "DJI Mic 3-ABC123", connected: state.online)
        data.addPaired(name: "DJI Mic Mini 2S-ABC123", connected: state.online)
        return data
    })
    let radio = TestRadio()
    let desk = DeskController(preferences: defaults, inventory: inventory,
                              engine: DeskEngine { _, _ in TestSink() }, makeRadio: { radio })
    desk.select(.device(.original))
    desk.choose(.direct)
    #expect(!desk.bluetooth && !desk.canRecord)
    for model in [MicModel.third, .mini2S] {
        state.online = false
        inventory.refresh()
        desk.select(.device(model))
        #expect(desk.usesInput && desk.profile == nil)
        desk.choose(.direct)
        desk.setVirtualMic(true)
        #expect(!desk.active && !desk.canRecord)
        state.online = true
        inventory.refresh()
        #expect(!desk.active && desk.canRecord)
        desk.setVirtualMic(true)
        #expect(radio.selected.model == model && radio.selected.experimental && !desk.ready)
        radio.frame()
        try await waitUntil { desk.ready }
        await desk.stop()
    }
}

@Test @MainActor func dictationToggleIsImmediateAndNeverStartsWAV() async throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    var commands: [DictationChord] = []
    let desk = DeskController(preferences: prefs, inventory: DeviceInventory(authorization: { .allowedAlways }, inspect: { .init() }),
        engine: DeskEngine { _, _ in TestSink() }, postChord: { commands.append($0); return true }, makeRadio: { radio })
    desk.singleAction = .dictate
    desk.dictationTarget = .global
    desk.setVirtualMic(true)
    radio.frame()
    await desk.sync()
    func press(_ t: Double) { desk.handleLinkPresses([t], revision: 0, now: t) }
    press(1)
    #expect(commands.count == 1)
    press(2)
    let chord = try #require(DictationChord.global("D"))
    #expect(commands == [chord, chord] && !desk.wantsRecording)
    desk.tripleAction = .mute
    press(3); press(3.2); press(3.5)
    #expect(desk.muted && commands.count == 2)
    await desk.stop()
    press(4)
    #expect(commands.count == 2)
    desk.select(.device(.mini))
    #expect(desk.tripleAction == .off)
    desk.select(.device(.second))
    #expect(desk.tripleAction == .mute && desk.singleAction == .dictate)
    prefs.set("custom", forKey: "primaryRecordingShortcut")
    prefs.set("hybrid", forKey: "primaryRecordingShortcutMode")
    prefs.set(Data(#"{"modifierFlagsRawValue":8650752,"kind":"key","keyCode":116}"#.utf8), forKey: "Shortcut_primaryRecording")
    #expect(DictationChord.voiceInk(prefs)?.display == "⌃Page Up")
    prefs.set("pushToTalk", forKey: "primaryRecordingShortcutMode")
    #expect(DictationChord.voiceInk(prefs) == nil)
    #expect(DictationChord.global("Return") == nil)
}

@Test @MainActor func inAppShortcutsAreExplicitAndScoped() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    desk.dictationTarget = .inApp
    let codex = DictationChord.codexID
    #expect(DictationChord.resolve(desk.appBindings, front: codex)?.display == "⇧⌘D")
    #expect(DictationChord.resolve(desk.appBindings, front: nil) == nil)
    #expect(DictationChord.resolve(desk.appBindings, front: "other") == nil)
    desk.setAppShortcut(DictationChord(code: 36, flags: 0x100000), for: "other")
    desk.setAppShortcut(DictationChord(code: 2, flags: 0), for: "other")
    #expect(desk.appBindings["other"] == nil)
    desk.setAppShortcut(.global("Z"), for: "other")
    desk.setAppShortcut(nil, for: codex)
    let saved = DeskController(preferences: prefs)
    #expect(saved.dictationTarget == .inApp)
    #expect(DictationChord.resolve(saved.appBindings, front: "other") == .global("Z"))
    #expect(DictationChord.resolve(saved.appBindings, front: codex) == nil)
}

@Test(arguments: RadioProfile.allCases)
@MainActor func everyDirectProfileDispatchesSinglePressOnlyWhileStreaming(_ profile: RadioProfile) async throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let radio = TestRadio()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var data = DeviceInventory.Snapshot()
        data.addPaired(name: profile.model.rawValue + "-ABC123", connected: true)
        return data
    })
    inventory.refresh()
    var posts: [DictationChord] = []
    let desk = DeskController(preferences: prefs, inventory: inventory, engine: DeskEngine { _, _ in TestSink() },
        postChord: { posts.append($0); return true }, makeRadio: { radio })
    desk.select(.device(profile.model))
    desk.choose(.direct)
    desk.singleAction = .dictate
    desk.dictationTarget = .global
    func press(_ time: Double) { desk.handleLinkPresses([time], revision: 0, now: time) }
    press(1)
    desk.setVirtualMic(true)
    press(2)
    #expect(posts.isEmpty && radio.selected == profile)
    radio.frame()
    try await waitUntil { desk.ready }
    for stamp in [3.0, 4.0, 5.5, 6.8] { press(stamp); press(stamp) }
    let chord = try #require(DictationChord.global("D"))
    #expect(posts == Array(repeating: chord, count: 4))
    #expect(!desk.wantsRecording && !desk.recording)
    await desk.stop()
    press(8)
    #expect(posts.count == 4)
}
