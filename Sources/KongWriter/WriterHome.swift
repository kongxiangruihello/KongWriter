import AppKit
import SwiftUI

@MainActor
final class WriterWorkspace: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        var url: URL
        var edited: Date?
        var chapterName: String?
        var historyID: UUID?
        var opened: Date?
        var favorite = false
        var group: String?
        // Optional so that workspaces written before tags still decode.
        var tags: [String]?
        var tagNames: [String] { tags ?? [] }
        var chapter: UUID?
        var caret = 0
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    static let shared = WriterWorkspace()
    @Published private(set) var entries: [Entry]
    private var activeFiles = Set<URL>()
    private var pendingPosition: [URL: (chapter: UUID?, caret: Int)] = [:]
    private var pendingEdit: [URL: (date: Date, title: String?, historyID: UUID?)] = [:]
    private var pendingSave: Task<Void, Never>?
    private var restored = false
    private let defaults: UserDefaults
    private static let entriesKey = "writerWorkspaceEntries"
    private static let relaunchKey = "writerWorkspaceRelaunchFiles"
    private static let importedRecentsKey = "writerWorkspaceImportedSystemRecents"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: Self.entriesKey)
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func entry(for url: URL) -> Entry? {
        let key = normalized(url)
        guard var entry = entries.first(where: { $0.url == key }) else { return nil }
        applyPending(to: &entry)
        return entry
    }

    func importSystemRecents() {
        guard !defaults.bool(forKey: Self.importedRecentsKey) else { return }
        defaults.set(true, forKey: Self.importedRecentsKey)
        let anchor = (entries.compactMap(\.opened).min() ?? Date()).addingTimeInterval(-1)
        for (index, item) in NSDocumentController.shared.recentDocumentURLs.prefix(60).enumerated() {
            let url = normalized(item)
            guard entry(for: url) == nil else { continue }
            modify(url) { $0.opened = anchor.addingTimeInterval(-Double(index)) }
        }
        persist()
    }

    func opened(_ url: URL) {
        let url = normalized(url)
        guard activeFiles.insert(url).inserted else { return }
        modify(url) { $0.opened = .now }
        persist()
    }

    func closed(_ url: URL) { activeFiles.remove(normalized(url)) }

    func toggleFavorite(_ url: URL) {
        modify(normalized(url)) { $0.favorite.toggle() }
        persist()
    }

    var allTags: [String] {
        Set(entries.flatMap(\.tagNames)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func setTags(_ value: String, for url: URL) {
        let known = allTags
        let tags = FileTags.parse(value).map { tag in
            known.first { $0.lowercased() == tag.lowercased() } ?? tag
        }
        modify(normalized(url)) { $0.tags = tags.isEmpty ? nil : tags }
        persist()
    }

    func organize(_ ids: Set<URL>, group: String) {
        let name = group.trimmingCharacters(in: .whitespacesAndNewlines)
        for index in entries.indices where ids.contains(entries[index].id) {
            entries[index].group = name.isEmpty ? nil : String(name.prefix(60))
        }
        persist()
    }

    func removeFavorites(_ ids: Set<URL>) {
        for index in entries.indices where ids.contains(entries[index].id) { entries[index].favorite = false }
        persist()
    }

    func replaceMissing(_ old: URL, with new: URL) {
        commitPending()
        guard let index = entries.firstIndex(where: { $0.id == old }),
              !FileManager.default.fileExists(atPath: old.path) else { return }
        let location = normalized(new)
        let previous = entries.remove(at: index)
        modify(location) {
            $0.favorite = $0.favorite || previous.favorite
            $0.group = $0.group ?? previous.group
            let merged = FileTags.parse(($0.tagNames + previous.tagNames).joined(separator: ","))
            $0.tags = merged.isEmpty ? nil : merged
            if $0.opened == nil || ($0.opened ?? .distantPast) < (previous.opened ?? .distantPast) {
                $0.opened = previous.opened
                $0.chapter = previous.chapter
                $0.caret = previous.caret
                $0.edited = previous.edited
                $0.chapterName = previous.chapterName
                $0.historyID = previous.historyID
            }
        }
        persist()
    }

    func clearRecent(_ url: URL) {
        modify(normalized(url)) { $0.opened = nil }
        persist()
    }

    // Coalesce transient input before publishing the shared list to all open windows.
    private func schedulePersist() {
        guard pendingSave == nil else { return }
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.persist()
        }
    }

    func remember(_ url: URL, chapter: UUID?, caret: Int) {
        let key = normalized(url)
        guard let saved = entries.first(where: { $0.url == key }) else { return }
        let current = pendingPosition[key] ?? (chapter: saved.chapter, caret: saved.caret)
        guard current.chapter != chapter || current.caret != caret else { return }
        pendingPosition[key] = (chapter, caret)
        schedulePersist()
    }

    func edited(_ url: URL, chapterName: String?, historyID: UUID?) {
        let key = normalized(url)
        if !entries.contains(where: { $0.url == key }) { entries.append(Entry(url: key)) }
        pendingEdit[key] = (.now, chapterName, historyID ?? pendingEdit[key]?.historyID)
        schedulePersist()
    }

    private func applyPending(to entry: inout Entry) {
        if let position = pendingPosition[entry.url] {
            entry.chapter = position.chapter
            entry.caret = position.caret
        }
        if let edit = pendingEdit[entry.url] {
            entry.edited = edit.date
            entry.chapterName = edit.title
            if let id = edit.historyID { entry.historyID = id }
        }
    }

    private func commitPending() {
        guard !pendingPosition.isEmpty || !pendingEdit.isEmpty else { return }
        var updated = entries
        for index in updated.indices { applyPending(to: &updated[index]) }
        pendingPosition.removeAll()
        pendingEdit.removeAll()
        entries = updated
    }

    func prepareForRelaunch() {
        persist()
        defaults.set(activeFiles.map(\.path).sorted(), forKey: Self.relaunchKey)
    }

    func restoreAfterUpdate() async {
        guard !restored else { return }
        restored = true
        guard let paths = defaults.stringArray(forKey: Self.relaunchKey) else { return }
        defaults.removeObject(forKey: Self.relaunchKey)
        for path in paths {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path) {
                _ = try? await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
            }
        }
    }

    func persist() {
        commitPending()
        pendingSave?.cancel()
        pendingSave = nil
        let recent = entries.filter { $0.opened != nil }.sorted { ($0.opened ?? .distantPast) > ($1.opened ?? .distantPast) }
        let retained = Set(recent.prefix(60).map(\.id)).union(activeFiles)
        let saved = entries.filter { $0.favorite || !$0.tagNames.isEmpty || retained.contains($0.id) }
        if saved != entries { entries = saved }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.entriesKey) }
    }

    private func normalized(_ url: URL) -> URL {
        if activeFiles.contains(url) { return url }
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func modify(_ url: URL, change: (inout Entry) -> Void) {
        if let index = entries.firstIndex(where: { $0.url == url }) {
            change(&entries[index])
        } else {
            var entry = Entry(url: url)
            change(&entry)
            entries.append(entry)
        }
    }
}

