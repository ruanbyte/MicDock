import AppKit
import IOKit.hid
import MicDeskCore
import Observation

/// A USB receiver is not a transmitter ID. Require a single physical receiver,
/// a single matching audio endpoint and an explicit button test each session.
struct ReceiverIdentity: Equatable {
    let location: UInt32
    let instance: UInt64
    let product: Int
    let name: String
    private let serial: String?
    static let vendor = 0x2ca3

    init(location: UInt32, instance: UInt64, product: Int, name: String, serial: String? = nil) {
        self.location = location
        self.instance = instance
        self.product = product
        self.name = name
        self.serial = serial?.isEmpty == false ? serial : nil
    }

    // Apple TN3190: product and serial (or hub location for a device with
    // no serial) identify the USB audio function. Never log or persist them.
    private func owns(_ input: MicEndpoint) -> Bool {
        let parts = input.id.components(separatedBy: ":")
        guard input.usb, parts.count == 5, parts[0] == "AppleUSBAudioEngine",
              !parts[1].isEmpty, parts[2] == name, !parts[3].isEmpty,
              parts[4].components(separatedBy: ",").allSatisfy({ UInt8($0) != nil }) else { return false }
        if let serial { return parts[3] == serial }
        let token = parts[3].lowercased()
        if token.hasPrefix("0x") { return UInt32(token.dropFirst(2), radix: 16) == location }
        return token == String(location)
    }

    private static func compact(_ name: String) -> String {
        name.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func agrees(_ name: String, with model: MicModel) -> Bool {
        let label = compact(name)
        if ["WIRELESSMICRX", "WIRELESSMICROPHONERX", "DJIWIRELESSMICRX",
            "DJIMICRX", "DJIMICRECEIVER", "DJIMIC"].contains(label) { return true }
        let device = compact(model.rawValue)
        return [device, device + "RX", device + "RECEIVER"].contains(label)
    }

    static func isCandidate(vendor: Int, product: Int, name: String) -> Bool {
        guard vendor == Self.vendor, (1...65535).contains(product) else { return false }
        return [0x4008, 0x4011, 0x4015, 0x4115].contains(product) ||
            MicModel.allCases.contains { agrees(name, with: $0) }
    }

    static func match(_ receivers: [Self], inputs: [MicEndpoint], selected: MicEndpoint, model: MicModel,
                      boundTo binding: Self? = nil) -> Self? {
        guard receivers.count == 1, let device = receivers.first, device.location != 0, device.instance != 0,
              binding == nil || binding == device, device.owns(selected),
              agrees(device.name, with: model), agrees(selected.name, with: model),
              inputs.filter({ $0.usb && $0.matches(model) }) == [selected] else { return nil }
        return device
    }
}

/// USB reports both down and up. Never act on the verification tap, a repeat,
/// a different usage, a stale event, or a press held across a HUD transition.
struct ReceiverPress {
    enum Result: Equatable { case none, verified, press(Double), invalid }
    static let usages: [UInt32] = [0xe9, 0xea]
    private var usage: UInt32?
    private var down: Double?
    private var last = -Double.infinity
    private var verified = false

    private mutating func invalidate() -> Result { self = Self(); return .invalid }

    mutating func receive(usage: UInt32, level: Int, stamp: Double, now: Double) -> Result {
        guard Self.usages.contains(usage), self.usage == nil || self.usage == usage,
              (0...1).contains(level), stamp.isFinite, stamp > 0, stamp <= now, stamp >= last,
              now - stamp < 0.2 else { return invalidate() }
        if level == 1 {
            if down == nil { down = stamp }
            self.usage = usage
            return .none
        }
        guard let began = down, stamp >= began, now - began < 0.35 else { return invalidate() }
        down = nil
        let interval = began - last
        last = stamp
        guard interval > 0.54 else { return .none }
        if !verified { verified = true; return .verified }
        return .press(began)
    }
}

@MainActor @Observable
final class ReceiverButton {
    enum State: Equatable {
        case off, permission, unavailable, testing, ready, changed
    }
    private(set) var state = State.off
    var connected: Bool { state == .testing || state == .ready }
    @ObservationIgnored private var device: IOHIDDevice?
    @ObservationIgnored private var binding: ReceiverIdentity?
    @ObservationIgnored private var input: MicEndpoint?
    @ObservationIgnored private var model: MicModel?
    @ObservationIgnored private var press = ReceiverPress()
    @ObservationIgnored private var expires: Double = 0
    @ObservationIgnored private var recheck: Double = 0
    @ObservationIgnored private var pending: Double?
    @ObservationIgnored private var started: Double = 0
    @ObservationIgnored private var timebase = mach_timebase_info_data_t()

    isolated deinit { stop() }

    private static var permitted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    // Called only by the explicit Verify button with an active USB input.
    func verify(input: MicEndpoint, model: MicModel) {
        stop()
        guard input.usb, let binding = Self.identity(input, model) else { state = .unavailable; return }
        if !Self.permitted {
            if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeUnknown {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }
            guard Self.permitted else { state = .permission; return }
        }
        guard let device = Self.control(for: binding), Self.identity(input, model) == binding,
              mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0,
              IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) == kIOReturnSuccess else {
            state = .unavailable
            return
        }
        self.device = device
        self.model = model
        self.input = input
        self.binding = binding
        started = ProcessInfo.processInfo.systemUptime
        expires = started + 20
        recheck = started + 1
        state = .testing

