import Foundation
import ZIPFoundation

/// Rewrites changed OPC parts without relying on the order of local ZIP records.
enum WordPackage {
    static let relationshipsNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let contentTypesNamespace = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let maxPartBytes = 16 * 1024 * 1024
    private static let maxPackageBytes = 128 * 1024 * 1024

    static func readXML(_ archive: Archive, entry: Entry) throws -> XMLDocument {
        guard entry.type == .file else { throw WordTransferError.malformed }
        guard entry.uncompressedSize <= UInt64(maxPartBytes) else { throw WordTransferError.tooLarge }
        var data = Data()
        let crc = try archive.extract(entry) { chunk in
            guard chunk.count <= maxPartBytes - data.count else { throw WordTransferError.tooLarge }
            data.append(chunk)
        }
        guard crc == entry.checksum, let source = String(data: data, encoding: .utf8),
              !source.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !source.localizedCaseInsensitiveContains("<!ENTITY") else { throw WordTransferError.malformed }
        return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    }

    static func rewrite(_ source: Archive, replacing parts: [String: Data]) throws -> Data {
        guard parts.values.allSatisfy({ $0.count <= maxPartBytes }) else { throw WordTransferError.tooLarge }
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }
        let output = scratch.appendingPathComponent("output.docx")
        let rewritten = try Archive(url: output, accessMode: .create)
        let spool = scratch.appendingPathComponent("part")
        guard manager.createFile(atPath: spool.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let contents = try FileHandle(forUpdating: spool)
        defer { try? contents.close() }

        var remaining = parts
        var bytesCopied: UInt64 = 0
        // ZIPFoundation 0.9.19 subtracts local offsets when removing an entry.
        // A Word file can legitimately list its central-directory entries in another order.
        for entry in source {
            let date = entry.fileAttributes[.modificationDate] as? Date ?? Date()
            let permissions = (entry.fileAttributes[.posixPermissions] as? NSNumber)?.uint16Value
            let compression: CompressionMethod = entry.isCompressed ? .deflate : .none
            if let replacement = remaining.removeValue(forKey: entry.path) {
                guard entry.type == .file else { throw WordTransferError.malformed }
                try add(replacement, at: entry.path, to: rewritten, date: date,
                        permissions: permissions, compression: compression)
            } else if entry.type == .directory {
                try rewritten.addEntry(with: entry.path, type: .directory, uncompressedSize: Int64(0),
                                       modificationDate: date, permissions: permissions) { _, _ in Data() }
            } else {
                try contents.truncate(atOffset: 0)
                try contents.seek(toOffset: 0)
                var extracted: UInt64 = 0
                let crc = try source.extract(entry) { chunk in
                    extracted += UInt64(chunk.count)
                    bytesCopied += UInt64(chunk.count)
                    guard extracted <= entry.uncompressedSize, bytesCopied <= 1024 * 1024 * 1024 else {
                        throw WordTransferError.tooLarge
                    }
                    try contents.write(contentsOf: chunk)
                }
                guard crc == entry.checksum, extracted == entry.uncompressedSize else { throw WordTransferError.malformed }
                try rewritten.addEntry(with: entry.path, type: entry.type, uncompressedSize: Int64(extracted),
                                       modificationDate: date, permissions: permissions, compressionMethod: compression) { offset, count in
                    try contents.seek(toOffset: UInt64(offset))
                    guard let chunk = try contents.read(upToCount: count), chunk.count == count else {
                        if count == 0 { return Data() }
                        throw WordTransferError.malformed
                    }
                    return chunk
                }
            }
        }
        for path in remaining.keys.sorted() {
            if let part = remaining[path] { try add(part, at: path, to: rewritten) }
        }
        return try ManuscriptVersions.read(output, limit: maxPackageBytes)
    }

    private static func add(_ bytes: Data, at path: String, to archive: Archive, date: Date = Date(),
                            permissions: UInt16? = nil, compression: CompressionMethod = .deflate) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), modificationDate: date,
                             permissions: permissions, compressionMethod: compression) { offset, count in
            let start = Int(offset)
            return bytes.subdata(in: start..<(start + count))
        }
    }
}
