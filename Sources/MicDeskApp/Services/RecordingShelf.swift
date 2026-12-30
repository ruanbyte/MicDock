import AppKit
import AVFoundation
import MicDeskCore
import MicDeskRecorder
import Observation
import UniformTypeIdentifiers

struct Take: Codable, Identifiable, Equatable, Sendable {
    var id: URL { url }
    var url: URL
    let duration: Double
    let model: MicModel?
    let demo: Bool
    var title: String { url.deletingPathExtension().lastPathComponent }

    // Older entries have no stamp and keep their original list-only removal.
    var savedFile: SavedFile?
    var managed: Bool { savedFile != nil }

    enum Source { case all, microphone, demo }

    func matches(_ query: String, source: Source) -> Bool {
        switch source {
        case .microphone where demo || model == nil: return false
        case .demo where !demo: return false
        default: break
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || url.lastPathComponent.localizedStandardContains(term)
            || model?.rawValue.localizedStandardContains(term) == true
    }

    static func clock(_ seconds: Double) -> String {
        let n = Int(max(0, min(seconds.isFinite ? seconds : 0, 359_999)))
        return String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
    }
}

/// Identify the file we finished, not just the name it used to occupy.
struct SavedFile: Codable, Equatable, Sendable {
    let volume: Int32
    let inode: UInt64
    let created: Int
    let modified: Int
    let size: Int64

    init?(_ url: URL, in directory: URL) {
        guard url.isFileURL, directory.isFileURL, url.pathExtension.lowercased() == "wav",
              url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else { return nil }
        var folder = stat(), file = stat()
        guard lstat(directory.path, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR,
              lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1 else { return nil }
        volume = file.st_dev
        inode = file.st_ino
        created = file.st_birthtimespec.tv_sec * 1_000_000_000 + file.st_birthtimespec.tv_nsec
        modified = file.st_mtimespec.tv_sec * 1_000_000_000 + file.st_mtimespec.tv_nsec
        size = file.st_size
    }
}

@MainActor protocol TakePlayer: AnyObject {
    var delegate: (any AVAudioPlayerDelegate)? { get set }
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    func play() -> Bool
    func pause()
    func stop()
}

extension AVAudioPlayer: TakePlayer {}

/// Removing an entry never deletes audio. Trashing a managed take is a separate action.
@MainActor @Observable
final class RecordingShelf: NSObject, AVAudioPlayerDelegate {
    private static let storageKey = "micdesk.localTakes.v1"
    private(set) var items: [Take]
    private(set) var playing: URL?
    private(set) var paused = false
    private(set) var position = 0.0
    private(set) var length = 0.0
    private(set) var busy = false
    var failure: Error?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var player: (any TakePlayer)?
    @ObservationIgnored private var progress: Task<Void, Never>?
    @ObservationIgnored private let load: (URL) throws -> any TakePlayer

    init(defaults: UserDefaults = .standard,
         load: @escaping (URL) throws -> any TakePlayer = { try AVAudioPlayer(contentsOf: $0) }) {
        self.load = load
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode([Take].self, from: data) {
            var seen = Set<URL>()
            items = Array(stored.filter {
                $0.url.isFileURL && $0.url.pathExtension.lowercased() == "wav" && seen.insert($0.url).inserted
            }.prefix(50))
        } else { items = [] }
        super.init()
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.storageKey) }
    }

    func remember(_ take: Take, replacing url: URL? = nil) {
        items.removeAll { $0.url == take.url || $0.url == url }
        items.insert(take, at: 0)
        items = Array(items.prefix(50))
        saveIndex()
    }

    func rememberRecording(_ take: Take, in directory: URL) {
        var saved = take
        saved.savedFile = SavedFile(saved.url, in: directory)
        remember(saved)
    }

    private enum LibraryFailure: Error { case fileChanged, cannotTrash }

