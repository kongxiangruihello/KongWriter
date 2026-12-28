import AppKit
import SwiftUI

/// Immutable recovery copies, separate from files the author is editing.
actor WritingHistory {
    static let shared = WritingHistory()
    struct Point: Identifiable, Sendable {
        var manuscript: UUID? {
            UUID(uuidString: url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)
        }
        let size: Int
        let url: URL
        let date: Date
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    let root: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "KongWriter/WritingHistory")) {
        self.root = root
    }

    func record(id: UUID, name: String, draft: DraftDocument) throws {
        try record(id: id, name: name, suffix: "kongwriter", bytes: draft.verifiedBytes())
    }

    private let historyLock = NSLock()

    nonisolated func recordSync(id: UUID, name: String, suffix: String, bytes: Data) throws {
        historyLock.lock()
        defer { historyLock.unlock() }
        try storeVersion(id: id, name: name, suffix: suffix, bytes: bytes)
    }

    func record(id: UUID, name: String, suffix: String, bytes: Data) throws {
        try recordSync(id: id, name: name, suffix: suffix, bytes: bytes)
    }

    private nonisolated func storeVersion(id: UUID, name: String, suffix: String, bytes: Data) throws {
        _ = try WriterLimits.checked(bytes)
        guard ["kongwriter", "docx", "md", "txt", "html"].contains(suffix) else { throw CocoaError(.fileWriteUnknown) }
        let directory = root.appending(path: id.uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard isFolder(directory) else { throw CocoaError(.fileWriteUnknown) }
        let previous = try points(in: directory)
        if let last = previous.first, last.size == bytes.count, last.url.pathExtension == suffix,
           (try? Self.read(last.url)) == bytes { return }
        let version = directory.appending(path: UUID().uuidString)
        let staging = directory.appending(path: ".writing-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var filename = String(clean.prefix(48))
        while filename.utf8.count > 220 { filename.removeLast() }
        let target = staging.appendingPathComponent(filename.isEmpty ? "未命名" : filename).appendingPathExtension(suffix)
        try FileSafety.replaceRecovery(bytes, at: target)
        try FileSafety.replaceRecovery(FileSafety.digest(bytes), at: staging.appending(path: ".sha256"))
        try fm.moveItem(at: staging, to: version)
        let fresh = Point(size: bytes.count, url: version.appendingPathComponent(target.lastPathComponent), date: .now)
        for old in Self.expired([fresh] + previous, now: fresh.date) {
            let folder = old.url.deletingLastPathComponent()
            guard isFolder(folder) else { continue }
            try fm.removeItem(at: old.url)
            let hash = folder.appending(path: ".sha256")
            if (try? hash.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                try? fm.removeItem(at: hash)
            }
            _ = folder.withUnsafeFileSystemRepresentation { path in path.map { rmdir($0) } }
        }
    }

    /// Input is newest first. Existing manual snapshots live in a separate store.
    nonisolated static func expired(_ points: [Point], now: Date, calendar: Calendar = .current) -> [Point] {
        var seen = Set<Date>()
        var extraBudget = 512 * 1024 * 1024
        let month = calendar.date(byAdding: .day, value: -30, to: now) ?? .distantPast
        let halfYear = calendar.date(byAdding: .month, value: -6, to: now) ?? .distantPast
        let day = now.addingTimeInterval(-86_400)
        var remove: [Point] = []
        for (index, point) in points.enumerated() {
            let unit: Calendar.Component = point.date >= day ? .hour : (point.date >= month ? .day : .weekOfYear)
            guard let bucket = calendar.dateInterval(of: unit, for: point.date)?.start else { continue }
            let first = seen.insert(bucket).inserted
            if index < 20 || point.date > now { continue }
            if first && point.date >= halfYear && point.size <= extraBudget {
                extraBudget -= point.size
            } else { remove.append(point) }
        }
        return remove
    }

    nonisolated static func read(_ url: URL) throws -> Data {
        let bytes = try ManuscriptVersions.read(url, limit: WriterLimits.document)
        let checksum = url.deletingLastPathComponent().appending(path: ".sha256")
        if FileManager.default.fileExists(atPath: checksum.path) {
            let expected = try ManuscriptVersions.read(checksum, limit: 32)
            guard FileSafety.digest(bytes) == expected else {
                throw WordTransferError.incompatible("这份历史记录的校验值不符，请选择其他版本。")
            }
        }
        return bytes
    }

    private nonisolated func isFolder(_ url: URL) -> Bool {
        guard UUID(uuidString: url.lastPathComponent) != nil,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink == false
    }

    private nonisolated func points(in directory: URL) throws -> [Point] {
        let fm = FileManager.default
        let versions = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                  options: [.skipsHiddenFiles])
        return versions.compactMap { version -> Point? in
            guard isFolder(version),
                  let children = try? fm.contentsOfDirectory(at: version, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
                  children.count == 1, let file = children.first,
                  ["kongwriter", "docx", "md", "txt", "html"].contains(file.pathExtension.lowercased()),
                  let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false else { return nil }
            return Point(size: info.fileSize ?? WriterLimits.document, url: file, date: info.contentModificationDate ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }

    func all() throws -> [Point] {
        historyLock.lock()
        defer { historyLock.unlock() }
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { isFolder($0) }.flatMap { (try? points(in: $0)) ?? [] }.sorted { $0.date > $1.date }
    }
}

struct WritingSaveStatus: View {
    let editor: NSTextView?
    let url: URL?
    let copy: () -> Void
    var quiet = false
    var native: SaveBaseline?
    @State private var status = ""
    @State private var failed = false

    var body: some View {
        HStack {
            if !quiet || failed {
                Text(status).foregroundStyle(failed ? Color.red : Color.secondary)
                if failed { Button("另存副本…", action: copy) }
                Spacer()
            }
        }.font(.caption).padding(.horizontal, 14)
        .task(id: url) {
            var rejected: UUID?
            failed = false
            while !Task.isCancelled {
                guard let url else { status = "尚未存入文件"; return }
                let owner = editor?.window?.windowController?.document as? NSDocument
                    ?? NSDocumentController.shared.document(for: url)
                if let owner {
                    if owner.isDocumentEdited {
                        if !failed {
                            status = "等待保存"
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            guard owner.fileURL == url, owner.isDocumentEdited else { continue }
                            status = "正在保存…"
                            let error: Error? = await withCheckedContinuation { continuation in
                                owner.autosave(withImplicitCancellability: false) { error in
                                    continuation.resume(returning: error)
                                }
                            }
                            guard !Task.isCancelled else { return }
                            if let error {
                                failed = true
                                status = "保存失败 · " + error.localizedDescription
                            }
                        }
                    } else if let native, let revision = native.pendingRevision {
                        if rejected != revision {
                            status = "正在校验…"
                            do {
                                try await Task.detached(priority: .utility) {
                                    try native.verifySavedFile(url, revision: revision)
                                }.value
                                guard !Task.isCancelled else { return }
                                failed = false
                                status = "已保存"
                            } catch {
                                guard !Task.isCancelled, native.pendingRevision == revision else { continue }
                                rejected = revision
                                failed = true
                                status = error.localizedDescription
                            }
                        }
                    } else {
                        failed = false
                        status = "已保存"
                    }
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }
}