enum HomeLocation: Hashable {
    case home, recent, favorites, group(String), tag(String), recovery

    var title: String {
        switch self {
        case .home: "首页"
        case .recent: "最近打开"
        case .favorites: "收藏"
        case .group(let name), .tag(let name): name
        case .recovery: "恢复检查点"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .recent: "clock"
        case .favorites: "star"
        case .group: "folder"
        case .tag: "tag"
        case .recovery: "clock.arrow.circlepath"
        }
    }

    func entries(_ entries: [WriterWorkspace.Entry], matching query: String) -> [WriterWorkspace.Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scoped = entries.filter { entry in
            switch self {
            case .home: !term.isEmpty || entry.opened != nil
            case .recent: entry.opened != nil
            case .favorites: entry.favorite
            case .group(let name): entry.group == name
            case .tag(let name): entry.tagNames.contains(name)
            case .recovery: false
            }
        }
        return scoped.filter { entry in
            term.isEmpty || entry.name.localizedStandardContains(term)
                || entry.url.path.localizedStandardContains(term)
                || entry.group?.localizedStandardContains(term) == true
                || entry.tagNames.contains { $0.localizedStandardContains(term) }
        }.sorted { lhs, rhs in
            if self == .recent || self == .home, lhs.opened != rhs.opened {
                return (lhs.opened ?? .distantPast) > (rhs.opened ?? .distantPast)
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

struct WriterHome: View {
    static let windowID = "writer-home"
    @ObservedObject private var workspace = WriterWorkspace.shared
    @Environment(\.newDocument) private var newDocument
    @Environment(\.openDocument) private var openDocument
    @State private var query = ""
    @State private var location: HomeLocation = .home
    @State private var selected = Set<URL>()
    @State private var tagging: WriterWorkspace.Entry?
    @State private var showOrganizer = false
    @State private var groupName = ""
    @State private var failure = ""
    @State private var checkpoints: [RecoveryCheckpoint.Entry] = []
    @State private var historyVisible = false
    @State private var interrupted = RecoverySession.interrupted
    private let accent = Color(red: 0.105, green: 0.16, blue: 0.27)

    private var groups: [String] {
        Set(workspace.entries.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }


    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                if geometry.size.width >= 700 {
                    HStack(spacing: 0) {
                        sidebar.frame(width: geometry.size.width >= 900 ? 224 : 186)
                        Divider()
                        browser
                    }
                } else {
                    VStack(spacing: 0) {
                        compactNavigation
                        Divider()
                        browser
                    }
                }
            }
            if !failure.isEmpty {
                Divider()
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.vertical, 8)
            }
        }
        .frame(minWidth: 510, minHeight: 370)
        .background(Color(red: 0.995, green: 0.991, blue: 0.982))
        .tint(accent)
        .environment(\.colorScheme, .light)
        .alert("上次写作可能意外中断", isPresented: $interrupted) {
            Button("打开恢复中心") { historyVisible = true }
            Button("稍后", role: .cancel) {}
        } message: { Text("请核对上次内容。恢复会生成独立副本，原件保持不变。") }
        .sheet(isPresented: $historyVisible) { RecoveryCenter() }
        .sheet(item: $tagging) { FileTagSheet(url: $0.url) }
        .sheet(isPresented: $showOrganizer) { organizer }
        .dropDestination(for: URL.self) { urls, _ in
            let supported = urls.filter { $0.isFileURL && ["kongwriter", "rtf", "docx", "txt", "md", "markdown", "html", "htm"].contains($0.pathExtension.lowercased()) }
            for url in supported { open(url) }
            return !supported.isEmpty
        }
        .onChange(of: workspace.allTags) { if case .tag(let name) = location, !workspace.allTags.contains(name) { select(.recent) } }
        .onChange(of: groups) { if case .group(let name) = location, !groups.contains(name) { select(.recent) } }
        .task {
            workspace.importSystemRecents()
            do { checkpoints = try await RecoveryCheckpoint.listing() }
            catch is CancellationError { return }
            catch { failure = error.localizedDescription }
            if location == .recent && !workspace.entries.contains(where: { $0.opened != nil }) {
                if workspace.entries.contains(where: \.favorite) { select(.favorites) }
                else if let first = workspace.allTags.first { select(.tag(first)) }
                else if !checkpoints.isEmpty { select(.recovery) }
            }
            let arguments = CommandLine.arguments
            if arguments.count == 3, arguments[1] == "--home-launch-test" {
                let home = URL(fileURLWithPath: arguments[2])
                try? Data("KongWriter home".utf8).write(to: home, options: .atomic)
                await SourceWindowVerification.run(in: home.deletingLastPathComponent())
            }
        }
    }

    private func newWord() {
        failure = ""
        do { try KongWriterWordDocument.create() }
        catch { failure = "无法新建 Word 文档。\(error.localizedDescription)" }
    }

    @ViewBuilder private var resumeWriting: some View {
            if let entry = workspace.entries.filter({ $0.edited != nil && $0.opened != nil })
                .max(by: { ($0.edited ?? .distantPast) < ($1.edited ?? .distantPast) }), let edited = entry.edited {
                HStack {
                    VStack(alignment: .leading) {
                        Text(entry.name).font(.headline).lineLimit(1)
                        Text([entry.chapterName, edited.formatted()].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("继续写作") { open(entry.url) }
                }.padding(.horizontal, 20).padding(.vertical, 8)
                Divider()
            }
    }

    private var shortcuts: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 90), spacing: 10), count: 4), spacing: 10) {
            WriterOfficeCard(number: "01", title: "Word 文档", detail: "DOCX", icon: "doc.text", color: .blue, action: newWord)
            WriterOfficeCard(number: "02", title: "长篇文稿", detail: "KongWriter", icon: "book.closed", color: .teal) {
                newDocument(DraftDocument())
            }
            WriterOfficeCard(number: "03", title: "Markdown", detail: "MD", icon: "text.alignleft", color: .brown) {
                KongWriterSourceDocument.create(.markdown)
            }
            WriterOfficeCard(number: "04", title: "网页", detail: "HTML", icon: "chevron.left.forwardslash.chevron.right", color: .indigo) {
                KongWriterSourceDocument.create(.html)
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button(action: chooseDocument) { Label("打开…", systemImage: "folder") }
            Menu {
                Button("KongWriter 文稿") { newDocument(DraftDocument()) }
                Divider()
                Button("Word 文档（.docx）", action: newWord)
                .accessibilityIdentifier("writer-home-new-docx")
                SourceNewButtons()
            } label: {
                Label("新建", systemImage: "plus")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .foregroundStyle(.white)
                    .background(accent, in: RoundedRectangle(cornerRadius: 7))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .controlSize(.regular)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                    Text("KongWriter").font(.system(size: 24, weight: .bold, design: .serif))
                        .lineLimit(1).minimumScaleFactor(0.72)
                }.padding(.vertical, 17).padding(.horizontal, 4)
                sidebarItem(.home)
                sidebarItem(.recent)
                sidebarItem(.favorites)
                if !checkpoints.isEmpty { sidebarItem(.recovery) }
                if !workspace.allTags.isEmpty {
                    Text("标签").font(.caption).foregroundStyle(.secondary)
                        .padding(.leading, 10).padding(.top, 13).padding(.bottom, 2)
                    ForEach(workspace.allTags, id: \.self) { sidebarItem(.tag($0)) }
                }
                if !groups.isEmpty {
                    Text("分组").font(.caption).foregroundStyle(.secondary)
                        .padding(.leading, 10).padding(.top, 13).padding(.bottom, 2)
                    ForEach(groups, id: \.self) { sidebarItem(.group($0)) }
                }
            }.padding(10)
        }
        .background(Color(red: 0.957, green: 0.952, blue: 0.941))
    }

    private func sidebarItem(_ item: HomeLocation) -> some View {
        Button { select(item) } label: {
            Label(item.title, systemImage: item.symbol)
                .lineLimit(1)
                .fontWeight(location == item ? .semibold : .regular)
                .foregroundStyle(location == item ? accent : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.system(size: 15)).padding(.horizontal, 12).frame(height: 42)
                .background(location == item ? accent.opacity(0.11) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var compactNavigation: some View {
        HStack(spacing: 8) {
            Button { select(.home) } label: { Label("首页", systemImage: "house") }
            Button { select(.recent) } label: { Label("最近打开", systemImage: "clock") }
                .tint(location == .recent ? accent : nil)
            Button { select(.favorites) } label: { Label("收藏", systemImage: "star") }
                .tint(location == .favorites ? accent : nil)
            if !groups.isEmpty || !checkpoints.isEmpty || !workspace.allTags.isEmpty {
                Menu {
                    if !checkpoints.isEmpty { Button("恢复检查点") { select(.recovery) } }
                    ForEach(workspace.allTags, id: \.self) { tag in
                        Button { select(.tag(tag)) } label: { Label(tag, systemImage: "tag") }
                    }
                    ForEach(groups, id: \.self) { name in
                        Button(name) { select(.group(name)) }
                    }
                } label: { Label("分类与恢复", systemImage: "folder") }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 16).padding(.vertical, 9)
    }

    private var browser: some View {
        VStack(spacing: 0) {
            listControls
            Divider()
            if location == .recovery {
                recoveryList
            } else {
                documentList
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var listControls: some View {
        HStack(spacing: 10) {
            if location == .recovery { Text(location.title).font(.headline) }
            if location != .recovery {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("搜索名称或标签",
                              text: $query)
                        .textFieldStyle(.plain).accessibilityLabel("搜索当前列表")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(minWidth: 112, maxWidth: 231)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                if location == .favorites {
                    Button(action: chooseFavorite) { Label("收藏文件…", systemImage: "star.circle").labelStyle(.iconOnly) }
                        .help("收藏文件…")
                }
                if !workspace.entries.isEmpty {
                    Button {
                        selected = []
                        groupName = ""
                        showOrganizer = true
                    } label: {
                        Label("批量整理…", systemImage: "checklist").labelStyle(.iconOnly)
                    }.help("批量整理…")
                }
            }
            Spacer(minLength: 0)
            Button { historyVisible = true } label: { Image(systemName: "clock.arrow.circlepath") }
                .help("恢复中心").accessibilityLabel("恢复中心")
            actionButtons
        }.padding(.horizontal, 16).frame(height: 62)
    }

    private var documentList: some View {
        let entries = location.entries(workspace.entries, matching: query)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if location == .home && query.isEmpty {
                    WriterOfficeBanner().padding(.bottom, 14)
                    shortcuts.padding(.bottom, 16)
                    resumeWriting
                }
                HStack {
                    Text(!query.isEmpty ? "搜索结果" : location == .home ? "最近打开" : location.title)
                        .font(.custom("Songti SC", size: 21).weight(.bold)).lineLimit(1)
                    Text(String(entries.count)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(.vertical, 12)
                Divider()
                if entries.isEmpty {
                    VStack(spacing: 10) {
                        Text(query.isEmpty ? emptyTitle : "未找到匹配的文稿").font(.headline)
                        if !query.isEmpty { Button("清除搜索") { query = "" } }
                        else if location == .favorites { Button("收藏文件…", action: chooseFavorite) }
                        else if location == .recent || location == .home {
                            Text("将文稿拖到这里，或从电脑打开").foregroundStyle(.secondary)
                            Button("打开已有文稿…", action: chooseDocument)
                        }
                    }.padding(22).frame(maxWidth: .infinity)
                    .accessibilityIdentifier("writer-home-welcome")
                }
                ForEach(entries) { entry in
                    row(entry)
                    Divider().padding(.leading, 46)
                }
            }.padding(.horizontal, 20).padding(.vertical, 16)
        }.id(location)
    }

    private var emptyTitle: String {
        switch location {
        case .home, .recent: "暂无最近文稿"
        case .favorites: "还没有收藏"
        case .group: "这个分组暂无文稿"
        case .tag: "这个标签暂无文稿"
        case .recovery: "暂无检查点"
        }
    }

    private var recoveryList: some View {
        List(checkpoints) { entry in
            Button {
                Task {
                    do {
                        var copy = try await RecoveryCheckpoint.open(entry.id)
                        copy.manuscriptID = UUID()
                        try FootnoteAnchors.migrate(&copy)
                        let restored = copy
                        newDocument(restored)
                    } catch { failure = error.localizedDescription }
                }
            } label: {
                HStack {
                    Label(entry.name, systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Text(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain).help("以新文稿窗口打开恢复副本")
        }.listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private func select(_ item: HomeLocation) {
        guard location != item || !query.isEmpty else { return }
        location = item
        query = ""
    }

    private var organizer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("批量整理文稿").font(.headline)
            List(workspace.entries, selection: $selected) { entry in
                LabeledContent(entry.name, value: entry.group ?? "未分组").tag(entry.id)
            }.frame(minHeight: 220)
            TextField("分组名称，留空移出分组", text: $groupName)
            HStack {
                Button("应用分组") {
                    workspace.organize(selected, group: groupName)
                }.disabled(selected.isEmpty)
                Button("取消选中文稿的收藏") { workspace.removeFavorites(selected) }.disabled(selected.isEmpty)
                Spacer()
                Button("关闭") { showOrganizer = false }
            }
        }.padding(18).frame(minWidth: 470)
    }

    private func relink(_ entry: WriterWorkspace.Entry) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = WriterSourceKind.openTypes
        panel.message = "请选择《\(entry.name)》移动后的文件。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        workspace.replaceMissing(entry.id, with: url)
    }


    private func chooseFavorite() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = WriterSourceKind.openTypes
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where workspace.entry(for: url)?.favorite != true {
            workspace.toggleFavorite(url)
        }
    }

    private func chooseDocument() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = WriterSourceKind.openTypes
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    private func open(_ url: URL) {
        failure = ""
        Task { @MainActor in
            do {
                if KongWriterWordDocument.accepts(url) {
                    try KongWriterWordDocument.open(url)
                } else if let kind = KongWriterSourceDocument.kind(for: url) {
                    try KongWriterSourceDocument.open(url, as: kind)
                } else { try await openDocument(at: url) }
            } catch { failure = "无法打开《\(url.lastPathComponent)》：\(error.localizedDescription)" }
        }
    }

    private func row(_ entry: WriterWorkspace.Entry) -> some View {
        let exists = FileManager.default.fileExists(atPath: entry.url.path)
        let suffix = entry.url.pathExtension.lowercased()
        return HStack(spacing: 10) {
            Button { if exists { open(entry.url) } else { relink(entry) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: fileSymbol(suffix))
                        .font(.system(size: 17)).foregroundStyle(exists ? accent : Color.secondary)
                        .frame(width: 32, height: 34)
                        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name).font(.body.weight(.medium)).lineLimit(1)
                        if !entry.tagNames.isEmpty {
                            Text(entry.tagNames.map { "#" + $0 }.joined(separator: "   "))
                                .font(.caption).foregroundStyle(accent).lineLimit(1)
                        }
                        Text(exists
                             ? "\(suffix.uppercased())  ·  \(entry.url.deletingLastPathComponent().lastPathComponent)"
                             : "文件已移动或暂时不可用")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(entry.url.path)
            if !exists {
                Button("重新定位…") { relink(entry) }.controlSize(.small)
            } else if let date = entry.opened {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { tagging = entry } label: {
                Image(systemName: entry.tagNames.isEmpty ? "tag" : "tag.fill")
                    .foregroundStyle(entry.tagNames.isEmpty ? Color.secondary : accent)
            }.buttonStyle(.borderless).help("编辑标签…").accessibilityLabel("编辑标签")
            Button { workspace.toggleFavorite(entry.url) } label: {
                Image(systemName: entry.favorite ? "star.fill" : "star")
                    .foregroundStyle(entry.favorite ? Color.orange : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(entry.favorite ? "取消收藏" : "添加收藏")
            .accessibilityLabel(entry.favorite ? "取消收藏 \(entry.name)" : "收藏 \(entry.name)")
        }
        .padding(.horizontal, 5).padding(.vertical, 8)
        .contextMenu {
            Button("编辑标签…") { tagging = entry }
            if exists {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            } else { Button("重新定位文件…") { relink(entry) } }
            if location == .recent || location == .home && entry.opened != nil { Button("从最近打开移除") { workspace.clearRecent(entry.url) } }
        }
    }

    private func fileSymbol(_ suffix: String) -> String {
        switch suffix {
        case "md", "markdown": "text.alignleft"
        case "html", "htm": "chevron.left.forwardslash.chevron.right"
        case "txt": "doc.plaintext"
        case "rtf": "doc.richtext"
        default: "doc.text"
        }
    }

}

struct WriterHomeCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("打开 Word 文档…") { KongWriterWordDocument.chooseFile() }
            Menu("新建源码文件") { SourceNewButtons() }
            Button("文稿首页") { openWindow(id: WriterHome.windowID) }
                .keyboardShortcut("0", modifiers: [.command, .shift])
        }
    }
}


struct SourceNewButtons: View {
    var body: some View {
        Button("纯文本（.txt）") { KongWriterSourceDocument.create(.plain) }
        Button("Markdown（.md）") { KongWriterSourceDocument.create(.markdown) }
        Button("HTML（.html）") { KongWriterSourceDocument.create(.html) }
    }
}
