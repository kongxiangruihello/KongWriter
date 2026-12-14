import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let kongWriter = UTType(exportedAs: "com.kongwriter.manuscript", conformingTo: .data)
    static let wordOpenXML = UTType(filenameExtension: "docx") ?? .data
}

struct StyleSpan: Codable, Equatable, Sendable {
    let offset: Int
    let length: Int
    let style: WriterParagraphStyle
}

struct WriterChapter: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title = "正文"
    var rtf = ChapterSnapshot(WriterChapter.emptyRTF)
    var styles: [StyleSpan] = []
    var restartPageNumber: Int?
    var progress: ChapterProgress?
    var memo: String?
    var pageLayout: WriterPageLayout?
    var referenceAnchors: [HeadingReferenceAnchor]?
    var containsCrossReferences: Bool?
    var isGeneratedContents: Bool?
    var reviewAnchors: [ReviewAnchorSpan]?

    static let emptyRTF = Data(#"{\rtf1\ansi\deff0{\fonttbl{\f0 Helvetica;}}\f0\fs30 }"#.utf8)

    @MainActor
    func attributedText() throws -> NSAttributedString {
        let text = try rtf.attributedText()
        let restored = NSMutableAttributedString(attributedString: text)
        for span in styles {
            guard span.offset >= 0, span.length >= 0, span.offset <= restored.length,
                  span.length <= restored.length - span.offset else { throw CocoaError(.fileReadCorruptFile) }
            restored.addAttribute(.writerParagraphStyle, value: span.style.rawValue,
                                  range: NSRange(location: span.offset, length: span.length))
        }
        for span in reviewAnchors ?? [] {
            guard span.offset >= 0, span.length > 0, span.offset <= restored.length,
                  span.length <= restored.length - span.offset else { throw CocoaError(.fileReadCorruptFile) }
            restored.addAttribute(.reviewThreads, value: span.threads.map(\.uuidString),
                                  range: NSRange(location: span.offset, length: span.length))
        }
        for anchor in referenceAnchors ?? [] {
            guard anchor.offset >= 0, anchor.length > 0, anchor.offset <= restored.length,
                  anchor.length <= restored.length - anchor.offset else { throw CocoaError(.fileReadCorruptFile) }
            restored.addAttribute(.writerHeadingReference, value: anchor.id.uuidString,
                                  range: NSRange(location: anchor.offset, length: anchor.length))
        }
        return restored
    }

    @MainActor
    mutating func update(from text: NSAttributedString) throws {
        let serialized = ChapterSnapshot(text: text)
        var semanticSpans: [StyleSpan] = []
        text.enumerateAttribute(.writerParagraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let raw = value as? String, let style = WriterParagraphStyle(rawValue: raw), style != .body else { return }
            semanticSpans.append(StyleSpan(offset: range.location, length: range.length, style: style))
        }
        var anchors: [ReviewAnchorSpan] = []
        text.enumerateAttribute(.reviewThreads, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let ids = (value as? [String])?.compactMap(UUID.init(uuidString:)) ?? []
            if !ids.isEmpty {
                anchors.append(ReviewAnchorSpan(offset: range.location, length: range.length, threads: ids))
            }
        }
        var referenceSpans: [HeadingReferenceAnchor] = []
        text.enumerateAttribute(.writerHeadingReference, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let raw = value as? String, let id = UUID(uuidString: raw) {
                referenceSpans.append(.init(id: id, offset: range.location, length: range.length))
            }
        }
        referenceAnchors = referenceSpans.isEmpty ? nil : referenceSpans
        var references = false
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if ManuscriptReferences.id(from: value) != nil { references = true; stop.pointee = true }
        }
        containsCrossReferences = references ? true : nil
        rtf = serialized
        styles = semanticSpans
        reviewAnchors = anchors.isEmpty ? nil : anchors
    }
}

struct WriterNote: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var number: Int
    var text: String
    var sourceID: UUID?
    var sourceURL: String?
    var sourceLinks: [String]?
    var citationLocator: String?
}

struct WriterSource: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case book = "专著"
        case article = "期刊论文"
        case classic = "古籍"
        var id: String { rawValue }
    }
    var id = UUID()
    var author = ""
    var title = ""
    var volume = ""
    var edition = ""
    var page = ""
    var url = ""
    var kind: Kind?

    var citation: String { citation(volume: volume, edition: edition, page: page) }

    func citation(volume: String, edition: String, page: String) -> String {
        [author, title.isEmpty ? "" : "《\(title)》", volume, edition, page]
            .filter { !$0.isEmpty }
            .joined(separator: "，")
    }
}

struct DraftDocument: FileDocument, Codable, Equatable, Sendable {
    static let readableContentTypes: [UTType] = [.kongWriter, .rtf]
    static let writableContentTypes: [UTType] = [.kongWriter, .rtf]

