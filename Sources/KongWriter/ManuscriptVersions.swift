import Foundation

struct ManuscriptVersion: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let title: String
    var date = Date()
    let chapters: Int
    var automaticKind: String?
}

struct ManuscriptVersions {
    private let root: URL

    init(root: URL? = nil) throws {
        if let root {
            self.root = root
        } else {
            self.root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
                .appendingPathComponent("KongWriter/Versions", isDirectory: true)
        }
    }

    func list(for manuscript: UUID) throws -> [ManuscriptVersion] {
        let directory = root.appendingPathComponent(manuscript.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles]).compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent),
                  let version = try? metadata(at: url), version.id == id else { return nil }
            return version
        }.sorted { $0.date > $1.date }
    }

    @discardableResult
    func save(_ draft: DraftDocument, titled name: String, automaticKind: String? = nil) throws -> ManuscriptVersion {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 120, let id = draft.manuscriptID else {
            throw WordTransferError.incompatible("请输入 1–120 字的版本名。")
        }
        let information = ManuscriptVersion(title: title, chapters: draft.chapters.count, automaticKind: automaticKind)
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let temporary = folder.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(information.id.uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        let payload = try JSONEncoder().encode(draft)
        guard payload.count <= 128 * 1024 * 1024 else { throw WordTransferError.tooLarge }
        try payload.write(to: temporary.appendingPathComponent("Draft.kongwriter"), options: .withoutOverwriting)
        try JSONEncoder().encode(information).write(to: temporary.appendingPathComponent("Info.json"),
                                                    options: .withoutOverwriting)
        try fm.moveItem(at: temporary, to: destination)
        return information
    }

    func capture(_ draft: DraftDocument, kind: String, retainDays: Int, now: Date = .now) throws {
        guard let id = draft.manuscriptID else { return }
        let existing = try list(for: id)
        let calendar = Calendar.current
        let today = existing.first { $0.automaticKind == kind && calendar.isDate($0.date, inSameDayAs: now) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let unchanged: Bool
        if kind == "导出前", let today {
            unchanged = try encoder.encode(load(today.id, manuscript: id)) == encoder.encode(draft)
        } else { unchanged = false }
        if kind == "每日" ? today == nil : !unchanged {
            let date = now.formatted(date: .numeric, time: .shortened)
            try save(draft, titled: kind + "快照 · " + date, automaticKind: kind)
        }
        guard let cutoff = calendar.date(byAdding: .day, value: -max(1, retainDays), to: now) else { return }
        for entry in existing where entry.automaticKind != nil && entry.date < cutoff {
            let folder = root.appendingPathComponent(id.uuidString).appendingPathComponent(entry.id.uuidString)
            guard (try? metadata(at: folder))?.id == entry.id else { continue }
            _ = try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        }
    }

    func load(_ id: UUID, manuscript: UUID) throws -> DraftDocument {
        let folder = root.appendingPathComponent(manuscript.uuidString).appendingPathComponent(id.uuidString)
        guard try metadata(at: folder).id == id else { throw CocoaError(.fileReadCorruptFile) }
        let data = try Self.read(folder.appendingPathComponent("Draft.kongwriter"), limit: 128 * 1024 * 1024)
        let draft = try DraftDocument.readNative(data)
        guard draft.manuscriptID == manuscript else { throw CocoaError(.fileReadCorruptFile) }
        return draft
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true, let size = properties.fileSize, size <= limit else {
            throw WordTransferError.tooLarge
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= limit else { throw WordTransferError.tooLarge }
        return data
    }

    private func metadata(at folder: URL) throws -> ManuscriptVersion {
        let data = try Self.read(folder.appendingPathComponent("Info.json"), limit: 32 * 1024)
        return try JSONDecoder().decode(ManuscriptVersion.self, from: data)
    }
}
