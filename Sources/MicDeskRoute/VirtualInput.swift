import CMicDeskPipe
import CoreAudio
import Foundation
import Synchronization

/// Offline endpoint. The same bounded mono PCM buffer runs in the HAL plug-in.
/// Its C implementation synchronizes all access. The pointer never escapes.
public final class VirtualInput: @unchecked Sendable {
    public static let uid = MD_DEVICE_UID
    public static let sampleRate = Int(MD_SAMPLE_RATE)
    public static let capacity = Int(MD_CAPACITY)
    private let pipe: OpaquePointer
    public init() {
        guard let pipe = MDPipeCreate() else { preconditionFailure("PCM buffer allocation failed") }
        self.pipe = pipe
    }
    deinit { MDPipeDestroy(pipe) }
    public func begin() -> UInt64 { MDPipeBegin(pipe) }
    public func end(token: UInt64) { MDPipeEnd(pipe, token) }

    @discardableResult public func write(_ samples: [Float], token: UInt64) -> Bool {
        samples.withUnsafeBufferPointer { MDPipeWrite(pipe, token, $0.baseAddress, $0.count) }
    }

    public func read(_ count: Int) -> [Float] {
        guard count > 0 else { return [] }
        var buffer = [Float](repeating: 0, count: count)
        buffer.withUnsafeMutableBufferPointer { MDPipeRead(pipe, $0.baseAddress, $0.count) }
        return buffer
    }

    public var diagnostics: MDPipeStats { MDPipeInspect(pipe) }
    public var stats: (queued: Int, dropped: Int, silent: Int) {
        let s = diagnostics
        return (Int(clamping: s.queued), Int(clamping: s.dropped), Int(clamping: s.silent))
    }
}

/// Explicit writer for a separately installed plug-in. No installation,
/// default device change, microphone read or automatic fallback.
public final class SystemInput: Sendable {
    public enum Failure: Error { case notInstalled, unavailable }
    public static var isInstalled: Bool { MDLocateInput() != 0 }
    /// Metadata only. No writer lease or audio session is acquired.
    public static var isInUse: Bool {
        let id = MDLocateInput()
        return id != 0 && MDInputHasClients(id)
    }
    private let device: UInt32
    private let session: UInt64
    private let active = Mutex(true)
    private let observation: ClientObservation?
    private let supportsKeepAlive: Bool

    public init(observingOn queue: DispatchQueue? = nil, changed: @escaping @Sendable () -> Void = {}) throws {
        let id = MDLocateInput()
        guard id != 0 else { throw Failure.notInstalled }
        let token = UInt64.random(in: 1 ... UInt64.max)
        guard MDInputBegin(id, token) else { throw Failure.unavailable }
        device = id
        session = token
        var stats = MDPipeStats()
        supportsKeepAlive = MDInputInspect(id, &stats)
        observation = queue.flatMap { ClientObservation(device: id, queue: $0, changed: changed) }
    }

    /// Old installations lack the metadata-only command. Never send audio
    /// or dummy PCM just to keep a producer lease alive while clients are idle.
    public func keepAlive() -> Bool {
        active.withLock { $0 && (!supportsKeepAlive || MDInputKeepAlive(device, session)) }
    }
    deinit { close() }
    public var hasClients: Bool {
        active.withLock { $0 && MDInputHasClients(device) }
    }
    /// Synchronous HAL IPC. Invoke from the producer queue, never an IO callback.
    @discardableResult public func write(_ samples: [Float]) -> Bool {
        active.withLock { available in
            guard available, (1...VirtualInput.capacity).contains(samples.count) else { return false }
            return samples.withUnsafeBufferPointer { MDInputSend(device, session, $0.baseAddress, $0.count) }
        }
    }
    public func close() {
        active.withLock { available in
            if available { _ = MDInputEnd(device, session) }
            available = false
        }
    }
}

/// Retain the exact block and queue used for registration. The caller still
/// polls as a fallback if a device fails to deliver change notifications.
private final class ClientObservation: @unchecked Sendable {
    private let device: AudioObjectID
    private let queue: DispatchQueue
    private let listener: AudioObjectPropertyListenerBlock
    private static var running: AudioObjectPropertyAddress {
        .init(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    init?(device: AudioObjectID, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        self.device = device
        self.queue = queue
        listener = { _, _ in changed() }
        var address = Self.running
        guard AudioObjectAddPropertyListenerBlock(device, &address, queue, listener) == noErr else { return nil }
    }

    deinit {
        var address = Self.running
        AudioObjectRemovePropertyListenerBlock(device, &address, queue, listener)
    }
}
