import CoreBluetooth
import CoreAudio
import Testing
@testable import MicDeskApp

@Test @MainActor func inventoryDistinguishesPairedFromConnected() {
    var state = DeviceInventory.Snapshot()
    state.addPaired(name: "DJI-Mic2-ABC123", connected: false)
    state.addPaired(name: "DJI Mic Mini - 2ABCDE", connected: true)
    state.addPaired(name: "DJI Mic Mini - BC321A", connected: false)
    state.addPaired(name: nil, connected: true)
    state.addPaired(name: "Headphones", connected: true)
    #expect(state.paired == [.second, .mini])
    #expect(state.connected == [.mini])
}

@Test @MainActor func inventoryGatesReadsAndClearsStaleState() {
    final class Access { var allowed = false }
    let access = Access()
    var reads = 0
    let inventory = DeviceInventory(authorization: { access.allowed ? .allowedAlways : .denied }, inspect: {
        reads += 1
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: "DJI Mic 2", connected: true)
        state.inputIsMic = true
        return state
    })
    inventory.start()
    #expect(reads == 0)
    access.allowed = true
    inventory.refresh()
    inventory.start()
    #expect(reads == 1)
    #expect(inventory.connected == [.second])
    #expect(inventory.inputIsMic && !inventory.outputIsMic)
    access.allowed = false
    inventory.refresh()
    #expect(reads == 1)
    #expect(inventory.paired.isEmpty && inventory.connected.isEmpty && !inventory.inputIsMic)
    inventory.stop()
    access.allowed = true
    inventory.start()
    #expect(reads == 2)
    inventory.stop()
    #expect(inventory.connected.isEmpty && !inventory.inputIsMic)
}

@Test @MainActor func inventoryWarningsIgnoreVirtualAndUSBDevices() {
    let name = "DJI Mic Mini-ABC123"
    #expect(DeviceInventory.isMic(name: name, transport: kAudioDeviceTransportTypeBluetooth))
    #expect(DeviceInventory.isMic(name: name, transport: kAudioDeviceTransportTypeBluetoothLE))
    #expect(!DeviceInventory.isMic(name: name, transport: kAudioDeviceTransportTypeVirtual))
    #expect(!DeviceInventory.isMic(name: name, transport: kAudioDeviceTransportTypeUSB))
    #expect(!DeviceInventory.isMic(name: "Headphones", transport: kAudioDeviceTransportTypeBluetooth))
}


@Test @MainActor func permissionLossIsNotDisconnectionAndGrantNeverStartsCapture() throws {
    final class Permission { var state = CBManagerAuthorization.notDetermined }
    let permission = Permission()
    var reads = 0
    let inventory = DeviceInventory(authorization: { permission.state }, inspect: {
        reads += 1
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: "DJI Mic Mini-ABC123", connected: true)
        return state
    })
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults, inventory: inventory,
                              makeRadio: { fatalError("Unexpected radio activation") })
    desk.language = .en
    desk.select(.device(.mini))
    desk.setVirtualMic(true)
    #expect(desk.status == "Access needed" && !desk.active && reads == 0)
    permission.state = .allowedAlways
    inventory.refresh()
    #expect(desk.status == "Connected" && !desk.active && reads == 1)
    permission.state = .denied
    inventory.refresh()
    #expect(desk.status == "Access denied" && desk.needsAccess && inventory.connected.isEmpty)
    permission.state = .restricted
    inventory.refresh()
    #expect(desk.status == "Restricted" && reads == 1)
    desk.bluetooth = false
    #expect(!desk.needsAccess)
}

@Test @MainActor func disconnectKeepsPairingButShowsCurrentConnection() throws {
    final class Link { var online = true }
    let link = Link()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var snapshot = DeviceInventory.Snapshot()
        snapshot.addPaired(name: "DJI Mic Mini-ABC123", connected: link.online)
        return snapshot
    })
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults, inventory: inventory)
    desk.language = .en
    desk.select(.device(.mini))
    inventory.refresh()
    #expect(desk.status == "Connected")
    link.online = false
    inventory.refresh()
    #expect(inventory.paired.contains(.mini) && !inventory.connected.contains(.mini))
    #expect(desk.status == "Not connected" && desk.connectionLabel(for: .mini) == desk.status)
    desk.language = .zh
    #expect(desk.status == "未连接")
    link.online = true
    inventory.refresh()
    #expect(desk.status == "已连接" && !desk.active)
}

