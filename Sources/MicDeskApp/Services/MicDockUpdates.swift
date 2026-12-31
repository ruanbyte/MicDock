import Foundation
import Observation
#if MICDOCK_SPARKLE
import Sparkle
#endif

/// Local builds don't link Sparkle. Distribution builds only trust signed
/// appcasts and app archives. The audio driver has a separate install path.
enum MicDockUpdatePolicy {
    static func configured(_ info: [String: Any]) -> Bool {
        guard let feed = info["SUFeedURL"] as? String,
              isHTTPS(URL(string: feed, encodingInvalidCharacters: false)),
              let key = info["SUPublicEDKey"] as? String,
              let bytes = Data(base64Encoded: key), bytes.count == 32,
              bytes.base64EncodedString() == key, bytes.contains(where: { $0 != 0 }) else { return false }
        return info["SURequireSignedFeed"] as? Bool == true
            && info["SURequireFeedBundleIdentifier"] as? Bool == true
            && info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
            && info["SUEnableAutomaticChecks"] as? Bool == true
            && info["SUAllowsPackageUpdates"] as? Bool == false
            && info["SUAllowsAutomaticUpdates"] as? Bool == false
            && info["SUAutomaticallyUpdate"] as? Bool == false
    }

    static func isHTTPS(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else { return false }
        return (url.port ?? 443) == 443 && url.query == nil
    }

    static func validateArchive(_ url: URL?, installationType: String,
                                feed: URL?, contentLength: UInt64) throws {
        guard let url, let feed, isHTTPS(feed), isHTTPS(url),
              feed.host?.lowercased() == url.host?.lowercased(),
              ["zip", "dmg"].contains(url.pathExtension.lowercased()),
              installationType == "application", contentLength > 0 else {
            throw NSError(domain: "MicDock.Updates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This update is not a valid MicDock app download."
            ])
        }
    }

    static func hasSpace(bytes: UInt64, free: Int?) -> Bool {
        guard let free, free >= 0, bytes > 0 else { return false }
        let reserve = 32 * 1024 * 1024
        return free >= reserve && bytes <= UInt64((free - reserve) / 3)
    }
}

@MainActor @Observable final class MicDockUpdates: NSObject {
    @ObservationIgnored private var busyCheck: @MainActor () -> Bool = { true }
    private(set) var available = false
    private(set) var pendingVersion: String?
    private(set) var failedToStart = false
    private(set) var isBusy = false
    private var ready = false
    private var scheduled = false

    #if MICDOCK_SPARKLE
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    #endif

    var automatic: Bool {
        get { scheduled }
        set {
            #if MICDOCK_SPARKLE
            guard available, let updater = controller?.updater else { return }
            updater.automaticallyChecksForUpdates = newValue
            scheduled = updater.automaticallyChecksForUpdates
            #endif
        }
    }

    var canCheck: Bool { available && ready && !isBusy && !busyCheck() }

    func start(isBusy: @escaping @MainActor () -> Bool) {
        busyCheck = isBusy
        #if MICDOCK_SPARKLE
        guard controller == nil else { return }
        guard MicDockUpdatePolicy.configured(Bundle.main.infoDictionary ?? [:]) else {
            failedToStart = true
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            failedToStart = true
            NSLog("MicDock could not start the update service (%ld).", (error as NSError).code)
            return
        }
        failedToStart = false
        self.controller = controller
        available = true
        scheduled = updater.automaticallyChecksForUpdates
        ready = updater.canCheckForUpdates
        observation = updater.observe(\.canCheckForUpdates) { [weak self] _, _ in
            Task { @MainActor in
                self?.ready = self?.controller?.updater.canCheckForUpdates ?? false
            }
        }
        // Pick up a release on launch, respecting the user's saved opt-out.
        if scheduled { updater.checkForUpdatesInBackground() }
        #endif
    }

    func check() {
        #if MICDOCK_SPARKLE
        guard canCheck, let updater = controller?.updater, updater.canCheckForUpdates else { return }
        isBusy = true
        updater.checkForUpdates()
        #endif
    }

    // Metadata checks can run during capture. Only a user action can start
    // an installation, and a session may have begun since the check.
    var mayRelaunch: Bool { !busyCheck() }

    func requireIdle() throws {
        guard mayRelaunch else {
            throw NSError(domain: "MicDock.Updates", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Finish the current MicDock session before updating."
            ])
        }
    }
}

#if MICDOCK_SPARKLE
extension MicDockUpdates: SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? {
        // Never inherit an older URL override from the app's defaults.
        Bundle.main.infoDictionary?["SUFeedURL"] as? String
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if updateCheck != .updatesInBackground { try requireIdle() }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        if updateCheck != .updatesInBackground { try requireIdle() }
        let feed = feedURLString(for: updater).flatMap { URL(string: $0) }
        try MicDockUpdatePolicy.validateArchive(item.isInformationOnlyUpdate ? nil : item.fileURL,
                                                installationType: item.installationType,
                                                feed: feed, contentLength: item.contentLength)
        for directory in [Bundle.main.bundleURL, FileManager.default.temporaryDirectory] {
            let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            guard MicDockUpdatePolicy.hasSpace(bytes: item.contentLength, free: free) else {
                throw NSError(domain: "MicDock.Updates", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Check available disk space before retrying the update."
                ])
            }
        }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { mayRelaunch }

    // A background check gets a quiet in-app reminder. The standard Sparkle
    // confirmation window only appears when the user invokes check().
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                             andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        pendingVersion = handleShowingUpdate ? nil : update.displayVersionString
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingVersion = nil
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        pendingVersion = nil
        isBusy = false
        ready = updater.canCheckForUpdates
    }
}
#endif
