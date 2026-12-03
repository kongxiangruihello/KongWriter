import Foundation

@MainActor
enum RecoveryCheckpoint {
    struct Entry: Identifiable {
        let id: UUID
        let name: String
        let recordedAt: Date
        let chapterCount: Int
    }

    private struct Record: Codable {
        let id: UUID
        let name: String
        let recordedAt: Date
        let document: DraftDocument
    }

    private static var timers: [UUID: Task<Void, Never>] = [:]
    private static var pending: [UUID: Record] = [:]
    private static var testDirectory: URL?

    static func useTestDirectory(_ directory: URL) {
        precondition(timers.isEmpty && pending.isEmpty)
        testDirectory = directory
    }

    static func schedule(_ document: DraftDocument, name: String) {
        guard let id = document.manuscriptID else { return }
        pending[id] = Record(id: id, name: name, recordedAt: Date(), document: document)
        timers[id]?.cancel()
        timers[id] = Task {
            do {
                try await Task.sleep(for: .milliseconds(600))
                try flush(id)
            } catch is CancellationError {}
            catch { NSLog("KongWriter recovery: %@", error.localizedDescription) }
        }
    }

    static func flush(_ id: UUID) throws {
        timers[id] = nil
        guard let record = pending[id] else { return }
        let destination = try directory().appendingPathComponent("\(id.uuidString).json")
        try JSONEncoder().encode(record).write(to: destination, options: .atomic)
        pending[id] = nil
    }

    static func flushAll() throws {
        for id in Array(pending.keys) { try flush(id) }
    }

    static func entries() throws -> [Entry] {
        try flushAll()
        let files = try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: [.fileSizeKey])
        var entries = files.filter { $0.pathExtension == "json" }.compactMap { url -> Entry? in
            guard let record = try? readRecord(url) else { return nil }
            return Entry(id: record.id, name: record.name, recordedAt: record.recordedAt,
                         chapterCount: record.document.chapters.count)
        }
        if let old = try? legacyURL(), let bytes = try? Data(contentsOf: old),
           let manuscript = try? DraftDocument.readNative(bytes) {
            let timestamp = (try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            entries.append(Entry(id: legacyID, name: "旧版检查点", recordedAt: timestamp, chapterCount: manuscript.chapters.count))
        }
        return entries.sorted { $0.recordedAt > $1.recordedAt }
    }

    static func load(_ id: UUID) throws -> DraftDocument {
        if id == legacyID { return try DraftDocument.readNative(Data(contentsOf: legacyURL())) }
        return try readRecord(directory().appendingPathComponent("\(id.uuidString).json")).document
    }

    private static let legacyID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    private static func readRecord(_ url: URL) throws -> Record {
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
        guard size.isSymbolicLink != true, (size.fileSize ?? Int.max) <= 128 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
        _ = try DraftDocument.readNative(JSONEncoder().encode(record.document))
        return record
    }

    private static func legacyURL() throws -> URL {
        if let testDirectory { return testDirectory.appendingPathComponent("legacy.recovery") }
        return try directory().deletingLastPathComponent().appendingPathComponent("recovery.kongwriter")
    }

    private static func directory() throws -> URL {
        let fm = FileManager.default
        let root: URL
        if let testDirectory {
            root = testDirectory
        } else {
            root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("KongWriter", isDirectory: true).appendingPathComponent("Recovery", isDirectory: true)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }
}
