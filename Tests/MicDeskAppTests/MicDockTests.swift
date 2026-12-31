import AppKit
import CoreAudio
import MicDeskCore
import Testing
@testable import MicDeskApp

@MainActor
private func isolatedMicDock(_ operation: (UserDefaults) throws -> Void) throws {
    let name = "local.micdock.tests.\(UUID().uuidString)"
    let prefs = try #require(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    try operation(prefs)
}

@Test func micDockDeviceNamesAndWarnings() {
    let names: [MicModel: String] = [.original: "Mic", .second: "Mic 2", .third: "Mic 3",
        .mini: "Mini", .mini2: "Mini 2", .mini2S: "Mini 2S"]
    for model in MicModel.allCases {
        #expect(model.displayName == names[model])
        #expect(model.rawValue.hasPrefix("DJI "))
        let risk = [MicModel.third, .mini2, .mini2S].contains(model)
        #expect((model.linkWarning(chinese: true)?.contains("双击") == true) == risk)
        #expect((model.linkWarning(chinese: false)?.contains("Double-pressing") == true) == risk)
        if risk { #expect(model.linkKeyPolicy == .singleOnly) }
    }
}

@Test @MainActor func micDockLaunchGuideHonorsManualChoices() throws {
    try isolatedMicDock { prefs in
        prefs.set(true, forKey: DesktopOption.startHidden)
        #expect(!DesktopOption.startInMenu(prefs, recordings: false))
        let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
            var state = DeviceInventory.Snapshot()
            state.addPaired(name: "DJI Mic Mini-123ABC", connected: true)
            return state
        })
        inventory.refresh()
        let desk = DeskController(preferences: prefs, inventory: inventory)
        desk.launch(recordings: false)
        #expect(desk.page == .setup)
        #expect(desk.model == .mini)
        #expect(!desk.active && !desk.systemInput && !desk.recording)
        #expect(!desk.options.lowCharge && !desk.options.lostConnection && !desk.options.muteKey)
        #expect(!desk.confirmSend && !desk.needsAccess)
        desk.chooseSetupModel(.second)
        desk.suggestConnectedDevice()
        #expect(desk.model == .second && desk.page == .setup)
        desk.finishSetup()
        #expect(!desk.needsSetup && desk.page == .device(.second))
        #expect(DesktopOption.startInMenu(prefs, recordings: false))
        #expect(!DesktopOption.startInMenu(prefs, recordings: true))
        let next = DeskController(preferences: prefs, inventory: inventory)
        next.launch(recordings: false)
        #expect(next.model == .second && next.page == .device(.second))
        #expect(!next.active && !next.systemInput)
        next.launch(recordings: true)
        #expect(next.page == .recordings)
        next.select(.setup)
        next.finishSetup(buttons: true)
        #expect(next.page == .remote && next.singleAction == .off)
        for page in [DeskPage.buttonPreview, .remote, .diagnostics, .health, .diagnostics, .device(.second)] {
            next.select(page)
            #expect(next.page == page)
            #expect(!next.active && !next.systemInput)
        }
    }
}

@Test @MainActor func micDockPreservesLegacyPerModelSettings() throws {
    try isolatedMicDock { prefs in
        prefs.set("DJI Mic 2", forKey: "micdesk.model")
        prefs.set("dictate", forKey: "link.DJI Mic 2.single")
        prefs.set(true, forKey: "confirmSend.DJI Mic 2")
        prefs.set("mute", forKey: "link.DJI Mic Mini.single")
        let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
            var state = DeviceInventory.Snapshot()
            state.addPaired(name: "DJI Mic Mini-CBA123", connected: true)
            return state
        })
        inventory.refresh()
        let desk = DeskController(preferences: prefs, inventory: inventory)
        desk.launch(recordings: false)
        #expect(desk.model == .second && desk.singleAction == .dictate && desk.confirmSend)
        desk.chooseSetupModel(.mini)
        #expect(desk.singleAction == .mute && !desk.confirmSend)
        desk.finishSetup()
        desk.select(.device(.second))
        #expect(desk.singleAction == .dictate && desk.confirmSend)
        #expect(prefs.string(forKey: "micdesk.model") == "DJI Mic 2")
        #expect(!desk.active && !desk.systemInput)
    }
}

