import Foundation

@MainActor
enum RecoveryCheckpoint {
    struct Entry: Identifiable, Codable, Sendable {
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

        var entry: Entry {
            Entry(id: id, name: name, recordedAt: recordedAt, chapterCount: document.chapters.count)
        }
    }

    private static var timers: [UUID: Task<Void, Never>] = [:]
    private static var pending: [UUID: Record] = [:]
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
        if journals[id] == nil {
            journals[id] = Task {
                do {
                    // Serialize periodic full snapshots with deltas. A delayed delta must
                    // never commit against a base that a parallel timer just replaced.
                    let clock = ContinuousClock()
                    var nextFull = clock.now.advanced(by: .seconds(10))
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(2))
                        let full = clock.now >= nextFull
                        try await persist(id, incremental: !full, periodic: true)
                        if full { nextFull = clock.now.advanced(by: .seconds(10)) }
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
        _ = try JSONDecoder().decode(Record.self, from: bytes).document.validated()
        return bytes
    }

    private static func persist(_ id: UUID, incremental: Bool, periodic: Bool = false) async throws {
        guard let record = pending[id], let generation = revisions[id] else { return }
        let file = try directory().appendingPathComponent(id.uuidString + ".json")
        let journal = file.deletingPathExtension().appendingPathExtension("delta")
        let payload = try await Task.detached(priority: .utility) { () throws -> FileSafety.Staged in
            let bytes = try encode(record)
            if incremental, let base = try? ManuscriptVersions.read(file, limit: WriterLimits.document) {
                let delta = try PropertyListEncoder().encode(RecoveryJournal(old: base, new: bytes))
                if delta.count < bytes.count { return try FileSafety.stage(delta, at: journal) }
            }
            return try FileSafety.stage(bytes, at: file)
        }.value
        defer { payload.discard() }
        guard !Task.isCancelled, revisions[id] != nil,
              periodic || generation == revisions[id] else { return }
        try payload.publish()
        if payload.target == file { try? FileManager.default.removeItem(at: journal) }
        cache(record.entry, for: file)
        if !incremental && generation == revisions[id] { clear(id) }
    }

    private static func clear(_ id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        journals.removeValue(forKey: id)?.cancel()
        revisions[id] = nil
        pending[id] = nil
    }

    static func flush(_ id: UUID) throws {
        guard let record = pending[id] else { return }
        let destination = try directory().appendingPathComponent(id.uuidString + ".json")
        try FileSafety.replaceRecovery(encode(record), at: destination)
        try? FileManager.default.removeItem(at: destination.deletingPathExtension().appendingPathExtension("delta"))
        cache(record.entry, for: destination)
        clear(id)
    }

    static func flushAll() throws {
        var failure: Error?
        for id in Array(pending.keys) {
            do { try flush(id) } catch { failure = error }
        }
        do { try WordRecovery.flushAll() } catch { failure = error }
        if let failure { throw failure }
    }

    // An index is disposable. It is never consulted when opening a manuscript.
    private struct Index: Codable {
        struct Stamp: Codable, Equatable {
            let inode: UInt64
            let bytes: Int
            let modified: Date

            init(_ url: URL) throws {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                      let number = attrs[.systemFileNumber] as? NSNumber,
                      let size = attrs[.size] as? NSNumber, size.intValue <= WriterLimits.document,
                      let date = attrs[.modificationDate] as? Date else { throw CocoaError(.fileReadCorruptFile) }
                inode = number.uint64Value
                bytes = size.intValue
                modified = date
            }
        }

        let base: Stamp
        let delta: Stamp?
        let entry: Entry
    }

    private nonisolated static func stamps(_ url: URL) throws -> (Index.Stamp, Index.Stamp?) {
        let base = try Index.Stamp(url)
        let journal = url.deletingPathExtension().appendingPathExtension("delta")
        do { return (base, try Index.Stamp(journal)) }
        catch CocoaError.fileReadNoSuchFile { return (base, nil) }
        catch CocoaError.fileNoSuchFile { return (base, nil) }
    }

    private nonisolated static func cache(_ entry: Entry, for url: URL) {
        guard let (base, delta) = try? stamps(url) else { return }
        writeIndex(Index(base: base, delta: delta, entry: entry), for: url)
    }

    private nonisolated static func writeIndex(_ index: Index, for url: URL) {
        let path = url.deletingPathExtension().appendingPathExtension("index")
        try? PropertyListEncoder().encode(index).write(to: path, options: .atomic)
    }

    nonisolated static func cachedEntry(for url: URL) -> Entry? {
        let path = url.deletingPathExtension().appendingPathExtension("index")
        guard let data = try? ManuscriptVersions.read(path, limit: 64 * 1024),
              let index = try? PropertyListDecoder().decode(Index.self, from: data),
              index.entry.id.uuidString == url.deletingPathExtension().lastPathComponent,
              let (base, delta) = try? stamps(url),
              index.base == base, index.delta == delta else { return nil }
        return index.entry
    }

    private nonisolated static func scan(_ root: URL, legacy: URL) throws -> [Entry] {
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var results: [Entry] = []
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent), id != legacyID else { continue }
            if let hit = cachedEntry(for: url) { results.append(hit); continue }
            let before = try? stamps(url)
            guard let record = try? readRecord(url) else { continue }
            results.append(record.entry)
            // Keep the original stamps even if the editor writes again while we decode.
            if let (base, delta) = before {
                writeIndex(Index(base: base, delta: delta, entry: record.entry), for: url)
            }
        }
        if let bytes = try? ManuscriptVersions.read(legacy, limit: WriterLimits.document),
           let manuscript = try? DraftDocument.readNative(bytes) {
            let timestamp = (try? legacy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            results.append(Entry(id: legacyID, name: "旧版检查点", recordedAt: timestamp, chapterCount: manuscript.chapters.count))
        }
        return results.sorted { $0.recordedAt > $1.recordedAt }
    }

