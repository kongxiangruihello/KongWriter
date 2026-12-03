import AppKit
import SwiftUI

enum ChapterProgress: String, Codable, CaseIterable, Identifiable, Sendable {
    case planning = "构思", drafting = "初稿", checking = "待核对", finished = "定稿"
    var id: String { rawValue }
}

struct WriterPageLayout: Codable, Equatable, Sendable {
    enum Numbering: String, Codable, CaseIterable, Identifiable, Sendable {
        case arabic = "1, 2, 3", roman = "i, ii, iii", hidden = "不显示"
        var id: String { rawValue }

        func label(_ number: Int) -> String {
            guard self != .hidden else { return "" }
            guard self == .roman, (1...3999).contains(number) else { return String(number) }
            var number = number
            var text = ""
            for (value, symbol) in [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"),
                                    (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"),
                                    (5, "v"), (4, "iv"), (1, "i")] {
                text += String(repeating: symbol, count: number / value)
                number %= value
            }
            return text
        }
    }

    var header = ""
    var footer = ""
    var numbering: Numbering = .arabic
    var hideFirstNumber = false
}

struct WriterPageLayoutControls: View {
    @Binding var layout: WriterPageLayout

    var body: some View {
        TextField("页眉", text: $layout.header)
        TextField("页脚", text: $layout.footer)
        Picker("页码格式", selection: $layout.numbering) {
            ForEach(WriterPageLayout.Numbering.allCases) { Text($0.rawValue).tag($0) }
        }
        Toggle("首页不显示页码", isOn: $layout.hideFirstNumber)
    }
}

struct WriterExportPreset: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var currentChapter: Bool
    var includeBibliography: Bool
    var includeContents: Bool
    var numberChapters: Bool
    var anonymous: Bool
    var chapterIDs: Set<UUID>?

    static let defaults = [
        Self(name: "期刊匿名稿", currentChapter: true, includeBibliography: true, includeContents: false, numberChapters: false, anonymous: true),
        Self(name: "出版社书稿", currentChapter: false, includeBibliography: true, includeContents: true, numberChapters: true, anonymous: false),
        Self(name: "课堂讲稿", currentChapter: true, includeBibliography: false, includeContents: false, numberChapters: false, anonymous: false)
    ]
}

struct CitationFinding: Identifiable {
    let id: String
    let note: UUID?
    let text: String
}

@MainActor
enum CitationAudit {
    static func findings(in draft: DraftDocument) -> [CitationFinding] {
        let sourceGroups = Dictionary(grouping: draft.sources, by: { normalized($0.author + "|" + $0.title + "|" + $0.edition) })
        let sources = Dictionary(draft.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var warnings: [CitationFinding] = []
        for group in sourceGroups.values where group.count > 1 && !group[0].title.isEmpty {
            let ids = Set(group.map(\.id))
            let linked = draft.notes.first { $0.sourceID.map(ids.contains) == true }
            warnings.append(.init(id: "duplicate-" + group[0].id.uuidString, note: linked?.id,
                                  text: "可能重复的文献《\(group[0].title)》（\(group.count) 条）"))
        }
        for note in draft.notes {
            let id = note.id.uuidString
            if let sourceID = note.sourceID, let source = sources[sourceID] {
                let location = note.citationLocator?.trimmingCharacters(in: .whitespacesAndNewlines)
                if (location ?? "").isEmpty && source.page.isEmpty && !note.text.contains("页") && !note.text.contains("卷") {
                    warnings.append(.init(id: id + "-locator", note: note.id, text: "未填写引证位置 · " + note.text))
                }
                if source.kind == .classic && source.volume.isEmpty && !note.text.contains("卷") && !note.text.contains("篇") {
                    warnings.append(.init(id: id + "-volume", note: note.id, text: "古籍未注明卷次或篇名 · " + source.title))
                }
            } else if note.sourceID != nil {
                warnings.append(.init(id: id + "-source", note: note.id, text: "关联文献已移除 · " + note.text))
            }
            let links = note.sourceLinks ?? [note.sourceURL ?? ""]
            if links.contains(where: { !$0.isEmpty && brokenLocalLink($0) }) {
                warnings.append(.init(id: id + "-link", note: note.id, text: "本地出处路径无法访问 · " + note.text))
            }
        }
        return warnings.sorted { $0.id < $1.id }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
            .filter { !$0.isWhitespace }
    }

    private static func brokenLocalLink(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme else { return true }
        if url.isFileURL { return !FileManager.default.fileExists(atPath: url.path) }
        guard scheme == "kongfolio" else { return false }
        guard let ref = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ref" })?.value,
              let data = Data(base64Encoded: ref),
              let source = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = source["path"] as? String else { return true }
        return !FileManager.default.fileExists(atPath: path)
    }
}
