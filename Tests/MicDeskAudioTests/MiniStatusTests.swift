import Foundation
import Testing
import MicDeskCore
@testable import MicDeskAudio

@Test(arguments: [RadioProfile.mini, .mini2, .trial3, .trial2S])
func miniRequiresIntactReportsAndReleasedBaseline(_ profile: RadioProfile) throws {
    let stream = try AudioStream(profile: profile)
    var number: UInt8 = 250
    func report(_ button: UInt8, _ time: Double, band: UInt8 = 2, corrupt: Bool = false) throws {
        var bytes: [UInt8] = [0x55,22,5,0,25,0,0,1,0x77,0,0,0,button,band] + Array(repeating: 0, count: 8)
        bytes[9] = AudioStream.checksum8(bytes[10...])
        if corrupt { bytes[9] ^= 1 }
        for byte in bytes {
            var block = [UInt8](repeating: 0, count: 125)
            block[6] = 0x55
            block[10] = 0x10
            block[11] = byte
            block[12] = number
            number &+= 1
            if profile == .mini2 {
                block[7] = 0x77
                block[8] = 5
                block[9] = 0x40 | (block[10...].reduce(UInt8(0), &+) & 63)
            }
            let data = Data([0xaa, profile == .mini2 ? 0x44 : 4, 0] + block + [0xa5])
            try stream.receive(data.prefix(10), now: time) { _ in }
            try stream.receive(data.dropFirst(10), now: time) { _ in }
        }
    }
    try report(1, 1)
    #expect(stream.transmitter.battery == nil)
    try report(0, 1.2)
    #expect(stream.transmitter.battery == 61...80)
    try report(1, 1.4)
    try report(1, 1.6)
    #expect(stream.transmitter.presses == [1.4])
    try report(0, 2, corrupt: true)
    try report(1, 2.3, band: 254)
    #expect(stream.transmitter.presses.isEmpty && stream.transmitter.battery == nil)
    try report(0, 3)
    number &+= 3
    try report(1, 3.2)
    #expect(stream.transmitter.presses.isEmpty)
}