        let elements = ReceiverPress.usages.map {
            [kIOHIDElementUsagePageKey: UInt32(12), kIOHIDElementUsageKey: $0]
        }
        IOHIDDeviceSetInputValueMatchingMultiple(device, elements as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(device, { pointer, status, _, value in
            guard let pointer else { return }
            let source = Unmanaged<ReceiverButton>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { source.receive(value, status: status) }
        }, context)
        IOHIDDeviceRegisterRemovalCallback(device, { pointer, _, _ in
            guard let pointer else { return }
            let source = Unmanaged<ReceiverButton>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { source.stop(.changed) }
        }, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    func stop(_ next: State = .off) {
        if let device {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
            IOHIDDeviceRegisterRemovalCallback(device, nil, nil)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        device = nil
        input = nil
        binding = nil
        model = nil
        pending = nil
        press = ReceiverPress()
        if state != next { state = next }
    }

    private func receive(_ value: IOHIDValue, status: IOReturn) {
        let element = IOHIDValueGetElement(value)
        let ticks = IOHIDValueGetTimeStamp(value)
        let now = ProcessInfo.processInfo.systemUptime
        let absolute = mach_absolute_time()
        guard status == kIOReturnSuccess, let device, IOHIDElementGetDevice(element) == device,
              IOHIDElementGetUsagePage(element) == 12, ticks != 0, ticks <= absolute else {
            stop(.changed); return
        }
        let age = Double(absolute - ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        let stamp = now - age
        guard stamp >= started else { return }
        let result = press.receive(usage: IOHIDElementGetUsage(element), level: IOHIDValueGetIntegerValue(value),
                                   stamp: stamp, now: now)
        switch result {
        case .none: break
        case .invalid: stop(.changed)
        case .verified:
            guard state == .testing, now < expires, NSApp.isActive else { stop(.changed); return }
            state = .ready
        case .press(let began):
            guard state == .ready, pending == nil else { stop(.changed); return }
            pending = began
        }
    }

    func stillBound(to selected: MicEndpoint?, model current: MicModel) -> Bool {
        guard state == .ready, let input, input == selected, model == current, Self.permitted,
              let binding, Self.identity(input, current, boundTo: binding) != nil else { return false }
        return true
    }

    func poll(input selected: MicEndpoint?, model current: MicModel, now: Double) -> Double? {
        guard connected else { return nil }
        guard let input, input == selected, let model, model == current,
              state != .testing || now < expires else { stop(.changed); return nil }
        if now >= recheck || pending != nil {
            guard Self.permitted, let binding, Self.identity(input, model, boundTo: binding) != nil else {
                stop(.changed); return nil
            }
            recheck = now + 1
        }
        defer { pending = nil }
        return pending
    }
}

private extension ReceiverButton {
    static func property(_ service: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func identity(_ input: MicEndpoint, _ model: MicModel,
                         boundTo binding: ReceiverIdentity? = nil) -> ReceiverIdentity? {
        guard let query = IOServiceMatching("IOUSBHostDevice") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, query, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var devices = [ReceiverIdentity]()
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            guard let vendor = property(entry, "idVendor") as? Int, vendor == ReceiverIdentity.vendor,
                  let product = property(entry, "idProduct") as? Int else { continue }
            let name = property(entry, "USB Product Name") as? String ?? ""
            guard ReceiverIdentity.isCandidate(vendor: vendor, product: product, name: name) else { continue }
            var instance: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &instance) == KERN_SUCCESS,
                  let location = property(entry, "locationID") as? UInt32 else { return nil }
            let serial = property(entry, "USB Serial Number") as? String
            devices.append(.init(location: location, instance: instance, product: product, name: name, serial: serial))
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return ReceiverIdentity.match(devices, inputs: MicEndpoint.available(), selected: input, model: model, boundTo: binding)
    }

    /// Descend from the selected USB device, not from a global keys tap.
    /// Refuse duplicate interfaces or anything that also reports keyboard keys.
    static func control(for binding: ReceiverIdentity) -> IOHIDDevice? {
        let parent = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(binding.instance))
        guard parent != 0 else { return nil }
        defer { IOObjectRelease(parent) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(parent, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: IOHIDDevice?
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            guard IOObjectConformsTo(entry, "IOHIDDevice") != 0,
                  property(entry, kIOHIDVendorIDKey) as? Int == ReceiverIdentity.vendor,
                  property(entry, kIOHIDProductIDKey) as? Int == binding.product,
                  property(entry, kIOHIDLocationIDKey) as? UInt32 == binding.location,
                  property(entry, kIOHIDTransportKey) as? String == "USB",
                  property(entry, kIOHIDPrimaryUsagePageKey) as? Int == 12,
                  property(entry, kIOHIDPrimaryUsageKey) as? Int == 1,
                  let device = IOHIDDeviceCreate(kCFAllocatorDefault, entry),
                  let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] else { continue }
            guard result == nil, !elements.contains(where: { IOHIDElementGetUsagePage($0) == 7 }),
                  elements.contains(where: { IOHIDElementGetUsagePage($0) == 12 &&
                      ReceiverPress.usages.contains(IOHIDElementGetUsage($0)) }) else { return nil }
            result = device
        }
        return IOIteratorIsValid(iterator) != 0 ? result : nil
    }
}
