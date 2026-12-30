import MicDeskRoute
import Testing
import Foundation

@Test func switchAndCloseQuarantineLateCallbacks() {
    let route = VirtualInput()
    let first = route.begin()
    #expect(route.write([0.1, 0.2], token: first))
    let second = route.begin()
    #expect(!route.write([0.5], token: first))
    route.end(token: first)
    #expect(route.write([0.9], token: second))
    #expect(route.read(3) == [0.9, 0, 0])
    #expect(route.stats.silent == 2)
    route.write([1], token: second)
    route.end(token: second)
    #expect(!route.write([0.2], token: second))
    #expect(route.read(2) == [0, 0])
}

@Test func boundMemoryKeepNewestAndClamp() {
    let route = VirtualInput()
    let token = route.begin()
    let cap = VirtualInput.capacity
    #expect(cap == 4800 && VirtualInput.sampleRate == 48000)
    route.write([Float](repeating: -1, count: cap + 16), token: token)
    #expect(route.read(3) == [-1, -1, -1])
    route.write([2, -2, .infinity, .nan, 0.3], token: token)
    #expect(route.stats.queued == cap && route.stats.dropped == 18)
    #expect(Array(route.read(cap).suffix(5)) == [1, -1, 0, 0, 0.3])
    #expect(route.read(0).isEmpty)
}

@Test func interruptedProducerCannotReplayStaleAudio() async throws {
    let route = VirtualInput()
    let token = route.begin()
    route.write([1], token: token)
    try await Task.sleep(for: .milliseconds(200))
    #expect(route.read(1) == [0])
    #expect(route.stats.dropped == 1)
    #expect(route.diagnostics.expired == 1)
    #expect(route.write([0.25], token: token))
    #expect(route.read(1) == [0.25])
}

@Test func diagnosticsDistinguishSilenceDropAndOverflow() {
    let route = VirtualInput()
    let token = route.begin()
    let pulse: [Float] = [0.5] + Array(repeating: 0, count: 238) + [-0.5]
    #expect(route.write(pulse, token: token))
    #expect(route.read(240) == pulse)
    let normal = route.diagnostics
    #expect(normal.delivered == 240 && normal.received == 240 && normal.silent == 0)
    #expect(normal.firstWrite <= normal.lastRead && normal.ageCount == 1)
    #expect(route.read(240) == [Float](repeating: 0, count: 240))
    #expect(route.write([Float](repeating: 0, count: VirtualInput.capacity + 12), token: token))
    let gap = route.diagnostics
    #expect(gap.silent == 240 && gap.busy == 0)
    #expect(gap.dropped == 12 && gap.expired == 0)
    #expect(gap.received == gap.delivered + gap.queued + gap.dropped)
    _ = route.begin()
    let reset = route.diagnostics
    #expect(reset.generation != gap.generation)
    #expect(reset.received == 0 && reset.ageCount == 0 && reset.silent == 0)
}
