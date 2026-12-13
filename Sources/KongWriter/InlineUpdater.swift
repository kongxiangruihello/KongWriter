import AppKit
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

    static func installationWritable(_ app: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) != true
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
    @Published private(set) var checkingInformation = false
    @Published private var sessionInProgress = false

    var canProbe: Bool {
        ready && canCheck && !sessionInProgress && !checkingInformation && !canInstallPrepared
    }

    @Published private(set) var startupFailure: String?
    @Published private(set) var availableVersion: String?
    @Published private(set) var status: String?
    @Published private(set) var canRetry = false
    @Published private(set) var canInstallPrepared = false
    private var preparedInstaller: (() -> Void)?
    private var controller: SPUStandardUpdaterController?
    private var statusTimer: Task<Void, Never>?
    private let receiptKey = "KongWriterExpectedUpdateBuild"
    private var terminationObserver: Any?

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
        confirmInstalledVersion()
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                      object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                WriterWorkspace.shared.persist()
                do { try RecoveryCheckpoint.flushAll() }
                catch { NSLog("KongWriter could not save a recovery checkpoint: %@", error.localizedDescription) }
            }
        }
        controller.updater.publisher(for: \.sessionInProgress).assign(to: &$sessionInProgress)
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.automaticallyChecksForUpdates = UserDefaults.standard.bool(forKey: "writerCheckUpdatesOnLaunch")
        controller.updater.automaticallyDownloadsUpdates = UserDefaults.standard.bool(forKey: "writerPrepareUpdates")
    }

    // The unified window owns discovery and settings. Ask Sparkle to present
    // its interactive installer only when the user chooses to review an update.
    func checkForInformation() {
        guard canProbe, let updater = controller?.updater, !updater.sessionInProgress else { return }
        availableVersion = nil
        canRetry = false
        checkingInformation = true
        waitForServer("正在检查更新…")
        updater.checkForUpdateInformation()
    }

    func reviewUpdate() {
        guard canCheck, !checkingInformation, !canInstallPrepared, availableVersion != nil else { return }
        canRetry = false
        controller?.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticPreparation(_ enabled: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = enabled
    }

    func installPrepared() {
        guard let preparedInstaller else { return }
        do {
            try RecoveryCheckpoint.flushAll()
            WriterWorkspace.shared.prepareForRelaunch()
            preparedInstaller()
        } catch { changeStatus(error.localizedDescription) }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        preparedInstaller = immediateInstallHandler
        canInstallPrepared = true
        changeStatus("更新已验证，您可以现在安装并重启，或在退出时安装。")
        return true
    }

    private func waitForServer(_ message: String) {
        statusTimer?.cancel()
        status = message
        statusTimer = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(25))
                self?.status = "更新服务器响应较慢，请稍候。"
            } catch {}
        }
    }

    private func changeStatus(_ value: String) {
        statusTimer?.cancel()
        status = value
    }

    private func confirmInstalledVersion() {
        let defaults = UserDefaults.standard
        guard let expected = defaults.string(forKey: receiptKey),
              expected == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        defaults.removeObject(forKey: receiptKey)
        status = "已更新到 \(InlineUpdateConfiguration.currentVersion)。"
        Task { @MainActor in await WriterWorkspace.shared.restoreAfterUpdate() }
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard InlineUpdateConfiguration.installationWritable(Bundle.main.bundleURL) else {
            throw WordTransferError.incompatible("当前安装位置不可写。请从可写的应用程序目录运行 KongWriter。")
        }
        // Flush pending snapshots before Sparkle can start an installation session.
        try RecoveryCheckpoint.flushAll()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        checkingInformation = false
        canRetry = false
        let version = item.displayVersionString
        availableVersion = allowedChannels(for: updater).contains("prerelease") && version == "0.1.0"
            ? "v0.1.0-alpha.\(item.versionString)" : version
        changeStatus("发现新版本。")
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        request.timeoutInterval = 40
        waitForServer("正在连接更新包服务器，下载进度会在安装窗口显示…")
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        changeStatus("正在验证更新…")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        WriterWorkspace.shared.prepareForRelaunch()
        UserDefaults.standard.set(item.versionString, forKey: receiptKey)
        changeStatus("准备安装并重启…")
        do { try RecoveryCheckpoint.flushAll() }
        catch { NSLog("KongWriter could not refresh a recovery checkpoint: %@", error.localizedDescription) }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        checkingInformation = false
        availableVersion = nil
        if (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] != nil {
            canRetry = false
            changeStatus("当前渠道暂无适用于此 Mac 的新版本。")
            return
        }
        preparedInstaller = nil
        canInstallPrepared = false
        canRetry = true
        changeStatus(error.localizedDescription)
    }

    func userDidCancelDownload(_ updater: SPUUpdater) {
        canRetry = true
        changeStatus("已取消。可重新检查更新。")
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        if let value = UserDefaults.standard.object(forKey: "writerIncludePrereleases") as? Bool {
            return value ? ["prerelease"] : []
        }
        return ["prerelease"]
    }
}