    static func entries() throws -> [Entry] {
        try flushAll()
        return try scan(directory(), legacy: legacyURL())
    }

    static func listing() async throws -> [Entry] {
        let root = try directory(), old = try legacyURL()
        let initial = pending.mapValues(\.entry)
        let work = Task.detached(priority: .utility) { try scan(root, legacy: old) }
        let disk = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        var items = initial
        for item in disk where item.recordedAt >= (items[item.id]?.recordedAt ?? .distantPast) { items[item.id] = item }
        for (id, record) in pending { items[id] = record.entry }
        return items.values.sorted { $0.recordedAt > $1.recordedAt }
    }

    static func load(_ id: UUID) throws -> DraftDocument {
        if let record = pending[id] { return record.document }
        return try readDocument(id, root: directory(), legacy: legacyURL())
    }

    static func open(_ id: UUID) async throws -> DraftDocument {
        if let record = pending[id] { return record.document }
        let root = try directory(), old = try legacyURL()
        let draft = try await Task.detached(priority: .userInitiated) {
            try readDocument(id, root: root, legacy: old)
        }.value
        try Task.checkCancellation()
        return draft
    }

    private nonisolated static func readDocument(_ id: UUID, root: URL, legacy: URL) throws -> DraftDocument {
        if id == legacyID { return try DraftDocument.readNative(ManuscriptVersions.read(legacy, limit: WriterLimits.document)) }
        return try readRecord(root.appendingPathComponent("\(id.uuidString).json")).document
    }

    private nonisolated static let legacyID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    private nonisolated static func readRecord(_ url: URL) throws -> Record {
        let base = try ManuscriptVersions.read(url, limit: WriterLimits.document)
        let journal = url.deletingPathExtension().appendingPathExtension("delta")
        let replay = try? PropertyListDecoder().decode(RecoveryJournal.self,
            from: ManuscriptVersions.read(journal, limit: WriterLimits.document)).replay(base)
        func decode(_ data: Data) throws -> Record {
            let record = try JSONDecoder().decode(Record.self, from: data)
            guard record.id.uuidString == url.deletingPathExtension().lastPathComponent,
                  record.id == record.document.manuscriptID else { throw CocoaError(.fileReadCorruptFile) }
            _ = try record.document.validated()
            return record
        }
        if let replay, let current = try? decode(replay) { return current }
        return try decode(base)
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
