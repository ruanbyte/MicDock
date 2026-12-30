import AVFAudio
import Foundation
import Testing
@testable import MicDeskRecorder

private typealias Fault = WAVRecorder.Failure

private func inWorkspace(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("micdesk-test-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root.appendingPathComponent("原始录音.wav"))
}

private func u32(_ bytes: Data, at start: Int) -> Int {
    bytes[start..<(start + 4)].reversed().reduce(0) { $0 * 256 + Int($1) }
}

@Test func pcm24RoundTripAndOddPadding() throws {
    try inWorkspace { url in
        let recorder = try WAVRecorder(url: url, sourceID: "private-token")
        try recorder.append([-2, -0.5, 0, 0.5, 2], sourceID: "private-token")
        #expect(try recorder.finish() == url)
        #expect(try recorder.finish() == url)
        #expect(throws: Fault.closed) { try recorder.append([0], sourceID: "private-token") }
        let bytes = try Data(contentsOf: url)
        #expect(bytes.count == 60 + 15 + 1)
        #expect(u32(bytes, at: 4) == bytes.count - 8)
        #expect(u32(bytes, at: 56) == 15)
        #expect(Array(bytes.suffix(16)) == [0, 0, 128, 0, 0, 192, 0, 0, 0, 0, 0, 64, 255, 255, 127, 0])
        #expect(bytes.range(of: Data("private-token".utf8)) == nil)
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 5)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == 48_000)
        #expect(file.fileFormat.streamDescription.pointee.mBitsPerChannel == 24)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 5))
        try file.read(into: pcm)
        let samples = try #require(pcm.floatChannelData?[0])
        for (i, value) in [Float(-1), -0.5, 0, 0.5, 1].enumerated() {
            #expect(abs(samples[i] - value) <= 0.0000002)
        }
        #expect(try WAVRecorder.recover(url) == url)
        #expect(try Data(contentsOf: url) == bytes)
    }
}

@Test func pauseSkipsSamplesAndReplacesPadOnResume() throws {
    try inWorkspace { url in
        let rec = try WAVRecorder(url: url, sourceID: "one")
        try rec.append([0.25], sourceID: "one")
        try rec.pause()
        try rec.pause()
        #expect(rec.isPaused)
        try rec.append(Array(repeating: 0.9, count: 480), sourceID: "one")
        #expect(rec.frameCount == 1)
        try rec.resume(sourceID: "one")
        try rec.append([-0.25], sourceID: "one")
        #expect(rec.frameCount == 2)
        #expect(rec.duration == Double(2) / 48_000)
        try rec.finish()
        #expect(!rec.isPaused && rec.isFinished)
        let result = try Data(contentsOf: url)
        #expect(result.count == 66)
        #expect(Array(result.suffix(6)) == [0, 0, 32, 0, 0, 224])
    }
}

@Test func sourceChangeOnlySavesOriginal() throws {
    try inWorkspace { url in
        let rec = try WAVRecorder(url: url, sourceID: "attempt-1")
        try rec.append([Float](repeating: 0, count: 240), sourceID: "attempt-1")
        #expect(throws: Fault.sourceChanged) {
            try rec.append([1, 1, 1], sourceID: "attempt-2")
        }
        #expect(rec.isFinished)
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 240)
        #expect(throws: Fault.closed) { try rec.resume(sourceID: "attempt-1") }
        let second = try WAVRecorder(url: url.deletingLastPathComponent().appendingPathComponent("b.wav"),
                                     sourceID: "first")
        try second.pause()
        #expect(throws: Fault.sourceChanged) { try second.resume(sourceID: "next") }
        #expect(second.isFinished && second.frameCount == 0)
    }
}

@Test func invalidSamplesNeverReachDisk() throws {
    try inWorkspace { url in
        let rec = try WAVRecorder(url: url, sourceID: "one")
        try rec.append([0, 0], sourceID: "one")
        #expect(throws: Fault.invalidSamples) {
            try rec.append([1, Float.nan, Float.infinity], sourceID: "one")
        }
        #expect(rec.isFinished)
        #expect(try AVAudioFile(forReading: url).length == 2)
    }
}

@Test func interruptedWriterRecoveryAndOpenLock() throws {
    try inWorkspace { url in
        let writer = try WAVRecorder(url: url, sourceID: "source")
        try writer.append(Array(repeating: 0.25, count: 48_000), sourceID: "source")
        try writer.append([0.5, 0.75, -0.125], sourceID: "source")
        #expect(throws: Fault.busy) { try WAVRecorder.recover(url) }
        #expect(throws: Fault.busy) { try WAVRecorder.rename(url, to: "busy.wav") }
        #expect(throws: Fault.busy) { try WAVRecorder.export(url, to: url) }
        // Snapshot the exact on-disk bytes before a final header update, plus
        // a simulated partial fourth sample from an interrupted system call.
        var partial = try Data(contentsOf: url)
        #expect(u32(partial, at: 56) == 48_000 * 3)
        partial.append(contentsOf: [0xff, 0xee])
        let orphan = url.deletingLastPathComponent().appendingPathComponent("orphan.wav")
        try partial.write(to: orphan)
        #expect(throws: Fault.incomplete) { try WAVRecorder.rename(orphan, to: "premature") }
        try writer.finish()
        try WAVRecorder.recover(orphan)
        #expect(try AVAudioFile(forReading: orphan).length == 48_003)
        #expect(try Data(contentsOf: orphan) == Data(contentsOf: url))
    }
}

