import Foundation
import CryptoKit

/// One atomic delta relative to the last complete checkpoint. A stale delta is harmless.
struct RecoveryJournal: Codable {
    let base: Data
    let result: Data
    let prefix: Int
    let suffix: Int
    let replacement: Data

    init(old: Data, new: Data) {
        base = Data(SHA256.hash(data: old))
        result = Data(SHA256.hash(data: new))
        let n = min(old.count, new.count)
        var a = 0, b = 0
        while a < n && old[a] == new[a] { a += 1 }
        while b < n - a && old[old.count - b - 1] == new[new.count - b - 1] { b += 1 }
        prefix = a
        suffix = b
        replacement = new.subdata(in: a..<(new.count - b))
    }

    func replay(_ old: Data) throws -> Data {
        guard prefix >= 0, prefix <= old.count, suffix >= 0, suffix <= old.count - prefix,
              replacement.count <= WriterLimits.document - prefix - suffix,
              Data(SHA256.hash(data: old)) == base else { throw CocoaError(.fileReadCorruptFile) }
        var new = Data(old.prefix(prefix))
        new.append(replacement)
        new.append(old.suffix(suffix))
        guard Data(SHA256.hash(data: new)) == result else { throw CocoaError(.fileReadCorruptFile) }
        return new
    }
}

@MainActor
enum RecoverySession {
    private static var open: [UUID: UUID] = [:]
    private static let key = "KongWriterPendingSessions.v2"
    private static let previous = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    private static var current = Set<String>()
    static var interrupted: Bool { !previous.isEmpty && !acknowledged }
    private static var acknowledged = false
    static func begin(_ id: UUID) {
        _ = previous
        current.insert(id.uuidString)
        var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !ids.contains(id.uuidString) { ids.append(id.uuidString); UserDefaults.standard.set(ids, forKey: key) }
    }
    static func end(_ id: UUID) {
        current.remove(id.uuidString)
        let ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        UserDefaults.standard.set(ids.filter { $0 != id.uuidString }, forKey: key)
    }
    static func acknowledge() {
        acknowledged = true
        UserDefaults.standard.set(Array(current), forKey: key)
    }
    static func claim(_ id: UUID, owner: UUID, url: URL?) -> UUID {
        let defaults = UserDefaults.standard
        let path = url?.standardizedFileURL.resolvingSymlinksInPath().path
        let previous = defaults.string(forKey: "KongWriterOwner." + id.uuidString)
        let duplicate = open[id].map { $0 != owner } == true ||
            (path != nil && previous != nil && previous != path && FileManager.default.fileExists(atPath: previous ?? ""))
        let result = duplicate ? UUID() : id
        open[result] = owner
        if let path { defaults.set(path, forKey: "KongWriterOwner." + result.uuidString) }
        return result
    }
    static func remember(_ id: UUID, owner: UUID, url: URL) {
        guard open[id] == owner else { return }
        UserDefaults.standard.set(url.standardizedFileURL.resolvingSymlinksInPath().path,
                                  forKey: "KongWriterOwner." + id.uuidString)
    }
    static func release(_ id: UUID, owner: UUID) {
        if open[id] == owner { open[id] = nil }
    }
}
