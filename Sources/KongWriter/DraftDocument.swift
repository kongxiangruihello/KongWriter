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
    var rtf = WriterChapter.emptyRTF
    var styles: [StyleSpan] = []
    var restartPageNumber: Int?

    static let emptyRTF = Data(#"{\rtf1\ansi\deff0{\fonttbl{\f0 Helvetica;}}\f0\fs30 }"#.utf8)

    @MainActor
    func attributedText() throws -> NSAttributedString {
        let text = try DraftDocument.decode(rtf)
        let restored = NSMutableAttributedString(attributedString: text)
        for span in styles {
            guard span.offset >= 0, span.length >= 0, span.offset <= restored.length,
                  span.length <= restored.length - span.offset else { throw CocoaError(.fileReadCorruptFile) }
            restored.addAttribute(.writerParagraphStyle, value: span.style.rawValue,
                                  range: NSRange(location: span.offset, length: span.length))
        }
        return restored
    }

    @MainActor
    mutating func update(from text: NSAttributedString) throws {
        let serialized = try DraftDocument.encode(text)
        var semanticSpans: [StyleSpan] = []
        text.enumerateAttribute(.writerParagraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let raw = value as? String, let style = WriterParagraphStyle(rawValue: raw), style != .body else { return }
            semanticSpans.append(StyleSpan(offset: range.location, length: range.length, style: style))
        }
        rtf = serialized
        styles = semanticSpans
    }
}

struct WriterNote: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var number: Int
    var text: String
}

struct WriterSource: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var author = ""
    var title = ""
    var volume = ""
    var edition = ""
    var page = ""
    var url = ""

    var citation: String {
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
    let saveBaseline = SaveBaseline()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, manuscriptID, chapters, notes, sources, margin, includeContentsInPDF
    }

    init() {}

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= 128 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if configuration.contentType == .rtf {
            self.init()
            _ = try Self.decode(data)
            chapters[0].rtf = data
        } else {
            self = try Self.readNative(data)
        }
        saveBaseline.accept(data)
    }

    static func readNative(_ data: Data) throws -> Self {
        let draft = try JSONDecoder().decode(Self.self, from: data)
        guard (1...2).contains(draft.schemaVersion), !draft.chapters.isEmpty,
              Set(draft.chapters.map(\.id)).count == draft.chapters.count,
              Set(draft.notes.map(\.id)).count == draft.notes.count,
              Set(draft.notes.map(\.number)).count == draft.notes.count,
              draft.notes.allSatisfy({ $0.number > 0 && $0.number < 1_000_000 }),
              draft.chapters.allSatisfy({ $0.restartPageNumber.map { (1...9999).contains($0) } ?? true }),
              (36...144).contains(draft.margin) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return draft
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data: Data
        if configuration.contentType == .rtf {
            guard chapters.count == 1, chapters[0].styles.isEmpty, notes.isEmpty, sources.isEmpty else {
                throw WordTransferError.incompatible("此稿包含章节、语义样式或学术资料。请保存为 KongWriter 文稿。")
            }
            data = chapters[0].rtf
        } else {
            data = try JSONEncoder().encode(self)
        }
        try saveBaseline.checkAndStage(existing: configuration.existingFile?.regularFileContents, output: data)
        return FileWrapper(regularFileWithContents: data)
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
