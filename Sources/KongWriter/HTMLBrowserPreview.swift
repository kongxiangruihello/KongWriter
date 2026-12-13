import AppKit

/// Each untitled editor owns one private file. Reuse its URL for browser refreshes.
final class HTMLPreviewFile {
    private var directory: URL?

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func write(_ text: String) throws -> URL {
        let data = try SourceBytes.encode(text, as: .utf8BOM)
        let folder = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("KongWriter-\(UUID().uuidString)", isDirectory: true)
        if directory == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            directory = folder
        }
        let page = folder.appendingPathComponent("Preview.html")
        try data.write(to: page, options: .atomic)
        return page
    }
}

extension HTMLTextView {
    func browserPreviewURL() async throws -> URL {
        guard let owner = window?.windowController?.document as? KongWriterSourceDocument else {
            throw WordTransferError.incompatible("无法定位当前 HTML 文稿，请重新打开文稿后再试。")
        }
        guard !hasMarkedText() else {
            throw WordTransferError.incompatible("请先完成输入法选字，再打开浏览器预览。")
        }
        guard let page = owner.fileURL else { return try browserFile.write(string) }

        // Keep relative links, scripts and styles rooted at the original document.
        // The regular document save path also checks for external changes.
        if owner.isDocumentEdited {
            let error: Error? = await withCheckedContinuation { continuation in
                owner.autosave(withImplicitCancellability: false) { error in
                    continuation.resume(returning: error)
                }
            }
            if let error { throw error }
        }
        let source = string
        let matches = await Task.detached(priority: .userInitiated) {
            guard page.isFileURL, KongWriterSourceDocument.kind(for: page) == .html,
                  let bytes = try? ManuscriptVersions.read(page, limit: SourceBytes.limit),
                  let (saved, _) = try? SourceBytes.decode(bytes) else { return false }
            return saved.utf8.elementsEqual(source.utf8)
        }.value
        guard matches, owner.fileURL == page, string.utf8.elementsEqual(source.utf8) else {
            throw WordTransferError.incompatible("磁盘上的页面与当前内容不一致。请确认文件已保存，再打开浏览器预览。")
        }
        return page
    }

    @discardableResult
    func openBrowserPreview(activate: Bool = true, onFailure: @escaping @MainActor @Sendable (String) -> Void)
        async throws -> (page: URL, browser: URL) {
        // Resolve the browser by web scheme only. The .html handler may be KongWriter itself.
        let workspace = NSWorkspace.shared
        guard let scheme = URL(string: "https://example.invalid/"),
              let browser = workspace.urlForApplication(toOpen: scheme),
              browser.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else {
            throw WordTransferError.incompatible("未找到默认浏览器。请在系统设置中选择默认网页浏览器。")
        }
        let page = try await browserPreviewURL()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        config.addsToRecentItems = false
        // A first-launch setup window may delay the reply indefinitely.
        // Only the save and handoff need to keep the toolbar button busy.
        workspace.open([page], withApplicationAt: browser, configuration: config,
                       completionHandler: Self.browserOpenCompletion(onFailure: onFailure))
        return (page, browser)
    }

    // LaunchServices calls this block on a background queue. Construct it outside
    // the text view's main actor so even entry into the block is safe there.
    nonisolated static func browserOpenCompletion(
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) -> @Sendable (NSRunningApplication?, Error?) -> Void {
        return { @Sendable app, error in
            guard error != nil || app == nil else { return }
            let message = error?.localizedDescription ?? "默认浏览器未能打开页面。"
            Task { @MainActor in onFailure(message) }
        }
    }
}
