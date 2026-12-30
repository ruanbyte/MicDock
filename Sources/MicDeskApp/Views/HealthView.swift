import Charts
import SwiftUI

struct HealthView: View {
    let history: HealthHistory
    let zh: Bool
    @State private var rows: [HealthPoint] = []
    @State private var readFailed = false
    @State private var minutes = 60
    @State private var memory = false

    var body: some View {
        let cutoff = Date.now.addingTimeInterval(-Double(minutes * 60))
        let visible = rows.prefix { $0.date >= cutoff }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(zh ? "运行统计" : "Performance").font(.title.bold())
                Spacer()
                Picker("", selection: $minutes) {
                    Text(zh ? "1 小时" : "1 hour").tag(60)
                    Text(zh ? "24 小时" : "24 hours").tag(1440)
                    Text(zh ? "7 天" : "7 days").tag(HealthStore.minutes)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack(spacing: 26) {
                metric("CPU", format(history.latest?.cpu, "%"))
                metric(zh ? "内存" : "Memory", format(history.latest?.memory, " MiB"))
                metric(zh ? "缺帧" : "Missing", String(visible.reduce(0) { $0 + $1.counters.missing }))
                metric(zh ? "应用丢帧" : "Dropped", String(visible.reduce(0) { $0 + $1.counters.dropped }))
                metric(zh ? "断线" : "Disconnects", String(visible.reduce(0) { $0 + $1.counters.disconnects }))
                Spacer()
                Picker("", selection: $memory) {
                    Text("CPU").tag(false)
                    Text(zh ? "内存" : "Memory").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if history.writeFailed || readFailed {
                Label(zh ? "无法读写本机运行统计。" : "Couldn’t access local history.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if visible.isEmpty {
                ContentUnavailableView(zh ? "等待首次采样" : "Collecting the first sample", systemImage: "chart.xyaxis.line",
                    description: Text(zh ? "每分钟采样一次，首次采样后显示趋势。" : "The first update appears after a minute."))
            } else {
                Chart(buckets(visible)) { point in
                    BarMark(x: .value(zh ? "时间" : "Time", point.time),
                            y: .value(memory ? "MiB" : "CPU %", point.mean))
                        .foregroundStyle(Color.accentColor)
                }
                .chartXScale(domain: cutoff...Date.now)
                .frame(height: 100)
                Table(Array(visible)) {
                    TableColumn(zh ? "时间" : "Time") { row in
                        Text(row.date, format: .dateTime.month(.twoDigits).day().hour().minute())
                    }.width(min: 100, ideal: 122)
                    TableColumn("CPU") { row in Text(format(row.cpu, "%")) }
                    TableColumn("MiB") { row in Text(format(row.memory)) }
                    TableColumn(zh ? "音频帧" : "Frames") { row in Text(String(row.counters.frames)) }
                    TableColumn(zh ? "已发送" : "Sent") { row in Text(String(row.counters.sent)) }
                    TableColumn(zh ? "缺帧" : "Missing") { row in Text(String(row.counters.missing)) }
                    TableColumn(zh ? "丢帧" : "Dropped") { row in Text(String(row.counters.dropped)) }
                    TableColumn(zh ? "断线" : "Lost links") { row in Text(String(row.counters.disconnects)) }
                    TableColumn(zh ? "间隔 ms" : "Gap ms") { row in Text(format(row.counters.gap)) }
                    TableColumn(zh ? "排队 ms" : "Wait ms") { row in Text(format(row.counters.queue)) }
                }.monospacedDigit()
            }
            Text(zh ? "CPU 按单核计算，内存为进程实际占用。每分钟记录增量，间隔和排队为会话峰值。仅展示本机近 7 天的统计，不保存音频。"
                 : "CPU uses one core as 100%. Counts are per interval. Gap and wait are session peaks. Shows 7 days of local data. No audio saved.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)
        .task {
            do {
                let loaded = try await history.store.read()
                guard !Task.isCancelled else { return }
                rows = loaded
                readFailed = false
            } catch { readFailed = true }
        }
        .onChange(of: history.latest?.date) {
            guard let point = history.latest, point.cpu != nil else { return }
            rows.removeAll { $0.id == point.id || $0.id <= point.id - HealthStore.minutes }
            rows.insert(point, at: 0)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }

    private func format(_ value: Double?, _ unit: String = "") -> String {
        guard let value else { return "—" }
        return String(format: "%.1f", value) + unit
    }

    private struct Bucket: Identifiable {
        let id: Int
        let mean: Double
        let time: Date
    }

    private func buckets(_ points: ArraySlice<HealthPoint>) -> [Bucket] {
        let width = minutes == 60 ? 1 : (minutes == 1440 ? 15 : 60)
        let groups = Dictionary(grouping: points) { $0.id / width }
        return groups.keys.sorted().compactMap { key in
            guard let group = groups[key] else { return nil }
            let values = group.compactMap { memory ? $0.memory : $0.cpu }
            guard !values.isEmpty else { return nil }
            return Bucket(id: key, mean: values.reduce(0,+) / Double(values.count),
                          time: group[group.count / 2].date)
        }
    }
}
