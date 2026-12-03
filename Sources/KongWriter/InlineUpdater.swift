import Combine
import Foundation
import Sparkle

enum InlineUpdateConfiguration {
    static let feed = "https://raw.githubusercontent.com/kongxiangruihello/KongWriter/kongwriter-updates/appcast.xml"

    static func accepts(_ info: [String: Any]) -> Bool {
        guard info["SUFeedURL"] as? String == feed,
              let key = info["SUPublicEDKey"] as? String,
              let bytes = Data(base64Encoded: key), bytes.count == 32,
              bytes.contains(where: { $0 != 0 }),
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              info["SURequireSignedFeed"] as? Bool == true else { return false }
        return true
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "KongWriterReleaseTag") as? String ?? "v0.1.0-alpha.5"
    }
}

@MainActor
final class InlineUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = InlineUpdater()

    @Published private(set) var canCheck = false
    @Published private(set) var ready = false
    @Published private(set) var startupFailure: String?
    private var controller: SPUStandardUpdaterController?

    func startIfConfigured() {
        guard controller == nil,
              InlineUpdateConfiguration.accepts(Bundle.main.infoDictionary ?? [:]) else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do {
            try controller.updater.start()
        } catch {
            startupFailure = error.localizedDescription
            return
        }
        self.controller = controller
        ready = true
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.automaticallyChecksForUpdates = UserDefaults.standard.bool(forKey: "writerCheckUpdatesOnLaunch")
    }

    func check() {
        guard canCheck else { return }
        controller?.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        if let value = UserDefaults.standard.object(forKey: "writerIncludePrereleases") as? Bool {
            return value ? ["prerelease"] : []
        }
        return ["prerelease"]
    }
}
