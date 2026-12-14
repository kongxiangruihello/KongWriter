import AppKit
import ZIPFoundation

/// The detached worker receives only immutable bytes, never live XML or editor objects.
struct WordSnapshot: Sendable {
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
    private var worker: Task<Void, Never>?
    private weak var latest: WordOriginalFile?
    private var revision = 0
    private var archived = 0
    var failed: ((String) -> Void)?

    func begin(_ original: Data, url: URL?) {
        guard !active else { return }
        if let url {
            name = url.deletingPathExtension().lastPathComponent
            id = WriterWorkspace.shared.entry(for: url)?.historyID ?? id
        }
        active = true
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
        let previous = worker
        worker = Task { [id, name, weak self] in
            await previous?.value
            do {
                let bytes = try await Task.detached(priority: .utility) { try snapshot.build() }.value
                try await WritingHistory.shared.record(id: id, name: name, suffix: "docx", bytes: bytes)
                self?.archived = number
            } catch { self?.failed?(error.localizedDescription) }
        }
    }

    func finish() {
        guard active else { return }
        scheduled?.cancel()
        capture()
        Task { [self] in
            await worker?.value
            if archived == revision { RecoverySession.end(id) }
        }
    }
}
