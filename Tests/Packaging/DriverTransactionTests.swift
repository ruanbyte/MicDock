import Darwin
import Foundation

/// Only runs in a fresh directory under .build. The privileged command
/// entry point is not linked into this test binary.
@main struct DriverTransactionTests {

    static func verify(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw TestFailure(message: message) }
    }
    struct TestFailure: Error { let message: String }

    static func refused(_ message: String, _ action: () throws -> Void) throws {
        do { try action() }
        catch { return }
        throw TestFailure(message: "Unexpected success: \(message)")
    }

    static func payload(_ folder: URL) throws -> [String:Data] {
        let files = ["Contents/Info.plist", "Contents/MacOS/MicDeskInput",
                     "Contents/Resources/LICENSE", "Contents/_CodeSignature/CodeResources"]
        return try Dictionary(uniqueKeysWithValues: files.map { path in
            (path, try Data(contentsOf: folder.appendingPathComponent(path)))
        })
    }

    static func main() {
        do { try run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() throws {
        let fm = FileManager.default
        // Foundation can shorten /private/tmp to /tmp, which is itself a
        // symlink. Use physical paths for the same NOFOLLOW moves as production.
        func physicalDirectory(_ path: String) throws -> URL {
            guard let resolved = realpath(path, nil) else {
                throw TestFailure(message: "Missing fixture path")
            }
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        }
        let root = try physicalDirectory(CommandLine.arguments[1])
        let qa = try physicalDirectory(fm.currentDirectoryPath)
            .appendingPathComponent(".build/driver-package-tests")
        guard geteuid() != 0, root.deletingLastPathComponent().path == qa.path,
              root.lastPathComponent.hasPrefix("sandbox.") else {
            throw TestFailure(message: "Expected a non-root fixture in .build/driver-package-tests")
        }

        let library = root.appendingPathComponent("Library")
        let plugins = library.appendingPathComponent("Audio/Plug-Ins")
        let hal = plugins.appendingPathComponent("HAL")
        let driver = hal.appendingPathComponent("MicDeskInput.driver")
        let vault = plugins.appendingPathComponent(".micdock-maintenance")
        let backup = vault.appendingPathComponent("Previous.driver")
        let license = driver.appendingPathComponent("Contents/Resources/LICENSE")
        let tx = DriverTransaction(library: library, owner: getuid())
        let new = try payload(root.appendingPathComponent("current.driver"))
        let old = try payload(root.appendingPathComponent("legacy.driver"))
        let foreign = try payload(root.appendingPathComponent("foreign.driver"))
        let junk = Data("unrelated".utf8)
        let unrelated = hal.appendingPathComponent("Other.driver")

        try fm.createDirectory(at: hal, withIntermediateDirectories: true)
        try junk.write(to: unrelated)
        try tx.perform(.remove)
        try refused("restore without backup") { try tx.perform(.restore) }
        try tx.perform(.install, payload: old)
        try verify(try payload(driver) == old, "initial install")
        try tx.perform(.install, payload: new)
        try verify(try payload(driver) == new, "upgrade")
        try verify(try payload(backup) == old, "previous backup")
        try tx.perform(.install, payload: new)
        try verify(try payload(backup) == old, "repair did not consume previous backup")
        try tx.perform(.restore)
        try verify(try payload(driver) == old, "restore old")
        try verify(try payload(backup) == new, "restore saves current")
        try tx.perform(.restore)
        try verify(try payload(driver) == new, "reverse restore")
        try refused("downgrade") { try tx.perform(.install, payload: old) }
        try refused("wrong signed identity") { try tx.perform(.install, payload: foreign) }
        var bad = new
        bad["Contents/Resources/LICENSE"] = junk
        try refused("bad incoming signature") { try tx.perform(.install, payload: bad) }
        try verify(try payload(driver) == new, "live driver unchanged")
        try verify(try payload(backup) == old, "prior version unchanged")
        print("PASS install, upgrade, repeat, restore, downgrade and foreign/tampered payload rejection")

        try junk.write(to: license)
        try refused("restore from a broken active bundle") { try tx.perform(.restore) }
        try tx.perform(.install, payload: new)
        try verify(try payload(driver) == new, "repair damaged LICENSE")
        try verify(try payload(backup) == old, "working backup kept")
        try fm.removeItem(at: driver.appendingPathComponent("Contents/Resources"))
        try tx.perform(.install, payload: new)
        try verify(try payload(driver) == new, "repair missing resources")
        try fm.removeItem(at: driver.appendingPathComponent("Contents/_CodeSignature"))
        try tx.perform(.install, payload: new)
        try verify(try payload(driver) == new, "repair missing signature resources")
        let damaged = try fm.contentsOfDirectory(atPath: vault.path).filter { $0.hasSuffix(".disabled") }
        try verify(damaged.count == 3, "damaged bundles isolated")
        print("PASS targeted repair, valid backup preserved, damaged bundles never offered for restore")

        let extra = driver.appendingPathComponent("Contents/unrelated")
        try junk.write(to: extra)
        try refused("unexpected nested file on upgrade") { try tx.perform(.install, payload: new) }
        try refused("unexpected nested file on uninstall") { try tx.perform(.remove) }
        try verify(try Data(contentsOf: extra) == junk, "unknown file kept")
        try fm.removeItem(at: extra)
        try fm.removeItem(at: license)
        try fm.createSymbolicLink(at: license, withDestinationURL: unrelated)
        try refused("symlink masquerading as LICENSE") { try tx.perform(.install, payload: new) }
        try fm.removeItem(at: license)
        try fm.linkItem(at: unrelated, to: license)
        try refused("hardlink masquerading as LICENSE") { try tx.perform(.install, payload: new) }
        try fm.removeItem(at: license)
        try new["Contents/Resources/LICENSE"]!.write(to: license)
        let identity = driver.appendingPathComponent("Contents/Info.plist")
        let info = String(data: new["Contents/Info.plist"]!, encoding: .utf8)!
        // Keep all version numbers unchanged so only signature validation can reject this.
        try Data((info + "\n").utf8).write(to: identity)
        try refused("forged metadata") { try tx.perform(.install, payload: new) }
        try new["Contents/Info.plist"]!.write(to: identity)
        let marker = backup.appendingPathComponent("other")
        try junk.write(to: marker)
        try refused("overwrite foreign backup") { try tx.perform(.install, payload: new) }
        try refused("remove foreign backup") { try tx.perform(.remove) }
        try verify(try Data(contentsOf: marker) == junk, "foreign backup preserved")
        try fm.removeItem(at: marker)
        let saved = root.appendingPathComponent("saved")
        try fm.moveItem(at: driver, to: saved)
        try fm.createSymbolicLink(at: driver, withDestinationURL: root.appendingPathComponent("absent"))
        try refused("dangling driver symlink") { try tx.perform(.install, payload: new) }
        try fm.removeItem(at: driver)
        try fm.moveItem(at: saved, to: driver)
        try fm.moveItem(at: hal, to: saved)
        try fm.createSymbolicLink(at: hal, withDestinationURL: saved)
        try refused("HAL directory symlink") { try tx.perform(.remove) }
        try fm.removeItem(at: hal)
        try fm.moveItem(at: saved, to: hal)
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: vault.path)
        try refused("writable private directory") { try tx.perform(.remove) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: vault.path)
        try refused("unexpected owner") { try DriverTransaction(library: library, owner: 0).perform(.remove) }
        try verify(try payload(driver) == new, "known directory preserved")
        print("PASS unexpected files, damaged metadata, unsafe permissions, symlinks, hardlinks and owner checks")

        try tx.perform(.remove)
        try tx.perform(.remove)
        try verify(!fm.fileExists(atPath: driver.path), "uninstalled current")
        try verify(!fm.fileExists(atPath: backup.path), "uninstalled backup")
        try verify(try Data(contentsOf: unrelated) == junk, "other plug-in unchanged")
        for name in damaged {
            try verify(fm.fileExists(atPath: vault.appendingPathComponent(name).path), "unknown data not erased")
        }
        print("PASS idempotent removal with unrelated files untouched")
    }
}