@Test func exportAndRenameDoNotReplaceOtherFiles() throws {
    try inWorkspace { url in
        let rec = try WAVRecorder(url: url, sourceID: "a")
        try rec.append(Array(repeating: 0.2, count: 96_000), sourceID: "a")
        try rec.finish()
        let content = try Data(contentsOf: url)
        let dir = url.deletingLastPathComponent()
        let other = dir.appendingPathComponent("existing.wav")
        let original = Data("unrelated file".utf8)
        try original.write(to: other)
        #expect(throws: Fault.alreadyExists) { try WAVRecorder(url: other, sourceID: "a") }
        #expect(throws: Fault.alreadyExists) { try WAVRecorder.export(url, to: other) }
        #expect(throws: Fault.alreadyExists) { try WAVRecorder.rename(url, to: "existing") }
        #expect(throws: Fault.invalidFormat) { try WAVRecorder.recover(other) }
        #expect(try Data(contentsOf: other) == original)
        #expect(try Data(contentsOf: url) == content)
        for name in ["", " . ", "../danger", "a/b", "c:d", ".hidden", "nul\u{0}name"] {
            #expect(throws: Fault.invalidName) { try WAVRecorder.rename(url, to: name) }
        }
        let renamed = try WAVRecorder.rename(url, to: "试听 2")
        #expect(renamed.lastPathComponent == "试听 2.wav")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try WAVRecorder.export(renamed, to: url)
        #expect(try Data(contentsOf: url) == content)
        #expect(try Data(contentsOf: renamed) == content)
        let alias = dir.appendingPathComponent("symlink.wav")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: renamed)
        #expect(throws: Fault.storage) { try WAVRecorder.recover(alias) }
    }
}

@Test func recoverRefusesSealedFileWithTrailingContent() throws {
    try inWorkspace { url in
        let rec = try WAVRecorder(url: url, sourceID: "one")
        try rec.append([0.45, -0.2], sourceID: "one")
        try rec.finish()
        var changed = try Data(contentsOf: url)
        changed.append(contentsOf: [0, 1, 2, 3, 4])
        try changed.write(to: url)
        #expect(throws: Fault.invalidFormat) { try WAVRecorder.recover(url) }
        #expect(try Data(contentsOf: url) == changed)
    }
}

@Test func reconnectCreatesPlayableSegmentsWithoutOverwritingNeighbours() throws {
    try inWorkspace { url in
        let first = try WAVRecorder(url: url, sourceID: "before")
        try first.append([0.2, 0.7], sourceID: "before")
        try first.finish()
        let original = try Data(contentsOf: url)
        let second = try WAVRecorder.nextSegment(after: url, sourceID: "again")
        #expect(second.url.lastPathComponent == "原始录音 - 002.wav")
        try second.append([0.3, 0.1, -0.4], sourceID: "again")
        try second.finish()
        let taken = url.deletingLastPathComponent().appendingPathComponent("原始录音 - 003.wav")
        let neighbour = Data("already here".utf8)
        try neighbour.write(to: taken)
        let third = try WAVRecorder.nextSegment(after: second.url, sourceID: "third")
        #expect(third.url.lastPathComponent == "原始录音 - 004.wav")
        try third.append([0.1], sourceID: "third")
        try third.finish()
        #expect(try Data(contentsOf: url) == original)
        #expect(try Data(contentsOf: taken) == neighbour)
        #expect(try AVAudioFile(forReading: first.url).length == 2)
        #expect(try AVAudioFile(forReading: second.url).length == 3)
        #expect(try AVAudioFile(forReading: third.url).length == 1)
    }
}

@Test func missingSegmentFolderReportsStorageFailure() throws {
    try inWorkspace { url in
        let lost = url.deletingLastPathComponent().appendingPathComponent("gone/first.wav")
        #expect(throws: Fault.storage) { try WAVRecorder.nextSegment(after: lost, sourceID: "next") }
        #expect(throws: Fault.invalidName) { try WAVRecorder.nextSegment(after: url.deletingPathExtension(), sourceID: "next") }
    }
}

@Test func interruptedSegmentWriteFailsClosedAndCanRecoverCompleteSamples() throws {
    try inWorkspace { url in
        let first = try WAVRecorder(url: url, sourceID: "one")
        try first.append([0.3], sourceID: "one")
        try first.finish()
        let saved = try Data(contentsOf: url)
        let rec = try WAVRecorder.nextSegment(after: url, sourceID: "two")
        try rec.append([0.1, -0.2], sourceID: "two")
        #expect(throws: Fault.storage) {
            try rec.append([0.5], sourceID: "two") { handle, bytes in
                try handle.write(contentsOf: bytes.prefix(2))
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(rec.isFinished && rec.frameCount == 2)
        #expect(throws: Fault.storage) { try rec.finish() }
        #expect(throws: Fault.storage) { try rec.append([0.7], sourceID: "two") }
        try WAVRecorder.recover(rec.url)
        #expect(try AVAudioFile(forReading: rec.url).length == 2)
        #expect(try Data(contentsOf: url) == saved)
    }
}
