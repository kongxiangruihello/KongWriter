import SwiftUI

struct WriterUpdateCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var updater = InlineUpdater.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("检查更新…") {
                if updater.ready { updater.check() }
                else { openWindow(id: WriterUpdateSheet.windowID) }
            }.disabled(updater.ready && !updater.canCheck)
            Button("软件更新设置…") { openWindow(id: WriterUpdateSheet.windowID) }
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
        VStack(alignment: .leading, spacing: 14) {
            Text("KongWriter 软件更新").font(.title2)
            LabeledContent("当前版本", value: InlineUpdateConfiguration.currentVersion)
            LabeledContent("可用版本", value: updater.availableVersion ?? "—")
            if let status = updater.status { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
            Picker("更新渠道", selection: $includePrereleases) {
                Text("稳定版").tag(false)
                Text("预发行版（含稳定版）").tag(true)
            }.disabled(!updater.ready)
            Toggle("自动检查更新", isOn: $automaticChecks).disabled(!updater.ready)
            Toggle("后台准备更新并在退出时安装", isOn: $prepareUpdates)
                .disabled(!updater.ready || !automaticChecks)
            if updater.ready {
                Text("发现新版本后，可在 KongWriter 中安装并重启。").foregroundStyle(.secondary)
            } else if let failure = updater.startupFailure {
                Text(failure).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                Text("此构建尚未配置已签名的更新源。").foregroundStyle(.secondary)
            }
            HStack {
                if updater.canInstallPrepared {
                    Button("立即安装并重新启动", action: updater.installPrepared)
                    Button("退出时安装") { dismissWindow(id: Self.windowID) }
                }
                Button(updater.canRetry ? "重试" : "检查更新…") { updater.check() }.disabled(!updater.canCheck)
                Spacer()
                Button("关闭") { dismissWindow(id: Self.windowID) }
            }
        }
        .padding(18).frame(minWidth: 460)
        .onChange(of: prepareUpdates) { _, enabled in updater.setAutomaticPreparation(enabled) }
        .onChange(of: automaticChecks) { _, enabled in updater.setAutomaticChecks(enabled) }
    }
}