@Test @MainActor func micDockPermissionsAndMultipleDevicesDoNotAutostart() throws {
    try isolatedMicDock { prefs in
        let inventory = DeviceInventory(authorization: { .denied }, inspect: { .init() })
        let desk = DeskController(preferences: prefs, inventory: inventory)
        desk.launch(recordings: false)
        desk.setVirtualMic(true)
        #expect(desk.page == .setup && desk.needsAccess)
        #expect(!desk.systemInput && !desk.active && !desk.recording)
        desk.finishSetup()
        #expect(!desk.needsSetup && !desk.active)
        let many = DeviceInventory(authorization: { .allowedAlways }, inspect: {
            var state = DeviceInventory.Snapshot()
            state.addPaired(name: "DJI Mic Mini-ABCDEF", connected: true)
            state.addPaired(name: "DJI Mic 3-CBA123", connected: true)
            return state
        })
        prefs.removeObject(forKey: DesktopOption.setupComplete)
        many.refresh()
        let undecided = DeskController(preferences: prefs, inventory: many)
        undecided.launch(recordings: false)
        #expect(undecided.model == .second)
        #expect(prefs.object(forKey: "micdesk.model") == nil)
        #expect(!undecided.active && !undecided.systemInput)
    }
}

@Test @MainActor func micDockRecordingLocationPreservesRealLegacyDirectory() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(DeskController.libraryDirectory(in: folder).lastPathComponent == "MicDock")
    let old = folder.appending(path: "MicDesk")
    try FileManager.default.createSymbolicLink(at: old, withDestinationURL: folder)
    #expect(DeskController.libraryDirectory(in: folder).lastPathComponent == "MicDock")
    try FileManager.default.removeItem(at: old)
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: false)
    #expect(DeskController.libraryDirectory(in: folder).lastPathComponent == "MicDesk")
}

@Test func micDockAlertsHaveHysteresisAndExcludeIntentionalDisconnects() {
    var alerts = DeviceAlerts()
    #expect(alerts.lowCharge(nil) == false)
    #expect(alerts.lowCharge(20...40) == false)
    #expect(alerts.lowCharge(1...20) == true)
    #expect(alerts.lowCharge(nil) == false)
    #expect(alerts.lowCharge(10...10) == false)
    #expect(alerts.lowCharge(22...22) == false)
    #expect(alerts.lowCharge(19...19) == false)
    #expect(alerts.lowCharge(61...80) == false)
    #expect(alerts.lowCharge(20...20) == true)
    #expect(alerts.disconnected(wasLive: false, intentional: false) == false)
    #expect(alerts.disconnected(wasLive: true, intentional: true) == false)
    #expect(alerts.disconnected(wasLive: true, intentional: false) == true)
    #expect(alerts.disconnected(wasLive: true, intentional: false) == false)
    alerts.recovered()
    #expect(alerts.disconnected(wasLive: true, intentional: false) == true)
}

@Test @MainActor func micDockSourceNamesOnlyDisambiguateIdenticalRoutes() throws {
    let mic = MicEndpoint(id: "one", deviceID: 1, name: "DJI-MIC2-000001", transport: kAudioDeviceTransportTypeBluetooth)
    let other = MicEndpoint(id: "two", deviceID: 2, name: "DJI-MIC2-000002", transport: kAudioDeviceTransportTypeBluetooth)
    let input = MicEndpoint(id: "three", deviceID: 3, name: "DJI Mic RX", transport: kAudioDeviceTransportTypeUSB)
    #expect(mic.matches(.second))
    #expect(mic.displayName == "Mic 2")
    #expect(mic.sourceName(false, among: [mic, input]) == "macOS Bluetooth")
    #expect(mic.sourceName(true, among: [mic]) == "系统蓝牙输入")
    #expect(input.sourceName(false, among: [mic, input]) == "USB receiver")
    #expect(mic.sourceName(true, among: [mic, other]) != other.sourceName(true, among: [mic, other]))
    try isolatedMicDock { prefs in
        let inventory = DeviceInventory(authorization: { .allowedAlways }, inputs: { [mic, input] }, inspect: { .init() })
        inventory.refresh()
        let desk = DeskController(preferences: prefs, inventory: inventory)
        #expect(desk.bluetooth && desk.allowsMultiPress)
        desk.choose(.input(mic))
        #expect(desk.previewKeysOnly && !desk.receiverControls && desk.usesInput)
        desk.choose(.input(input))
        #expect(!desk.previewKeysOnly && desk.receiverControls)
        desk.choose(.direct)
        #expect(desk.bluetooth && !desk.active && !desk.systemInput)
    }
}

