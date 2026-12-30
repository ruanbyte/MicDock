import Testing
@testable import MicDeskApp

struct AudioRouteGuardTests {
    let camera = RoutePolicy.Endpoint(id: 1, uid: "Brio")
    let phones = RoutePolicy.Endpoint(id: 2, uid: "Headphones")
    let speakers = RoutePolicy.Endpoint(id: 3, uid: "Speakers")
    let mic = RoutePolicy.Endpoint(id: 4, uid: "DJI:input")
    let out = RoutePolicy.Endpoint(id: 5, uid: "DJI:output")

    var ordinary: RoutePolicy.Snapshot {
        .init(available: [camera, phones, speakers], microphones: [],
              defaults: [.input: camera, .output: phones, .alerts: speakers])
    }
    var connected: RoutePolicy.Snapshot {
        var state = ordinary
        state.microphones = [mic, out]
        state.available.formUnion(state.microphones)
        return state
    }

    @Test func simultaneousTakeoverAndManualReselection() {
        var p = RoutePolicy()
        _ = p.update(ordinary, now: 0)
        var state = connected
        state.defaults = [.input: mic, .output: out, .alerts: out]
        let actions = p.update(state, now: 1)
        #expect(actions == [.init(role: .input, expected: mic, target: camera),
                            .init(role: .output, expected: out, target: phones),
                            .init(role: .alerts, expected: out, target: speakers)])
        #expect(p.update(state, now: 1.1).isEmpty)
        #expect(p.update(connected, now: 1.2).isEmpty)
        #expect(p.update(state, now: 1.3).isEmpty)
    }

    @Test func delayedDefaultsAreIndependent() {
        var p = RoutePolicy()
        _ = p.update(ordinary, now: 0)
        var state = connected
        state.defaults[.output] = nil
        #expect(p.update(state, now: 1).isEmpty)
        state.defaults[.output] = out
        #expect(p.update(state, now: 2) == [.init(role: .output, expected: out, target: phones)])
        state.defaults[.alerts] = out
        #expect(p.update(state, now: 2.5) == [.init(role: .alerts, expected: out, target: speakers)])
        state.defaults[.input] = mic
        #expect(p.update(state, now: 4).isEmpty)
    }

    @Test func launchWithDJIAndUnrelatedChanges() {
        var p = RoutePolicy()
        var state = connected
        state.defaults[.input] = mic
        #expect(p.update(state, now: 0).isEmpty)
        state.defaults[.output] = out
        #expect(p.update(state, now: 1).isEmpty)
        #expect(p.update(ordinary, now: 2).isEmpty)
        state = connected
        state.defaults[.output] = speakers
        #expect(p.update(state, now: 3).isEmpty)
        state.defaults[.output] = out
        #expect(p.update(state, now: 3.2).isEmpty)
    }

    @Test func missingOrReusedDeviceIsNeverChosen() {
        var p = RoutePolicy()
        _ = p.update(ordinary, now: 0)
        var state = connected
        state.available.remove(phones)
        state.available.insert(.init(id: phones.id, uid: "Different"))
        state.defaults[.output] = out
        #expect(p.update(state, now: 1).isEmpty)
    }
}
