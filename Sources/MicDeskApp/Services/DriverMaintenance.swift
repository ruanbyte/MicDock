import AppKit
import CoreAudio
import MicDeskRoute
import Observation
import Security

/// The installed bundle and the device currently loaded in Core Audio can
/// disagree until the next restart. Only the live device is usable for audio.
struct DriverSnapshot: Equatable, Sendable {
    struct Release: Equatable, Sendable {
        let version: String
        let build: UInt32
        init?(_ version: String?, _ build: String?) {
            guard let version, let build, let number = UInt32(build), number > 0 else { return nil }
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, parts.allSatisfy({ UInt32($0) != nil }) else { return nil }
            self.version = version
            self.build = number
        }
    }
    enum Disk: Equatable { case absent, installed(Release), damaged(Release), unknown }
    enum Status { case missing, ready, upgrade, restart, removed, damaged, newer, unknown }
    enum Operation: String, Identifiable {
        case install = "MicDock-Input.pkg"
        case restore = "MicDock-Restore-Input.pkg"
        case remove = "MicDock-Remove-Input.pkg"
        var id: String { rawValue }
    }

    var disk: Disk
    var included: Release?
    var live: Bool
    var liveName: String?
    var defaultInput: Bool?
    var inUse: Bool

    var release: Release? {
        switch disk {
        case .installed(let version), .damaged(let version): version
        default: nil
        }
    }

    var status: Status {
        switch disk {
        case .unknown: return .unknown
        case .absent: return live ? .removed : .missing
        case .installed(let release), .damaged(let release):
            if let included {
                if release.build > included.build { return .newer }
                if release.build == included.build && release.version != included.version { return .unknown }
                if release.build < included.build { return .upgrade }
            }
            if case .damaged = disk { return .damaged }
            return live && liveName == "MicDock" ? .ready : .restart
        }
    }

    func permits(_ operation: Operation) -> Bool {
        guard included != nil, !inUse, status != .unknown else { return false }
        switch operation {
        case .install: return status != .newer
        case .restore: return release != nil && status != .newer
        case .remove: return release != nil && defaultInput == false
        }
    }

    static func validSignature(_ location: URL, metadataOnly: Bool = false) -> Bool {
        var code: SecStaticCode?
        let validation = metadataOnly ? kSecCSBasicValidateOnly : kSecCSCheckAllArchitectures | kSecCSStrictValidate
        let flags = SecCSFlags(rawValue: validation | SecCSFlags.noNetworkAccess.rawValue)
        guard SecStaticCodeCreateWithPath(location as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }

    static func installed(at location: URL) -> Disk {
        var node = stat()
        guard lstat(location.path, &node) == 0 else { return errno == ENOENT ? .absent : .unknown }
        let plist = location.appending(path: "Contents/Info.plist")
        guard node.st_mode & S_IFMT == S_IFDIR, plist.resolvingSymlinksInPath().path == plist.path,
              let bytes = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "local.micdesk.input.driver",
              info["CFBundleExecutable"] as? String == "MicDeskInput",
              let release = Release(info["CFBundleShortVersionString"] as? String, info["CFBundleVersion"] as? String)
        else { return .unknown }
        if validSignature(location) { return .installed(release) }
        return validSignature(location, metadataOnly: true) ? .damaged(release) : .unknown
    }

    static func inspect() -> Self {
        let info = Bundle.main.infoDictionary
        let uid = try? AudioHardwareSystem.shared.defaultInputDevice?.uid
        return Self(disk: installed(at: URL(filePath: "/Library/Audio/Plug-Ins/HAL/MicDeskInput.driver")),
                    included: Release(info?["MicDockDriverVersion"] as? String, info?["MicDockDriverBuild"] as? String),
                    live: SystemInput.isInstalled, liveName: DiagnosticCheck.virtualInputName(),
                    defaultInput: uid.map { $0 == VirtualInput.uid }, inUse: SystemInput.isInUse)
    }

    /// Only hand a resource sealed in this build to Apple's Installer.
    static func package(_ operation: Operation, bundle: Bundle = .main) -> URL? {
        guard let resources = bundle.resourceURL else { return nil }
        let url = resources.appending(path: "Installers").appending(path: operation.rawValue)
        guard url.resolvingSymlinksInPath().path == url.path,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              validSignature(bundle.bundleURL) else { return nil }
        return url
    }
}

@MainActor @Observable
final class DriverMaintenance {
    private(set) var snapshot: DriverSnapshot?
    private(set) var opening = false
    enum Failure { case busy, changed, unavailable }
    var failure: Failure?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    private let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                             kAudioHardwarePropertyServiceRestarted]

    func start() {
        guard listener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        listener = block
        for selector in selectors {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
        refresh()
    }

    func stop() {
        pending?.cancel()
        guard let listener else { return }
        for selector in selectors {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        self.listener = nil
    }

    func refresh() {
        pending?.cancel()
        pending = Task { [weak self] in
            let value = await Task.detached(priority: .utility) { DriverSnapshot.inspect() }.value
            guard !Task.isCancelled, self?.snapshot != value else { return }
            self?.snapshot = value
        }
    }

    func open(_ operation: DriverSnapshot.Operation, expected: DriverSnapshot,
              busy: @MainActor () -> Bool,
              prepare: @escaping @Sendable (DriverSnapshot.Operation) -> (DriverSnapshot, URL?) = { action in
                  let installer = DriverSnapshot.package(action)
                  return (DriverSnapshot.inspect(), installer)
              },
              launch: @MainActor (URL) async throws -> Void = { package in
                  let installer = URL(filePath: "/System/Library/CoreServices/Installer.app")
                  _ = try await NSWorkspace.shared.open([package], withApplicationAt: installer, configuration: .init())
              },
              quit: @MainActor () -> Void = { NSApp.terminate(nil) }) async {
        guard !opening else { return }
        guard !busy() else { failure = .busy; return }
        opening = true
        failure = nil
        defer { opening = false }
        pending?.cancel()
        let (current, url) = await Task.detached(priority: .userInitiated) { prepare(operation) }.value
        snapshot = current
        guard !busy(), !current.inUse else { failure = .busy; return }
        guard current.disk == expected.disk, current.permits(operation) else { failure = .changed; return }
        guard !Task.isCancelled, let url else { failure = .unavailable; return }
        do { try await launch(url) }
        catch { failure = .unavailable; return }
        guard !busy() else { failure = .busy; return }
        quit()
    }
}
