import Foundation

@MainActor
enum RecoveryCheckpoint {
    struct Entry: Identifiable {
        let id: UUID
        let name: String
        let recordedAt: Date
        let chapterCount: Int
    }

    private struct Record: Codable, Sendable {
        let id: UUID
        let name: String
        let recordedAt: Date
        let document: DraftDocument
    }

    private static var timers: [UUID: Task<Void, Never>] = [:]
    private static var pending: [UUID: Record] = [:]
    private static var deadlines: [UUID: Task<Void, Never>] = [:]
    private static var journals: [UUID: Task<Void, Never>] = [:]
    private static var revisions: [UUID: UUID] = [:]
    private static var testDirectory: URL?

    static func useTestDirectory(_ directory: URL) {
        precondition(timers.isEmpty && pending.isEmpty)
        testDirectory = directory
    }

    static func schedule(_ document: DraftDocument, name: String) {
        guard let id = document.manuscriptID else { return }
        pending[id] = Record(id: id, name: name, recordedAt: Date(), document: document)
        revisions[id] = UUID()
        if deadlines[id] == nil {
            deadlines[id] = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                    try flush(id)
                } catch is CancellationError {} catch { notify(error) }
            }
        }
        if journals[id] == nil {
            journals[id] = Task {
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(2))
                        try await persist(id, incremental: true)
                    }
                } catch is CancellationError {} catch { journals[id] = nil; notify(error) }
            }
        }
        timers[id]?.cancel()
        timers[id] = Task {
            do {
                try await Task.sleep(for: .milliseconds(600))
                try await persist(id, incremental: false)
            } catch is CancellationError {}
            catch { notify(error) }
        }
    }

    static func notify(_ error: Error) {
        NotificationCenter.default.post(name: .writerRecoveryFailed, object: error.localizedDescription)
        NSLog("KongWriter recovery: %@", error.localizedDescription)
    }

    private nonisolated static func encode(_ record: Record) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try WriterLimits.checked(encoder.encode(record))
        _ = try JSONDecoder().decode(Record.self, from: bytes)
        return bytes
    }

    private static func persist(_ id: UUID, incremental: Bool) async throws {
        guard let record = pending[id], let generation = revisions[id] else { return }
        let file = try directory().appendingPathComponent(id.uuidString + ".json")
        let journal = file.deletingPathExtension().appendingPathExtension("delta")
        let payload = try await Task.detached(priority: .utility) { () throws -> (Data, Bool) in
            let bytes = try encode(record)
            if incremental, let base = try? ManuscriptVersions.read(file, limit: WriterLimits.document) {
                let delta = try PropertyListEncoder().encode(RecoveryJournal(old: base, new: bytes))
                if delta.count < bytes.count { return (delta, true) }
            }
            return (bytes, false)
        }.value
        guard !Task.isCancelled, revisions[id] != nil,
              incremental || generation == revisions[id] else { return }
        if payload.1 {
            try payload.0.write(to: journal, options: .atomic)
        } else {
            try payload.0.write(to: file, options: .atomic)
            try? FileManager.default.removeItem(at: journal)
        }
        if !incremental && generation == revisions[id] { clear(id) }
    }

    private static func clear(_ id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        deadlines.removeValue(forKey: id)?.cancel()
        journals.removeValue(forKey: id)?.cancel()
        revisions[id] = nil
        pending[id] = nil
    }

    static func flush(_ id: UUID) throws {
        guard let record = pending[id] else { return }
        let destination = try directory().appendingPathComponent(id.uuidString + ".json")
        try encode(record).write(to: destination, options: .atomic)
        try? FileManager.default.removeItem(at: destination.deletingPathExtension().appendingPathExtension("delta"))
        clear(id)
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
        let base = try Data(contentsOf: url)
        let journal = url.deletingPathExtension().appendingPathExtension("delta")
        let replay = try? PropertyListDecoder().decode(RecoveryJournal.self,
            from: ManuscriptVersions.read(journal, limit: WriterLimits.document)).replay(base)
        let record = try JSONDecoder().decode(Record.self, from: replay ?? base)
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

extension Notification.Name { static let writerRecoveryFailed = Notification.Name("KongWriter.recoveryFailed") }
