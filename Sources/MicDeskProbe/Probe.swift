import AudioToolbox
import CoreAudio
import Foundation
import MicDeskCore

struct ProbeFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Registry: Encodable {
    let converterFormats: [String]
    let decoderCount: Int
    let unnamedDecoders: Int
    let lc3CandidateIDs: [String]

    static func inspect() throws -> Self {
        let property = kAudioFormatProperty_DecodeFormatIDs
        var bytes: UInt32 = 0
        let query = AudioFormatGetPropertyInfo(property, 0, nil, &bytes)
        let stride = UInt32(MemoryLayout<AudioFormatID>.stride)
        guard query == noErr, bytes > 0, bytes % stride == 0 else {
            throw ProbeFailure("Cannot read decoder list size (\(query), \(bytes) bytes)")
        }
        var ids = [AudioFormatID](repeating: 0, count: Int(bytes / stride))
        let status = ids.withUnsafeMutableBytes { pointer in
            AudioFormatGetProperty(property, 0, nil, &bytes, pointer.baseAddress!)
        }
        guard status == noErr, bytes > 0, bytes % stride == 0, Int(bytes / stride) <= ids.count else {
            throw ProbeFailure("Invalid AudioToolbox decoder list (\(status), \(bytes) bytes)")
        }
        let formats = Set(ids.prefix(Int(bytes / stride)).map(CodecEvidence.fourCC))
        var matches = formats.filter(CodecEvidence.suggestsLC3)
        var filter = AudioComponentDescription(componentType: kAudioDecoderComponentType,
            componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        var previous: AudioComponent?
        var count = 0, unnamed = 0
        while let component = AudioComponentFindNext(previous, &filter) {
            previous = component
            count += 1
            var name: Unmanaged<CFString>?
            var spec = AudioComponentDescription()
            guard AudioComponentGetDescription(component, &spec) == noErr else {
                throw ProbeFailure("Cannot inspect an installed decoder")
            }
            let id = CodecEvidence.fourCC(spec.componentSubType)
            let result = AudioComponentCopyName(component, &name)
            let label = name?.takeRetainedValue() as String?
            if result != noErr || label == nil { unnamed += 1 }
            if CodecEvidence.suggestsLC3(id) || CodecEvidence.suggestsLC3(label ?? "") {
                matches.insert(id)
            }
        }
        return Registry(converterFormats: formats.sorted(), decoderCount: count,
                        unnamedDecoders: unnamed, lc3CandidateIDs: matches.sorted())
    }
}

struct Endpoint: Encodable {
    let candidate: String
    let transport: String
    let hasInput: Bool
    let nominalHz: Double?
    let selectedFor: [String]
}

struct Inspection: Encodable {
    let os: String
    let registry: Registry
    let deviceCount: Int
    let inputDeviceCount: Int
    let uninspectedCount: Int
    let endpoints: [Endpoint]
    let unavailableRoutes: [String]

    static func inspect() throws -> Self {
        let system = AudioHardwareSystem.shared
        let devices = try system.devices
        guard !devices.isEmpty else {
            throw ProbeFailure("Core Audio returned zero devices. Check access to the system audio service.")
        }
        var routes: [(String, AudioObjectID)] = []
        var missing: [String] = []
        let defaults = [("input", try? system.defaultInputDevice),
                        ("output", try? system.defaultOutputDevice),
                        ("alerts", try? system.defaultSoundEffectsDevice)]
        for (name, device) in defaults {
            if let id = device?.id { routes.append((name, id)) }
            else { missing.append(name) }
        }
        var inputs = 0, skipped = 0
        var endpoints: [Endpoint] = []
        for device in devices {
            do {
                let input = try device.streams.contains { try $0.direction == .input }
                if input { inputs += 1 }
                let transport = try device.transportType
                let bluetooth = transport == kAudioDeviceTransportTypeBluetooth ||
                    transport == kAudioDeviceTransportTypeBluetoothLE
                let usb = transport == kAudioDeviceTransportTypeUSB
                guard let hint = EndpointHint.classify(name: try device.name, bluetooth: bluetooth, usb: usb) else { continue }
                let rate = try? device.nominalSampleRate
                endpoints.append(Endpoint(candidate: hint.label, transport: bluetooth ? "Bluetooth" : usb ? "USB" : "other",
                    hasInput: input, nominalHz: rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                    selectedFor: routes.filter { $0.1 == device.id }.map(\.0)))
            } catch { skipped += 1 }
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return Inspection(os: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
            registry: try Registry.inspect(), deviceCount: devices.count, inputDeviceCount: inputs,
            uninspectedCount: skipped, endpoints: endpoints, unavailableRoutes: missing)
    }

    func display() {
        print("MicDesk · macOS \(os) · 只读检测")
        print("音频输入设备 \(inputDeviceCount) / 全部设备 \(deviceCount)，未能检查 \(uninspectedCount)")
        if !unavailableRoutes.isEmpty { print("无法判断的默认设备类型：\(unavailableRoutes.joined(separator: ", "))") }
        print("候选 DJI 设备 \(endpoints.count)")
        for d in endpoints {
            let rate = d.nominalHz.map { String(format: "%.0f Hz", $0) } ?? "未知采样率"
            print("  \(d.candidate) · \(d.transport) · \(d.hasInput ? "有输入" : "无输入") · \(rate)")
            if d.selectedFor.contains("alerts") || d.selectedFor.contains("output") {
                print("  注意：此设备当前接收播放或提示音，可能干扰蓝牙数据流。")
            }
        }
        print("转换器输入格式 \(registry.converterFormats.count) 种，解码组件 \(registry.decoderCount) 个，名称不可读 \(registry.unnamedDecoders) 个")
        print(registry.lc3CandidateIDs.isEmpty ? "未发现标为 LC3 的公开解码器候选。" : "LC3 候选：\(registry.lc3CandidateIDs)")
        print("仅检查设备与格式登记信息，不证明实际收音或 5 ms 解码可用。")
    }
}

@main
struct MicDeskProbe {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.isEmpty || args == ["--json"] else {
            FileHandle.standardError.write(Data("Usage: micdesk-probe [--json]\n".utf8))
            exit(2)
        }
        do {
            let result = try Inspection.inspect()
            if args.isEmpty { result.display() }
            else {
                let json = JSONEncoder()
                json.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try json.encode(result), as: UTF8.self))
            }
        } catch {
            let detail = (error as? ProbeFailure)?.description ?? "Core Audio error \((error as NSError).code)"
            FileHandle.standardError.write(Data("Probe unavailable: \(detail)\n".utf8))
            exit(1)
        }
    }
}