    var schemaVersion = 2
    var manuscriptID: UUID? = UUID()
    var chapters = [WriterChapter()]
    var notes: [WriterNote] = []
    var sources: [WriterSource] = []
    var margin: Double = 72
    var includeContentsInPDF: Bool?
    var restartFootnotesByChapter: Bool?
    var reviewThreads: [ReviewThread]?
    var pageLayout: WriterPageLayout?
    let saveBaseline = SaveBaseline()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, manuscriptID, chapters, notes, sources, margin, includeContentsInPDF, reviewThreads, restartFootnotesByChapter, pageLayout
    }

    init() {}

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= 128 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if configuration.contentType == .rtf {
            self.init()
            _ = try Self.decode(data)
            chapters[0].rtf = ChapterSnapshot(data)
        } else {
            self = try Self.readNative(data)
        }
        saveBaseline.accept(data)
    }

    static func readNative(_ data: Data) throws -> Self {
        try JSONDecoder().decode(Self.self, from: WriterLimits.checked(data)).validated()
    }

    func validated() throws -> Self {
        let draft = self
        let threads = draft.reviewThreads ?? []
        guard (1...3).contains(draft.schemaVersion), Set(threads.map(\.id)).count == threads.count,
              threads.allSatisfy({ !$0.messages.isEmpty &&
                  Set($0.messages.map(\.id)).count == $0.messages.count }), !draft.chapters.isEmpty,
              Set(draft.chapters.map(\.id)).count == draft.chapters.count,
              draft.chapters.filter({ $0.isGeneratedContents == true }).count <= 1,
              Set(draft.notes.map(\.id)).count == draft.notes.count,
              Set(draft.notes.map(\.number)).count == draft.notes.count,
              draft.notes.allSatisfy({ $0.number > 0 && $0.number < 1_000_000 }),
              draft.chapters.allSatisfy({ $0.restartPageNumber.map { (1...9999).contains($0) } ?? true }),
              (36...144).contains(draft.margin) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return draft
    }

    func verifiedBytes() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try WriterLimits.checked(encoder.encode(self))
        _ = try Self.readNative(data)
        return data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data: Data
        if configuration.contentType == .rtf {
            guard chapters.count == 1, chapters[0].styles.isEmpty, notes.isEmpty, sources.isEmpty,
                  reviewThreads?.isEmpty != false, restartFootnotesByChapter != true, pageLayout == nil,
                  chapters[0].pageLayout == nil, chapters[0].progress == nil, chapters[0].memo?.isEmpty != false,
                  chapters[0].referenceAnchors?.isEmpty != false, chapters[0].containsCrossReferences != true else {
                throw WordTransferError.incompatible("此稿包含章节、语义样式或学术资料。请保存为 KongWriter 文稿。")
            }
            data = try WriterLimits.checked(chapters[0].rtf.bytes())
            _ = try Self.decode(data)
        } else {
            data = try verifiedBytes()
        }
        try saveBaseline.checkAndStage(existing: configuration.existingFile?.regularFileContents, output: data)
        return FileWrapper(regularFileWithContents: data)
    }

    @MainActor
    func recoveryExcerpt(limit: Int = 12_000) throws -> String {
        var result = ""
        var remaining = limit
        for (i, chapter) in chapters.enumerated() {
            if remaining == 0 { return result + Self.previewNotice }
            let heading = chapters.count > 1 ? (i == 0 ? "" : "\n\n") + chapter.title + "\n" : ""
            let text = try chapter.rtf.attributedText().string
            for part in [heading, text] {
                let prefix = part.prefix(remaining)
                result += prefix
                if prefix.endIndex != part.endIndex { return result + Self.previewNotice }
                remaining -= prefix.count
            }
        }
        return result
    }

    static let previewNotice = "\n\n……仅显示部分正文，恢复副本将保留全文。"

    static func recoveryExcerpt(_ text: String) -> String {
        let prefix = text.prefix(12_000)
        return String(prefix) + (prefix.endIndex == text.endIndex ? "" : previewNotice)
    }

    @MainActor
    func compiledText() throws -> NSAttributedString {
        let all = NSMutableAttributedString(string: "")
        for (index, chapter) in chapters.enumerated() {
            if index > 0 { all.append(NSAttributedString(string: "\n\n")) }
            if chapters.count > 1 {
                all.append(NSAttributedString(string: chapter.title + "\n", attributes: WriterParagraphStyle.heading1.attributes()))
            }
            all.append(try chapter.attributedText())
        }
        return all
    }

    static func decode(_ data: Data) throws -> NSAttributedString {
        try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                               documentAttributes: nil)
    }

    static func encode(_ text: NSAttributedString) throws -> Data {
        try text.data(from: NSRange(location: 0, length: text.length),
                      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }
}
