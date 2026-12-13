import SwiftUI

struct WriterUpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            WriterUpdateMenuItem()
        }
    }
}

/// Always allow access to preferences, even while a check is running.
struct WriterUpdateMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("软件更新…") {
            openWindow(id: WriterUpdateSheet.windowID)
            InlineUpdater.shared.checkForInformation()
        }
    }
}

struct WriterUpdateSheet: View {
    static let windowID = "software-update"
    @Environment(\.dismissWindow) private var dismissWindow
    @ObservedObject private var updater = InlineUpdater.shared
    @AppStorage("writerIncludePrereleases") private var includePrereleases = true
    @AppStorage("writerPrepareUpdates") private var prepareUpdates = false
    @AppStorage("writerCheckUpdatesOnLaunch") private var automaticChecks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("KongWriter").font(.title2.weight(.semibold))
                    Text("当前版本 \(InlineUpdateConfiguration.currentVersion)").foregroundStyle(.secondary)
                    if let version = updater.availableVersion {
                        Text("可用版本 \(version)").foregroundStyle(Color.accentColor)
                    }
                }
                Spacer()
                if updater.checkingInformation {
                    ProgressView().controlSize(.small).accessibilityLabel("正在检查更新")
                }
                Button(updater.canRetry ? "重试" : "检查更新", action: updater.checkForInformation)
                    .disabled(!updater.canProbe)
            }
            Text(updater.status ?? updater.startupFailure ??
                 (updater.ready ? "可在此检查并安装更新。" : "此构建尚未配置已签名的更新源。"))
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Picker("更新渠道", selection: $includePrereleases) {
                Text("稳定版").tag(false)
                Text("预发行版（含稳定版）").tag(true)
            }
            .disabled(!updater.canProbe)
            .onChange(of: includePrereleases) { _, _ in updater.checkForInformation() }
            Toggle("自动检查更新", isOn: $automaticChecks).disabled(!updater.ready)
            Toggle("后台准备更新并在退出时安装", isOn: $prepareUpdates)
                .disabled(!updater.ready || !automaticChecks)
            Divider()
            HStack {
                Spacer()
                Button("关闭") { dismissWindow(id: Self.windowID) }.keyboardShortcut(.cancelAction)
                if updater.canInstallPrepared {
                    Button("退出时安装") { dismissWindow(id: Self.windowID) }
                    Button("立即安装并重新启动", action: updater.installPrepared)
                } else if updater.availableVersion != nil {
                    Button("查看并安装…", action: updater.reviewUpdate).disabled(!updater.canCheck)
                }
            }
        }
        .padding(22).frame(width: 480)
        .onChange(of: prepareUpdates) { _, enabled in updater.setAutomaticPreparation(enabled) }
        .onChange(of: automaticChecks) { _, enabled in updater.setAutomaticChecks(enabled) }
    }
}
