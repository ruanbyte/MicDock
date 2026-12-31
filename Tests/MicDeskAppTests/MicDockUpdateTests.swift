import Foundation
import Testing
@testable import MicDeskApp

private let feedKey = Data(repeating: 17, count: 32).base64EncodedString()

private func signedUpdateInfo() -> [String: Any] {
    ["SUFeedURL": "https://updates.example.invalid/micdock.xml", "SUPublicEDKey": feedKey,
     "SURequireSignedFeed": true, "SURequireFeedBundleIdentifier": true, "SUVerifyUpdateBeforeExtraction": true,
     "SUEnableAutomaticChecks": true, "SUAllowsPackageUpdates": false, "SUAllowsAutomaticUpdates": false,
     "SUAutomaticallyUpdate": false]
}

@Test func micDockUpdateRequiresCompleteSignedConfigurationAndAutomaticChecks() {
    let info = signedUpdateInfo()
    #expect(MicDockUpdatePolicy.configured(info))
    for (key, value) in info {
        var incomplete = info
        incomplete.removeValue(forKey: key)
        #expect(!MicDockUpdatePolicy.configured(incomplete))
        if let enabled = value as? Bool {
            incomplete[key] = !enabled
            #expect(!MicDockUpdatePolicy.configured(incomplete))
        }
    }
    for key in ["", "BadKey", feedKey + "\n", Data(repeating: 0, count: 32).base64EncodedString(),
                Data(repeating: 1, count: 31).base64EncodedString()] {
        var invalid = info
        invalid["SUPublicEDKey"] = key
        #expect(!MicDockUpdatePolicy.configured(invalid))
    }
}

@Test func micDockUpdateRejectsUnsafeFeedsAndNonAppInstalls() throws {
    for feed in ["http://example.invalid/a", "https:///a", "https://user:pass@example.invalid/a",
                 "file:///tmp/test", "https://example.invalid:65536/a", "https://example.invalid/a#fragment"] {
        var invalid = signedUpdateInfo()
        invalid["SUFeedURL"] = feed
        #expect(!MicDockUpdatePolicy.configured(invalid))
        #expect(throws: NSError.self) {
            try MicDockUpdatePolicy.validateArchive(URL(string: feed), installationType: "application", feed: URL(string: feed), contentLength: 1)
        }
    }
    let source = URL(string: "https://updates.example.invalid/micdock.xml")
    let archive = URL(string: "https://updates.example.invalid/MicDock.zip")
    try MicDockUpdatePolicy.validateArchive(archive, installationType: "application", feed: source, contentLength: 1)
    for type in ["package", "interactive-package", ""] {
        #expect(throws: NSError.self) { try MicDockUpdatePolicy.validateArchive(archive, installationType: type, feed: source, contentLength: 1) }
    }
}

@Test @MainActor func micDockUpdateDoesNotStartInUnconfiguredBundleOrDuringWork() throws {
    let updates = MicDockUpdates()
    #expect(!updates.mayRelaunch)
    @MainActor final class Activity { var working = false }
    let activity = Activity()
    updates.start { activity.working }
    updates.automatic = true
    updates.check()
    #expect(!updates.available)
    #expect(!updates.automatic)
    #expect(!updates.isBusy)
    #expect(!updates.canCheck)
    #expect(updates.pendingVersion == nil)
    try updates.requireIdle()
    activity.working = true
    #expect(!updates.mayRelaunch)
    #expect(throws: NSError.self) { try updates.requireIdle() }
    activity.working = false
    #expect(updates.mayRelaunch)
    try updates.requireIdle()
}

@Test func updatePreflightRejectsExternalDownloadsAndInvalidSizes() throws {
    let feed = URL(string: "https://github.com/ruanbyte/MicDock/releases/latest/download/appcast.xml")
    let dmg = URL(string: "https://github.com/ruanbyte/MicDock/releases/download/v0.9.6/MicDock-0.9.6-arm64.dmg")
    try MicDockUpdatePolicy.validateArchive(dmg, installationType: "application", feed: feed, contentLength: 42)
    for link in [nil, URL(string: "https://example.invalid/MicDock.zip"), URL(string: "https://github.com/page"),
                 URL(string: "https://github.com:444/MicDock.dmg"), URL(string: "https://github.com/installer.pkg")] {
        #expect(throws: NSError.self) {
            try MicDockUpdatePolicy.validateArchive(link, installationType: "application", feed: feed, contentLength: 42)
        }
    }
    #expect(throws: NSError.self) {
        try MicDockUpdatePolicy.validateArchive(dmg, installationType: "application", feed: feed, contentLength: 0)
    }
    #expect(!MicDockUpdatePolicy.hasSpace(bytes: 42, free: nil))
    #expect(!MicDockUpdatePolicy.hasSpace(bytes: .max, free: .max))
    #expect(!MicDockUpdatePolicy.hasSpace(bytes: 42, free: 32 * 1024 * 1024))
    #expect(MicDockUpdatePolicy.hasSpace(bytes: 42, free: 32 * 1024 * 1024 + 126))
}
