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
    @State var showReviews = false
    @State var reviewTarget: ReviewThread.Target?
    @State var reviewParagraphRange: NSRange?
    @State private var pendingNoteReview: UUID?
    @State private var recoveryOwner = UUID()
    @State private var recoveryActive = false
    @State var recoveryEntries: [RecoveryCheckpoint.Entry] = []
    @State var recoverySheet = false
    @State var recoveryPreview: DraftDocument?
    @State var recoverySelection: UUID?
    @State var recoveryText = ""
    @State var externalChange: String?
    @State var activeChapter = 0
    @State var editor: WriterTextView?
    @State var selection = NSRange(location: 0, length: 0)
    @AppStorage("writerShowFormatBar") private var showFormatBar = true
    @State private var showOutline = true
    @State private var showInspector = false
    @State var showSearch = false
    @State var query = ""
    @State var replacement = ""
    @State var searchWholeManuscript = false
    @State var searchRefresh: Task<Void, Never>?
    @State var searchResult: SearchResult?
    @State var searchWorker = ManuscriptSearch()
    @State var searching = false
    var searchHits: [ManuscriptHit] { searchResult?.hits ?? [] }
    @State private var outlineChapter: UUID?
    @State private var outlineRevision: UUID?
    @State private var outlineHeadings: [(offset: Int, title: String, level: Int)] = []
    @State private var confirmReplacement = false
    @State var navigateOnChapterChange: NSRange?
    @State private var headingDepth = 3
    @State private var paragraphBefore = 0.0
    @State private var leftIndent = 24.0
    @State private var failure: String?
    @State var notice: String?
    @State var imported: DocxImport?
    @State var importedPreview: Data?
    @State var importedName: String?
    @State var wordLayoutChanges: [String] = []
    @State var preview: Data?
    @State private var sectionCache = PageComposer.SectionCache()
    @State private var showPreview = false
    @State private var fontName = ""
    @State private var size = 15.0
    @State private var lineSpace = 0.0
    @State private var paragraphSpace = 5.0
    @State var showLibrary = false
    @State var showCitationAudit = false
    @State var citationFindings: [CitationFinding] = []
    @State var showReferences = false
    @State private var referenceRefresh: Task<Void, Never>?
    @State var referenceTargets: [ManuscriptReferences.Target] = []
    @AppStorage("writerDailySnapshots") private var dailySnapshots = true
    @AppStorage("writerExportSnapshots") private var exportSnapshots = true
    @AppStorage("writerSnapshotRetentionDays") private var snapshotRetention = 30
    @State private var lastDailySnapshot: Date?
    @AppStorage("writerSavedExportPresets") var savedExportPresets = Data()
    @State var presetName = ""
    @State var exportContents = false
    @State var exportNumbered = false
    @State var exportAnonymous = false
    @State var source = WriterSource()
    @State var note = ""
    @State private var citeSource: UUID?
    @State private var citeVolume = ""
    @State private var citeEdition = ""
    @State private var citePage = ""
    @State var sourceURL: URL?
    @State var showTransferConfirmation = false
    @State var exportChapters = Set<UUID>()
    @State var exportIncludeBibliography = false
    @State var exportScope: ExportScope = .word

    enum ExportScope { case word, pdf }
    @State private var focusedNote: UUID?
    @State var lastExport: URL?
    @State var showExportComplete = false
    @Environment(\.undoManager) private var undoManager

    var currentIndex: Int { min(activeChapter, document.chapters.count - 1) }
    var chapter: Binding<WriterChapter> {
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
            .onChange(of: showSearch) { scheduleSearch() }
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
        sectionCache.clear()
        referenceRefresh?.cancel()
        searchRefresh?.cancel()
        if let id = document.manuscriptID {
            do { try RecoveryCheckpoint.flush(id); RecoverySession.end(id) }
            catch { RecoveryCheckpoint.notify(error) }
            RecoverySession.release(id, owner: recoveryOwner)
        }
    }

    private func chapterDidChange() {
        if !searchWholeManuscript { scheduleSearch() }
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
            do { try await WritingHistory.shared.record(id: id, name: name, draft: draft) }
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
                    StorageNotice(url: fileURL)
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
            WritingSaveStatus(editor: editor, url: fileURL, copy: exportNative, native: document.saveBaseline)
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
                    let headingItems = outlineChapter == document.chapters[currentIndex].id ? outlineHeadings : []
                    let currentHeading = headingItems.last { $0.offset <= selection.location }?.offset
                    ForEach(headingItems.filter { $0.level <= headingDepth }, id: \.offset) { item in
                        Button(item.title) { editor?.navigate(NSRange(location: item.offset, length: 0)) }
                            .disabled(outlineRevision != document.chapters[currentIndex].rtf.revision)
                            .buttonStyle(.plain).padding(.leading, CGFloat(max(0, item.level - 1)) * 8)
                            .foregroundStyle(currentHeading == item.offset ? Color.accentColor : Color.primary)
                    }
                }
            }.listStyle(.sidebar)
            .task(id: document.chapters[currentIndex].rtf.revision) {
                let item = document.chapters[currentIndex]
                if outlineRevision == item.rtf.revision && outlineChapter == item.id { return }
                if outlineRevision != nil {
                    do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                }
                guard !Task.isCancelled, let text = try? item.attributedText() else { return }
                outlineHeadings = headings(in: text)
                outlineChapter = item.id
                outlineRevision = item.rtf.revision
            }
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
                Text(matchStatus).font(.caption).monospacedDigit().fixedSize()
                Button(action: previousMatch) { Image(systemName: "chevron.up") }
                    .accessibilityLabel("上一处").help("上一处 ⇧⌘G")
                    .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(searchHits.isEmpty)
                Button(action: nextMatch) { Image(systemName: "chevron.down") }
                    .accessibilityLabel("下一处").help("下一处 ⌘G")
                    .keyboardShortcut("g", modifiers: .command).disabled(searchHits.isEmpty)
                TextField("替换为", text: $replacement)
                Button("替换", action: replaceMatch).disabled(searchHits.isEmpty || imported?.readOnly == true)
                Button("全部替换") { confirmReplacement = true }.disabled(searchHits.isEmpty || imported?.readOnly == true)
                Button { showSearch = false } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭查找")
            }
            if searchWholeManuscript && !searchHits.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack {
                        ForEach(searchResult?.groups ?? [], id: \.first.chapter) { group in
                            let index = group.first.chapter
                            if document.chapters.indices.contains(index) {
                                Button("\(document.chapters[index].title)（\(group.count)）") {
                                    navigate(group.first)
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

    private func exportNative() {
        do {
            var copy = document
            copy.manuscriptID = UUID()
            try saveVersionCopy(copy, name: (importedName ?? "文稿") + "-副本")
        } catch { report(error) }
    }

    func exportPDF() {
        do {
            let data = try PageComposer.pdf(for: selectedExport())
            try export(type: .pdf, name: "文稿.pdf") {
                try captureExportSnapshot()
                try DocxTransfer.writeExclusive(data, to: $0)
            }
        } catch { report(error) }
    }

    func captureExportSnapshot() throws {
        if exportSnapshots { try ManuscriptVersions().capture(document, kind: "导出前", retainDays: snapshotRetention) }
    }

    func export(type: UTType, name: String, writer: (URL) throws -> Void) throws {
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
            if preview == nil { preview = try PageComposer.pdf(for: ManuscriptReferences.refresh(document), cache: sectionCache) }
            showPreview = true
        } catch { report(error) }
    }

    private func trackDocument(_ url: URL?) {
        document.saveBaseline.bind(url)
        if trackedURL == url { return }
        if let trackedURL { workspace.closed(trackedURL) }
        trackedURL = url
        workspacePosition = nil
        guard let url else { return }
        if let id = document.manuscriptID { RecoverySession.remember(id, owner: recoveryOwner, url: url) }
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

    func performDocumentEdit(_ revised: DraftDocument, name: String) {
        DocumentEditUndo(binding: $document, undo: undoManager, name: name).apply(revised)
    }

    func report(_ error: Error) {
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
