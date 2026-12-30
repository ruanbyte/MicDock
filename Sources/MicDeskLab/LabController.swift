import AVFoundation
import CoreAudio
import CoreBluetooth
import IOBluetooth
import MicDeskAudio
import MicDeskCore
import Observation

/// Retries share a single window. Discovering the same Bluetooth address
/// by the deadline permits profile negotiation, never another device.
struct RecoveryWindow {
    private(set) var deadline: Double?
    mutating func lost(at now: Double) {
        if deadline == nil { deadline = now + 60 }
    }
    func accepts(_ device: String, pinned: String?, at now: Double) -> Bool {
        guard let deadline else { return pinned == nil || pinned == device }
        return pinned == device && now <= deadline
    }
    mutating func reset() { deadline = nil }
}

@MainActor @Observable
package final class LabController: NSObject, CBCentralManagerDelegate, AVAudioPlayerDelegate {
    package override init() { super.init() }
    @ObservationIgnored package var output: (@Sendable ([Float]) -> Void)?
    @ObservationIgnored package var interrupted: (@MainActor () -> Void)?
    @ObservationIgnored package var lostLink: (@MainActor () -> Void)?
    @ObservationIgnored package var awaitingReset = false
    @ObservationIgnored private var recovery = RecoveryWindow()
    package var selected = RadioProfile.mic2
    package var preview = false
    @ObservationIgnored package var readsBattery = false
    package private(set) var running = false
    package private(set) var playing = false
    package private(set) var message = "先在系统蓝牙设置中连接发射器。"
    package private(set) var snapshot = Capture.Snapshot()
    package private(set) var streaming = false
    package private(set) var slow = false
    package private(set) var seconds = 0
    package private(set) var reconnects = 0
    package private(set) var mtu = 0
    package private(set) var hasClip = false
    @ObservationIgnored private var clip: [Float] = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var permission: CBCentralManager?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var link: RadioLink?
    private var standby: RadioLink?
    package var holdingConnection: Bool { standby?.canStandBy == true }
    @ObservationIgnored private var pinned: String?
    @ObservationIgnored private var connectedAt: Double?
    @ObservationIgnored private var queried = false
    @ObservationIgnored private var deadline = 0.0
    @ObservationIgnored private var nextLookup = 0.0
    @ObservationIgnored private var opened = 0.0
    @ObservationIgnored private var failures = 0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    package nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {}

    package func start() {
        guard !running else { return }
        task?.cancel()
        clearPreview()
        snapshot = .init()
        seconds = 0
        mtu = 0
        running = true
        reconnects = 0
        failures = 0
        nextLookup = 0
        recovery.reset()
        awaitingReset = false
        deadline = now + 60
        message = "正在检查蓝牙权限…"
        permission = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func tick() {
        guard running else { return }
        let time = now
        if let limit = recovery.deadline, time > limit, connectedAt == nil {
            end("重连已超时，请手动开始收音。")
            return
        }
        guard !awaitingReset else { return }
        switch CBManager.authorization {
        case .notDetermined:
            if recovery.deadline != nil { end("蓝牙授权已改变。"); return }
            message = "请在系统提示中允许蓝牙访问。"
            deadline = time + 60
            return
        case .allowedAlways: break
        default:
            end("请在系统设置的隐私与安全性中允许蓝牙访问。")
            return
        }
        guard permission?.state == .poweredOn else {
            if let link {
                if let capture = link.sink.capture { snapshot = capture.poll() }
                retry("蓝牙已断开", at: time)
                return
            }
            connectedAt = nil
            if recovery.deadline == nil && time >= deadline { end("蓝牙未就绪，请打开蓝牙再试。") }
            return
        }

        if let link {
            guard let capture = link.sink.capture else { end("收音会话不可用。"); return }
            snapshot = capture.poll()
            if snapshot.failed { end("解码失败，已停止收音。"); return }
            if !link.isCurrent || link.sink.current == .closed { retry("连接已中断", at: time); return }
            guard link.sink.current == .open else {
                if time - opened >= 12 { retry("蓝牙串口打开超时", at: time) }
                return
            }
            if time - (snapshot.lastAudio ?? opened) > (snapshot.firstAudio == nil ? 12 : 5) {
                retry("没有收到有效音频，请退出占用麦克风的应用", at: time)
                return
            }
            mtu = link.mtu
            guard let first = snapshot.firstAudio, let last = snapshot.lastAudio else {
                message = "通道已打开，等待有效音频…"
                return
            }
            seconds = max(0, Int(last - first))
            if seconds >= 10 { failures = 0 }
            streaming = time - last <= 0.5
            if streaming { recovery.reset() }
            if readsBattery && streaming && seconds >= 1 && snapshot.stats.decoded >= 100 {
                link.refreshBattery(at: time)
            }
            slow = (snapshot.fps ?? 200) < 190
            if !streaming { message = "音频暂时中断，正在等候恢复…" }
            else if slow { message = "实际帧率偏低，请检查是否有通话或播放占用。" }
            else if snapshot.fps == nil { message = "正在收音，测量帧率…" }
            else { message = "正在收音 · 48 kHz 单声道" }
            return
        }

        guard time >= nextLookup || (recovery.deadline.map { time >= $0 - 0.75 } ?? false) else { return }
        nextLookup = time + 0.75
        if recovery.deadline == nil && time >= deadline { end("等待超时，请确认设备已连接并重试。"); return }
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let matches = paired.filter { device in
            guard let name = device.name, let id = device.addressString, !id.isEmpty,
                  MicModel.bluetoothCandidate(name) == selected.model else { return false }
            return device.isConnected() && recovery.accepts(id, pinned: pinned, at: connectedAt ?? time)
        }
        guard matches.count <= 1 else { end("有多支同型号设备在线，请只连接要测试的一支。"); return }
        guard let device = matches.first else {
            connectedAt = nil
            queried = false
            message = "请在系统蓝牙设置中连接选中的麦克风。"
            return
        }
        if connectedAt == nil {
            pinned = device.addressString
            connectedAt = time
        }
        // Let macOS settle its own profiles before sharing RFCOMM, especially on Mic 2.
        let elapsed = time - (connectedAt ?? time)
        if elapsed < (selected == .mic2 ? 3 : 0.75) {
            message = "正在等待系统蓝牙连接稳定…"
            return
        }
        let ports = RadioLink.ports(device)
        if ports.isEmpty {
            if !queried {
                queried = true
                _ = device.performSDPQuery(nil)
            }
            if elapsed >= 12 { end("未找到标准串口服务，请重新连接设备。") }
            else { message = "正在确认设备提供的音频通道…" }
            return
        }
        guard RadioProfile(model: selected.model, standardSerialPorts: ports, allowTrial: selected.experimental) == selected else {
            end("服务与型号不符或不唯一，未打开通道。")
            return
        }
        do {
            // Revalidate the device, serial profile and lease on every start.
            let reused = try standby?.resume(device:device, profile:selected, preview:preview, output:output) == true
            if reused {
                link = standby
                standby = nil
            } else {
                releaseConnection()
                link = try RadioLink(device: device, selected: selected, preview: preview, output: output)
            }
            opened = time
            snapshot = .init()
            seconds = 0
            mtu = 0
            message = reused ? "已复用蓝牙连接，等待音频…" : "正在打开蓝牙串口…"
        } catch RadioLink.LinkError.busy {
            retry("蓝牙串口忙", at: time)
        } catch {
            end("通道或解码器不可用，请重新连接后再试。")
        }
    }

    private func retry(_ reason: String, at time: Double) {
        let closed = link?.close() ?? true
        link = nil
        guard closed else { end("串口未确认关闭，请先重新连接蓝牙设备。"); return }
        streaming = false
        slow = false
        failures += 1
        if pinned != nil && (snapshot.firstAudio != nil || recovery.deadline != nil) {
            recovery.lost(at: time)
            lostLink?()
        }
        guard recovery.deadline != nil || failures <= 3 else { end(reason + "，已停止重试。"); return }
        reconnects += 1
        message = reason + "，将重试原设备。"
        connectedAt = nil
        queried = false
        nextLookup = time + min(3, Double(failures))
    }

    package func releaseConnection() {
        if !running { task?.cancel(); task = nil }
        standby?.close()
        standby = nil
        if !running { message = "已释放蓝牙通道。" }
    }

    package func stop(allowStandby: Bool = true) {
        guard running else { return }
        end("收音已停止。", keepPreview: preview, allowStandby: allowStandby)
    }

    private func end(_ reason: String, keepPreview: Bool = false, allowStandby: Bool = false) {
        let notify = running
        task?.cancel()
        task = nil
        let finished = link?.sink.detach()
        clip = finished?.finish(keepPreview:keepPreview) ?? []
        if let finished { snapshot = finished.poll() }
        var closed = true
        // A second Stop may arrive while Start is still validating a parked link.
        if allowStandby, let candidate = link ?? standby, candidate.canStandBy {
            standby = candidate
            task = Task { [weak self, weak candidate] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                    guard let self, !self.running, let candidate, self.standby === candidate else { return }
                    if !candidate.canStandBy || CBManager.authorization != .allowedAlways {
                        self.releaseConnection()
                        self.message = "蓝牙连接已断开。"
                        return
                    }
                }
            }
        } else {
            closed = link?.close() ?? true
            releaseConnection()
        }
        hasClip = !clip.isEmpty
        link = nil
        permission = nil
        connectedAt = nil
        queried = false
        recovery.reset()
        awaitingReset = false
        pinned = nil
        streaming = false
        slow = false
        running = false
        if notify { interrupted?() }
        message = !closed ? "串口未确认关闭，请先重新连接蓝牙设备。" :
            (holdingConnection ? "收音已停止，保留蓝牙通道，丢弃传入数据。" : reason)
    }

    package func clearPreview() {
        player?.stop()
        player = nil
        playing = false
        clip = []
        hasClip = false
    }

    package func clear() {
        clearPreview()
        end("先在系统蓝牙设置中连接发射器。")
        snapshot = .init()
        seconds = 0
        mtu = 0
        reconnects = 0
    }

    package func togglePlayback() {
        if playing {
            player?.stop()
            playing = false
            return
        }
        guard !running, hasClip else { return }
        do {
            let output = try AudioHardwareSystem.shared.defaultOutputDevice
            if let output, MicModel.bluetoothCandidate(try output.name) != nil {
                message = "请先将声音输出切换到耳机或扬声器。"
                return
            }
            let audio = try AVAudioPlayer(data: Self.wav(clip))
            audio.delegate = self
            player = audio
            playing = audio.play()
            if !playing { message = "无法播放，请检查声音输出设备。" }
        } catch { message = "无法播放，请检查声音输出设备。" }
    }

    package nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == id else { return }
            self.playing = false
            self.player = nil
        }
    }

    /// In memory only. Clamp samples before converting to signed 16-bit.
    static func wav(_ samples: [Float]) -> Data {
        var result = Data()
        func text(_ s: String) { result.append(contentsOf: s.utf8) }
        func word<T: FixedWidthInteger>(_ n: T) {
            withUnsafeBytes(of: n.littleEndian) { result.append(contentsOf: $0) }
        }
        let length = UInt32(samples.count * 2)
        text("RIFF"); word(length + 36); text("WAVEfmt "); word(UInt32(16))
        word(UInt16(1)); word(UInt16(1)); word(UInt32(48_000)); word(UInt32(96_000))
        word(UInt16(2)); word(UInt16(16)); text("data"); word(length)
        for x in samples { word(Int16(max(-1, min(1, x)) * 32767)) }
        return result
    }
}
