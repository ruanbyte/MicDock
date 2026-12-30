import AVFoundation
import CoreAudio
import Observation
import Synchronization

// Confined to a single HAL input callback. The engine accepts exactly 5 ms
// of mono float PCM per submission, independent of the hardware buffer size.
final class EndpointPCM: @unchecked Sendable {
    private let source: AVAudioPCMBuffer
    private let converted: AVAudioPCMBuffer
    private let converter: AVAudioConverter?
    private var pending = [Float]()
    private let emit: @Sendable ([Float]) -> Void
    let lastFrame = Atomic<UInt64>(0)
    let invalid = Atomic<Bool>(false)

    init?(rate: Double, emit: @escaping @Sendable ([Float]) -> Void) {
        guard (8_000...192_000).contains(rate),
              let input = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4096),
              let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 24576) else { return nil }
        self.source = source
        self.converted = converted
        converter = rate == 48_000 ? nil : AVAudioConverter(from: input, to: output)
        guard rate == 48_000 || converter != nil else { return nil }
        self.emit = emit
        pending.reserveCapacity(240)
    }

    func push(_ buffers: UnsafePointer<AudioBufferList>) {
        guard !invalid.load(ordering: .relaxed) else { return }
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
        guard let first = inputs.first, first.mNumberChannels > 0 else { return }
        let frames = Int(first.mDataByteSize) / (Int(first.mNumberChannels) * 4)
        if frames == 0 { return }
        guard frames <= source.frameCapacity, let mono = source.floatChannelData?[0] else {
            invalid.store(true, ordering: .relaxed)
            return
        }
        source.frameLength = AVAudioFrameCount(frames)
        mono.update(repeating: 0, count: frames)
        var channels = 0
        for buffer in inputs {
            let stride = Int(buffer.mNumberChannels)
            guard stride > 0, Int(buffer.mDataByteSize) == frames * stride * 4,
                  let data = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                invalid.store(true, ordering: .relaxed)
                return
            }
            channels += stride
            for frame in 0..<frames {
                for ch in 0..<stride { mono[frame] += data[frame * stride + ch] }
            }
        }
        for i in 0..<frames {
            mono[i] /= Float(channels)
            guard mono[i].isFinite else { invalid.store(true, ordering: .relaxed); return }
        }
        if let converter {
            converted.frameLength = 0
            let feeder = Feed(source)
            let result = converter.convert(to: converted, error: nil) { _, status in
                status.pointee = feeder.sent ? .noDataNow : .haveData
                if feeder.sent { return nil }
                feeder.sent = true
                return feeder.input
            }
            guard result != .error else { invalid.store(true, ordering: .relaxed); return }
            append(converted)
        } else { append(source) }
    }

    // AVAudioConverter consumes each input buffer synchronously exactly once.
    private final class Feed: @unchecked Sendable {
        let input: AVAudioPCMBuffer
        var sent = false
        init(_ input: AVAudioPCMBuffer) { self.input = input }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        for i in 0..<Int(buffer.frameLength) {
            pending.append(data[i])
            if pending.count == 240 {
                emit(pending)
                pending.removeAll(keepingCapacity: true)
                lastFrame.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
            }
        }
    }
}

@MainActor @Observable
final class EndpointCapture {
    private let endpoint: MicEndpoint
    var output: (@Sendable ([Float]) -> Void)?
    var interrupted: (@MainActor () -> Void)?
    private(set) var streaming = false
    private(set) var message = "Waiting for audio input…"
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var proc: AudioDeviceIOProcID?

    init(endpoint: MicEndpoint) { self.endpoint = endpoint }

    private func sampleRate() -> Double? {
        do {
            guard !endpoint.id.isEmpty,
                  [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth,
                   kAudioDeviceTransportTypeBluetoothLE].contains(endpoint.transport),
                  let device = try AudioHardwareSystem.shared.devices.first(where: { $0.id == endpoint.deviceID }),
                  try device.isAlive, try device.uid == endpoint.id, try device.transportType == endpoint.transport
            else { return nil }
            let rate = try device.nominalSampleRate
            let inputs = try device.streams.filter { try $0.direction == .input }
            guard !inputs.isEmpty else { return nil }
            for stream in inputs {
                let f = try stream.virtualFormat
                guard f.mSampleRate == rate, f.mFormatID == kAudioFormatLinearPCM,
                      f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32 else { return nil }
            }
            return rate
        } catch { return nil }
    }

    func start() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            let permission = AVCaptureDevice.authorizationStatus(for: .audio)
            let granted = permission == .notDetermined
                ? await AVCaptureDevice.requestAccess(for: .audio) : permission == .authorized
            guard !Task.isCancelled else { return }
            guard granted else { self?.fail("Allow microphone access in System Settings."); return }
            guard let rate = self?.sampleRate(), let output = self?.output,
                  let pcm = EndpointPCM(rate: rate, emit: output),
                  self?.open(pcm, rate: rate) == true else {
                self?.fail("Cannot open the selected input. Check its connection and audio format.")
                return
            }
            let start = DispatchTime.now().uptimeNanoseconds
            var checks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                checks += 1
                if pcm.invalid.load(ordering: .relaxed) || (checks % 5 == 0 && sampleRate() != rate) {
                    fail("Input disconnected or audio format changed.")
                    return
                }
                let last = pcm.lastFrame.load(ordering: .relaxed)
                if DispatchTime.now().uptimeNanoseconds - max(last, start) > (last == 0 ? 5_000_000_000 : 1_500_000_000) {
                    fail("No audio frames from the selected input.")
                    return
                }
                if last > 0 && !streaming { streaming = true }
            }
        }
    }

    // IOProcs are bound to one device object, never to the system default.
    private func open(_ pcm: EndpointPCM, rate: Double) -> Bool {
        var token: AudioDeviceIOProcID?
        let device = endpoint.deviceID
        let status = AudioDeviceCreateIOProcIDWithBlock(&token, device, nil, Self.callback(pcm))
        guard status == noErr, let token else { return false }
        proc = token
        return sampleRate() == rate && AudioDeviceStart(device, token) == noErr
    }

    private nonisolated static func callback(_ pcm: EndpointPCM) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in pcm.push(input) }
    }

    private func fail(_ reason: String) {
        message = reason
        stop()
        interrupted?()
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        if let proc {
            AudioDeviceStop(endpoint.deviceID, proc)
            AudioDeviceDestroyIOProcID(endpoint.deviceID, proc)
            self.proc = nil
        }
        streaming = false
    }
}
