import Foundation
import MicDeskCore
import Testing
@testable import MicDeskAudio

private func micTwoEnvelope(_ prefix: [UInt8], length: Int) -> Data {
    var frame: [UInt8] = [0x55, UInt8(length), 4, 0, 0x3a, 2] + prefix
    frame += [UInt8](repeating: 0, count: length - 2 - frame.count)
    frame[3] = AudioStream.checksum8(frame.prefix(3))
    let sum = MicTwoStatus.crc16(frame[...])
    return Data([0xaa, 0, UInt8(length)] + frame + [UInt8(truncatingIfNeeded: sum), UInt8(sum >> 8), 0xa5])
}

@Test func batteryReadsAreModelScopedAndMatchOnlyCurrentReplies() throws {
    for profile in [RadioProfile.mini, .mini2] {
        let stream = try AudioStream(profile: profile)
        #expect(stream.batteryRequest(now: 0) == nil)
    }
    let stream = try AudioStream(profile: .mic2)
    let bytes = try #require(stream.batteryRequest(now: 10))
    #expect(bytes.count == 17 && bytes.starts(with: [0xaa, 0, 13]) && bytes.last == 0xa5)
    #expect(AudioStream.validControl(bytes[3..<16]))
    #expect(Array(bytes[7...8]) == [2, 0x3a] && Array(bytes[11...13]) == [0x40, 5, 6])
    #expect(stream.batteryRequest(now: 129) == nil)
    func reply(_ value: UInt8, sequence: UInt8, time: Double = 11, length: Int = 53) throws {
        let data = micTwoEnvelope([sequence, bytes[10], 0x80, 5, 6, value], length: length)
        try stream.receive(data, now: time) { _ in Issue.record("Unexpected audio") }
    }
    try reply(54, sequence: bytes[9] &+ 1)
    try reply(101, sequence: bytes[9])
    try reply(15, sequence: bytes[9], length: 52)
    #expect(stream.transmitter.battery == nil)
    try reply(0, sequence: bytes[9])
    try reply(55, sequence: bytes[9])
    #expect(stream.transmitter.battery == 0...0)
    let next = try #require(stream.batteryRequest(now: 130))
    let stale = micTwoEnvelope([next[9], next[10], 0x80, 5, 6, 99], length: 53)
    try stream.receive(stale, now: 136) { _ in }
    #expect(stream.transmitter.battery == 0...0)
}

@Test func micTwoLinkRequiresFreshRisingEdgeAndIntactMessage() throws {
    let stream = try AudioStream(profile: .mic2)
    func status(_ sequence: UInt16, _ down: Bool, _ time: Double, corrupt: Bool = false) throws {
        let prefix: [UInt8] = [UInt8(truncatingIfNeeded: sequence), UInt8(sequence >> 8), 0, 2, 0xff]
        var data = micTwoEnvelope(prefix + Array(repeating: 0, count: 9) + [down ? 8 : 0], length: 58)
        if corrupt { data[23] ^= 1 }
        try stream.receive(data, now: time) { _ in Issue.record("Unexpected audio") }
    }
    try status(65534, true, 0)
    try status(65535, false, 1)
    try status(0, true, 2)
    try status(0, false, 2.1)
    try status(65535, false, 2.2)
    try status(1, true, 2.3)
    try status(2, false, 3)
    try status(3, true, 7)
    #expect(stream.transmitter.presses == [2])
    try status(4, false, 7.5)
    try status(5, true, 8, corrupt: true)
    try status(6, true, 9)
    #expect(stream.transmitter.presses.isEmpty && stream.stats.rejected == 1)
}
