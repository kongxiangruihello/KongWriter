import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let writerMarkdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

enum WriterSourceKind: String, CaseIterable, Identifiable, Sendable {
    case plain, markdown, html

    var id: Self { self }
    var title: String {
        switch self {
        case .plain: "纯文本"
        case .markdown: "Markdown"
        case .html: "HTML"
        }
    }
    var suffix: String {
        switch self {
        case .plain: "txt"
        case .markdown: "md"
        case .html: "html"
        }
    }
    var type: UTType {
        switch self {
        case .plain: .plainText
        case .markdown: .writerMarkdown
        case .html: .html
        }
    }
    var initialText: String {
        switch self {
        case .plain, .markdown: ""
        case .html: """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <title>文档</title>
        </head>
        <body>

        </body>
        </html>
        """
        }
    }

    static let openTypes = DraftDocument.readableContentTypes + [.writerMarkdown, .html, .plainText]
}

struct PlainSourceDocument: FileDocument, Sendable {
    static let readableContentTypes: [UTType] = [.plainText]
    var source = SourceFile(.plain)

    init() {}
    init(configuration: ReadConfiguration) throws { source = try SourceFile(configuration.file) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try source.write(existing: configuration.existingFile)
    }
}

struct MarkdownSourceDocument: FileDocument, Sendable {
    static let readableContentTypes: [UTType] = [.writerMarkdown]
    var source = SourceFile(.markdown)

    init() {}
    init(configuration: ReadConfiguration) throws { source = try SourceFile(configuration.file) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try source.write(existing: configuration.existingFile)
    }
}

struct HTMLSourceDocument: FileDocument, Sendable {
    static let readableContentTypes: [UTType] = [.html]
    var source = SourceFile(.html)

    init() {}
    init(configuration: ReadConfiguration) throws { source = try SourceFile(configuration.file) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try source.write(existing: configuration.existingFile)
    }
}

struct SourceFile: Sendable {
    var text: String
    private var encoding = SourceBytes.Encoding.utf8
    let saveBaseline = SaveBaseline()

    init(_ kind: WriterSourceKind) { text = kind.initialText }

    init(_ file: FileWrapper) throws {
        guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        (text, encoding) = try SourceBytes.decode(data)
        saveBaseline.accept(data)
    }

    func write(existing: FileWrapper?) throws -> FileWrapper {
        let data = try SourceBytes.encode(text, as: encoding)
        try saveBaseline.checkAndStage(existing: existing?.regularFileContents, output: data)
        return FileWrapper(regularFileWithContents: data)
    }
}

enum SourceBytes {
    static let limit = 32 * 1024 * 1024
    enum Encoding: CaseIterable, Sendable {
        case utf8, utf8BOM, utf16LE, utf16BE
        var bom: Data {
            switch self {
            case .utf8: Data()
            case .utf8BOM: Data([0xEF, 0xBB, 0xBF])
            case .utf16LE: Data([0xFF, 0xFE])
            case .utf16BE: Data([0xFE, 0xFF])
            }
        }
        var characterEncoding: String.Encoding {
            switch self {
            case .utf8, .utf8BOM: .utf8
            case .utf16LE: .utf16LittleEndian
            case .utf16BE: .utf16BigEndian
            }
        }
    }

    static func decode(_ data: Data) throws -> (String, Encoding) {
        guard data.count <= limit else { throw WordTransferError.tooLarge }
        let encoding = Encoding.allCases.first { !$0.bom.isEmpty && data.starts(with: $0.bom) } ?? .utf8
        if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        guard let text = String(data: data.dropFirst(encoding.bom.count), encoding: encoding.characterEncoding),
              !text.utf8.contains(0) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return (text, encoding)
    }

    static func encode(_ text: String, as encoding: Encoding) throws -> Data {
        guard let bytes = text.data(using: encoding.characterEncoding),
              bytes.count + encoding.bom.count <= limit else { throw WordTransferError.tooLarge }
        return encoding.bom + bytes
    }
}
