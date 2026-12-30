import Darwin
import Foundation

/// Confine this synchronous writer to the audio worker, never a real-time callback.
/// Bind sourceID to a connection, not just the transmitter model. It stays in RAM.
public final class WAVRecorder {
    public enum Failure: LocalizedError, Equatable {
        case invalidName, alreadyExists, busy, invalidFormat, incomplete
        case closed, sourceChanged, invalidSamples, limit, storage

        public var errorDescription: String? {
            switch self {
            case .invalidName: "Choose a valid WAV file name."
            case .alreadyExists: "A file already exists at that location."
            case .busy: "This recording is still in use."
            case .invalidFormat: "This isn’t a supported MicDock recording."
            case .incomplete: "Recover this recording before using it."
            case .closed: "Recording has ended."
            case .sourceChanged: "The source changed. The previous recording was saved."
            case .invalidSamples: "Invalid audio. The previous samples were saved."
            case .limit: "The WAV size limit was reached. Start a new recording."
            case .storage: "Couldn’t access the recording. Check the folder and available disk space."
            }
        }
    }

    public let url: URL
    public let sourceID: String
    public private(set) var frameCount = 0
    public private(set) var isPaused = false
    public var duration: Double { Double(frameCount) / 48_000 }
    public var isFinished: Bool { file == nil }

    private var file: FileHandle?
    private var checkpoint = 0
    private var failed = false
    private static let headerSize = 60
    static let capacity = (Int(UInt32.max) - (headerSize - 8) - 1) / 3

    public init(url: URL, sourceID: String) throws {
        guard !sourceID.isEmpty else { throw Failure.sourceChanged }
        self.url = url
        self.sourceID = sourceID
        let handle = try Self.openFile(url, create: true)
        do {
            try handle.write(contentsOf: Self.header(0))
            file = handle
        } catch {
            try? handle.close()
            throw Failure.storage
        }
    }

    deinit { if file != nil { _ = try? finish() } }

    /// Called once the new connection delivers audio. Keep the first take's
    /// chosen name intact. The exclusive create itself resolves collisions.
    public static func nextSegment(after previous: URL, sourceID: String) throws -> WAVRecorder {
        try validate(previous)
        let folder = previous.deletingLastPathComponent()
        var stem = previous.deletingPathExtension().lastPathComponent
        var index = 2
        if let separator = stem.range(of: " - ", options: .backwards) {
            let suffix = stem[separator.upperBound...]
            if suffix.count >= 3, suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int(suffix), number >= 1, number < 1_000_000 {
                stem = String(stem[..<separator.lowerBound])
                index = number + 1
            }
        }
        // Bound synchronous work on the worker even in a crowded directory.
        for n in index..<(index + 64) {
            let name = stem + String(format: " - %03d.wav", n)
            do {
                return try WAVRecorder(url: folder.appendingPathComponent(name), sourceID: sourceID)
            } catch Failure.alreadyExists { continue }
        }
        throw Failure.alreadyExists
    }

    public func append(_ samples: [Float], sourceID: String) throws {
        try append(samples, sourceID: sourceID) { try $0.write(contentsOf: $1) }
    }

