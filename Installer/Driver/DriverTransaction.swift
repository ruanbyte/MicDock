import Darwin
import Foundation
import Security

/// The installed bundle keeps its original path and identifiers. The HAL name
/// comes from the binary. No driver code runs in the installer.
struct DriverTransaction {
    enum Operation: String { case install, remove, restore }
    enum Failure: Error {
        case unsafePath, unexpectedContents, invalidSignature, wrongDriver
        case downgrade, signerChanged, noBackup, alreadyRunning, readback
    }

    let library: URL
    let owner: uid_t

    private let files = ["Contents/Info.plist", "Contents/MacOS/MicDeskInput",
                         "Contents/Resources/LICENSE", "Contents/_CodeSignature/CodeResources"]
    private let directories = ["", "Contents", "Contents/MacOS", "Contents/Resources", "Contents/_CodeSignature"]
    private var plugins: URL { library.appendingPathComponent("Audio/Plug-Ins") }
    private var hal: URL { plugins.appendingPathComponent("HAL") }
    private var current: URL { hal.appendingPathComponent("MicDeskInput.driver") }
    private var vault: URL { plugins.appendingPathComponent(".micdock-maintenance") }
    private var previous: URL { vault.appendingPathComponent("Previous.driver") }

    // Never use fileExists: a dangling symlink is not an absent destination.
    private func info(_ path: URL) throws -> stat? {
        var result = stat()
        if lstat(path.path, &result) == 0 { return result }
        if errno == ENOENT { return nil }
        throw Failure.unsafePath
    }

    private func require(_ path: URL, directory: Bool, privateFolder: Bool = false) throws {
        guard let node = try info(path),
              node.st_uid == owner, node.st_mode & 0o022 == 0,
              node.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              directory || node.st_nlink == 1,
              !privateFolder || node.st_mode & 0o7777 == 0o700 else { throw Failure.unsafePath }
    }

    private struct Record: Equatable {
        let version: [UInt32]
        let build: UInt32
        let cdHash: Data
        let team: String?
    }

    private func inspect(_ path: URL, damaged: Bool = false) throws -> Record {
        // Exact allowlist, including invisible entries. No arbitrary recursive
        // removal, symlink traversal or execution of an installed executable.
        for dir in directories {
            let location = dir.isEmpty ? path : path.appendingPathComponent(dir)
            if damaged, ["Contents/Resources", "Contents/_CodeSignature"].contains(dir), try info(location) == nil {
                continue
            }
            try require(location, directory: true)
            let prefix = dir.isEmpty ? "" : dir + "/"
            let children = (directories + files).compactMap { name -> String? in
                guard !name.isEmpty, name.hasPrefix(prefix) else { return nil }
                let relative = name.dropFirst(prefix.count)
                return relative.contains("/") ? nil : String(relative)
            }
            let actual = try FileManager.default.contentsOfDirectory(atPath: location.path)
            guard damaged ? Set(actual).isSubset(of: children) : Set(actual) == Set(children)
                else { throw Failure.unexpectedContents }
        }
        for file in files {
            let location = path.appendingPathComponent(file)
            if damaged, file.hasPrefix("Contents/Resources/") || file.hasPrefix("Contents/_CodeSignature/"),
               try info(location) == nil { continue }
            try require(location, directory: false)
        }

        let data = try Data(contentsOf: path.appendingPathComponent("Contents/Info.plist"))
        let factory = "F9E37C58-33D4-47A4-A977-C12F010EEC99"
        let type = "443ABAB8-E7B3-491A-B985-BEB9187030DB"
        let identifier = "local.micdesk.input.driver"
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == identifier,
              plist["CFBundleExecutable"] as? String == "MicDeskInput",
              plist["CFBundlePackageType"] as? String == "BNDL",
              let name = plist["CFBundleName"] as? String, ["MicDesk Input", "MicDock Input"].contains(name),
              plist["CFPlugInFactories"] as? [String:String] == [factory:"MicDeskFactory"],
              plist["CFPlugInTypes"] as? [String:[String]] == [type:[factory]],
              let raw = plist["CFBundleVersion"] as? String, let build = UInt32(raw), build > 0,
              let release = plist["CFBundleShortVersionString"] as? String else { throw Failure.wrongDriver }
        let parts = release.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt32($0) }
        guard parts.count == 3, numbers.count == 3 else { throw Failure.wrongDriver }

