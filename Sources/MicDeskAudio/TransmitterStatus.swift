import Foundation

package struct TransmitterStatus: Sendable, Equatable {
    package private(set) var battery: ClosedRange<Int>?
    package private(set) var measuredAt: Double?
    package private(set) var presses: [Double] = []
    package private(set) var revision = 0
    package private(set) var reports = 0
    package init() {}

    mutating func measure(_ value: ClosedRange<Int>?, at time: Double) {
        battery = value
        measuredAt = time
    }

    mutating func press(at time: Double) {
        if let last = presses.last, time - last < 0.12 { return }
        presses.append(time)
        if presses.count > 4 { presses.removeFirst() }
    }

    mutating func reset() {
        revision += 1
        presses.removeAll()
    }

    mutating func report() { reports += 1 }
}

struct MiniStatus {
    private var bytes: [UInt8] = []
    private var sequence: UInt8?
    private var previousByte: UInt8?
    private var down: Bool?
    private var lastBand: UInt8?
    private static let bands = [81...100, 61...80, 41...60, 21...40, 11...20, 4...10, 0...3]

    mutating func append(_ block: ArraySlice<UInt8>, now: Double, to status: inout TransmitterStatus) {
        let i = block.startIndex
        let value = block[i + 11]
        if block[i + 10] == 0x10 {
            let n = block[i + 12]
            if let sequence {
                if n == sequence && previousByte == value { return }
                if n != sequence &+ 1 {
                    self = Self()
                    status.reset()
                }
            }
            sequence = n
            previousByte = value
        }
        if bytes.isEmpty && value != 0x55 {
            if down != nil { down = nil; status.reset() }
            return
        }
        bytes.append(value)
        guard bytes.count == 22 else { return }
        guard bytes[1] & 127 == 22, bytes[7] == 1, bytes[8] == 0x77,
              bytes[12] <= 1, AudioStream.checksum8(bytes[10...]) == bytes[9] else {
            down = nil
            lastBand = nil
            status.reset()
            bytes = Array(bytes.dropFirst().drop(while: { $0 != 0x55 }))
            return
        }
        status.report()
        let band = bytes[13]
        if !(1...7).contains(band) { status.measure(nil, at: now) }
        else if lastBand == band { status.measure(Self.bands[Int(band)-1], at: now) }
        lastBand = band
        let pressed = bytes[12] == 1
        if down == false && pressed { status.press(at: now) }
        down = pressed
        bytes.removeAll(keepingCapacity: true)
    }
}
