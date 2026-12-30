import MicDeskRadio
import SwiftUI
import MicDeskAudio
import MicDeskCore

struct LabView: View {
    @Bindable var lab: LabController

    private var level: Double {
        lab.streaming ? max(-60, min(0, 20 * log10(max(Double(lab.snapshot.level), 0.001)))) : -60
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 36)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("MicDesk").font(.title2.bold())
                    Text("蓝牙直连测试").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%02d:%02d:%02d", lab.seconds / 3600,
                            lab.seconds / 60 % 60, lab.seconds % 60))
                    .monospacedDigit().font(.title2.weight(.medium))
                    .accessibilityLabel("本次连接已收音 \(lab.seconds) 秒")
            }
            Picker("发射器", selection: $lab.selected) {
                ForEach(RadioProfile.allCases, id: \.self) { profile in
                    Text(profile.model.rawValue.replacingOccurrences(of: "DJI ", with: "")).tag(profile)
                }
            }
            .labelsHidden().pickerStyle(.segmented)
            .disabled(lab.running || lab.playing)
            .onChange(of: lab.selected) { lab.clear() }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Circle().fill(lab.slow ? Color.orange : (lab.streaming ? .green : .secondary))
                        .frame(width: 8, height: 8)
                    Text(lab.message).font(.callout)
                    Spacer(minLength: 4)
                    Text(level <= -60 ? "— dBFS" : String(format: "%.1f dBFS", level))
                        .monospacedDigit().font(.callout.weight(.medium))
                }
                HStack(spacing: 2) {
                    ForEach(0..<48, id: \.self) { i in
                        let active = Double(i) < (level + 60) * 0.8
                        let tint: Color = i >= 45 ? .red : (i >= 38 ? .orange : .green)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(active ? tint : Color.secondary.opacity(0.16))
                    }
                }
                .frame(height: 29)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("输入峰值")
                .accessibilityValue("\(Int(level)) 分贝")
                HStack {
                    Text("−60"); Spacer(); Text("−45"); Spacer(); Text("−30")
                    Spacer(); Text("−15"); Spacer(); Text("0")
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Divider()
                HStack {
                    metric("有效帧 / 秒", lab.snapshot.fps.map { String(format: "%.0f", $0) } ?? "—")
                    Spacer()
                    metric("跳号", String(lab.snapshot.stats.gaps))
                    Spacer()
                    metric("补帧", String(lab.snapshot.stats.concealed))
                    Spacer()
                    metric("中断", String(lab.snapshot.interruptions))
                    Spacer()
                    metric("重试", String(lab.reconnects))
                }
                DisclosureGroup("连接详情") {
                    let stats = lab.snapshot.stats
                    VStack(alignment: .leading, spacing: 5) {
                        Text("本段已解码 \(stats.decoded) 帧 · 目标 200 帧/秒 · MTU \(lab.mtu)")
                        Text("重复 \(stats.duplicates) · 拒绝 \(stats.rejected) 包 · 坏帧 \(stats.corrupt) · 解码重置 \(stats.resets)")
                        Text("丢弃 \(stats.skippedBytes) 字节 · 可计数缺帧 \(stats.missing)")
                    }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.callout).foregroundStyle(.secondary)
            }
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 6) {
                Toggle("停止后可试听最后 8 秒", isOn: $lab.preview)
                    .disabled(lab.running || lab.playing)
                    .onChange(of: lab.preview) { if !lab.preview { lab.clearPreview() } }
                Text("仅在内存中保留试听片段，切换设备或关闭窗口即清除。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if lab.holdingConnection && !lab.running {
                    Button("释放连接") { lab.releaseConnection() }
                        .help("释放通道后，Mic Mini 可能与 Mac 断开连接。")
                }
                if lab.hasClip {
                    Button(lab.playing ? "停止播放" : "试听", systemImage: lab.playing ? "stop.fill" : "play.fill") {
                        lab.togglePlayback()
                    }
                    Button("清除") { lab.clearPreview() }
                }
                Spacer()
                Button(lab.running ? "停止收音" : "开始收音", systemImage: lab.running ? "stop.fill" : "mic.fill") {
                    if lab.running { lab.stop() } else { lab.start() }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(lab.playing)
            }
        }
        .padding(24).frame(width: 500)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium).monospacedDigit())
        }
    }
}