    func trash(_ take: Take, in directory: URL, move: @escaping @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) {
        guard !busy, items.contains(take), let expected = take.savedFile else { return }
        if playing == take.url { silence() }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    guard SavedFile(take.url, in: directory) == expected else { throw LibraryFailure.fileChanged }
                    try move(take.url)
                }.value
                if items.contains(take) { forget(take) }
            } catch { failure = (error as? LibraryFailure) ?? .cannotTrash }
        }
    }

    // A disconnected volume or denied access doesn't mean the user deleted a take.
    private nonisolated static func missing(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) != 0, errno == ENOENT else { return false }
        return stat(url.deletingLastPathComponent().path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    func refreshFiles() async {
        guard !busy, !items.isEmpty else { return }
        let snapshot = items
        let missing = await Task.detached(priority: .utility) {
            snapshot.filter { Self.missing($0.url) }
        }.value
        guard !Task.isCancelled, !busy, !missing.isEmpty else { return }
        // A save or rename may have finished while the file checks were running.
        let removed = items.filter { missing.contains($0) }
        guard !removed.isEmpty else { return }
        if removed.contains(where: { $0.url == playing }) { silence() }
        items.removeAll { removed.contains($0) }
        saveIndex()
    }

    func forget(_ take: Take) {
        if playing == take.url { silence() }
        items.removeAll { $0.id == take.id }
        saveIndex()
    }

    func silence() {
        progress?.cancel()
        progress = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        playing = nil
        paused = false
        length = 0
        position = 0
    }

    // A paused take retains its position until stopped or another file is opened.
    func play(_ take: Take) {
        guard !busy else { return }
        failure = nil
        if playing == take.url, let player, !paused {
            progress?.cancel()
            player.pause()
            position = player.currentTime
            paused = true
            return
        }
        do {
            if playing != take.url {
                silence()
                let audio = try load(take.url)
                guard audio.duration.isFinite, audio.duration > 0 else { throw WAVRecorder.Failure.invalidFormat }
                audio.delegate = self
                player = audio
                playing = take.url
                length = audio.duration
            }
            guard let player, player.play() else { throw WAVRecorder.Failure.invalidFormat }
            paused = false
            progress = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    guard let self, !self.paused, let current = self.player else { return }
                    self.position = current.currentTime
                }
            }
        } catch {
            silence()
            failure = error
        }
    }

    func seek(to value: Double) {
        guard let player, value.isFinite else { return }
        // Starting a paused player at EOF can fail without a finish callback.
        let target = min(max(0, length - 1 / 48_000), max(0, value))
        player.currentTime = target
        position = target
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == id else { return }
            self.silence()
            if !flag { self.failure = WAVRecorder.Failure.invalidFormat }
        }
    }

    static func destination(name: String, title: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = name
        panel.title = title
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    func rename(_ take: Take, to name: String) {
        edit(replacing: take.url) {
            if let expected = take.savedFile, SavedFile(take.url, in: take.url.deletingLastPathComponent()) != expected {
                throw LibraryFailure.fileChanged
            }
            var renamed = take
            renamed.url = try WAVRecorder.rename(take.url, to: name)
            return renamed
        }
    }

    func export(_ take: Take, to url: URL) {
        edit {
            try WAVRecorder.export(take.url, to: url)
            return nil
        }
    }

    func recover(zh: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav]
        panel.allowsMultipleSelection = false
        panel.message = zh ? "选择异常中断的 MicDock WAV 文件。修复会更新所选文件的音频长度。"
                           : "Choose an interrupted MicDock WAV. Recovery updates the selected file in place."
        panel.prompt = zh ? "修复" : "Recover"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let previous = items.first { $0.url == url }
        edit {
            try WAVRecorder.recover(url)
            let file = try AVAudioFile(forReading: url)
            return Take(url: url, duration: Double(file.length) / file.fileFormat.sampleRate,
                        model: previous?.model, demo: previous?.demo ?? false)
        }
    }

    private func edit(replacing url: URL? = nil, _ operation: @escaping @Sendable () throws -> Take?) {
        guard !busy else { return }
        silence()
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated, operation: operation).value
                if let result { remember(result, replacing: url) }
            } catch { failure = error }
        }
    }

    func errorText(zh: Bool) -> String? {
        guard let failure else { return nil }
        if let issue = failure as? LibraryFailure {
            switch issue {
            case .fileChanged: return zh ? "原文件已移动或变更。请在访达中核对。" : "The file moved or changed. Check it in Finder."
            case .cannotTrash: return zh ? "无法移到废纸篓，请检查文件权限。" : "Couldn’t move the recording to the Trash. Check file permissions."
            }
        }
        guard zh else { return failure.localizedDescription }
        switch failure as? WAVRecorder.Failure {
        case .alreadyExists: return "文件已存在，请换个名字。"
        case .busy: return "录音还在使用，请稍后再试。"
        case .invalidName: return "请使用有效的 WAV 文件名。"
        case .incomplete: return "请先修复中断的录音。"
        case .invalidFormat: return "无法读取此文件，请选择 MicDock 创建的 WAV 录音。"
        default: return "文件操作失败，请检查文件位置、使用权限及可用空间。"
        }
    }
}
