import AppKit
import CoreAudio
import CoreBluetooth
import IOBluetooth
import MicDeskCore
import Observation

/// Read-only display hints. A matching model never authorizes capture or reconnection.
@MainActor @Observable
final class DeviceInventory: NSObject, CBCentralManagerDelegate {
    struct Snapshot: Equatable {
        private(set) var paired: Set<MicModel> = []
        private(set) var connected: Set<MicModel> = []
        var peers: [BluetoothPeer] = []
        var outputIsMic = false
        var inputIsMic = false

        mutating func exclude(_ ids: Set<String>) {
            for i in peers.indices where ids.contains(peers[i].id) {
                let peer = peers[i]
                peers[i] = BluetoothPeer(id: peer.id, name: peer.name, model: peer.model, connected: false)
                if !peers.contains(where: { $0.model == peer.model && $0.connected }) {
                    connected.remove(peer.model)
                }
            }
        }

        mutating func addPaired(name: String?, connected online: Bool, address: String? = nil) {
            guard let name, let model = MicModel.bluetoothCandidate(name) else { return }
            if let address, !address.isEmpty {
                peers.append(BluetoothPeer(id: address, name: name, model: model, connected: online))
            }
            paired.insert(model)
            if online { connected.insert(model) }
        }
    }

    private(set) var inputs: [MicEndpoint] = []
    private let readInputs: @MainActor () -> [MicEndpoint]
    private var snapshot = Snapshot()
    @ObservationIgnored private var rejected = Set<String>()
    @ObservationIgnored private var watchers: [String: IOBluetoothUserNotification] = [:]
    private let observesSystem: Bool
    @ObservationIgnored private var routeListener: AudioObjectPropertyListenerBlock?
    private let routes = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice]

    // A failed page can leave isConnected true. Require a down edge or a
    // successful explicit retry before trusting the same address again.
    func rejectConnection(_ id: String) {
        rejected.insert(id)
        snapshot.exclude([id])
    }

    func allowRetry(_ id: String) { rejected.remove(id) }

    @objc nonisolated private func didDisconnect(_ token: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let id = device.addressString else { return }
        let identity = ObjectIdentifier(token)
        Task { @MainActor [weak self] in
            guard let self, let current = watchers[id], ObjectIdentifier(current) == identity else { return }
            watchers.removeValue(forKey: id)?.unregister()
            rejectConnection(id)
            refresh()
        }
    }

    private func observeDisconnects(_ online: Set<String>) {
        for id in Array(watchers.keys) where !online.contains(id) {
            watchers.removeValue(forKey: id)?.unregister()
        }
        for id in online where watchers[id] == nil {
            watchers[id] = IOBluetoothDevice(addressString: id)?.register(
                forDisconnectNotification: self, selector: #selector(didDisconnect(_:device:)))
        }
    }
    var peers: [BluetoothPeer] { snapshot.peers }
    var paired: Set<MicModel> { snapshot.paired }
    var connected: Set<MicModel> { snapshot.connected }
    var outputIsMic: Bool { snapshot.outputIsMic }
    var inputIsMic: Bool { snapshot.inputIsMic }

    @ObservationIgnored private var monitor: Task<Void, Never>?
    private(set) var access: CBManagerAuthorization
    private let authorization: @MainActor () -> CBManagerAuthorization
    @ObservationIgnored private var request: CBCentralManager?
    private let inspect: @MainActor () -> Snapshot

    init(authorization: @escaping @MainActor () -> CBManagerAuthorization = { CBManager.authorization },
         inputs: (@MainActor () -> [MicEndpoint])? = nil,
         inspect: (@MainActor () -> Snapshot)? = nil) {
        self.authorization = authorization
        access = authorization()
        observesSystem = inspect == nil
        if let inputs { readInputs = inputs }
        else if inspect == nil { readInputs = { MicEndpoint.available() } }
        else { readInputs = { [] } }
        self.inspect = inspect ?? DeviceInventory.readSystem
    }

    func start() {
        guard monitor == nil else { return }
        if observesSystem {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.monitor != nil else { return }
                    self.refreshRoutes()
                }
            }
            routeListener = block
            for selector in routes {
                var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
                AudioObjectAddPropertyListenerBlock(AudioHardwareSystem.shared.id, &address, .main, block)
            }
        }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4), tolerance: .milliseconds(500)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
        refresh()
    }

    func stop() {
        if let block = routeListener {
            for selector in routes {
                var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
                AudioObjectRemovePropertyListenerBlock(AudioHardwareSystem.shared.id, &address, .main, block)
            }
            routeListener = nil
        }
        monitor?.cancel()
        monitor = nil
        observeDisconnects([])
        rejected.removeAll()
        inputs = []
        snapshot = Snapshot()
    }

    func refresh() {
        // Do not instantiate CBCentralManager, query SDP, open channels or start audio.
        let endpoints = readInputs()
        if inputs != endpoints { inputs = endpoints }
        let current = authorization()
        if access != current { access = current }
        if current != .notDetermined { request = nil }
        var next = current == .allowedAlways ? inspect() : Snapshot()
        // System audio defaults are readable before Bluetooth permission.
        // Never query paired devices without that separate authorization.
        if observesSystem { Self.readRoutes(into: &next) }
        let online = Set(next.peers.filter { $0.connected }.map { $0.id })
        if observesSystem && monitor != nil { observeDisconnects(online) }
        rejected.formIntersection(online)
        next.exclude(rejected)
        if next != snapshot { snapshot = next }
    }

    // An explicit permission request must never create a capture session.
    func requestAccess() {
        refresh()
        switch access {
        case .notDetermined:
            guard request == nil else { return }
            request = CBCentralManager(delegate: self, queue: .main,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
        case .denied, .restricted:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                NSWorkspace.shared.open(url)
            }
        default: break
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    nonisolated static func isMic(name: String, transport: UInt32) -> Bool {
        guard transport == kAudioDeviceTransportTypeBluetooth ||
              transport == kAudioDeviceTransportTypeBluetoothLE else { return false }
        return MicModel.bluetoothCandidate(name) != nil
    }

    private static func readSystem() -> Snapshot {
        var result = Snapshot()
        for device in IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [] {
            result.addPaired(name: device.name, connected: device.isConnected(), address: device.addressString)
        }
        return result
    }

    private func refreshRoutes() {
        var next = snapshot
        Self.readRoutes(into: &next)
        if snapshot != next { snapshot = next }
    }

    private static func readRoutes(into result: inout Snapshot) {
        func matches(_ device: AudioHardwareDevice?) -> Bool {
            guard let device, let transport = try? device.transportType,
                  let name = try? device.name else { return false }
            return isMic(name: name, transport: transport)
        }
        let system = AudioHardwareSystem.shared
        result.inputIsMic = matches(try? system.defaultInputDevice)
        result.outputIsMic = matches(try? system.defaultOutputDevice)
    }
}
