import Foundation
import Testing
@testable import MicDeskApp

private func driverFixture() throws -> DriverSnapshot {
    let current = try #require(DriverSnapshot.Release("0.3.1", "3"))
    return DriverSnapshot(disk: .installed(current), included: current, live: true,
                          liveName: "MicDock", defaultInput: false, inUse: false)
}

@Test func driverDiskAndLiveStatusAreIndependent() throws {
    var value = try driverFixture()
    #expect(value.status == .ready)
    let version = try #require(value.included)
    value.liveName = "MicDesk"
    #expect(value.status == .restart)
    value.disk = .installed(try #require(DriverSnapshot.Release("0.2.0", "1")))
    #expect(value.status == .upgrade)
    value.disk = .absent
    #expect(value.status == .removed)
    #expect(!value.permits(.restore) && !value.permits(.remove))
    value.live = false
    value.liveName = nil
    #expect(value.status == .missing && value.permits(.install))
    value.disk = .installed(version)
    #expect(value.status == .restart)
    value.disk = .damaged(version)
    #expect(value.status == .damaged && value.permits(.install))
    value.disk = .installed(try #require(DriverSnapshot.Release("0.4.0", "5")))
    #expect(value.status == .newer && !value.permits(.install) && !value.permits(.restore))
    value.disk = .unknown
    #expect(!value.permits(.install) && !value.permits(.remove) && !value.permits(.restore))
    #expect(DriverSnapshot.Release("0.3", "3") == nil)
    #expect(DriverSnapshot.Release("0.3.1", "0") == nil)
    #expect(DriverSnapshot.Release("0..3.1", "7") == nil)
}

@Test func driverRemovalProtectsDefaultAndActiveInputs() throws {
    var state = try driverFixture()
    #expect(state.permits(.install) && state.permits(.remove) && state.permits(.restore))
    state.defaultInput = true
    #expect(state.permits(.install) && !state.permits(.remove))
    state.defaultInput = nil
    #expect(!state.permits(.remove))
    state.defaultInput = false
    state.inUse = true
    #expect(!state.permits(.install) && !state.permits(.remove) && !state.permits(.restore))
    state.inUse = false
    state.included = nil
    #expect(!state.permits(.install) && !state.permits(.remove) && !state.permits(.restore))
}

@Test func driverInspectionRejectsUnknownFilesAndLinks() throws {
    let manager = FileManager.default
    let path = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: path) }
    try manager.createDirectory(at: path, withIntermediateDirectories: true)
    let location = path.appendingPathComponent("MicDeskInput.driver")
    #expect(DriverSnapshot.installed(at: location) == .absent)
    try manager.createSymbolicLink(at: location, withDestinationURL: path.appendingPathComponent("missing"))
    #expect(DriverSnapshot.installed(at: location) == .unknown)
    try manager.removeItem(at: location)
    try Data("unrelated".utf8).write(to: location)
    #expect(DriverSnapshot.installed(at: location) == .unknown)
    #expect(!DriverSnapshot.validSignature(location))
}

@Test @MainActor func maintenanceChecksAgainAfterConsentAndQuitsOnlyOnSuccess() async throws {
    let service = DriverMaintenance()
    let expected = try driverFixture()
    let file = URL(filePath: "/fixture/MicDock-Remove-Input.pkg")
    let prepare: @Sendable (DriverSnapshot.Operation) -> (DriverSnapshot, URL?) = { _ in (expected, file) }
    var launches = [URL]()
    var quitCount = 0
    let launch: @MainActor (URL) async throws -> Void = { url in
        #expect(service.opening)
        launches.append(url)
    }
    let quit: @MainActor () -> Void = { quitCount += 1 }
    await service.open(.remove, expected: expected, busy: { true }, prepare: prepare, launch: launch, quit: quit)
    #expect(service.failure == .busy)
    for kind in 0...3 {
        await service.open(.remove, expected: expected, busy: { false }, prepare: { _ in
            var state = expected
            if kind == 0 { state.defaultInput = true }
            if kind == 1 { state.disk = .absent }
            if kind == 2 { state.inUse = true }
            return (state, kind == 3 ? nil : file)
        }, launch: launch, quit: quit)
        #expect(service.failure == (kind == 2 ? .busy : kind == 3 ? .unavailable : .changed))
    }
    await service.open(.remove, expected: expected, busy: { false }, prepare: prepare,
                       launch: { _ in throw CocoaError(.fileReadUnknown) }, quit: quit)
    #expect(service.failure == .unavailable)
    #expect(launches.isEmpty && quitCount == 0 && !service.opening)
    await service.open(.remove, expected: expected, busy: { false }, prepare: prepare, launch: launch, quit: quit)
    #expect(service.failure == nil && launches == [file] && quitCount == 1 && !service.opening)
}

@Test @MainActor func driverHandoffLocksSourcesAndRespectsAConcurrentSession() async throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: prefs)
    let current = try driverFixture()
    let file = URL(filePath: "/fixture/MicDock-Input.pkg")
    var lateActivity = false
    var quit = false
    #expect(!desk.busyForMaintenance && !desk.maintenanceLocked)
    await desk.driver.open(.install, expected: current, busy: { desk.busyForMaintenance || lateActivity },
                           prepare: { _ in (current, file) }, launch: { _ in
        #expect(!desk.canRecord && !desk.canChangeSource && !desk.canPlayRecording)
        #expect(desk.requestMicSwitch(to: .mini) == .busy)
        desk.setVirtualMic(true)
        #expect(!desk.active && !desk.systemInput && desk.model == .second)
        lateActivity = true
    }, quit: { quit = true })
    #expect(!quit && desk.driver.failure == .busy && !desk.maintenanceLocked && desk.canChangeSource)
}