    // Keep write failures testable without exhausting space on the host volume.
    func append(_ samples: [Float], sourceID: String,
                write: (FileHandle, Data) throws -> Void) throws {
        let handle = try activeFile(sourceID)
        guard !isPaused, !samples.isEmpty else { return }
        guard samples.count <= Self.capacity - frameCount else {
            try finish()
            throw Failure.limit
        }
        guard samples.allSatisfy({ $0.isFinite }) else {
            try finish()
            throw Failure.invalidSamples
        }
        do {
            // Bound even an unusually large synthetic callback. No session-sized buffer.
            for base in stride(from: 0, to: samples.count, by: 4096) {
                let end = min(base + 4096, samples.count)
                var bytes = Data(count: (end - base) * 3)
                bytes.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                    for i in base..<end {
                        let clipped = max(-1, min(1, samples[i]))
                        let v = min(8_388_607, Int32((clipped * 8_388_608).rounded()))
                        let j = (i - base) * 3
                        p[j] = UInt8(truncatingIfNeeded: v)
                        p[j + 1] = UInt8(truncatingIfNeeded: v >> 8)
                        p[j + 2] = UInt8(truncatingIfNeeded: v >> 16)
                    }
                }
                try write(handle, bytes)
                frameCount += end - base
                if frameCount - checkpoint >= 48_000 {
                    try Self.flush(handle, frames: frameCount, seal: false)
                    checkpoint = frameCount
                }
            }
        } catch { throw fail(handle) }
    }

    public func pause() throws {
        let handle = try activeFile(sourceID)
        guard !isPaused else { return }
        do {
            try Self.flush(handle, frames: frameCount, seal: false)
            try handle.synchronize()
            isPaused = true
            checkpoint = frameCount
        } catch { throw fail(handle) }
    }

    public func resume(sourceID: String) throws {
        _ = try activeFile(sourceID)
        isPaused = false
    }

    @discardableResult
    public func finish() throws -> URL {
        guard !failed else { throw Failure.storage }
        guard let handle = file else { return url }
        do {
            try Self.flush(handle, frames: frameCount, seal: true)
            try handle.close()
            file = nil
            isPaused = false
            return url
        } catch { throw fail(handle) }
    }

    private func activeFile(_ id: String) throws -> FileHandle {
        guard let file else { throw failed ? Failure.storage : Failure.closed }
        guard id == sourceID else {
            try finish()
            throw Failure.sourceChanged
        }
        return file
    }

    private func fail(_ handle: FileHandle) -> Failure {
        failed = true
        file = nil
        isPaused = false
        try? handle.close()
        return .storage
    }

    // RIFF allows a padding chunk. Its eight bytes identify this layout and
    // distinguish an unfinished take from a sealed file with later metadata.
    private static func header(_ frames: Int, sealed: Bool = false) -> Data {
        let bytes = UInt32(frames * 3)
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func word<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        text("RIFF"); word(bytes + UInt32(headerSize - 8) + (bytes & 1)); text("WAVEfmt ")
        word(UInt32(16)); word(UInt16(1)); word(UInt16(1))
        word(UInt32(48_000)); word(UInt32(144_000)); word(UInt16(3)); word(UInt16(24))
        text("JUNK"); word(UInt32(8)); text(sealed ? "MDWAV01." : "MDWAV01*")
        text("data"); word(bytes)
        return data
    }

    private static func flush(_ handle: FileHandle, frames: Int, seal: Bool) throws {
        let end = UInt64(headerSize + frames * 3)
        try handle.seek(toOffset: end)
        if frames % 2 == 1 { try handle.write(contentsOf: Data([0])) }
        if seal { try handle.truncate(atOffset: end + UInt64(frames % 2)) }
        let h = header(frames)
        // Leave the format and recovery signature untouched on checkpoints.
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: h[4..<8])
        try handle.seek(toOffset: 56)
        try handle.write(contentsOf: h[56..<60])
        if seal {
            try handle.synchronize()
            try handle.seek(toOffset: 51)
            try handle.write(contentsOf: Data([0x2e]))
            try handle.synchronize()
        } else {
            // Overwrite the optional alignment pad with the next sample.
            try handle.seek(toOffset: end)
        }
    }

    /// Recover complete samples from our own interrupted file only. An active
    /// writer holds the lock. A sealed recording is never rewritten.
    @discardableResult
    public static func recover(_ url: URL) throws -> URL {
        let handle = try openFile(url, repair: true)
        defer { try? handle.close() }
        if let frames = try inspect(handle) { try flush(handle, frames: frames, seal: true) }
        return url
    }

    private static func inspect(_ handle: FileHandle) throws -> Int? {
        let size = try handle.seekToEnd()
        guard size >= headerSize, size <= headerSize + capacity * 3 + 1 else { throw Failure.invalidFormat }
        try handle.seek(toOffset: 0)
        guard let actual = try handle.read(upToCount: headerSize), actual.count == headerSize else {
            throw Failure.invalidFormat
        }
        let frames = (Int(size) - headerSize) / 3
        guard frames <= capacity else { throw Failure.invalidFormat }
        if actual == header(frames, sealed: true), Int(size) == headerSize + frames * 3 + frames % 2 {
            return nil
        }
        let active = header(0)
        guard actual[..<4] == active[..<4], actual[8..<56] == active[8..<56] else {
            throw Failure.invalidFormat
        }
        return frames
    }

    @discardableResult
    public static func export(_ url: URL, to destination: URL) throws -> URL {
        let input = try openFile(url)
        defer { try? input.close() }
        guard try inspect(input) == nil else { throw Failure.incomplete }
        try validate(destination)
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        let output = try openFile(temp, create: true)
        do {
            try input.seek(toOffset: 0)
            while let chunk = try input.read(upToCount: 65_536), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.synchronize()
            try output.close()
            try moveExclusive(temp, destination)
            return destination
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    @discardableResult
    public static func rename(_ url: URL, to name: String) throws -> URL {
        let handle = try openFile(url)
        defer { try? handle.close() }
        guard try inspect(handle) == nil else { throw Failure.incomplete }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = trimmed.lowercased().hasSuffix(".wav") ? trimmed : trimmed + ".wav"
        guard !leaf.hasPrefix("."), leaf.rangeOfCharacter(from: .controlCharacters) == nil,
              !leaf.contains("/"), !leaf.contains(":"), !leaf.contains("\\") else { throw Failure.invalidName }
        let destination = url.deletingLastPathComponent().appendingPathComponent(leaf)
        guard destination.path != url.path else { return url }
        try moveExclusive(url, destination)
        return destination
    }

    private static func moveExclusive(_ src: URL, _ dst: URL) throws {
        guard renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 else { throw fileError(errno) }
    }

    private static func validate(_ url: URL) throws {
        guard url.isFileURL, !url.hasDirectoryPath, url.pathExtension.lowercased() == "wav",
              !url.path.utf8.contains(0) else { throw Failure.invalidName }
    }

    private static func openFile(_ url: URL, create: Bool = false, repair: Bool = false) throws -> FileHandle {
        try validate(url)
        let mode = create || repair ? O_RDWR | O_EXLOCK : O_RDONLY | O_SHLOCK
        let flags = mode | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | (create ? O_CREAT | O_EXCL : 0)
        let descriptor = Darwin.open(url.path, flags, mode_t(0o600))
        guard descriptor >= 0 else { throw fileError(errno) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              !repair || info.st_nlink == 1 else {
            Darwin.close(descriptor)
            throw Failure.invalidFormat
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func fileError(_ code: Int32) -> Failure {
        if code == EEXIST { return .alreadyExists }
        if code == EWOULDBLOCK { return .busy }
        return .storage
    }
}
