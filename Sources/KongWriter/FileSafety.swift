import Darwin
import CryptoKit
import Foundation
import SwiftUI

enum FileSafety {
    static func check(bytes: Int, available: Int64?, conflict: Bool) throws {
        if conflict {
            throw WordTransferError.incompatible("系统报告此文稿有未解决的同步冲突。请先另存本地副本，再在 iCloud 或同步服务中核对版本。")
        }
        if let available, available >= 0, available < Int64(bytes) {
            let needed = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            throw WordTransferError.incompatible("磁盘空间不足。写入至少需要 \(needed)，当前可用 \(free)。请释放空间或另存到其他磁盘。")
        }
    }

    static func hasConflict(_ target: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: target.path) else { return false }
        // Avoid the per-URL metadata cache when the same file remains open for hours.
        var fresh = target
        fresh.removeAllCachedResourceValues()
        let info = try fresh.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey])
        return info.ubiquitousItemHasUnresolvedConflicts == true ||
            NSFileVersion.unresolvedConflictVersionsOfItem(at: fresh)?.isEmpty == false
    }

    static func freeBytes(in folder: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func preflight(_ target: URL, bytes: Int, checkVersions: Bool = true) throws {
        let conflict = try checkVersions && hasConflict(target)
        try check(bytes: bytes, available: freeBytes(in: target.deletingLastPathComponent()), conflict: conflict)
    }

    static func warning(for url: URL?) -> String? {
        if let url, (try? hasConflict(url)) == true {
            return "检测到未解决的同步冲突，请先另存本地副本。"
        }
        let backup = URL.applicationSupportDirectory
        let locations = [url?.deletingLastPathComponent(), backup].compactMap { $0 }
        if let free = locations.compactMap({ freeBytes(in: $0) }).min(), free < 128 * 1024 * 1024 {
            let label = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            return "文稿或恢复记录所在磁盘仅余 \(label)。请及时释放空间或另存到其他磁盘。"
        }
        return nil
    }

    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    // Stream a fresh read so checking a large snapshot does not double its memory footprint.
    static func verify(_ url: URL, expected: Data) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var count = 0
        while let part = try handle.read(upToCount: 1024 * 1024), !part.isEmpty {
            guard part.count <= expected.count - count else { throw mismatch }
            count += part.count
            hash.update(data: part)
        }
        guard count == expected.count, Data(hash.finalize()) == digest(expected) else { throw mismatch }
    }

    static var mismatch: WordTransferError {
        .incompatible("保存后内容校验失败。请保留当前窗口并另存副本。")
    }

    /// Private recovery data only. Publish a complete, verified file in one rename.
    struct Staged: Sendable {
        let temporary: URL
        let target: URL
        func discard() { try? FileManager.default.removeItem(at: temporary) }
        func publish() throws {
            if rename(temporary.path, target.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    static func stage(_ data: Data, at target: URL) throws -> Staged {
        try preflight(target, bytes: data.count, checkVersions: false)
        let fm = FileManager.default
        let temp = target.deletingLastPathComponent().appendingPathComponent(".pending-" + UUID().uuidString)
        try data.write(to: temp, options: .withoutOverwriting)
        do { try verify(temp, expected: data) }
        catch { try? fm.removeItem(at: temp); throw error }
        return Staged(temporary: temp, target: target)
    }

    static func replaceRecovery(_ data: Data, at target: URL) throws {
        let staged = try stage(data, at: target)
        defer { staged.discard() }
        try staged.publish()
    }
}

// Advisory only. A low-space warning does not prevent a smaller save.
struct StorageNotice: View {
    let url: URL?
    @State private var warning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14))
            }
        }
        .task(id: url) {
            while !Task.isCancelled {
                let result = await Task.detached(priority: .utility) { [url] in
                    FileSafety.warning(for: url)
                }.value
                guard !Task.isCancelled else { return }
                warning = result
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }
}