@Test @MainActor func manualBluetoothDoesNotStartCaptureOrSwitchDevices() async throws {
    @MainActor final class Devices {
        var paired = false
        var online = false
        var requests: [String] = []
        func snapshot() -> DeviceInventory.Snapshot {
            var state = DeviceInventory.Snapshot()
            if paired {
                state.addPaired(name: "DJI Mic Mini-ABC123", connected: false, address: "A")
                state.addPaired(name: "DJI Mic Mini-DEF456", connected: online, address: "B")
            }
            return state
        }
        func change(_ peer: BluetoothPeer) -> Bool {
            requests.append(peer.id)
            if requests.count == 1 { return false }
            online = !peer.connected
            return true
        }
    }
    let devices = Devices()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: { devices.snapshot() })
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults, inventory: inventory, changeLink: { peer in
        try? await Task.sleep(for: .milliseconds(40))
        return await devices.change(peer)
    }, makeRadio: { fatalError("Manual connection started capture") })
    desk.language = .en
    desk.select(.device(.mini))
    inventory.refresh()
    #expect(desk.linkTitle == "Pair")
    devices.paired = true
    inventory.refresh()
    #expect(desk.linkTitle == "Connect" && desk.linkTargets.count == 2)
    let target = try #require(desk.linkTargets.last)
    let first = Task { await desk.toggleLink(target) }
    for _ in 0..<100 where desk.changingLink == nil { await Task.yield() }
    #expect(desk.status == "Connecting…" && !desk.canRecord && !desk.canChangeSource)
    desk.setVirtualMic(true)
    await desk.toggleLink(target)
    await first.value
    #expect(desk.linkTitle == "Retry" && desk.linkFailed)
    await desk.toggleLink(target)
    #expect(desk.linkTitle == "Disconnect" && desk.linkTargets.count == 1)
    await desk.toggleLink(target)
    #expect(devices.requests == ["B","B"])
    await desk.toggleLink(try #require(desk.linkTargets.first))
    #expect(desk.linkTitle == "Connect" && desk.status == "Not connected")
    #expect(!desk.active && !desk.systemInput && !desk.wantsRecording)
    #expect(devices.requests == ["B","B","B"])
}

@Test @MainActor func failedMic2PageCannotBeOverriddenByStaleConnectedBit() async throws {
    @MainActor final class Device {
        var online = false
        var attempts = 0
        func change() -> Bool {
            attempts += 1
            online = true
            return attempts > 1
        }
    }
    let device = Device()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: "DJI-MIC2-ABC123", connected: device.online, address: "A")
        return state
    })
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults, inventory: inventory,
                              changeLink: { _ in await device.change() },
                              makeRadio: { fatalError("Should never start capture") })
    desk.language = .en
    desk.select(.device(.second))
    inventory.refresh()
    let target = try #require(desk.linkTargets.first)
    await desk.toggleLink(target)
    for _ in 0..<3 { inventory.refresh() }
    #expect(desk.status == "Connection failed")
    #expect(desk.connectionLabel(for: .second) == desk.status)
    #expect(desk.linkTitle == "Retry" && desk.linkTargets == [target])
    #expect(inventory.connected.isEmpty && inventory.paired == [.second])
    desk.language = .zh
    #expect(desk.status == "连接失败" && desk.linkTitle == "重试")
    await desk.toggleLink(target)
    #expect(device.attempts == 2 && desk.status == "已连接" && !desk.active)
}

@Test @MainActor func provisionalBluetoothLinkDropsBeforeConfirmation() async throws {
    @MainActor final class Device {
        var reads = 0
        var attempting = false
        func change() -> Bool { attempting = true; return true }
    }
    let device = Device()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var state = DeviceInventory.Snapshot()
        if device.attempting { device.reads += 1 }
        state.addPaired(name: "DJI Mic Mini-ABC123", connected: device.reads == 1, address: "A")
        return state
    })
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let desk = DeskController(preferences: defaults, inventory: inventory,
                              changeLink: { _ in await device.change() })
    desk.language = .en
    desk.select(.device(.mini))
    inventory.refresh()
    let target = try #require(desk.linkTargets.first)
    let attempt = Task { await desk.toggleLink(target) }
    for _ in 0..<100 where device.reads == 0 { try await Task.sleep(for: .milliseconds(1)) }
    #expect(desk.connectionLabel(for: .mini) == "Connecting…")
    await attempt.value
    #expect(desk.status == "Connection failed" && desk.linkTitle == "Retry")
    #expect(!desk.active && inventory.connected.isEmpty)
}

@Test @MainActor func rejectedAddressDoesNotHideSiblingOrLaterExternalConnection() {
    @MainActor final class Device { var online = true }
    let device = Device()
    let inventory = DeviceInventory(authorization: { .allowedAlways }, inspect: {
        var state = DeviceInventory.Snapshot()
        state.addPaired(name: "DJI Mic Mini-ABC123", connected: device.online, address: "A")
        state.addPaired(name: "DJI Mic Mini-DEF456", connected: true, address: "B")
        return state
    })
    inventory.refresh()
    inventory.rejectConnection("A")
    inventory.refresh()
    #expect(inventory.peers.map { $0.connected } == [false, true])
    #expect(inventory.connected == [.mini])
    device.online = false
    inventory.refresh()
    device.online = true
    inventory.refresh()
    #expect(inventory.peers.allSatisfy { $0.connected })
}
