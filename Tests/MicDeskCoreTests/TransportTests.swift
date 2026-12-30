import Testing
@testable import MicDeskCore

private func sample(_ first: UInt8, count: Int = 5, trailer: Int = 0) -> [UInt8] {
    let word = (count << 10) | trailer
    var data: [UInt8] = [0xaa, UInt8(word >> 8), UInt8(truncatingIfNeeded: word)]
    for index in 0..<count {
        var block = [UInt8](repeating: 0, count: 125)
        block[6...8] = [0x55, 0x77, 5]
        block[10] = 0x10
        block[12] = first &+ UInt8(index)
        // Sentinel-like bytes ensure packet ends are located by length.
        block[13] = 0xa5
        block[14] = 0xaa
        data += block
    }
    data += [UInt8](repeating: 0x42, count: trailer)
    data.append(0xa5)
    return data
}

@Test func standardPortSelectionIsModelSpecific() {
    typealias Profile = TransportAudit.Profile
    #expect(Profile(model: .second, standardSerialPorts: [10]) == .mic2)
    #expect(Profile(model: .mini, standardSerialPorts: [12]) == .mini)
    #expect(Profile(model: .mini, standardSerialPorts: [10]) == nil)
    #expect(Profile(model: .mini, standardSerialPorts: [12, nil]) == nil)
    #expect(Profile(model: .second, standardSerialPorts: []) == nil)
    #expect(Profile(model: .mini2S, standardSerialPorts: [12]) == nil)
}

@Test func callbackBoundariesAreIndependentOfPackets() throws {
    let data = sample(252, trailer: 38) + sample(1, trailer: 37)
    for width in [1, 2, 3, 125, 625, 666, 667, 1024, data.count] {
        var audit = TransportAudit(.mic2)
        for start in stride(from: 0, to: data.count, by: width) {
            try audit.accept(data[start..<min(data.count, start + width)])
        }
        try audit.checkEnd()
        #expect(audit.candidateBlocks == 10)
        #expect(audit.discontinuities == 0)
        #expect(audit.duplicates == 0)
    }
}

@Test func miniEverySingleSplitAndLargeTrailer() throws {
    let data = sample(0, count: 2, trailer: 271)
    for cut in 0...data.count {
        var audit = TransportAudit(.mini)
        try audit.accept(data.prefix(cut))
        try audit.accept(data.dropFirst(cut))
        try audit.checkEnd()
        #expect(audit.candidateBlocks == 2)
    }
}

@Test func distinguishStatusDuplicateAndGap() throws {
    var status = sample(0, count: 1)
    status[13] = 0x20
    var audit = TransportAudit(.mini)
    try audit.accept(sample(1, count: 1) + status + sample(1, count: 1) + sample(3, count: 1))
    try audit.checkEnd()
    #expect(audit.duplicates == 1)
    #expect(audit.discontinuities == 1)
    #expect(audit.candidateBlocks == 2)
}

@Test func truncatedOrCorruptedPacketsNeverSucceed() throws {
    typealias Failure = TransportAudit.Failure
    var audit = TransportAudit(.mic2)
    try audit.accept(sample(8).dropLast())
    #expect(throws: Failure.incompletePacket) { try audit.checkEnd() }
    #expect(throws: Failure.invalidTerminator) { try audit.accept([0]) }
    #expect(throws: Failure.alreadyFailed) { try audit.accept(sample(8)) }
    #expect(audit.candidateBlocks == 0)
    var broken = sample(1)
    broken[3 + 4 * 125 + 6] = 0
    var fresh = TransportAudit(.mic2)
    #expect(throws: Failure.invalidBlock) { try fresh.accept(broken) }
    #expect(fresh.candidateBlocks == 0)
    var mini = TransportAudit(.mini)
    #expect(throws: Failure.invalidHeader) { try mini.accept([0xaa, 0x24, 0]) }
}

@Test func miniCompatibilityRequiresOptInAndUniqueSerialService() {
    for model in [MicModel.third, .mini2S] {
        #expect(RadioProfile(model: model, standardSerialPorts: [12]) == nil)
        #expect(RadioProfile(model: model, standardSerialPorts: [12], allowTrial: true)?.model == model)
        for ports: [UInt8?] in [[], [10], [12, nil], [12, 12]] {
            #expect(RadioProfile(model: model, standardSerialPorts: ports, allowTrial: true) == nil)
        }
    }
    #expect(RadioProfile(model: .original, standardSerialPorts: [12], allowTrial: true) == nil)
}
