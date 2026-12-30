import CoreAudio
import Foundation
import Observation

struct RoutePolicy {
    enum Role: CaseIterable { case input, output, alerts }
    struct Endpoint: Hashable {
        let id: AudioDeviceID
        let uid: String
    }
    struct Snapshot {
        var available: Set<Endpoint>
        var microphones: Set<Endpoint>
        var defaults: [Role: Endpoint]
    }
    struct Restore: Equatable {
        let role: Role
        let expected: Endpoint
        let target: Endpoint
    }

    private var previous: Set<Endpoint>?
    private var choices: [Role: Endpoint] = [:]
    private var deadlines: [Role: [Endpoint: TimeInterval]] = [:]

    // Core Audio can announce a new device and its default roles in either order.
    // Never infer preferences from a launch snapshot or enforce them continuously.
    mutating func update(_ snapshot: Snapshot, now: TimeInterval) -> [Restore] {
        let arrived = snapshot.microphones.subtracting(previous ?? snapshot.microphones)
        previous = snapshot.microphones
        var actions: [Restore] = []
        for role in Role.allCases {
            var pending = (deadlines[role] ?? [:]).filter {
                snapshot.microphones.contains($0.key) && now < $0.value
            }
            for endpoint in arrived { pending[endpoint] = now + 3 }
            deadlines[role] = pending
            if let old = choices[role], !snapshot.available.contains(old) {
                choices[role] = nil
                deadlines[role] = nil
            }
            guard let current = snapshot.defaults[role] else { continue }
            let old = choices[role]
            choices[role] = current
            guard current != old else { continue }
            deadlines[role] = nil
            guard pending[current] != nil, let old, !snapshot.microphones.contains(old),
                  snapshot.available.contains(old) else { continue }
            actions.append(Restore(role: role, expected: current, target: old))
        }
        return actions
    }
}

@MainActor @Observable
final class AudioRouteGuard {
    private static let key = "micdesk.allowDJIRouting"
    var enabled = !UserDefaults.standard.bool(forKey: key) {
        didSet {
            UserDefaults.standard.set(!enabled, forKey: Self.key)
            if running { stop(); start() }
        }
    }
    @ObservationIgnored private var running = false
    @ObservationIgnored private var policy = RoutePolicy()
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    private let system = AudioHardwareSystem.shared
    private let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                             kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]

    func start() {
        guard !running else { return }
        running = true
        guard enabled else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.check() }
        }
        listener = block
        for selector in selectors {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(system.id, &address, .main, block)
        }
        check()
    }

    func stop() {
        running = false
        policy = RoutePolicy()
        guard let listener else { return }
        for selector in selectors {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(system.id, &address, .main, listener)
        }
        self.listener = nil
    }

    private func current(_ role: RoutePolicy.Role) -> AudioHardwareDevice? {
        switch role {
        case .input: try? system.defaultInputDevice
        case .output: try? system.defaultOutputDevice
        case .alerts: try? system.defaultSoundEffectsDevice
        }
    }

    private func endpoint(_ device: AudioHardwareDevice) -> RoutePolicy.Endpoint? {
        guard (try? device.isAlive) == true, let uid = try? device.uid, !uid.isEmpty else { return nil }
        return .init(id: device.id, uid: uid)
    }

    private func check() {
        guard running, enabled, let devices = try? system.devices, !devices.isEmpty else { return }
        var snapshot = RoutePolicy.Snapshot(available: [], microphones: [], defaults: [:])
        for device in devices {
            guard let key = endpoint(device), let transport = try? device.transportType,
                  let name = try? device.name else { continue }
            snapshot.available.insert(key)
            if DeviceInventory.isMic(name: name, transport: transport) { snapshot.microphones.insert(key) }
        }
        for role in RoutePolicy.Role.allCases {
            if let device = current(role), let key = endpoint(device), snapshot.available.contains(key) {
                snapshot.defaults[role] = key
            }
        }
        for action in policy.update(snapshot, now: ProcessInfo.processInfo.systemUptime) {
            guard let target = devices.first(where: { $0.id == action.target.id }),
                  endpoint(target) == action.target, let live = current(action.role),
                  endpoint(live) == action.expected else { continue }
            do {
                switch action.role {
                case .input: try system.setDefaultInputDevice(target)
                case .output: try system.setDefaultOutputDevice(target)
                case .alerts: try system.setDefaultSoundEffectsDevice(target)
                }
            } catch {
                NSLog("MicDock could not restore %@ (%ld)", String(describing: action.role), (error as NSError).code)
            }
        }
    }
}