@Test @MainActor func micDockBadgeLegibility() {
    #expect(ChargeLabel.text(80...80) == "80%")
    #expect(ChargeLabel.text(41...60) == "41–60%")
    let original = BrandMark.image
    #expect(original.isTemplate && original.size.width == 16)
    let live = MenuBadge.badge(original, active: true, charge: nil)
    #expect(live.size.width > original.size.width && live.isTemplate)
    let charged = MenuBadge.badge(original, active: true, charge: "41–60%")
    #expect(charged.isTemplate && charged.size.width > live.size.width)
    #expect(NSImage(systemSymbolName: "microphone.and.signal.meter", accessibilityDescription: nil) != nil)
}

@Test func dockFollowsOnlyOpenDesktopAndSettingsScenes() {
    var dock = DockPresence()
    #expect(dock.setOpen(.desktop, false) == .accessory)
    #expect(dock.setOpen(.desktop, true) == .regular)
    #expect(dock.setOpen(.desktop, true) == .regular)
    #expect(dock.setOpen(.settings, true) == .regular)
    #expect(dock.setOpen(.desktop, false) == .regular)
    #expect(dock.setOpen(.settings, false) == .accessory)
    #expect(dock.setOpen(.settings, true) == .regular)
    #expect(dock.setOpen(.desktop, true) == .regular)
    #expect(dock.setOpen(.settings, false) == .regular)
    #expect(dock.setOpen(.desktop, false) == .accessory)
}

@Test @MainActor func returningUsersSeeOnlyPermissionsForEnabledFeatures() throws {
    try isolatedMicDock { prefs in
        @MainActor final class Access {
            var reading = PermissionReadings(microphone: .pending, accessibility: false)
        }
        let access = Access()
        prefs.set(true, forKey: DesktopOption.setupComplete)
        prefs.set("dictate", forKey: "link.DJI Mic 2.single")
        let inventory = DeviceInventory(authorization: { .denied }, inspect: { .init() })
        let desk = DeskController(preferences: prefs, inventory: inventory, readPermissions: { access.reading })
        desk.launch(recordings: false)
        #expect(desk.page == .device(.second))
        #expect(desk.missingPermissions == [.bluetooth, .accessibility])
        desk.singleAction = .record
        #expect(desk.missingPermissions == [.bluetooth])
        desk.choose(.input(nil))
        #expect(desk.missingPermissions == [.microphone])
        desk.singleAction = .dictate
        #expect(desk.missingPermissions == [.microphone, .accessibility])
        access.reading = .init(microphone: .allowed, accessibility: true)
        desk.refreshPermissions()
        #expect(desk.missingPermissions.isEmpty)
        access.reading = .init(microphone: .allowed, accessibility: false)
        desk.refreshPermissions()
        #expect(desk.missingPermissions == [.accessibility])
        #expect(!desk.active && !desk.systemInput && !desk.recording)
        desk.choose(.demo)
        #expect(desk.missingPermissions.isEmpty)
    }
}

@Test @MainActor func soundWarningFollowsBothSystemDevicesEvenBeforeCapture() throws {
    try isolatedMicDock { prefs in
        @MainActor final class Audio {
            var routes = DeviceInventory.Snapshot()
        }
        let audio = Audio()
        let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: { audio.routes })
        let desk = DeskController(preferences: prefs, inventory: inventory)
        desk.launch(recordings: false)
        #expect(desk.page == .setup && desk.soundWarning == nil)
        audio.routes.outputIsMic = true
        inventory.refresh()
        #expect(desk.soundWarning == .output)
        audio.routes.inputIsMic = true
        inventory.refresh()
        #expect(desk.soundWarning == .both)
        #expect(desk.soundWarning?.hasOutput == true && desk.soundWarning?.hasInput == true)
        desk.finishSetup()
        #expect(desk.soundWarning == .both)
        audio.routes.outputIsMic = false
        inventory.refresh()
        #expect(desk.soundWarning == .input && desk.soundWarning?.hasOutput == false)
        audio.routes.inputIsMic = false
        inventory.refresh()
        #expect(desk.soundWarning == nil && !desk.active)
    }
}

@Test func accessibilityInstructionsFollowSystemNames() {
    #expect(MicPermission.accessibilityPane(false, os: .init(majorVersion: 26, minorVersion: 4, patchVersion: 0)) == "Accessibility")
    #expect(MicPermission.accessibilityPane(false, os: .init(majorVersion: 27, minorVersion: 2, patchVersion: 0)) == "Device Control and Data Access")
    #expect(MicPermission.accessibilityPane(true, os: .init(majorVersion: 27, minorVersion: 3, patchVersion: 0)) == "系统与App保护覆盖")
}
