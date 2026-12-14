import AppKit

/// Immutable editor snapshot. The lock protects the shared encoded representation.
/// The wire format remains the original single Data value, including old JSON archives.
final class ChapterSnapshot: Codable, Equatable, @unchecked Sendable {
    // Identity of this immutable revision. Never persisted in the RTF archive.
    let revision = UUID()
    private let text: NSAttributedString?
    private let lock = NSLock()
    private var data: Data?

    init(_ data: Data) { self.data = data; text = nil }
    init(text: NSAttributedString) { self.text = NSAttributedString(attributedString: text) }

    required convenience init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(Data.self))
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(bytes())
    }

    func bytes() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let data { return data }
        guard let text else { throw CocoaError(.fileWriteUnknown) }
        let encoded = try DraftDocument.encode(text)
        data = encoded
        return encoded
    }

    func searchText() throws -> String {
        if let text { return text.string }
        return try DraftDocument.decode(bytes()).string
    }

    @MainActor func attributedText() throws -> NSAttributedString {
        if let text { return text }
        return try DraftDocument.decode(bytes())
    }

    static func == (lhs: ChapterSnapshot, rhs: ChapterSnapshot) -> Bool {
        if lhs === rhs { return true }
        if let a = lhs.text, let b = rhs.text { return a.isEqual(to: b) }
        guard let a = try? lhs.bytes(), let b = try? rhs.bytes() else { return false }
        return a == b
    }
}
