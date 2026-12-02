import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WriterUpdateCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("检查更新…") { openWindow(id: WriterUpdateSheet.windowID) }
        }
    }
}

struct WriterUpdateSheet: View {
    static let windowID = "software-update"
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("writerIncludePrereleases") private var includePrereleases = true
    @AppStorage("writerCheckUpdatesOnLaunch") private var checkOnLaunch = false
    @State private var release: WriterRelease?
    @State private var task: Task<Void, Never>?
    @State private var progress: Double?
    @State private var status = "正在查询 GitHub 发布…"
    @State private var downloaded: URL?
    @State private var failure: String?
    @State private var retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("KongWriter 软件更新").font(.title2)
            LabeledContent("当前版本", value: ReleaseUpdater.currentVersion)
            LabeledContent("可用版本", value: release?.tag_name ?? "—")
            Picker("更新渠道", selection: $includePrereleases) {
                Text("稳定版").tag(false)
                Text("预发行版（含稳定版）").tag(true)
            }.disabled(task != nil)
            Toggle("启动时自动检查更新", isOn: $checkOnLaunch)
            if let progress {
                ProgressView(value: progress) { Text(status) } currentValueLabel: {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                }
            } else if task != nil {
                ProgressView(status)
            } else {
                Text(failure ?? status).foregroundStyle(failure == nil ? Color.secondary : Color.red)
            }
            HStack {
                if let release {
                    Button("发布说明") { NSWorkspace.shared.open(release.html_url) }
                    if release.diskImage != nil, downloaded == nil {
                        Button("下载并校验 DMG…") { chooseDownload(release) }.disabled(task != nil)
                    }
                }
                if let downloaded {
                    Button("打开安装包") { verifyAndOpen(downloaded) }
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([downloaded]) }
                }
                if let retry, failure != nil {
                    Button("重试", action: retry)
                }
                Spacer()
                if task != nil {
                    Button("取消") { task?.cancel() }
                } else if failure == nil {
                    Button("重新检查", action: check)
                }
                Button("关闭") { dismissWindow(id: Self.windowID) }
            }
        }.padding(18).frame(minWidth: 540)
        .onAppear(perform: check)
        .onChange(of: includePrereleases) { _, _ in check() }
        .onDisappear { task?.cancel() }
    }

    private func check() {
        guard task == nil else { return }
        failure = nil
        downloaded = nil
        release = nil
        retry = check
        status = "正在查询 GitHub 发布…"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let result = try await ReleaseUpdater.available(includingPrerelease: includePrereleases)
                try Task.checkCancellation()
                release = result
                status = release == nil ? "此渠道未找到高于当前版本的更新。" : "发现新版本。"
            } catch {
                if Task.isCancelled { status = "检查已取消。" }
                else { failure = error.localizedDescription }
            }
        }
    }

    private func verifyAndOpen(_ url: URL) {
        guard let asset = release?.diskImage else { return }
        do {
            let data = try ManuscriptVersions.read(url, limit: asset.size)
            try ReleaseUpdater.validate(data, for: asset)
            guard NSWorkspace.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
            status = "安装包已打开。请在磁盘映像中完成安装。"
        } catch {
            failure = "无法打开已校验的安装包：" + error.localizedDescription
        }
    }

    private func chooseDownload(_ release: WriterRelease) {
        guard let asset = release.diskImage else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asset.name
        if let type = UTType(filenameExtension: "dmg") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let target = panel.url else { return }
        download(release, asset: asset, to: target)
    }

    private func download(_ release: WriterRelease, asset: WriterRelease.Asset, to target: URL) {
        guard task == nil else { return }
        failure = nil
        progress = 0
        status = "正在下载…"
        retry = { download(release, asset: asset, to: target) }
        task = Task { @MainActor in
            defer { task = nil; progress = nil }
            do {
                let bytes = try await ReleaseUpdater.download(asset, tag: release.tag_name) { value in
                    progress = value
                    status = value == 1 ? "正在校验 SHA-256…" : "正在下载…"
                }
                try Task.checkCancellation()
                try DocxTransfer.writeExclusive(bytes, to: target)
                downloaded = target
                status = "下载和 SHA-256 校验通过。打开磁盘映像可安装。"
            } catch {
                if Task.isCancelled {
                    status = "下载已取消。"
                    failure = status
                } else {
                    failure = error.localizedDescription
                }
            }
        }
    }
}
