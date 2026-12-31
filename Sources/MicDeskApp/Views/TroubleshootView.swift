import SwiftUI

struct TroubleshootView: View {
    let desk: DeskController
    let showPerformance: () -> Void
    let showButtons: () -> Void
    @Environment(\.openSettings) private var settings
    @State private var result: DiagnosticCheck?
    @State private var revision = 0
    @State private var checking = false
    @State private var failedToOpen = false

    var body: some View {
        DiagnosticReportView(result: result, checking: checking, zh: desk.zh,
                             recheck: { revision += 1 }, showPerformance: showPerformance) { action in
            switch action {
            case .driver:
                desk.preferencesTab = .maintenance
                settings()
            case .input: desk.select(.device(desk.model))
            case .buttons: showButtons()
            case .settings(.accessibility):
                Task { failedToOpen = !(await desk.requestPermission(.accessibility)) }
            case .settings(let settings): failedToOpen = !settings.open()
            }
        }
        .task(id: revision) {
            checking = true
            if let report = await DiagnosticCheck.read(desk), !Task.isCancelled {
                result = report
                checking = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !checking { revision += 1 }
        }
        .alert(desk.zh ? "无法打开系统设置" : "Couldn’t open System Settings", isPresented: $failedToOpen) {
            Button(desk.zh ? "好" : "OK") {}
        }
    }
}

struct DiagnosticReportView: View {
    let result: DiagnosticCheck?
    let checking: Bool
    let zh: Bool
    let recheck: () -> Void
    let showPerformance: () -> Void
    let perform: (DiagnosticCheck.Action) -> Void

    private func summary(_ problems: Int) -> String {
        if checking || result == nil { return zh ? "正在检查…" : "Checking…" }
        if problems == 0 { return zh ? "检查完成" : "Check complete" }
        if zh { return "\(problems) 项需要处理" }
        return problems == 1 ? "1 item needs attention" : "\(problems) items need attention"
    }

    var body: some View {
        let rows = result?.rows(zh) ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(summary(rows.filter { $0.state == .attention }.count))
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if checking { ProgressView().controlSize(.small) }
                    Button(action: recheck) {
                        Label(zh ? "重新检查" : "Check again", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(checking)
                }
                .padding(.bottom, 12)
                ForEach(rows) { row in
                    Divider()
                    HStack(spacing: 12) {
                        HStack(spacing: 10) {
                            status(row.state).font(.system(size: 15, weight: .medium)).frame(width: 20)
                            Text(row.title).fontWeight(.medium)
                                .frame(width: 122, alignment: .leading)
                            Text(row.detail).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                        if let action = row.action {
                            Button(label(action)) { perform(action) }
                                .accessibilityLabel(row.title + ", " + label(action))
                                .disabled(checking)
                        }
                    }
                    .padding(.vertical, 11)
                    .frame(minHeight: 48)
                }
                Divider()
                HStack {
                    Text(zh ? "检查不会开启麦克风或更改设置。" : "Checks never turn on your mic or change settings.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: showPerformance) {
                        Label(zh ? "运行统计" : "Performance", systemImage: "chart.xyaxis.line")
                    }.buttonStyle(.link)
                }.padding(.top, 16)
            }
            .frame(maxWidth: 690)
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private func label(_ action: DiagnosticCheck.Action) -> String {
        switch action {
        case .driver: zh ? "驱动设置" : "Driver Settings"
        case .input: zh ? "收音台" : "Input"
        case .buttons: zh ? "按键设置" : "Buttons"
        case .settings(let settings): settings.label(zh)
        }
    }

    @ViewBuilder private func status(_ state: DiagnosticCheck.Row.State) -> some View {
        switch state {
        case .verified: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityLabel(zh ? "已确认" : "Verified")
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
                .accessibilityLabel(zh ? "提示" : "Note")
        case .attention: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .accessibilityLabel(zh ? "请检查" : "Needs attention")
        }
    }
}
