import CoreAudio
import MicDeskCore
import Testing
@testable import MicDeskApp

private let rx84 = MicEndpoint(id: "AppleUSBAudioEngine:DJI:Wireless Mic RX:0x00000007:1,2", deviceID: 10, name: "Wireless Mic RX", transport: kAudioDeviceTransportTypeUSB)

@Test(arguments: MicModel.allCases)
func receiverNeedsOneMatchingPortAndAnExplicitEndpoint(_ model: MicModel) {
    let receiver = ReceiverIdentity(location: 7, instance: 100, product: 0x4011, name: rx84.name)
    let other = ReceiverIdentity(location: 7, instance: 101, product: 0x4011, name: rx84.name)
    func accepts(_ receivers: [ReceiverIdentity], _ inputs: [MicEndpoint] = [rx84]) -> Bool {
        ReceiverIdentity.match(receivers, inputs: inputs, selected: rx84, model: model) == receiver
    }
    #expect(accepts([receiver]))
    #expect(!accepts([receiver, other]))
    // A new attachment may be verified from scratch, never by an old binding.
    #expect(ReceiverIdentity.match([other], inputs: [rx84], selected: rx84, model: model, boundTo: receiver) == nil)
    #expect(ReceiverIdentity.match([other], inputs: [rx84], selected: rx84, model: model) == other)
    #expect(!accepts([receiver], []))
    #expect(!accepts([receiver], [rx84, rx84]))
    #expect(!accepts([]))
    #expect(ReceiverIdentity.match([.init(location: 0, instance: 100, product: 0x4011, name: rx84.name)],
                                   inputs: [rx84], selected: rx84, model: model) == nil)
    #expect(!ReceiverIdentity.isCandidate(vendor: 0x05ac, product: 0x4011, name: rx84.name))
    #expect(!ReceiverIdentity.isCandidate(vendor: 0x2ca3, product: 9000, name: "DJI Camera"))
    #expect(ReceiverIdentity.isCandidate(vendor: 0x2ca3, product: 0x4008, name: "DJI Mic"))
}

@Test func conflictingKnownModelNeverArmsTheReceiver() {
    let named = ReceiverIdentity(location: 12, instance: 3, product: 0x4011, name: "DJI Mic Mini 2 RX")
    #expect(ReceiverIdentity.match([named], inputs: [rx84], selected: rx84, model: .mini) == nil)
    let audio = MicEndpoint(id: "two", deviceID: 14, name: "DJI Mic 2 RX", transport: kAudioDeviceTransportTypeUSB)
    #expect(ReceiverIdentity.match([named], inputs: [audio], selected: audio, model: .mini2) == nil)
    let unrecognized = ReceiverIdentity(location: 12, instance: 3, product: 0x4011, name: "DJI Mic Mini 22 RX")
    #expect(ReceiverIdentity.match([unrecognized], inputs: [rx84], selected: rx84, model: .mini2) == nil)
}

@Test func receiverRequiresPracticeAndCompleteTimelyEdges() {
    var key = ReceiverPress()
    func edge(_ t: Double, _ level: Int, usage: UInt32 = 0xe9, age: Double = 0) -> ReceiverPress.Result {
        key.receive(usage: usage, level: level, stamp: t, now: t + age)
    }
    #expect(edge(1, 1) == .none)
    #expect(edge(1.05, 1) == .none)
    #expect(edge(1.1, 0) == .verified)
    #expect(edge(1.3, 1) == .none)
    #expect(edge(1.4, 0) == .none)
    #expect(edge(2, 1) == .none)
    #expect(edge(2.1, 0) == .press(2))
    #expect(edge(3, 1) == .none)
    #expect(edge(3.8, 0) == .invalid)
    #expect(edge(4, 1) == .none)
    #expect(edge(4.1, 0) == .verified)
    #expect(edge(5, 1, usage: 0xea) == .invalid)
    #expect(edge(6, 1, age: 1) == .invalid)
    #expect(edge(6.5, 0) == .invalid)
    #expect(edge(7, 1, age: -1) == .invalid)
    #expect(edge(8, 1, usage: 0x30) == .invalid)
    #expect(edge(9, 2) == .invalid)
}

@Test func receiverPressCannotCrossConfirmationBoundary() {
    var key = ReceiverPress()
    for t in [1.0, 2.0] {
        _ = key.receive(usage: 0xea, level: 1, stamp: t, now: t)
        let release = key.receive(usage: 0xea, level: 0, stamp: t + 0.12, now: t + 0.15)
        #expect(release == (t == 1 ? .verified : .press(t)))
    }
    _ = key.receive(usage: 0xea, level: 1, stamp: 3, now: 3)
    let stale = key.receive(usage: 0xea, level: 0, stamp: 3.2, now: 3.5)
    #expect(stale == .invalid)
}


@Test func usbAudioMustBelongToTheSamePhysicalReceiver() {
    let name = rx84.name
    let serial = ReceiverIdentity(location: 7, instance: 1, product: 0x4011, name: name, serial: "DJI-test")
    let port = ReceiverIdentity(location: 7, instance: 2, product: 0x4011, name: name)
    func matches(_ device: ReceiverIdentity, _ uid: String) -> Bool {
        let input = MicEndpoint(id: uid, deviceID: 2, name: name, transport: rx84.transport)
        return ReceiverIdentity.match([device], inputs: [input], selected: input, model: .second) != nil
    }
    #expect(matches(port, rx84.id))
    #expect(!matches(serial, rx84.id))
    #expect(matches(serial, "AppleUSBAudioEngine:DJI:Wireless Mic RX:DJI-test:2"))
    for bad in ["AppleUSBAudioEngine:DJI:Wireless Mic RX:DJI-test2:2",
                "AppleUSBAudioEngine:DJI:Wireless Mic RX:0x00000008:2",
                "AppleUSBAudioEngine:DJI:Other:DJI-test:2", "AppleUSBAudioEngine:DJI:Wireless Mic RX:0x7:",
                "AppleUSBAudioEngine:DJI:Wireless Mic RX:0x7:xyz", "Other:DJI:Wireless Mic RX:DJI-test:1"] {
        #expect(!matches(serial, bad))
        #expect(!matches(port, bad))
    }
}
