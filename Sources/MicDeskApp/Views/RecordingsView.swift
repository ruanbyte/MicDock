import SwiftUI

struct RecordingsView: View {
    let desk: DeskController
    private var shelf: RecordingShelf { desk.shelf }
    private var zh: Bool { desk.zh }
    @State private var trashTarget: Take?
    @State private var renameTarget: Take?
    @State private var newName = ""
    @State private var query = ""
    @State private var folderAvailable = false
    @State private var source = Take.Source.all

    private var matches: [Take] { shelf.items.filter { $0.matches(query, source: source) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(zh ? "录音库" : "Recordings").font(.title.bold())
                Spacer()
                if shelf.busy { ProgressView().controlSize(.small) }
                Button(zh ? "录音文件夹" : "Recordings folder", systemImage: "folder") {
                    if !NSWorkspace.shared.open(desk.recordingsDirectory) {
                        shelf.failure = CocoaError(.fileReadNoSuchFile)
                    }
                }.disabled(!folderAvailable)
                    .task(id: shelf.items.first?.url) {
                        folderAvailable = FileManager.default.fileExists(atPath: desk.recordingsDirectory.path)
                    }
                Button(zh ? "修复录音…" : "Recover…", systemImage: "waveform.badge.plus") { shelf.recover(zh: zh) }
                    .disabled(shelf.busy || desk.recording || desk.startingFile || desk.pendingSegment)
                    .help(zh ? "修复意外中断的 MicDock WAV 文件" : "Repair an interrupted MicDock WAV file")
            }
            if desk.active {
                HStack {
                    if desk.live {
                        RouteToggle(desk: desk, compact: true).frame(maxWidth: 340)
                    } else {
                        Label(zh ? "模拟音频" : "Demo audio", systemImage: "waveform")
                    }
                    Spacer(minLength: 24)
                    AudioControls(desk: desk, compact: true).frame(maxWidth: 320)
                }
                if !desk.canPlayRecording && !shelf.busy && !shelf.items.isEmpty {
                    Text(zh ? "停止录音后即可播放。" : "Stop recording to play a clip.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let message = shelf.errorText(zh: zh) {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(zh ? "关闭" : "Dismiss") { shelf.failure = nil }
                }
            }
            if shelf.items.isEmpty {
                empty
            } else {
                filters
                library(matches)
                if let current = shelf.items.first(where: { $0.url == shelf.playing }) {
                    PlaybackBar(shelf: shelf, take: current, zh: zh)
                        .id(current.url)
                }
            }
        }
        .padding(24)
        .task {
            while !Task.isCancelled {
                await shelf.refreshFiles()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onDisappear { shelf.silence() }
        .alert(zh ? "将录音移到废纸篓？" : "Move recording to Trash?",
               isPresented: Binding(get: { trashTarget != nil }, set: { if !$0 { trashTarget = nil } }),
               presenting: trashTarget) { take in
            Button(zh ? "移到废纸篓" : "Move to Trash", role: .destructive) {
                shelf.trash(take, in: desk.recordingsDirectory)
            }
            Button(zh ? "取消" : "Cancel", role: .cancel) {}
        } message: { take in
            Text(zh ? "文件「\(take.url.lastPathComponent)」也会从录音库移除，可从废纸篓恢复文件。"
                    : "“\(take.url.lastPathComponent)” will also leave the library. You can restore the file from the Trash.")
        }
        .sheet(item: $renameTarget) { take in
            VStack(alignment: .leading, spacing: 18) {
                Text(zh ? "重命名录音" : "Rename recording").font(.headline)
                TextField(zh ? "录音名称" : "Recording name", text: $newName)
                HStack {
                    Spacer()
                    Button(zh ? "取消" : "Cancel") { renameTarget = nil }.keyboardShortcut(.cancelAction)
                    Button(zh ? "存储" : "Save") {
                        shelf.rename(take, to: newName)
                        renameTarget = nil
                    }.keyboardShortcut(.defaultAction)
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(22).frame(width: 380)
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(desk.recording ? (zh ? "正在录音" : "Recording in progress") :
                    (zh ? "还没有录音" : "No recordings yet"), systemImage: "waveform")
        } description: {
            if desk.startingFile || desk.pendingSegment {
                Text(desk.detail)
            } else if desk.recording {
                Text(zh ? "结束录音后，文件会显示在这里。" : "Finish recording to see your file here.")
            } else {
                Text(zh ? "点「录音」即可开始，停止后 WAV 文件会自动保存到「音乐」里的 \(desk.recordingsDirectory.lastPathComponent) 文件夹。"
                        : "Click Record. When you stop, your WAV file is saved automatically in Music/\(desk.recordingsDirectory.lastPathComponent).")
            }
        } actions: {
            if !desk.active {
                Button(zh ? "前往录音" : "Go to recorder") {
                    desk.select(.device(desk.model))
                }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var filters: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(zh ? "搜索文件名或设备" : "Search by name or device", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(zh ? "清空搜索" : "Clear search")
                }
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Picker(zh ? "来源" : "Source", selection: $source) {
                Text(zh ? "全部" : "All").tag(Take.Source.all)
                Text(zh ? "麦克风" : "Mic").tag(Take.Source.microphone)
                Text(zh ? "模拟" : "Demo").tag(Take.Source.demo)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        }
    }

    @ViewBuilder private func library(_ results: [Take]) -> some View {
        if results.isEmpty {
            ContentUnavailableView {
                Label(zh ? "没有匹配的录音" : "No matching recordings", systemImage: "magnifyingglass")
            } actions: {
                Button(zh ? "显示全部录音" : "Show all recordings") { query = ""; source = .all }
            }
        } else {
            List(results) { take in
                row(take).padding(.vertical, 8).contextMenu { actions(take) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            HStack {
                Text(zh ? "共 \(results.count) 条" : "\(results.count) \(results.count == 1 ? "recording" : "recordings")")
                Spacer()
                Text(zh ? "仅列出最近 50 条。移出列表会保留原文件。" :
                        "Last 50 recordings. Removing an entry keeps the file.")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ take: Take) -> some View {
        let current = shelf.playing == take.url
        let playing = current && !shelf.paused
        return HStack(spacing: 14) {
            Button { shelf.play(take) } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 29)).foregroundStyle(.tint)
            }.buttonStyle(.plain)
                .disabled(!desk.canPlayRecording)
                .accessibilityLabel((playing ? (zh ? "暂停 " : "Pause ") : (zh ? "播放 " : "Play ")) + take.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(take.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(current ? Color.accentColor : .primary)
                    .help(take.url.path)
                HStack(spacing: 8) {
                    if let model = take.model { Text(model.displayName) }
                    if take.demo { Text(zh ? "模拟" : "Demo") }
                    Text("WAV · 48 kHz · 24-bit")
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(Take.clock(take.duration)).font(.callout.monospacedDigit())
            Button { reveal(take) } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless).help(zh ? "在访达中显示" : "Show in Finder")
                .accessibilityLabel(zh ? "在访达中显示" : "Show in Finder")
            Menu { actions(take) } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(zh ? "录音操作" : "Recording actions")
        }.disabled(shelf.busy)
    }

    private func reveal(_ take: Take) {
        NSWorkspace.shared.activateFileViewerSelecting([take.url])
    }

    @ViewBuilder private func actions(_ take: Take) -> some View {
        Group {
            Button(zh ? "重命名…" : "Rename…") { newName = take.title; renameTarget = take }
            Button(zh ? "导出副本…" : "Export copy…") {
                if let url = RecordingShelf.destination(name: take.title + (zh ? " 副本.wav" : " copy.wav"),
                                                        title: zh ? "导出副本" : "Export Copy") {
                    shelf.export(take, to: url)
                }
            }
            Button(zh ? "在访达中显示" : "Show in Finder") { reveal(take) }
            Divider()
            Button(zh ? "移出列表" : "Remove from list") { shelf.forget(take) }
            if take.managed {
                Button(zh ? "移到废纸篓…" : "Move to Trash…", role: .destructive) { trashTarget = take }
            }
        }.disabled(shelf.busy)
    }
}

private struct PlaybackBar: View {
    let shelf: RecordingShelf
    let take: Take
    let zh: Bool
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 8) {
            Divider()
            HStack(spacing: 14) {
                Button { shelf.seek(to: shelf.position - 10) } label: { Image(systemName: "gobackward.10") }
                    .accessibilityLabel(zh ? "后退 10 秒" : "Back 10 seconds")
                Button { shelf.play(take) } label: {
                    Image(systemName: shelf.paused ? "play.fill" : "pause.fill")
                        .font(.title3).frame(width: 20)
                }.accessibilityLabel(shelf.paused ? (zh ? "继续播放" : "Resume") : (zh ? "暂停" : "Pause"))
                Button { shelf.seek(to: shelf.position + 10) } label: { Image(systemName: "goforward.10") }
                    .accessibilityLabel(zh ? "前进 10 秒" : "Forward 10 seconds")
                Text(take.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { shelf.silence() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel(zh ? "停止播放" : "Stop playback")
            }.buttonStyle(.plain).padding(.top, 4)
            HStack {
                Text(Take.clock(scrub ?? shelf.position))
                Slider(value: Binding(get: { scrub ?? shelf.position }, set: {
                    if scrub != nil { scrub = $0 } else { shelf.seek(to: $0) }
                }), in: 0...shelf.length, onEditingChanged: { editing in
                    if editing { scrub = shelf.position }
                    else if let target = scrub { shelf.seek(to: target); scrub = nil }
                })
                .accessibilityLabel(zh ? "播放进度" : "Playback position")
                .accessibilityValue(Take.clock(scrub ?? shelf.position))
                Text(Take.clock(shelf.length))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}
