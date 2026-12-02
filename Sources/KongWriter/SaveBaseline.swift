import CryptoKit
import Foundation

/// Shared by a document's value snapshots. The bytes are hashed without retaining the document.
final class SaveBaseline: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var known: [SHA256.Digest] = []
    private var externallyChanged = false

    static func == (lhs: SaveBaseline, rhs: SaveBaseline) -> Bool { lhs === rhs }

    func checkAndStage(existing: Data?, output: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        if externallyChanged || existing.map({ !known.contains(SHA256.hash(data: $0)) }) == true {
            throw WordTransferError.incompatible("磁盘文件已被其他程序修改。当前稿件仍保留，请使用新的文件名保存副本。")
        }
        remember(SHA256.hash(data: output))
    }

    func accept(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        remember(SHA256.hash(data: data))
    }

    func markExternalChange(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        externallyChanged = value
    }

    func accepts(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return known.contains(SHA256.hash(data: data))
    }

    private func remember(_ digest: SHA256.Digest) {
        known.removeAll { $0 == digest }
        known.append(digest)
        if known.count > 16 { known.removeFirst(known.count - 16) }
    }
}
