import Foundation
import IOBluetooth
import MicDeskCore
import MicDeskAudio
import Synchronization

/// Each open attempt receives a fresh delegate. Late callbacks can only
/// affect the retired capture, never the next device or session.
final class ChannelSink: NSObject, IOBluetoothRFCOMMChannelDelegate {
    enum Phase: Equatable { case opening, open, closed }
    private let phase = Mutex(Phase.opening)
    var current: Phase { phase.withLock { $0 } }
    // Detach before finishing. A late callback can only see its original
    // capture (whose finish is synchronized), or no consumer at all.
    private let consumer: Mutex<Capture?>
    var capture: Capture? { consumer.withLock { $0 } }
    func detach() -> Capture? {
        consumer.withLock { old in
            defer { old = nil }
            return old
        }
    }
    func attach(_ next: Capture) -> Bool {
        guard current == .open else { return false }
        return consumer.withLock { slot in
            guard slot == nil else { return false }
            slot = next
            return true
        }
    }

    init(profile: RadioProfile, preview: Bool, output: (@Sendable ([Float]) -> Void)? = nil) throws {
        consumer = Mutex(try Capture(profile: profile, preview: preview, output: output))
    }

    func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        opened(success: status == kIOReturnSuccess && channel?.isOpen() == true)
    }

    func opened(success: Bool) {
        phase.withLock {
            if $0 == .opening { $0 = success ? .open : .closed }
        }
    }

    func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        guard let pointer, (1...65_535).contains(length), current == .open, let capture else { return }
        capture.receive(Data(bytes: pointer, count: length), at: ProcessInfo.processInfo.systemUptime)
    }

    // IOBluetooth can deliver completion on another thread. Only one
    // outstanding read is permitted, even if the driver loses a callback.
    let pendingWrite = Mutex<UInt?>(nil)
    func rfcommChannelWriteComplete(_ channel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        guard let refcon else { return }
        pendingWrite.withLock { token in
            if token == UInt(bitPattern: refcon) { token = nil }
        }
    }

    func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        phase.withLock { $0 = .closed }
    }
}

/// Connection handles are scoped to one baseband link. Never send close
/// to a new connection that might have recycled a remote channel number.
struct LinkLease {
    let original: BluetoothConnectionHandle
    func isCurrent(connected: Bool, handle: BluetoothConnectionHandle) -> Bool {
        connected && handle == original
    }
    func shouldClose(phase: ChannelSink.Phase, connected: Bool, handle: BluetoothConnectionHandle) -> Bool {
        phase != .closed && isCurrent(connected: connected, handle: handle)
    }
}

@MainActor
final class RadioLink {
    let profile: RadioProfile
    private let device: IOBluetoothDevice
    var canStandBy: Bool {
        profile == .mini && isCurrent && sink.current == .open && channel?.isOpen() == true
    }
    func resume(device candidate: IOBluetoothDevice, profile selected: RadioProfile,
                preview: Bool, output: (@Sendable ([Float]) -> Void)?) throws -> Bool {
        guard selected == profile, canStandBy, let address = candidate.addressString,
              address == device.addressString, candidate.connectionHandle == lease.original else { return false }
        return sink.attach(try Capture(profile:selected, preview:preview, output:output))
    }
    private let lease: LinkLease
    var isCurrent: Bool {
        lease.isCurrent(connected: device.isConnected(), handle: device.connectionHandle)
    }
    let sink: ChannelSink
    private var channel: IOBluetoothRFCOMMChannel?
    var mtu: Int { channel.map { Int($0.getMTU()) } ?? 0 }

    static func ports(_ device: IOBluetoothDevice) -> [UInt8?] {
        guard let uuid = IOBluetoothSDPUUID(uuid16: 0x1101),
              let records = device.services as? [IOBluetoothSDPServiceRecord] else { return [] }
        return records.filter { $0.hasService(from: [uuid]) }.map { item in
            var port: BluetoothRFCOMMChannelID = 0
            return item.getRFCOMMChannelID(&port) == kIOReturnSuccess ? port : nil
        }
    }

    enum LinkError: Error { case unavailable, busy }
    init(device: IOBluetoothDevice, selected: RadioProfile, preview: Bool, output: (@Sendable ([Float]) -> Void)? = nil) throws {
        guard device.isConnected(), let name = device.name,
              MicModel.bluetoothCandidate(name) == selected.model,
              RadioProfile(model: selected.model, standardSerialPorts: Self.ports(device), allowTrial: selected.experimental) == selected else {
            throw LinkError.unavailable
        }
        profile = selected
        self.device = device
        lease = LinkLease(original: device.connectionHandle)
        sink = try ChannelSink(profile: selected, preview: preview, output: output)
        var requested: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&requested, withChannelID: selected.port, delegate: sink)
        guard status == kIOReturnSuccess, let requested else { throw LinkError.busy }
        channel = requested
    }

    // Keep a single stable buffer alive through completion or channel close.
    private var batteryBuffer: NSMutableData?
    private var nextBatteryRead = 0.0

    func refreshBattery(at now: Double) {
        guard profile == .mic2, now >= nextBatteryRead, isCurrent, sink.current == .open,
              let channel, channel.isOpen(), mtu >= 17, sink.pendingWrite.withLock({ $0 == nil }),
              let packet = sink.capture?.batteryRequest(now: now), packet.count == 17 else { return }
        nextBatteryRead = now + 120
        let buffer = NSMutableData(data: Data(packet))
        batteryBuffer = buffer
        let pointer = buffer.mutableBytes
        sink.pendingWrite.withLock { $0 = UInt(bitPattern: pointer) }
        if channel.writeAsync(pointer, length: UInt16(packet.count), refcon: pointer) != kIOReturnSuccess {
            sink.pendingWrite.withLock { $0 = nil }
            batteryBuffer = nil
        }
    }

    @discardableResult
    func close() -> Bool {
        _ = sink.detach()?.finish(keepPreview:false)
        var closed = true
        if let channel {
            _ = channel.setDelegate(nil)
            if lease.shouldClose(phase: sink.current, connected: device.isConnected(), handle: device.connectionHandle) {
                closed = channel.close() == kIOReturnSuccess
            }
        }
        channel = nil
        return closed
    }
}