        var code: SecStaticCode?
        var attributes: CFDictionary?
        let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | SecCSFlags.noNetworkAccess.rawValue)
        // A damaged existing bundle can only be moved OUT of HAL during
        // repair. Its code signature must still cover the exact Info.plist
        // and signing identifier. Only a strict check can authorize incoming
        // code, a backup or a restore. Never load any inspected executable.
        let metadata = SecCSFlags(rawValue: kSecCSBasicValidateOnly | SecCSFlags.noNetworkAccess.rawValue)
        guard SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, damaged ? metadata : strict, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &attributes) == errSecSuccess,
              let meta = attributes as? [String:Any],
              meta[kSecCodeInfoIdentifier as String] as? String == identifier,
              let hash = meta[kSecCodeInfoUnique as String] as? Data else { throw Failure.invalidSignature }
        return Record(version: numbers, build: build, cdHash: hash, team: meta[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    private func record(_ path: URL) throws -> Record? {
        try info(path) == nil ? nil : inspect(path)
    }

    private func move(_ from: URL, _ to: URL, swap: Bool) throws {
        let flags = UInt32(RENAME_NOFOLLOW_ANY | (swap ? RENAME_SWAP : RENAME_EXCL))
        guard renamex_np(from.path, to.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func stage(_ payload: [String:Data], at target: URL) throws -> Record {
        guard Set(payload.keys) == Set(files) else { throw Failure.unexpectedContents }
        // Do not copy ACLs, extended attributes or untrusted permission bits.
        for dir in directories {
            let path = dir.isEmpty ? target : target.appendingPathComponent(dir)
            guard mkdir(path.path, 0o755) == 0 else { throw Failure.unsafePath }
        }
        for file in files {
            let path = target.appendingPathComponent(file)
            guard let bytes = payload[file] else { throw Failure.unexpectedContents }
            try bytes.write(to: path, options: .withoutOverwriting)
            let mode: mode_t = file == "Contents/MacOS/MicDeskInput" ? 0o755 : 0o644
            guard chmod(path.path, mode) == 0 else { throw Failure.unsafePath }
        }
        return try inspect(target)
    }

    func perform(_ operation: Operation, payload: [String:Data] = [:]) throws {
        for directory in [library, library.appendingPathComponent("Audio"), plugins, hal] {
            try require(directory, directory: true)
        }
        let lock = open(hal.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard lock >= 0 else { throw Failure.unsafePath }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.alreadyRunning }
        let installed: Record?
        let quarantine: Bool
        do {
            installed = try record(current)
            quarantine = false
        } catch where operation == .install {
            installed = try inspect(current, damaged: true)
            quarantine = true
        }
        if try info(vault) == nil {
            if operation == .remove && installed == nil { return }
            if operation == .restore { throw Failure.noBackup }
            guard mkdir(vault.path, 0o700) == 0 else { throw Failure.unsafePath }
        }
        try require(vault, directory: true, privateFolder: true)
        defer { _ = rmdir(vault.path) } // Only remove an empty vault.
        let saved = try record(previous)
        let temp = vault.appendingPathComponent(UUID().uuidString + ".driver")
        guard try info(temp) == nil else { throw Failure.unsafePath }

        switch operation {
        case .install:
            var disposable = true
            defer { if disposable { try? FileManager.default.removeItem(at: temp) } }
            let next = try stage(payload, at: temp)
            if let installed {
                guard next.build >= installed.build, !next.version.lexicographicallyPrecedes(installed.version)
                    else { throw Failure.downgrade }
                guard installed.team == nil || next.team == installed.team else { throw Failure.signerChanged }
            }
            // Never expose an incomplete bundle or remove the live driver
            // before the replacement is ready. On unsupported volumes fail closed.
            try move(temp, current, swap: installed != nil)
            disposable = false
            do {
                guard try inspect(current) == next else { throw Failure.readback }
                if quarantine {
                    let isolated = vault.appendingPathComponent("Damaged-" + UUID().uuidString + ".disabled")
                    try move(temp, isolated, swap: false)
                } else if let installed, installed.build != next.build || installed.version != next.version {
                    try move(temp, previous, swap: saved != nil)
                }
                disposable = true
            } catch {
                // Until rollback succeeds the temp file may be the only copy
                // of the user's last working driver. Do not discard it.
                try move(current, temp, swap: installed != nil)
                disposable = true
                throw error
            }
        case .restore:
            guard let saved, installed != nil else { throw Failure.noBackup }
            try move(previous, current, swap: true)
            do {
                guard try inspect(current) == saved else { throw Failure.readback }
            } catch {
                try move(previous, current, swap: true)
                throw error
            }
        case .remove:
            // Both exact bundle trees were checked above. Never erase the
            // parent directory recursively or touch other plug-ins.
            if installed != nil { try move(current, temp, swap: false) }
            do {
                if saved != nil { try FileManager.default.removeItem(at: previous) }
            } catch {
                if installed != nil { try move(temp, current, swap: false) }
                throw error
            }
            if installed != nil { try FileManager.default.removeItem(at: temp) }
        }
    }
}
