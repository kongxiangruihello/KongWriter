import AppKit
import ZIPFoundation

/// The detached worker receives only immutable bytes, never live XML or editor objects.
struct WordSnapshot: Sendable, Codable {
    let original: Data
    let replacements: [String: Data]

    func build() throws -> Data {
        if replacements.isEmpty { return original }
        let output = try WordPackage.rewrite(Archive(data: original, accessMode: .read), replacing: replacements)
        let archive = try Archive(data: output, accessMode: .read)
        for path in replacements.keys {
            guard let part = archive[path] else { throw WordTransferError.malformed }
            _ = try WordPackage.readXML(archive, entry: part)
        }
        return output
    }
}

@MainActor
final class WordRecovery {
    private(set) var id = UUID()
    private var name = "未命名"
    private var active = false
    private var scheduled: Task<Void, Never>?
    private var writing = false
    private weak var latest: WordOriginalFile?
    private var revision = 0
    private var archived = -1
    private var queued: (WordSnapshot, Int)?
    private static let sessions = NSHashTable<WordRecovery>.weakObjects()
    private let writes = DispatchQueue(label: "KongWriter.WordRecovery", qos: .utility)
    private var finishing = false
    private var initial: Data?

    static func flushAll() throws {
        var failure: Error?
        for session in sessions.allObjects {
            do { try session.flush() }
            catch { session.failed?(error.localizedDescription); failure = error }
        }
        if let failure { throw failure }
    }

    private nonisolated static func store(_ snapshot: WordSnapshot, id: UUID, name: String) throws {
        try WritingHistory.shared.recordSync(id: id, name: name, suffix: "docx", bytes: snapshot.build())
    }

    private func flush() throws {
        guard active, archived < revision else { return }
        let snapshot: WordSnapshot
        if let latest { snapshot = try latest.snapshot() }
        else if revision == 0, let initial { snapshot = WordSnapshot(original: initial, replacements: [:]) }
        else { throw CocoaError(.fileWriteUnknown) }
        // The serial writer never waits for AppKit. A delayed older write cannot overtake this one.
        try writes.sync { try Self.store(snapshot, id: id, name: name) }
        archived = revision
        initial = nil
        queued = nil
        scheduled?.cancel()
        scheduled = nil
    }
    var failed: ((String) -> Void)?

    func begin(_ original: Data, url: URL?) {
        guard !active else { return }
        if let url {
            name = url.deletingPathExtension().lastPathComponent
            id = WriterWorkspace.shared.entry(for: url)?.historyID ?? id
        }
        active = true
        Self.sessions.add(self)
        initial = original
        RecoverySession.begin(id)
        enqueue(WordSnapshot(original: original, replacements: [:]), revision: 0)
    }

    func changed(_ file: WordOriginalFile, url: URL?) {
        begin(file.bytes, url: url)
        if let url { name = url.deletingPathExtension().lastPathComponent }
        latest = file
        revision += 1
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self else { return }
            self.scheduled = nil
            self.capture()
        }
    }

    func capture() {
        guard let latest, archived < revision else { return }
        do { enqueue(try latest.snapshot(), revision: revision) }
        catch { failed?(error.localizedDescription) }
    }

    private func enqueue(_ snapshot: WordSnapshot, revision number: Int) {
        // Coalesce intermediate revisions while a large archive is being written.
        // The original and the most recent revision are always kept.
        if writing {
            queued = (snapshot, number)
            return
        }
        writing = true
        writes.async { [self, id, name] in
            let result = Result { try Self.store(snapshot, id: id, name: name) }
            Task { @MainActor [self] in
                if number > archived {
                    switch result {
                    case .success: archived = number; initial = nil
                    case .failure(let error): failed?(error.localizedDescription)
                    }
                }
                writing = false
                if let (next, nextRevision) = queued {
                    queued = nil
                    if nextRevision > archived { enqueue(next, revision: nextRevision) }
                }
                if finishing && active && archived == revision { endSession() }
            }
        }
    }

    private func endSession() {
        active = false
        Self.sessions.remove(self)
        RecoverySession.end(id)
    }

    func finish() {
        guard active else { return }
        scheduled?.cancel()
        finishing = true
        do { try flush(); endSession() }
        catch { failed?(error.localizedDescription); capture() }
    }
}
