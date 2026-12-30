import Foundation
import Testing
@testable import MicDeskApp

private let feedKey = Data(repeating: 17, count: 32).base64EncodedString()

private func signedUpdateInfo() -> [String: Any] {
    ["SUFeedURL": "https://updates.example.invalid/micdock.xml", "SUPublicEDKey": feedKey,
     "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true,
     "SUEnableAutomaticChecks": false, "SUAllowsAutomaticUpdates": false,
     "SUAutomaticallyUpdate": false]
}

@Test func micDockUpdateRequiresCompleteSignedConfigurationAndExplicitConsent() {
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
            try MicDockUpdatePolicy.validateArchive(URL(string: feed), installationType: "application")
        }
    }
    let archive = URL(string: "https://updates.example.invalid/MicDock.zip")
    try MicDockUpdatePolicy.validateArchive(archive, installationType: "application")
    for type in ["package", "interactive-package", ""] {
        #expect(throws: NSError.self) { try MicDockUpdatePolicy.validateArchive(archive, installationType: type) }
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
