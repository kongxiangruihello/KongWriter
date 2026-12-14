import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct DraftWindow: View {
    @Binding var document: DraftDocument
    let fileURL: URL?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var workspace = WriterWorkspace.shared
    @State private var trackedURL: URL?
    @State private var workspacePosition: WriterWorkspace.Entry?
    @State private var showVersions = false
    @State private var showReviews = false
    @State private var reviewTarget: ReviewThread.Target?
    @State private var reviewParagraphRange: NSRange?
    @State private var pendingNoteReview: UUID?
    @State private var recoveryOwner = UUID()
    @State private var recoveryActive = false
    @State private var recoveryEntries: [RecoveryCheckpoint.Entry] = []
    @State private var recoverySheet = false
    @State private var recoveryPreview: DraftDocument?
    @State private var externalChange: String?
    @State private var activeChapter = 0
    @State private var editor: WriterTextView?
    @State private var selection = NSRange(location: 0, length: 0)
    @AppStorage("writerShowFormatBar") private var showFormatBar = true
    @State private var showOutline = true
    @State private var showInspector = false
    @State private var showSearch = false
    @State private var query = ""
    @State private var replacement = ""
    @State private var searchWholeManuscript = false
    @State private var searchRefresh: Task<Void, Never>?
    @State private var searchHits: [ManuscriptHit] = []
    @State private var confirmReplacement = false
    @State private var navigateOnChapterChange: NSRange?
    @State private var headingDepth = 3
    @State private var paragraphBefore = 0.0
    @State private var leftIndent = 24.0
    @State private var failure: String?
    @State private var notice: String?
    @State private var imported: DocxImport?
    @State private var importedPreview: Data?
    @State private var importedName: String?
    @State private var wordLayoutChanges: [String] = []
    @State private var preview: Data?
    @State private var showPreview = false
    @State private var fontName = ""
    @State private var size = 15.0
    @State private var lineSpace = 0.0
    @State private var paragraphSpace = 5.0
    @State private var showLibrary = false
    @State private var showCitationAudit = false
    @State private var citationFindings: [CitationFinding] = []
    @State private var showReferences = false
    @State private var referenceRefresh: Task<Void, Never>?
    @State private var referenceTargets: [ManuscriptReferences.Target] = []
    @AppStorage("writerDailySnapshots") private var dailySnapshots = true
    @AppStorage("writerExportSnapshots") private var exportSnapshots = true
    @AppStorage("writerSnapshotRetentionDays") private var snapshotRetention = 30
    @State private var lastDailySnapshot: Date?
    @AppStorage("writerSavedExportPresets") private var savedExportPresets = Data()
    @State private var presetName = ""
    @State private var exportContents = false
    @State private var exportNumbered = false
    @State private var exportAnonymous = false
    @State private var source = WriterSource()
    @State private var note = ""
    @State private var citeSource: UUID?
    @State private var citeVolume = ""
    @State private var citeEdition = ""
    @State private var citePage = ""
    @State private var sourceURL: URL?
    @State private var showTransferConfirmation = false
    @State private var exportChapters = Set<UUID>()
    @State private var exportIncludeBibliography = false
    @State private var exportScope: ExportScope = .word

    private enum ExportScope { case word, pdf }
    @State private var focusedNote: UUID?
    @State private var lastExport: URL?
    @State private var showExportComplete = false
    @Environment(\.undoManager) private var undoManager

    private var currentIndex: Int { min(activeChapter, document.chapters.count - 1) }
    private var chapter: Binding<WriterChapter> {
        let index = currentIndex
        return Binding(get: { document.chapters[index] }, set: { changed in
            guard document.chapters.indices.contains(index), document.chapters[index].id == changed.id else { return }
            document.chapters[index] = changed
        })
    }

    var body: some View {
        editorDialogs
            .onAppear(perform: prepareDocumentWindow)
            .onDisappear(perform: closeDocumentWindow)
            .onReceive(NotificationCenter.default.publisher(for: .writerRecoveryFailed)) {
                if let error = $0.object as? String { failure = "自动恢复写入失败。" + error }
            }
            .onChange(of: fileURL) { trackDocument(fileURL) }
            .onChange(of: editor) { restoreWorkspacePosition() }
            .onChange(of: query) { scheduleSearch() }
            .onChange(of: searchWholeManuscript) { scheduleSearch() }
            .onChange(of: activeChapter) { chapterDidChange() }
            .onChange(of: document) { old, _ in
                if writingHistoryTask == nil { archive(old) }
                writingHistoryTask?.cancel()
                writingHistoryTask = Task {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    archive(document)
                }
                if let fileURL { workspace.edited(fileURL, chapterName: document.chapters[currentIndex].title, historyID: nil) }
                documentDidChange()
            }
            .onChange(of: scenePhase) { if scenePhase == .active { inspectDiskVersion() } }
    }

    private var editorSheets: some View {
        writingArea
        .sheet(isPresented: $showPreview) {
            if let preview {
                VStack {
                    HStack {
                        Text(imported?.readOnly == true ? "DOCX 分页预览" : "A4 分页预览").font(.headline)
                        Spacer()
                        Button("关闭") { showPreview = false }
                    }.padding(.horizontal, 12).padding(.top, 12)
                    PagePreview(data: preview)
                }.frame(minWidth: 650, minHeight: 640)
            }
        }
        .sheet(isPresented: $showLibrary, onDismiss: {
            if let pendingNoteReview {
                self.pendingNoteReview = nil
                openReviews(for: .footnote(pendingNoteReview))
            }
        }) { library }
        .sheet(isPresented: $showVersions) {
            ManuscriptReviewView(draft: $document, suggestedName: fileURL?.deletingPathExtension().lastPathComponent ?? "文稿",
                                 saveCopy: saveVersionCopy, applyChange: applyComparedChange)
        }
        .sheet(isPresented: $showReviews) {
            ReviewThreadsView(document: $document, initialTarget: reviewTarget, add: addReview,
                              reply: replyToReview, toggleResolved: toggleReview, navigate: navigateReview)
        }
        .sheet(isPresented: $recoverySheet) { recovery }
        .sheet(isPresented: $showTransferConfirmation) { exportOptions }
        .sheet(isPresented: $showReferences) { referenceSheet }
        .sheet(isPresented: $showCitationAudit) { citationAuditSheet }
    }

    private var editorDialogs: some View {
        editorSheets
        .confirmationDialog("全部替换", isPresented: $confirmReplacement, titleVisibility: .visible) {
            Button("替换 \(searchHits.count) 处", role: .destructive, action: replaceAll)
        } message: {
            Text(replacementSummary)
        }
        .alert("DOCX 副本已导出", isPresented: $showExportComplete) {
            if let lastExport {
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([lastExport]) }
                Button("用默认应用打开") { NSWorkspace.shared.open(lastExport) }
            }
            Button("关闭", role: .cancel) {}
        }
        .alert("无法完成操作", isPresented: $failure.valuePresent) {
            Button("关闭") { failure = nil }
            Button("保存副本") { failure = nil; exportNative() }
        } message: { Text(failure ?? "") }
        .alert("KongWriter", isPresented: $notice.valuePresent) {
            Button("确定") { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private func prepareDocumentWindow() {
        trackDocument(fileURL)
        do {
            try FootnoteAnchors.migrate(&document)
            let id = RecoverySession.claim(document.manuscriptID ?? UUID(), owner: recoveryOwner, url: fileURL)
            if id != document.manuscriptID { document.manuscriptID = id }
            if fileURL != nil { captureDailySnapshot() }
        } catch { report(error) }
    }

    private func closeDocumentWindow() {
        if let trackedURL { workspace.closed(trackedURL) }
        if writingHistoryTask != nil { writingHistoryTask?.cancel(); archive(document) }
        workspace.persist()
        trackedURL = nil
        referenceRefresh?.cancel()
        searchRefresh?.cancel()
        if let id = document.manuscriptID {
            do { try RecoveryCheckpoint.flush(id); RecoverySession.end(id) }
            catch { RecoveryCheckpoint.notify(error) }
            RecoverySession.release(id, owner: recoveryOwner)
        }
    }

    private func chapterDidChange() {
        if !searchWholeManuscript { refreshSearch() }
        if let range = navigateOnChapterChange {
            navigateOnChapterChange = nil
            Task { @MainActor in editor?.navigate(range) }
        }
        restoreWorkspacePosition()
    }

    @State private var writingHistoryTask: Task<Void, Never>?
    private func archive(_ draft: DraftDocument) {
        guard let id = draft.manuscriptID else { return }
        let name = fileURL?.deletingPathExtension().lastPathComponent ?? draft.chapters[0].title
        Task {
            do { try await WritingHistory.shared.record(id: id, name: name, suffix: "kongwriter", bytes: try await Task.detached(priority: .utility) { try draft.verifiedBytes() }.value) }
            catch { report(error) }
        }
    }

    private func documentDidChange() {
        preview = nil
        scheduleSearch()
        let name = fileURL?.deletingPathExtension().lastPathComponent ?? importedName ?? document.chapters[0].title
        if !recoveryActive, let id = document.manuscriptID {
            RecoverySession.begin(id)
            recoveryActive = true
        }
        RecoveryCheckpoint.schedule(document, name: name)
        if fileURL != nil { captureDailySnapshot() }
        scheduleReferenceRefresh()
    }

    private func scheduleReferenceRefresh() {
        referenceRefresh?.cancel()
        guard document.chapters.contains(where: { $0.containsCrossReferences == true }) else { return }
        referenceRefresh = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(900))
                guard editor?.hasMarkedText() != true else { return }
                let caret = editor?.selectedRange()
                let revised = try ManuscriptReferences.refresh(document)
                if revised != document {
                    document = revised
                    if let caret { Task { @MainActor in
                        guard let editor, caret.location <= (editor.string as NSString).length else { return }
                        editor.setSelectedRange(NSRange(location: caret.location, length: 0))
                    } }
                }
            } catch is CancellationError {} catch { report(error) }
        }
    }

    private func captureDailySnapshot() {
        guard dailySnapshots, lastDailySnapshot.map({ !Calendar.current.isDateInToday($0) }) ?? true else { return }
        lastDailySnapshot = .now
        let draft = document
        let days = snapshotRetention
        Task { @MainActor in
            do { try await Task.detached(priority: .utility) {
                try ManuscriptVersions().capture(draft, kind: "每日", retainDays: days)
            }.value } catch { report(error) }
        }
    }

    private var writingArea: some View {
        VStack(spacing: 0) {
            editorToolbar
            Divider()
            if showFormatBar {
                FormatBar(editor: imported?.readOnly == true ? nil : editor, selection: selection)
                Divider()
            }
            HSplitView {
                if showOutline { outline.frame(minWidth: 160, idealWidth: 210, maxWidth: 340) }
                VStack(spacing: 0) {
                    if showSearch { searchBar }
                    if let externalChange {
                        HStack {
                            Text(externalChange).font(.callout)
                            Spacer()
                            Button("另存副本", action: exportNative)
                        }.padding(8).background(.yellow.opacity(0.12))
                    }
                    if let imported, imported.readOnly {
                        HStack(spacing: 10) {
                            Text("DOCX 分页预览 · 只读").font(.headline)
                            Spacer()
                            Button("兼容性详情") {
                                notice = imported.unsupported.joined(separator: "、")
                            }
                            Button("关闭预览", action: closeWordPreview)
                        }.padding(10)
                        Divider()
                        if let importedPreview {
                            PagePreview(data: importedPreview)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("无法生成分页，以下为文档文字。").font(.callout)
                                    Text(imported.text.string).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding()
                            }
                        }
                    } else {
                        if showFormatBar { ParagraphRuler(editor: editor, selection: selection) }
                        EditorView(chapter: chapter, editorView: $editor, didSelect: { trackSelection($0) },
                                   openNote: { id in focusedNote = id; showLibrary = true },
                                   openReference: navigateReference,
                                   notesForCopy: notesForClipboard, restorePastedNotes: mergeNotes) {
                            error in report(error)
                        }
                    }
                }.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                if showInspector { inspector.frame(minWidth: 200, idealWidth: 245, maxWidth: 350) }
            }
            Divider()
            WritingSaveStatus(editor: editor, url: fileURL, copy: exportNative)
            HStack {
                Text("第 \(currentIndex + 1) / \(document.chapters.count) 章")
                Spacer()
                Text(statistics).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6)
        }
        .frame(minWidth: 600, minHeight: 430)
        .dropDestination(for: URL.self) { urls, _ in KongWriterWordDocument.openDropped(urls) }
    }

    private enum ToolbarCommand: CaseIterable, Hashable {
        case export, imported, formatBar, preview, library, review, inspector
    }

    var editorToolbar: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((0...ToolbarCommand.allCases.count).reversed(), id: \.self) { count in
                editorToolbarRow(visibleCount: count)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: SourceEditor.toolbarHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .background(.bar)
    }

    private func editorToolbarRow(visibleCount: Int) -> some View {
        let visible = Set(ToolbarCommand.allCases.prefix(visibleCount))
        return ToolbarItems {
            Button { showOutline.toggle() } label: { Label("大纲", systemImage: "sidebar.left") }
                .foregroundStyle(showOutline ? Color.accentColor : Color.primary)
            if visible.contains(.imported) { editorToolbarCommand(.imported, inMenu: false) }
            if visible.contains(.export) { editorToolbarCommand(.export, inMenu: false) }
            Menu {
                ForEach(WriterParagraphStyle.allCases) { style in
                    Button(style.title) { editor?.useStyle(style) }
                }
                Divider()
                Button("清除格式") { editor?.resetFormatting() }
                Button("粘贴纯文本") { editor?.pasteAsPlainText(nil) }
            } label: { Label("段落样式", systemImage: "textformat") }
            if visible.contains(.formatBar) { editorToolbarCommand(.formatBar, inMenu: false) }
            Button { showSearch.toggle() } label: { Label("查找与替换", systemImage: "magnifyingglass") }

            ForEach([ToolbarCommand.preview, .library, .review, .inspector].filter(visible.contains), id: \.self) { command in
                editorToolbarCommand(command, inMenu: false)
            }

            Menu {
                let hidden = ToolbarCommand.allCases.dropFirst(visibleCount)
                if !hidden.isEmpty {
                    ForEach(hidden, id: \.self) { command in editorToolbarCommand(command, inMenu: true) }
                    Divider()
                }
                Button("文稿首页") { openWindow(id: WriterHome.windowID) }
                if let url = fileURL {
                    Button(workspace.entry(for: url)?.favorite == true ? "取消收藏本文稿" : "收藏本文稿") {
                        workspace.toggleFavorite(url)
                    }
                }
                WriterUpdateMenuItem()
                Button("恢复文稿检查点…", action: openRecovery)
            } label: { Label("更多", systemImage: "ellipsis.circle") }
            .help("更多文稿操作")
        }
    }

    @ViewBuilder private func editorToolbarCommand(_ command: ToolbarCommand, inMenu: Bool) -> some View {
        switch command {
        case .imported: importMenu(icon: !inMenu)
        case .export: exportMenu(icon: !inMenu)
        case .review: reviewMenu(icon: !inMenu)
        case .formatBar:
            if inMenu { Toggle("格式工具栏", isOn: $showFormatBar) }
            else {
                Button { showFormatBar.toggle() } label: { Label("格式工具栏", systemImage: "textformat") }
                    .foregroundStyle(showFormatBar ? Color.accentColor : Color.primary)
            }
        case .preview:
            if inMenu { Button("分页预览", action: presentPages) }
            else { Button(action: presentPages) { Label("分页预览", systemImage: "doc.richtext") } }
        case .library:
            if inMenu { Button("脚注与文献") { showLibrary = true } }
            else { Button { showLibrary = true } label: { Label("脚注与文献", systemImage: "books.vertical") } }
        case .inspector:
            if inMenu { Toggle("检查器", isOn: $showInspector) }
            else {
                Button { showInspector.toggle() } label: { Label("检查器", systemImage: "sidebar.right") }
                    .foregroundStyle(showInspector ? Color.accentColor : Color.primary)
            }
        }
    }

    private func importMenu(icon: Bool) -> some View {
        Menu {
            Button("导入 DOCX 或 TXT…", action: openTransfer)
            Button("粘贴 KongFolio 原文与出处") { pasteFolioExcerpt(asNote: false) }
            Button("粘贴原文，出处入脚注") { pasteFolioExcerpt(asNote: true) }
            Button("导入结构化摘录 JSON…", action: importExcerpt)
        } label: {
            if icon { Label("导入", systemImage: "square.and.arrow.down") }
            else { Text("导入") }
        }
    }

    private func exportMenu(icon: Bool) -> some View {
        Menu {
            Button("导出 Word 副本…") { prepareExport(.word) }
            Button("导出 TXT…", action: exportText)
            Button("导出 PDF…") { prepareExport(.pdf) }
            Button("保存 KongWriter 副本…", action: exportNative)
        } label: {
            if icon { Label("导出", systemImage: "square.and.arrow.up") }
            else { Text("导出") }
        }
    }

    private func reviewMenu(icon: Bool) -> some View {
        Menu {
            Button("版本快照与两稿对照…") { showVersions = true }
            Button("查看批注…") { openReviews(for: nil) }
            Button("批注当前段落…") { openParagraphReview() }
        } label: {
            if icon { Label("审阅", systemImage: "text.bubble") }
            else { Text("审阅") }
        }
    }

    private var outline: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("章节与大纲").font(.headline)
                Spacer()
                Button { showOutline = false } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    .accessibilityLabel("关闭大纲")
            }.padding(10)
            List {
                Section("章节") {
                    ForEach(Array(document.chapters.enumerated()), id: \.element.id) { index, item in
                        Button {
                            imported = nil
                            activeChapter = index
                        } label: {
                            HStack {
                                Text(item.title)
                                if let progress = item.progress {
                                    Text(progress.rawValue).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }.buttonStyle(.plain)
                            .foregroundStyle(index == currentIndex ? Color.accentColor : Color.primary)
                            .draggable(item.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard let first = items.first, let key = UUID(uuidString: first),
                                      let from = document.chapters.firstIndex(where: { $0.id == key }) else { return false }
                                return reorderChapter(from: from, to: index)
                            }

                    }
                }
                Section("本章标题") {
                    Picker("显示层级", selection: $headingDepth) {
                        Text("一级").tag(1)
                        Text("二级").tag(2)
                        Text("三级").tag(3)
                    }.pickerStyle(.segmented)
                    let currentHeading = headingItems.last { $0.offset <= selection.location }?.offset
                    ForEach(headingItems.filter { $0.level <= headingDepth }, id: \.offset) { item in
                        Button(item.title) { editor?.navigate(NSRange(location: item.offset, length: 0)) }
                            .buttonStyle(.plain).padding(.leading, CGFloat(max(0, item.level - 1)) * 8)
                            .foregroundStyle(currentHeading == item.offset ? Color.accentColor : Color.primary)
                    }
                }
            }.listStyle(.sidebar)
            HStack {
                Button { addChapter() } label: { Image(systemName: "plus") }.help("添加章节")
                Button { moveChapter(-1) } label: { Image(systemName: "arrow.up") }.disabled(currentIndex == 0).help("上移章节")
                Button { moveChapter(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(currentIndex + 1 >= document.chapters.count).help("下移章节")
                Spacer()
                Menu("章节工具") {
                    Button("在光标处拆分本章", action: splitChapter)
                    Button("生成或刷新全稿目录", action: insertTOC)
                }
            }.padding(8)
        }
    }

    private var inspector: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("格式与页面").font(.headline)
                Spacer()
                Button { showInspector = false } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    .accessibilityLabel("关闭检查器")
            }
            Form {
                TextField("章名", text: chapter.title)
                Picker("写作状态", selection: Binding(
                    get: { chapter.wrappedValue.progress ?? .planning },
                    set: { chapter.wrappedValue.progress = $0 }
                )) { ForEach(ChapterProgress.allCases) { Text($0.rawValue).tag($0) } }
                TextField("本章备忘", text: Binding(
                    get: { chapter.wrappedValue.memo ?? "" },
                    set: { chapter.wrappedValue.memo = $0.isEmpty ? nil : $0 }
                ), axis: .vertical).lineLimit(2...5)
                TextField("字体名称", text: $fontName, prompt: Text("系统字体"))
                Stepper("字号 \(Int(size)) pt", value: $size, in: 8...72)
                Stepper("行间距 \(Int(lineSpace)) pt", value: $lineSpace, in: 0...36)
                Stepper("段前间距 \(Int(paragraphBefore)) pt", value: $paragraphBefore, in: 0...48)
                Stepper("段后间距 \(Int(paragraphSpace)) pt", value: $paragraphSpace, in: 0...48)
                Stepper("引文缩进 \(Int(leftIndent)) pt", value: $leftIndent, in: 0...96, step: 4)
                Button("应用格式") {
                    editor?.updateFormatting(font: NSFont(name: fontName, size: size) ?? .systemFont(ofSize: size),
                                             lineSpacing: lineSpace, paragraphSpacing: paragraphSpace,
                                             paragraphBefore: paragraphBefore)
                }
                Button("将选区设为自定义引文") {
                    editor?.useStyle(.quotation)
                    editor?.updateFormatting(font: NSFont(name: fontName, size: size) ?? .systemFont(ofSize: size),
                                             lineSpacing: lineSpace, paragraphSpacing: paragraphSpace,
                                             paragraphBefore: paragraphBefore, leftIndent: leftIndent)
                }
                Toggle("PDF 自动生成目录", isOn: Binding(
                    get: { document.includeContentsInPDF ?? false },
                    set: { document.includeContentsInPDF = $0 }
                ))
                Toggle("脚注按章重新编号", isOn: Binding(
                    get: { document.restartFootnotesByChapter == true },
                    set: { document.restartFootnotesByChapter = $0 }
                ))
                Toggle("本章重新编号", isOn: Binding(
                    get: { chapter.wrappedValue.restartPageNumber != nil },
                    set: { chapter.wrappedValue.restartPageNumber = $0 ? 1 : nil }
                ))
                if let number = chapter.wrappedValue.restartPageNumber {
                    Stepper("本章起始页码 \(number)", value: Binding(
                        get: { chapter.wrappedValue.restartPageNumber ?? 1 },
                        set: { chapter.wrappedValue.restartPageNumber = $0 }
                    ), in: 1...9999)
                }
                Stepper("A4 页边距 \(Int(document.margin)) pt", value: $document.margin, in: 36...144, step: 4)
                pageLayoutSettings
                DisclosureGroup("自动版本快照") {
                    Toggle("每日快照", isOn: $dailySnapshots)
                    Toggle("导出前保存快照", isOn: $exportSnapshots)
                    Stepper("保留自动快照 \(snapshotRetention) 天", value: $snapshotRetention, in: 1...365)
                }
            }
            Spacer()
        }.padding(10)
    }

    private var pageLayoutSettings: some View {
        DisclosureGroup("页眉页脚与页码（PDF）") {
            WriterPageLayoutControls(layout: Binding(
                get: { document.pageLayout ?? .init() },
                set: { document.pageLayout = $0 }
            ))
            Toggle("本章使用独立页眉页脚与页码", isOn: Binding(
                get: { chapter.wrappedValue.pageLayout != nil },
                set: { chapter.wrappedValue.pageLayout = $0 ? document.pageLayout ?? .init() : nil }
            ))
            if chapter.wrappedValue.pageLayout != nil {
                WriterPageLayoutControls(layout: Binding(
                    get: { chapter.wrappedValue.pageLayout ?? .init() },
                    set: { chapter.wrappedValue.pageLayout = $0 }
                ))
            }
        }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("查找", text: $query).onSubmit { nextMatch() }
                Toggle("全稿", isOn: $searchWholeManuscript).toggleStyle(.checkbox)
                Text("\(searchHits.count) 处").font(.caption)
                Button("下一处", action: nextMatch).disabled(searchHits.isEmpty)
                TextField("替换为", text: $replacement)
                Button("替换", action: replaceMatch).disabled(searchHits.isEmpty)
                Button("全部替换") { confirmReplacement = true }.disabled(searchHits.isEmpty)
                Button { showSearch = false } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭查找")
            }
            if searchWholeManuscript && !searchHits.isEmpty {
                let grouped = Dictionary(grouping: searchHits, by: \.chapter)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(grouped.keys.sorted(), id: \.self) { index in
                            if let first = grouped[index]?.first, document.chapters.indices.contains(index) {
                                Button("\(document.chapters[index].title)（\(grouped[index]?.count ?? 0)）") {
                                    navigate(first)
                                }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
        }.padding(7)
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("脚注与文献").font(.headline)
                Spacer()
                Button("关闭") { showLibrary = false }
            }
            let captions = noteCaptions()
            HSplitView {
                VStack(alignment: .leading) {
                    TextField("脚注内容", text: $note, axis: .vertical)
                    Button("在光标处插入脚注", action: addNote).disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("正文脚注以 ⁎ 标记，PDF 和 Word 依正文顺序自动编号。")
                        .font(.caption).foregroundStyle(.secondary)
                    List {
                        ForEach($document.notes) { $item in
                            HStack {
                                Button(captions[item.id] ?? "未引用") { navigateNote(item.id) }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(focusedNote == item.id ? Color.accentColor : Color.primary)
                                TextField("注释", text: $item.text, axis: .vertical)
                                let sourceLinks = item.sourceLinks ?? [item.sourceURL ?? document.sources.first { $0.id == item.sourceID }?.url ?? ""]
                                ForEach(Array(sourceLinks.enumerated()), id: \.offset) { index, raw in
                                    if let url = folioURL(raw) {
                                        Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                                            .accessibilityLabel("在 KongFolio 中打开出处 \(index + 1)")
                                    }
                                }
                                Button {
                                    pendingNoteReview = item.id
                                    showLibrary = false
                                } label: { Image(systemName: "text.bubble") }
                                    .buttonStyle(.plain).accessibilityLabel("批注脚注")
                                Button { removeNote(item.id) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.plain).accessibilityLabel("删除脚注")
                            }
                        }
                    }
                }.frame(minWidth: 270)
                VStack(alignment: .leading) {
                    Picker("文献类型", selection: Binding(
                        get: { source.kind ?? .book },
                        set: { source.kind = $0 }
                    )) { ForEach(WriterSource.Kind.allCases) { Text($0.rawValue).tag($0) } }
                    TextField("作者", text: $source.author)
                    TextField("书名或篇名", text: $source.title)
                    TextField("卷次", text: $source.volume)
                    TextField("版本或出版信息", text: $source.edition)
                    TextField("页码", text: $source.page)
                    Button("加入文献") {
                        document.sources.append(source)
                        source = WriterSource()
                    }.disabled(source.title.isEmpty)
                    HStack {
                        Button("导入 BibTeX 或 RIS…", action: importCitations)
                        Button("导出文献 TXT…", action: exportBibliography).disabled(document.sources.isEmpty)
                    }
                    if !document.sources.isEmpty {
                        Picker("从文献生成脚注", selection: $citeSource) {
                            Text("选择文献").tag(nil as UUID?)
                            ForEach(document.sources) { Text($0.title).tag(Optional($0.id)) }
                        }
                        if let item = document.sources.first(where: { $0.id == citeSource }) {
                            HStack {
                                TextField("卷次", text: $citeVolume, prompt: Text(item.volume))
                                TextField("版本", text: $citeEdition, prompt: Text(item.edition))
                                TextField("页码、篇章或条目", text: $citePage, prompt: Text(item.page))
                            }
                            Button("插入文献脚注") {
                                let citation = item.citation(
                                    volume: citeVolume.isEmpty ? item.volume : citeVolume,
                                    edition: citeEdition.isEmpty ? item.edition : citeEdition,
                                    page: citePage.isEmpty ? item.page : citePage
                                )
                                if insertNote(citation, sourceID: item.id, sourceURL: item.url,
                                              citationLocator: citePage.isEmpty ? item.page : citePage) {
                                    citeVolume = ""
                                    citeEdition = ""
                                    citePage = ""
                                    showLibrary = false
                                }
                            }
                        }
                    }
                    List($document.sources) { $item in
                        VStack(alignment: .leading) {
                            TextField("作者", text: $item.author)
                            TextField("书名", text: $item.title)
                            TextField("卷次", text: $item.volume)
                            TextField("版本", text: $item.edition)
                            TextField("页码", text: $item.page)
                            Button("插入引文") { insertText(item.citation); showLibrary = false }
                        }
                    }
                }.frame(minWidth: 270)
            }
        }.padding().frame(minWidth: 620, minHeight: 380)
    }

    private var headingItems: [(offset: Int, title: String, level: Int)] {
        guard let text = try? document.chapters[currentIndex].attributedText() else { return [] }
        return headings(in: text)
    }

    private var statistics: String {
        guard let storage = editor?.textStorage else { return "0 字" }
        let range = selection
        if range.length > 0 && range.location <= storage.length && range.length <= storage.length - range.location {
            return "选区 \(WritingMetrics.measure((storage.string as NSString).substring(with: range))) 字"
        }
        return "本章 \(editor?.metrics.count ?? 0) 字"
    }

    private var replacementSummary: String {
        let groups = Dictionary(grouping: searchHits, by: \.chapter)
        return groups.keys.sorted().compactMap { index in
            guard document.chapters.indices.contains(index) else { return nil }
            return "\(document.chapters[index].title)：\(groups[index]?.count ?? 0) 处"
        }.joined(separator: "\n")
    }

    private func scheduleSearch() {
        searchRefresh?.cancel()
        if query.isEmpty { searchHits = []; return }
        searchRefresh = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard editor?.hasMarkedText() != true else { return }
            refreshSearch()
        }
    }

    private func refreshSearch() {
        searchHits = ManuscriptSearch.find(query, in: document, only: searchWholeManuscript ? nil : currentIndex)
    }

    private func fontTrait(_ trait: NSFontTraitMask) -> Bool {
        guard let font = editor?.typingAttributes[.font] as? NSFont else { return false }
        return NSFontManager.shared.traits(of: font).contains(trait)
    }

    private func headings(in text: NSAttributedString) -> [(offset: Int, title: String, level: Int)] {
        let value = text.string as NSString
        var results: [(Int, String, Int)] = []
        var location = 0
        while location < value.length {
            let span = value.paragraphRange(for: NSRange(location: location, length: 0))
            let level = DocxTransfer.semanticStyle(in: text, at: location).headingLevel
            if level > 0 {
                let title = value.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { results.append((location, title, level)) }
            }
            location = NSMaxRange(span)
        }
        return results
    }

    private func navigate(_ hit: ManuscriptHit) {
        guard document.chapters.indices.contains(hit.chapter) else { return }
        if hit.chapter == currentIndex {
            editor?.navigate(hit.range)
        } else {
            navigateOnChapterChange = hit.range
            activeChapter = hit.chapter
        }
    }

    private func nextMatch() {
        if let hit = searchHits.first(where: { $0.chapter > currentIndex ||
            ($0.chapter == currentIndex && $0.range.location >= NSMaxRange(selection)) }) ?? searchHits.first {
            navigate(hit)
        }
    }

    private func replaceMatch() {
        guard imported?.readOnly != true, let editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        guard searchHits.contains(where: { $0.chapter == currentIndex && $0.range == range }) else { nextMatch(); return }
        editor.insertText(replacement, replacementRange: range)
    }

    private func replaceAll() {
        guard imported?.readOnly != true, editor?.hasMarkedText() != true else { return }
        do {
            let verified = ManuscriptSearch.find(query, in: document, only: searchWholeManuscript ? nil : currentIndex)
            guard verified == searchHits else {
                searchHits = verified
                throw WordTransferError.incompatible("文稿内容已变动，请重新确认替换范围。")
            }
            let revised = try ManuscriptSearch.replacing(verified, with: replacement, in: document)
            performDocumentEdit(revised, name: "全部替换")
        } catch { report(error) }
    }

    private func addChapter() {
        var item = WriterChapter()
        item.title = "第 \(document.chapters.count + 1) 章"
        document.chapters.append(item)
        activeChapter = document.chapters.count - 1
    }

    private func moveChapter(_ delta: Int) {
        let index = currentIndex
        let next = index + delta
        guard document.chapters.indices.contains(next) else { return }
        _ = reorderChapter(from: index, to: next)
    }

    private func reorderChapter(from: Int, to: Int) -> Bool {
        guard document.chapters.indices.contains(from), document.chapters.indices.contains(to), from != to else {
            return false
        }
        let chapter = document.chapters.remove(at: from)
        document.chapters.insert(chapter, at: to)
        activeChapter = to
        return true
    }

    private func splitChapter() {
        do {
            let source = try document.chapters[currentIndex].attributedText()
            let offset = selection.location
            guard offset > 0, offset < source.length else {
                throw WordTransferError.incompatible("请把光标放在本章正文内部。")
            }
            var head = document.chapters[currentIndex]
            var tail = WriterChapter(title: head.title + "（续）")
            try head.update(from: source.attributedSubstring(from: NSRange(location: 0, length: offset)))
            try tail.update(from: source.attributedSubstring(from: NSRange(location: offset, length: source.length - offset)))
            document.chapters[currentIndex] = head
            document.chapters.insert(tail, at: currentIndex + 1)
            activeChapter = currentIndex + 1
        } catch { report(error) }
    }

    private func insertTOC() {
        do {
            let content = document.chapters.filter { $0.isGeneratedContents != true }
            var lines: [String] = []
            for chapter in content {
                if content.count > 1 { lines.append(chapter.title) }
                let items = headings(in: try chapter.attributedText())
                lines += items.map { entry in
                    String(repeating: "　", count: entry.level - 1 + (content.count > 1 ? 1 : 0)) + entry.title
                }
            }
            guard !lines.isEmpty else {
                throw WordTransferError.incompatible("先为相应段落设置标题样式。")
            }
            var revised = document
            let existing = revised.chapters.firstIndex { $0.isGeneratedContents == true }
            var contents = existing.map { revised.chapters[$0] } ?? WriterChapter(title: "目录")
            contents.isGeneratedContents = true
            try contents.update(from: NSAttributedString(string: lines.joined(separator: "\n"),
                                                        attributes: WriterParagraphStyle.body.attributes()))
            let index = existing ?? 0
            if existing == nil { revised.chapters.insert(contents, at: index) }
            else { revised.chapters[index] = contents }
            performDocumentEdit(revised, name: "刷新目录")
            activeChapter = index
        } catch { report(error) }
    }

    private func openCitationAudit() {
        citationFindings = CitationAudit.findings(in: document)
        showCitationAudit = true
    }

    private var citationAuditSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("脚注与引文核对").font(.headline)
            if citationFindings.isEmpty {
                ContentUnavailableView("未发现需要核对的项目", systemImage: "checkmark.circle")
            } else {
                List(citationFindings) { item in
                    if let note = item.note {
                        Button(item.text) {
                            showCitationAudit = false
                            navigateNote(note)
                        }.buttonStyle(.plain)
                    } else {
                        Text(item.text)
                    }
                }
            }
            HStack {
                Spacer()
                Button("关闭") { showCitationAudit = false }
            }
        }.padding(18).frame(minWidth: 510, minHeight: 320)
    }

    private func openReferencePicker() {
        do {
            referenceTargets = try ManuscriptReferences.targets(in: document)
            showReferences = true
        } catch { report(error) }
    }

    private var referenceSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("交叉引用").font(.headline)
            List(referenceTargets) { target in
                Button(target.label) {
                    showReferences = false
                    insertReference(target)
                }.buttonStyle(.plain)
            }
            Button("关闭") { showReferences = false }
        }.padding(16).frame(minWidth: 460, minHeight: 330)
    }

    private func insertReference(_ target: ManuscriptReferences.Target) {
        guard let editor, !editor.hasMarkedText(), imported?.readOnly != true,
              let targetIndex = document.chapters.firstIndex(where: { $0.id == target.chapter }) else { return }
        do {
            let selection = editor.selectedRange()
            var revised = document
            if let range = target.range {
                let anchored = NSMutableAttributedString(attributedString: try revised.chapters[targetIndex].attributedText())
                guard NSMaxRange(range) <= anchored.length else { return }
                anchored.addAttribute(.writerHeadingReference, value: target.id.uuidString, range: range)
                try revised.chapters[targetIndex].update(from: anchored)
            }
            let text = NSMutableAttributedString(attributedString: try revised.chapters[currentIndex].attributedText())
            guard NSMaxRange(selection) <= text.length else { return }
            var attributes = editor.typingAttributes
            attributes[.link] = ManuscriptReferences.url(for: target.id)
            attributes[.writerHeadingReference] = nil
            text.replaceCharacters(in: selection, with: NSAttributedString(string: "见" + target.label, attributes: attributes))
            try revised.chapters[currentIndex].update(from: text)
            performDocumentEdit(revised, name: "插入交叉引用")
        } catch { report(error) }
    }

    private func refreshReferences() {
        do {
            let revised = try ManuscriptReferences.refresh(document)
            if revised != document { performDocumentEdit(revised, name: "刷新交叉引用") }
            let missing = try ManuscriptReferences.missing(in: revised)
            if !missing.isEmpty { notice = "这些章节含有目标缺失的交叉引用：\(missing.joined(separator: "、"))" }
        } catch { report(error) }
    }

    private func navigateReference(_ id: UUID) {
        do {
            guard let target = try ManuscriptReferences.targets(in: document).first(where: { $0.id == id }),
                  let index = document.chapters.firstIndex(where: { $0.id == target.chapter }) else {
                notice = "这个交叉引用的章节或标题已移除。"
                return
            }
            let range = target.range ?? NSRange(location: 0, length: 0)
            if index == currentIndex { editor?.navigate(range) }
            else { navigateOnChapterChange = range; activeChapter = index }
        } catch { report(error) }
    }

    private func insertText(_ text: String) {
        guard let editor, imported?.readOnly != true else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func notesForClipboard(_ ids: [UUID]) -> [WriterNote] {
        let selected = Set(ids)
        return document.notes.filter { selected.contains($0.id) }
    }

    private func mergeNotes(_ additions: [WriterNote]) {
        var existing = Set(document.notes.map(\.id))
        var next = (document.notes.map(\.number).max() ?? 0) + 1
        for var note in additions where existing.insert(note.id).inserted {
            note.number = next
            document.notes.append(note)
            next += 1
        }
    }

    private func noteCaptions() -> [UUID: String] {
        if document.restartFootnotesByChapter != true {
            return FootnoteAnchors.numbers(for: document).mapValues { "注 \($0)" }
        }
        var captions: [UUID: String] = [:]
        for (index, chapter) in document.chapters.enumerated() {
            guard let text = try? chapter.attributedText() else { continue }
            for (id, number) in FootnoteAnchors.numbers(in: text) where captions[id] == nil {
                captions[id] = "第 \(index + 1) 章 · 注 \(number)"
            }
        }
        return captions
    }

    private func addNote() {
        guard insertNote(note) else { return }
        note = ""
        showLibrary = false
    }

    @discardableResult
    private func insertNote(_ text: String, sourceID: UUID? = nil, sourceURL: String? = nil,
                            sourceLinks: [String]? = nil, citationLocator: String? = nil) -> Bool {
        guard let editor, imported?.readOnly != true, !editor.hasMarkedText() else { return false }
        let item = WriterNote(number: (document.notes.map(\.number).max() ?? 0) + 1, text: text,
                              sourceID: sourceID, sourceURL: sourceURL, sourceLinks: sourceLinks, citationLocator: citationLocator)
        let selection = editor.selectedRange()
        let insertion = NSRange(location: NSMaxRange(selection), length: 0)
        let attributes = editor.typingAttributes
        editor.insertText(FootnoteAnchors.symbol(item.id, attributes: attributes), replacementRange: insertion)
        var next = attributes
        next[.link] = nil
        next[.superscript] = nil
        editor.typingAttributes = next
        document.notes.append(item)
        return true
    }

    private func navigateNote(_ id: UUID) {
        for (index, chapter) in document.chapters.enumerated() {
            guard let text = try? chapter.attributedText(),
                  let location = FootnoteAnchors.locations(in: text).first(where: { $0.0 == id }) else { continue }
            activeChapter = index
            showLibrary = false
            Task { @MainActor in editor?.navigate(location.1) }
            return
        }
    }

    private func removeNote(_ id: UUID) {
        do {
            var revised = document
            for index in revised.chapters.indices {
                let text = NSMutableAttributedString(attributedString: try revised.chapters[index].attributedText())
                let anchorRanges = FootnoteAnchors.locations(in: text).filter { $0.0 == id }
                for (_, range) in anchorRanges.reversed() { text.deleteCharacters(in: range) }
                if !anchorRanges.isEmpty { try revised.chapters[index].update(from: text) }
            }
            revised.notes.removeAll { $0.id == id }
            performDocumentEdit(revised, name: "删除脚注")
        } catch { report(error) }
    }

    private func pasteFolioExcerpt(asNote: Bool) {
        do {
            guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
                throw WordTransferError.incompatible("请在 KongFolio 使用「原文与出处」，再回到此处粘贴。")
            }
            var richLinks: [URL] = []
            if let rtf = NSPasteboard.general.data(forType: .rtf), let value = try? DraftDocument.decode(rtf) {
                value.enumerateAttribute(.link, in: NSRange(location: 0, length: value.length)) { item, _, _ in
                    if let url = folioURL((item as? URL)?.absoluteString ?? item as? String) { richLinks.append(url) }
                }
            }
            var seen = Set<URL>()
            let links = richLinks.filter { seen.insert($0).inserted }
            let lines = text.split(whereSeparator: \.isNewline)
            let citation = try NSRegularExpression(pattern: #"^(?:(.*?)：)?《(.+?)》(.*?)，PDF 第 ([0-9]+) 页(.*)$"#)
            var records: [WriterSource] = []
            var quoteLines: [String] = []
            var citationLines: [String] = []
            var pendingLink: Int?
            for line in lines {
                if let link = folioURL(String(line)) {
                    if let pendingLink { records[pendingLink].url = link.absoluteString }
                    pendingLink = nil
                    continue
                }
                pendingLink = nil
                let source = String(line) as NSString
                guard let match = citation.firstMatch(in: String(line), range: NSRange(location: 0, length: source.length)) else {
                    quoteLines.append(String(line))
                    continue
                }
                citationLines.append(String(line))
                func value(_ index: Int) -> String {
                    let range = match.range(at: index)
                    return range.location == NSNotFound ? "" : source.substring(with: range)
                }
                records.append(WriterSource(author: value(1), title: value(2),
                                            edition: value(3).trimmingCharacters(in: CharacterSet(charactersIn: "， ")),
                                            page: "PDF 第 \(value(4)) 页" + value(5)))
                pendingLink = records.count - 1
            }
            guard !records.isEmpty else {
                throw WordTransferError.incompatible("剪贴板中未识别到 KongFolio 的 PDF 页码行。请使用「原文与出处」复制。")
            }
            if links.count == records.count {
                for index in records.indices where records[index].url.isEmpty { records[index].url = links[index].absoluteString }
            }
            guard editor != nil, imported?.readOnly != true else { return }
            if asNote {
                guard !quoteLines.isEmpty else {
                    throw WordTransferError.incompatible("剪贴板只有出处，请先在 KongFolio 复制带原文的摘录。")
                }
                insertText(quoteLines.joined(separator: "\n"))
                let single = records.count == 1 ? records.first : nil
                let retained = records.map(\.url).filter { !$0.isEmpty }
                guard insertNote(citationLines.joined(separator: "\n"), sourceID: single?.id,
                                 sourceURL: single?.url, sourceLinks: retained.isEmpty ? nil : retained) else { return }
            } else {
                insertText(text)
            }
            document.sources.append(contentsOf: records)
        } catch { report(error) }
    }

    private func folioURL(_ raw: String?) -> URL? {
        guard let raw, let components = URLComponents(string: raw),
              components.scheme == "kongfolio", components.host == "source",
              components.queryItems?.contains(where: { $0.name == "ref" && $0.value?.isEmpty == false }) == true else { return nil }
        return components.url
    }

    private func importCitations() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["bib", "bibtex", "ris"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try ManuscriptVersions.read(url, limit: 4 * 1024 * 1024)
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            let records = try CitationImport.read(text, extension: url.pathExtension)
            var revised = document
            for item in records where !revised.sources.contains(where: { $0.author == item.author && $0.title == item.title && $0.edition == item.edition }) {
                revised.sources.append(item)
            }
            performDocumentEdit(revised, name: "导入文献")
        } catch { report(error) }
    }

    private func exportBibliography() {
        do {
            let bibliography = document.sources.enumerated().map { "\($0.offset + 1). \($0.element.citation)" }.joined(separator: "\n")
            try export(type: .plainText, name: "参考文献.txt") { try DocxTransfer.writeExclusive(Data(bibliography.utf8), to: $0) }
        } catch { report(error) }
    }

    private func openTransfer() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wordOpenXML, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if url.pathExtension.lowercased() == "docx" {
                let result = try DocxTransfer.read(url)
                wordLayoutChanges = result.changes
                if result.readOnly {
                    importedPreview = result.preview.flatMap { try? PageComposer.pdf(for: $0) }
                    imported = result
                } else {
                    try installImport(result.text, name: url.deletingPathExtension().lastPathComponent)
                    mergeNotes(result.notes)
                    sourceURL = url
                    if !result.changes.isEmpty {
                        notice = "可编辑并导出。以下版面可能变化：\n" + result.changes.joined(separator: "、")
                    }
                }
            } else {
                let content = try String(contentsOf: url, encoding: .utf8)
                let text = content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
                try installImport(NSAttributedString(string: text), name: url.deletingPathExtension().lastPathComponent)
            }
        } catch { report(error) }
    }

    private func installImport(_ text: NSAttributedString, name: String) throws {
        var next = WriterChapter()
        try next.update(from: text)
        next.title = name
        // Always add content independently rather than replacing an open user's draft.
        if document.chapters.count == 1 && (try? document.chapters[0].attributedText().length) == 0
            && document.notes.isEmpty && document.sources.isEmpty {
            document.chapters[0] = next
            activeChapter = 0
        } else {
            document.chapters.append(next)
            activeChapter = document.chapters.count - 1
        }
        importedName = name
        closeWordPreview()
    }

    private func closeWordPreview() {
        imported = nil
        preview = nil
        importedPreview = nil
    }

    private func importExcerpt() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            struct Excerpt: Decodable {
                let text: String
                let source: String
                let page: Int
            }
            let excerpt = try JSONDecoder().decode(Excerpt.self, from: Data(contentsOf: url))
            guard !excerpt.text.isEmpty, !excerpt.source.isEmpty, excerpt.page > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            document.sources.append(WriterSource(title: excerpt.source, page: "第 \(excerpt.page) 页"))
            insertText(excerpt.text + "\n（\(excerpt.source)，第 \(excerpt.page) 页）")
        } catch { report(error) }
    }

    private func prepareExport(_ format: ExportScope) {
        guard imported?.readOnly != true else {
            report(WordTransferError.incompatible("请关闭只读预览，再导出当前文稿。"))
            return
        }
        exportScope = format
        exportChapters = Set(document.chapters.map(\.id))
        exportIncludeBibliography = false
        exportContents = document.includeContentsInPDF == true
        exportNumbered = false
        exportAnonymous = false
        showTransferConfirmation = true
    }

    private var exportOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exportScope == .word ? "导出 Word 副本" : "导出 PDF").font(.headline)
            HStack {
                Button("全稿") { exportChapters = Set(document.chapters.map(\.id)) }
                Button("当前章") { exportChapters = [document.chapters[currentIndex].id] }
            }
            List(document.chapters) { chapter in
                Toggle(chapter.title, isOn: Binding(
                    get: { exportChapters.contains(chapter.id) },
                    set: { if $0 { exportChapters.insert(chapter.id) } else { exportChapters.remove(chapter.id) } }
                )).toggleStyle(.checkbox)
            }.frame(minHeight: 125)
            exportPresetControls
            Toggle("附选中章节引用的文献", isOn: $exportIncludeBibliography).toggleStyle(.checkbox)
            Toggle("附目录", isOn: $exportContents).toggleStyle(.checkbox)
            Toggle("给章标题添加序号", isOn: $exportNumbered).toggleStyle(.checkbox)
            Toggle("省略页眉页脚及作者元数据", isOn: $exportAnonymous).toggleStyle(.checkbox)
            if exportScope == .word {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    GridRow { Text("保留"); Text("标题层级、基本富文本、选中章节引用的脚注") }
                    GridRow { Text("转换"); Text("A4 页面、Word 脚注和相应分节。页眉页脚请使用 PDF。") }
                    GridRow { Text("仅保存在原生稿"); Text("批注、快照、出处跳转和文献库") }
                }.font(.callout)
                if !wordLayoutChanges.isEmpty {
                    DisclosureGroup("查看导入时发现的版面变化") {
                        ForEach(Array(wordLayoutChanges.enumerated()), id: \.offset) { _, entry in
                            Text(entry).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { showTransferConfirmation = false }
                Button("继续选择新文件…") {
                    showTransferConfirmation = false
                    Task { @MainActor in
                        if exportScope == .word { exportWord() } else { exportPDF() }
                    }
                }.disabled(exportChapters.isEmpty)
            }
        }.padding(18).frame(minWidth: 510)
    }

    private var exportPresetControls: some View {
        HStack {
            Menu("交稿预设") {
                ForEach(WriterExportPreset.defaults + customPresets) { preset in
                    Button(preset.name) { applyExportPreset(preset) }
                }
            }
            TextField("自订预设名称", text: $presetName)
            Button("保存预设") { saveExportPreset() }
                .disabled(exportChapters.isEmpty || presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var customPresets: [WriterExportPreset] {
        (try? JSONDecoder().decode([WriterExportPreset].self, from: savedExportPresets)) ?? []
    }

    private func saveExportPreset() {
        let name = String(presetName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty else { return }
        var presets = customPresets.filter { $0.name != name }
        let isCurrent = exportChapters == [document.chapters[currentIndex].id]
        let explicit = !isCurrent && exportChapters.count != document.chapters.count ? exportChapters : nil
        presets.append(.init(name: name, currentChapter: isCurrent,
                             includeBibliography: exportIncludeBibliography, includeContents: exportContents,
                             numberChapters: exportNumbered, anonymous: exportAnonymous, chapterIDs: explicit))
        if let bytes = try? JSONEncoder().encode(Array(presets.suffix(30))) { savedExportPresets = bytes; presetName = "" }
    }

    private func applyExportPreset(_ preset: WriterExportPreset) {
        let available = Set(document.chapters.map(\.id))
        let saved = preset.chapterIDs?.intersection(available) ?? []
        if preset.currentChapter { exportChapters = [document.chapters[currentIndex].id] }
        else { exportChapters = saved.isEmpty ? available : saved }
        exportIncludeBibliography = preset.includeBibliography
        exportContents = preset.includeContents
        exportNumbered = preset.numberChapters
        exportAnonymous = preset.anonymous
    }

    private func selectedExport() throws -> DraftDocument {
        var revised = try ManuscriptReferences.refresh(document)
        revised.chapters = revised.chapters.filter { exportChapters.contains($0.id) && $0.isGeneratedContents != true }
        if exportAnonymous {
            if revised.pageLayout != nil { revised.pageLayout?.header = ""; revised.pageLayout?.footer = "" }
            for index in revised.chapters.indices {
                revised.chapters[index].pageLayout?.header = ""
                revised.chapters[index].pageLayout?.footer = ""
            }
        }
        if exportNumbered {
            for index in revised.chapters.indices { revised.chapters[index].title = "\(index + 1). " + revised.chapters[index].title }
        }
        revised.includeContentsInPDF = exportContents
        guard !revised.chapters.isEmpty else { throw WordTransferError.incompatible("请至少选择一章。") }
        if exportIncludeBibliography {
            var ids = Set<UUID>()
            for chapter in revised.chapters {
                ids.formUnion(FootnoteAnchors.locations(in: try chapter.attributedText()).map { $0.0 })
            }
            let sources = Set(revised.notes.filter { ids.contains($0.id) }.compactMap(\.sourceID))
            let cited = revised.sources.filter { sources.contains($0.id) }
            if !cited.isEmpty {
                var references = WriterChapter(title: "参考文献")
                let list = cited.enumerated().map { "\($0.offset + 1). \($0.element.citation)" }.joined(separator: "\n")
                try references.update(from: NSAttributedString(string: list, attributes: WriterParagraphStyle.body.attributes()))
                revised.chapters.append(references)
            }
        }
        if exportContents && exportScope == .word {
            var contents = WriterChapter(title: "目录")
            var lines: [String] = []
            for chapter in revised.chapters {
                lines.append(chapter.title)
                lines += headings(in: try chapter.attributedText()).map { String(repeating: "　", count: $0.level) + $0.title }
            }
            try contents.update(from: NSAttributedString(string: lines.joined(separator: "\n")))
            revised.chapters.insert(contents, at: 0)
        }
        return revised
    }

    private func exportWord() {
        do {
            let revised = try selectedExport()
            try export(type: .wordOpenXML, name: (importedName ?? "文稿") + "-编辑稿.docx") {
                try captureExportSnapshot()
                if revised.restartFootnotesByChapter == true, revised.chapters.count > 1 {
                    let sections = try revised.chapters.map { chapter in
                        let text = NSMutableAttributedString(string: chapter.title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
                        text.append(try chapter.attributedText())
                        return text as NSAttributedString
                    }
                    try DocxTransfer.writeSections(sections, notes: revised.notes, to: $0)
                } else if exportNumbered, revised.chapters.count == 1, let item = revised.chapters.first {
                    let text = NSMutableAttributedString(string: item.title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
                    text.append(try item.attributedText())
                    try DocxTransfer.write(text, notes: revised.notes, to: $0)
                } else {
                    try DocxTransfer.write(revised.compiledText(), notes: revised.notes, to: $0)
                }
                lastExport = $0
                showExportComplete = true
            }
        } catch { report(error) }
    }

    private func exportText() {
        do {
            let text = try document.compiledText().string + document.notes.map { "\n[\($0.number)] \($0.text)" }.joined()
            try export(type: .plainText, name: "文稿.txt") { try DocxTransfer.writeExclusive(Data(text.utf8), to: $0) }
        } catch { report(error) }
    }

    private func applyComparedChange(_ revised: DraftDocument, chapter: UUID?, range: NSRange?) {
        performDocumentEdit(revised, name: "采用旧稿改动")
        guard let chapter, let range, let index = document.chapters.firstIndex(where: { $0.id == chapter }) else { return }
        if index == currentIndex {
            Task { @MainActor in editor?.navigate(range) }
        } else {
            navigateOnChapterChange = range
            activeChapter = index
        }
    }

    private func saveVersionCopy(_ copy: DraftDocument, name: String) throws {
        let data = try copy.verifiedBytes()
        let safeName = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        try export(type: .kongWriter, name: String(safeName.prefix(100)) + ".kongwriter") {
            try DocxTransfer.writeExclusive(data, to: $0)
        }
    }

    private func openReviews(for target: ReviewThread.Target?) {
        reviewTarget = target
        reviewParagraphRange = nil
        showReviews = true
    }

    private func openParagraphReview() {
        guard imported?.readOnly != true, let editor, !editor.hasMarkedText() else {
            report(WordTransferError.incompatible("请先关闭只读预览或完成输入法组词。"))
            return
        }
        let text = editor.string as NSString
        let caret = min(editor.selectedRange().location, text.length)
        let paragraph = text.paragraphRange(for: NSRange(location: caret, length: 0))
        guard paragraph.length > 0,
              !text.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            report(WordTransferError.incompatible("请把光标移到要批注的段落。"))
            return
        }
        reviewTarget = .paragraph(chapter: document.chapters[currentIndex].id)
        reviewParagraphRange = paragraph
        showReviews = true
    }

    private func addReview(_ target: ReviewThread.Target, author: String, message: String) throws {
        guard (1...12_000).contains(message.count) else {
            throw WordTransferError.incompatible("请输入 1–12,000 字的批注。")
        }
        let id = UUID()
        var revised = document
        let excerpt: String
        switch target {
        case .paragraph(let chapter):
            guard let index = revised.chapters.firstIndex(where: { $0.id == chapter }), let range = reviewParagraphRange else {
                throw WordTransferError.incompatible("原段落已无法定位，请重新选择。")
            }
            let rich = NSMutableAttributedString(attributedString: try revised.chapters[index].attributedText())
            guard range.location < rich.length, range.length <= rich.length - range.location else {
                throw WordTransferError.incompatible("原段落已发生变化，请重新选择。")
            }
            excerpt = (rich.string as NSString).substring(with: range)
            ParagraphReviews.add(id, to: range, in: rich)
            try revised.chapters[index].update(from: rich)
        case .footnote(let note):
            guard let item = revised.notes.first(where: { $0.id == note }) else {
                throw WordTransferError.incompatible("找不到这条脚注。")
            }
            excerpt = "脚注：" + item.text
        }
        let thread = ReviewThread(id: id, target: target, excerpt: String(excerpt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)),
                                  messages: [.init(author: author, text: message)])
        revised.reviewThreads = (revised.reviewThreads ?? []) + [thread]
        revised.schemaVersion = max(3, revised.schemaVersion)
        performDocumentEdit(revised, name: "添加批注")
    }

    private func replyToReview(_ id: UUID, author: String, message: String) throws {
        guard (1...12_000).contains(message.count) else {
            throw WordTransferError.incompatible("请输入 1–12,000 字的回复。")
        }
        var revised = document
        var threads = revised.reviewThreads ?? []
        guard let index = threads.firstIndex(where: { $0.id == id }), !threads[index].resolved else {
            throw WordTransferError.incompatible("请先重新打开这条批注。")
        }
        threads[index].messages.append(.init(author: author, text: message))
        revised.reviewThreads = threads
        performDocumentEdit(revised, name: "回复批注")
    }

    private func toggleReview(_ id: UUID) throws {
        var revised = document
        var threads = revised.reviewThreads ?? []
        guard let index = threads.firstIndex(where: { $0.id == id }) else {
            throw WordTransferError.incompatible("找不到这条批注。")
        }
        threads[index].resolved.toggle()
        revised.reviewThreads = threads
        performDocumentEdit(revised, name: "变更批注状态")
    }

    private func navigateReview(_ thread: ReviewThread) throws {
        guard let (index, range) = try ParagraphReviews.location(of: thread, in: document) else {
            throw WordTransferError.incompatible("这条批注的原文已移除或无法唯一定位。")
        }
        imported = nil
        showReviews = false
        if index == currentIndex {
            Task { @MainActor in editor?.navigate(range) }
        } else {
            navigateOnChapterChange = range
            activeChapter = index
        }
    }

    private func exportNative() {
        do {
            var copy = document
            copy.manuscriptID = UUID()
            try saveVersionCopy(copy, name: (importedName ?? "文稿") + "-副本")
        } catch { report(error) }
    }

    private func exportPDF() {
        do {
            let data = try PageComposer.pdf(for: selectedExport())
            try export(type: .pdf, name: "文稿.pdf") {
                try captureExportSnapshot()
                try DocxTransfer.writeExclusive(data, to: $0)
            }
        } catch { report(error) }
    }

    private func captureExportSnapshot() throws {
        if exportSnapshots { try ManuscriptVersions().capture(document, kind: "导出前", retainDays: snapshotRetention) }
    }

    private func export(type: UTType, name: String, writer: (URL) throws -> Void) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.resolvingSymlinksInPath().standardizedFileURL == sourceURL?.resolvingSymlinksInPath().standardizedFileURL {
            throw WordTransferError.cannotOverwrite
        }
        try writer(url)
    }

    private func presentPages() {
        if imported?.readOnly == true {
            guard let importedPreview else { return }
            preview = importedPreview
            showPreview = true
            return
        }
        do {
            if preview == nil { preview = try PageComposer.pdf(for: ManuscriptReferences.refresh(document)) }
            showPreview = true
        } catch { report(error) }
    }

    private func trackDocument(_ url: URL?) {
        if trackedURL == url { return }
        if let trackedURL { workspace.closed(trackedURL) }
        trackedURL = url
        workspacePosition = nil
        guard let url else { return }
        let previous = workspace.entry(for: url)
        workspace.opened(url)
        if writingHistoryTask != nil && previous == nil {
            workspace.edited(url, chapterName: document.chapters[currentIndex].title, historyID: nil)
            workspace.remember(url, chapter: document.chapters[currentIndex].id, caret: selection.location == NSNotFound ? 0 : selection.location)
        }
        guard let previous, let index = document.chapters.firstIndex(where: { $0.id == previous.chapter }) else { return }
        workspacePosition = previous
        if index == currentIndex { restoreWorkspacePosition() }
        else { activeChapter = index }
    }

    private func restoreWorkspacePosition() {
        guard let editor, let saved = workspacePosition, saved.chapter == document.chapters[currentIndex].id else { return }
        Task { @MainActor in
            guard workspacePosition == saved, saved.chapter == document.chapters[currentIndex].id else { return }
            workspacePosition = nil
            let length = (editor.string as NSString).length
            editor.navigate(NSRange(location: min(length, max(0, saved.caret)), length: 0))
        }
    }

    private func trackSelection(_ range: NSRange) {
        selection = range
        if workspacePosition == nil, let url = fileURL, range.location != NSNotFound {
            workspace.remember(url, chapter: document.chapters[currentIndex].id, caret: range.location)
        }
    }

    private func inspectDiskVersion() {
        guard let fileURL else { return }
        do {
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            let changed = !document.saveBaseline.accepts(data)
            document.saveBaseline.markExternalChange(changed)
            externalChange = changed ? "磁盘文件已被修改。当前窗口保留编辑内容，可另存副本。" : nil
        } catch {
            document.saveBaseline.markExternalChange(true)
            externalChange = "找不到原文件或无法读取。当前窗口保留编辑内容。"
        }
    }

    private func openRecovery() {
        do {
            recoveryEntries = try RecoveryCheckpoint.entries()
            recoveryPreview = nil
            recoverySheet = true
        } catch { report(error) }
    }

    private var recovery: some View {
        VStack(alignment: .leading) {
            Text("文稿检查点").font(.headline)
            HSplitView {
                List(recoveryEntries) { entry in
                    Button {
                        do { recoveryPreview = try RecoveryCheckpoint.load(entry.id) }
                        catch { report(error) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(entry.name)
                            Text("\(entry.chapterCount) 章 · \(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }.frame(minWidth: 220)
                ScrollView {
                    if let recoveryPreview, let text = try? recoveryPreview.compiledText() {
                        Text(text.string).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("选择文稿查看检查点。").foregroundStyle(.secondary)
                    }
                }.frame(minWidth: 300).padding(8)
            }
            HStack {
                Spacer()
                Button("关闭") { recoverySheet = false }
                Button("另存恢复副本…") { saveRecoveryCopy() }.disabled(recoveryPreview == nil)
            }
        }.padding().frame(minWidth: 600, minHeight: 360)
    }

    private func saveRecoveryCopy() {
        guard var copy = recoveryPreview else { return }
        do {
            try FootnoteAnchors.migrate(&copy)
            copy.manuscriptID = UUID()
            let data = try copy.verifiedBytes()
            try export(type: .kongWriter, name: "检查点-恢复副本.kongwriter") {
                try DocxTransfer.writeExclusive(data, to: $0)
            }
        } catch { report(error) }
    }

    private func performDocumentEdit(_ revised: DraftDocument, name: String) {
        DocumentEditUndo(binding: $document, undo: undoManager, name: name).apply(revised)
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in failure = message }
    }
}

private extension Optional where Wrapped == String {
    var valuePresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}
