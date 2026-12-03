import AppKit
import SwiftUI

@MainActor
final class WriterWorkspace: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        var url: URL
        var opened: Date?
        var favorite = false
        var group: String?
        var chapter: UUID?
        var caret = 0
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    static let shared = WriterWorkspace()
    @Published private(set) var entries: [Entry]
    private var activeFiles = Set<URL>()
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
        entries.first { $0.url == normalized(url) }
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
        guard let index = entries.firstIndex(where: { $0.id == old }),
              !FileManager.default.fileExists(atPath: old.path) else { return }
        let location = normalized(new)
        let previous = entries.remove(at: index)
        modify(location) {
            $0.favorite = $0.favorite || previous.favorite
            $0.group = $0.group ?? previous.group
            if $0.opened == nil || ($0.opened ?? .distantPast) < (previous.opened ?? .distantPast) {
                $0.opened = previous.opened
                $0.chapter = previous.chapter
                $0.caret = previous.caret
            }
        }
        persist()
    }

    func clearRecent(_ url: URL) {
        modify(normalized(url)) { $0.opened = nil }
        persist()
    }

    func remember(_ url: URL, chapter: UUID, caret: Int) {
        let url = normalized(url)
        guard let index = entries.firstIndex(where: { $0.url == url }),
              entries[index].chapter != chapter || entries[index].caret != caret else { return }
        entries[index].chapter = chapter
        entries[index].caret = caret
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.persist()
        }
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
        pendingSave?.cancel()
        pendingSave = nil
        let recent = entries.filter { $0.opened != nil }.sorted { ($0.opened ?? .distantPast) > ($1.opened ?? .distantPast) }
        let retained = Set(recent.prefix(60).map(\.id)).union(activeFiles)
        let saved = entries.filter { $0.favorite || retained.contains($0.id) }
        if saved != entries { entries = saved }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.entriesKey) }
    }

    private func normalized(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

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

struct WriterHome: View {
    static let windowID = "writer-home"
    @ObservedObject private var workspace = WriterWorkspace.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.newDocument) private var newDocument
    @Environment(\.openDocument) private var openDocument
    @State private var query = ""
    @State private var groupFilter: String?
    @State private var selected = Set<URL>()
    @State private var showOrganizer = false
    @State private var groupName = ""
    @State private var failure = ""
    @State private var checkpoints: [RecoveryCheckpoint.Entry] = []

    private var groups: [String] {
        Set(workspace.entries.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var filtered: [WriterWorkspace.Entry] {
        workspace.entries.filter {
            let matchesGroup = groupFilter == nil || groupFilter == $0.group
            return matchesGroup && (query.isEmpty || $0.name.localizedStandardContains(query)
                || $0.url.path.localizedStandardContains(query) || $0.group?.localizedStandardContains(query) == true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("KongWriter").font(.largeTitle.weight(.semibold))
                    Text("文稿工作台").foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: chooseDocument) {
                    Label("打开文稿…", systemImage: "folder")
                }
                Menu {
                    Button("KongWriter 文稿") { newDocument(DraftDocument()) }
                    Divider()
                    SourceNewButtons()
                } label: {
                    Label("新建", systemImage: "plus")
                }.menuStyle(.borderedButton)
            }
            HStack {
                TextField("查找文稿或分组", text: $query).textFieldStyle(.roundedBorder)
                Picker("分组", selection: $groupFilter) {
                    Text("所有分组").tag(nil as String?)
                    ForEach(groups, id: \.self) { Text($0).tag(Optional($0)) }
                }.frame(maxWidth: 190)
                Button("批量整理…") { selected = []; showOrganizer = true }
            }
            List {
                Section("收藏") {
                    let favorites = filtered.filter(\.favorite).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    if favorites.isEmpty { Text("在文稿右侧点击星标，即可添加收藏。").foregroundStyle(.secondary) }
                    ForEach(favorites) { entry in row(entry, isRecent: false) }
                }
                Section("最近打开") {
                    let recent = filtered.filter { $0.opened != nil }.sorted { ($0.opened ?? .distantPast) > ($1.opened ?? .distantPast) }
                    if recent.isEmpty { Text("暂无最近文稿").foregroundStyle(.secondary) }
                    ForEach(recent) { entry in row(entry, isRecent: true) }
                }
                if !checkpoints.isEmpty {
                    Section("文稿检查点") {
                        ForEach(checkpoints) { entry in
                            Button {
                                do {
                                    var copy = try RecoveryCheckpoint.load(entry.id)
                                    copy.manuscriptID = UUID()
                                    try FootnoteAnchors.migrate(&copy)
                                    let restored = copy
                                    newDocument(restored)
                                } catch { failure = error.localizedDescription }
                            } label: {
                                HStack {
                                    Label(entry.name, systemImage: "clock.arrow.circlepath")
                                    Spacer()
                                    Text(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain).help("以新文稿窗口打开恢复副本")
                        }
                    }
                }
            }.listStyle(.inset)
            HStack {
                if !failure.isEmpty { Text(failure).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("收藏文件…", action: chooseFavorite)
                Button("软件更新…") { openWindow(id: WriterUpdateSheet.windowID) }
            }
        }
        .padding(24).frame(minWidth: 680, minHeight: 470)
        .sheet(isPresented: $showOrganizer) { organizer }
        .dropDestination(for: URL.self) { urls, _ in
            let supported = urls.filter { $0.isFileURL && ["kongwriter", "rtf", "txt", "md", "markdown", "html", "htm"].contains($0.pathExtension.lowercased()) }
            for url in supported { open(url) }
            return !supported.isEmpty
        }
        .task {
            workspace.importSystemRecents()
            refreshCheckpoints()
            let arguments = CommandLine.arguments
            if arguments.count == 3, arguments[1] == "--home-launch-test" {
                try? Data("KongWriter home".utf8).write(to: URL(fileURLWithPath: arguments[2]), options: .atomic)
            } else if arguments.count == 4, arguments[1] == "--source-window-test" {
                try? await Task.sleep(for: .milliseconds(550))
                let output = URL(fileURLWithPath: arguments[3])
                switch arguments[2] {
                case "new-plain": KongWriterSourceDocument.create(.plain)
                case "new-markdown": KongWriterSourceDocument.create(.markdown)
                case "new-html": KongWriterSourceDocument.create(.html)
                default:
                    do {
                        let url = URL(fileURLWithPath: arguments[2])
                        if let kind = KongWriterSourceDocument.kind(for: url) {
                            try KongWriterSourceDocument.open(url, as: kind)
                        } else { try await openDocument(at: url) }
                    } catch { try? Data(error.localizedDescription.utf8).write(to: output, options: .atomic) }
                }
            }
        }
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
                    if let groupFilter, !groups.contains(groupFilter) { self.groupFilter = nil }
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

    private func refreshCheckpoints() { checkpoints = (try? RecoveryCheckpoint.entries()) ?? [] }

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
                if let kind = KongWriterSourceDocument.kind(for: url) {
                    try KongWriterSourceDocument.open(url, as: kind)
                } else { try await openDocument(at: url) }
            } catch { failure = "无法打开《\(url.lastPathComponent)》：\(error.localizedDescription)" }
        }
    }

    private func row(_ entry: WriterWorkspace.Entry, isRecent: Bool) -> some View {
        HStack {
            Button {
                open(entry.url)
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(entry.name)
                        Text(entry.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } icon: { Image(systemName: "doc.text").foregroundStyle(Color.accentColor) }
            }.buttonStyle(.plain)
            Spacer()
            if let group = entry.group { Text(group).font(.caption).foregroundStyle(.secondary) }
            if isRecent, let date = entry.opened {
                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Button { workspace.toggleFavorite(entry.url) } label: {
                Image(systemName: entry.favorite ? "star.fill" : "star")
                    .foregroundStyle(entry.favorite ? Color.orange : Color.secondary)
            }.buttonStyle(.borderless).help(entry.favorite ? "取消收藏" : "添加收藏")
        }.contextMenu {
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            if !FileManager.default.fileExists(atPath: entry.url.path) {
                Button("重新定位文件…") { relink(entry) }
            }
            if isRecent { Button("从最近打开移除") { workspace.clearRecent(entry.url) } }
        }
    }
}

struct WriterHomeCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(after: .newItem) {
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
