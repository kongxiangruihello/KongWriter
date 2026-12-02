import CryptoKit
import Foundation

struct WriterRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let size: Int
        let digest: String?
        let browser_download_url: URL
    }

    let tag_name: String
    let html_url: URL
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    var diskImage: Asset? {
        assets.first { ReleaseUpdater.validDownload($0, tag: tag_name) }
    }
}

enum ReleaseUpdater {
    private static let endpoint = URL(string: "https://api.github.com/repos/kongxiangruihello/KongWriter/releases?per_page=30")!

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "KongWriterReleaseTag") as? String ?? "v0.1.0-alpha.4"
    }

    static func available(includingPrerelease: Bool = true) async throws -> WriterRelease? {
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let result = response as? HTTPURLResponse, result.statusCode == 200,
              result.url?.host == "api.github.com", data.count < 2_000_000 else {
            throw URLError(.badServerResponse)
        }
        return select(from: try JSONDecoder().decode([WriterRelease].self, from: data),
                      installed: currentVersion, includingPrerelease: includingPrerelease)
    }

    static func select(from releases: [WriterRelease], installed: String, includingPrerelease: Bool) -> WriterRelease? {
        releases.filter {
            !$0.draft && (includingPrerelease || (!$0.prerelease && version($0.tag_name)?.identifiers.isEmpty == true))
                && isReleaseURL($0.html_url) && $0.html_url.path == "/kongxiangruihello/KongWriter/releases/tag/" + $0.tag_name
                && precedes(installed, $0.tag_name)
        }.max { precedes($0.tag_name, $1.tag_name) }
    }

    static func isReleaseURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "github.com" &&
            url.path.hasPrefix("/kongxiangruihello/KongWriter/releases/tag/") && url.user == nil
    }

    static func validDownload(_ asset: WriterRelease.Asset, tag: String) -> Bool {
        let url = asset.browser_download_url
        let root = "/kongxiangruihello/KongWriter/releases/download/"
        guard let digest = asset.digest, digest.hasPrefix("sha256:"), digest.utf8.count == 71 else { return false }
        return version(tag) != nil && asset.name == "KongWriter-\(tag)-macos-arm64.dmg"
            && url.scheme == "https" && url.host == "github.com" && url.user == nil && url.port == nil
            && url.path == root + tag + "/" + asset.name
            && asset.size > 0 && asset.size <= 256 * 1024 * 1024
            && digest.dropFirst(7).utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validate(_ data: Data, for asset: WriterRelease.Asset) throws {
        guard data.count == asset.size else { throw URLError(.cannotDecodeContentData) }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard asset.digest == "sha256:" + hash else { throw URLError(.cannotDecodeContentData) }
    }

    static func download(_ asset: WriterRelease.Asset, tag: String,
                         progress: @MainActor @Sendable (Double) -> Void = { _ in }) async throws -> Data {
        guard validDownload(asset, tag: tag) else { throw URLError(.unsupportedURL) }
        let url = asset.browser_download_url
        let (stream, response) = try await URLSession.shared.bytes(for: URLRequest(url: url, timeoutInterval: 90))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", let host = http.url?.host,
              ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host) else {
            throw URLError(.cannotDecodeContentData)
        }
        var bytes = Data()
        bytes.reserveCapacity(min(asset.size, 8 * 1024 * 1024))
        var lastReported = 0
        let stride = max(16_384, asset.size / 100)
        for try await byte in stream {
            guard bytes.count < asset.size else { throw URLError(.dataLengthExceedsMaximum) }
            bytes.append(byte)
            if bytes.count - lastReported >= stride {
                try Task.checkCancellation()
                lastReported = bytes.count
                await progress(Double(bytes.count) / Double(asset.size))
            }
        }
        guard bytes.count == asset.size else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        await progress(1)
        try validate(bytes, for: asset)
        return bytes
    }

    static func precedes(_ a: String, _ b: String) -> Bool {
        guard let lhs = version(a), let rhs = version(b) else { return false }
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        if lhs.identifiers.isEmpty != rhs.identifiers.isEmpty { return !lhs.identifiers.isEmpty }
        for (x, y) in zip(lhs.identifiers, rhs.identifiers) where x != y {
            switch (Int(x), Int(y)) {
            case (let n?, let m?): return n < m
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return x < y
            }
        }
        return lhs.identifiers.count < rhs.identifiers.count
    }

    private static func version(_ raw: String) -> (numbers: [Int], identifiers: [Substring])? {
        let clean = raw.hasPrefix("v") ? raw.dropFirst() : raw[...]
        let components = clean.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = components.first else { return nil }
        let pieces = first.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { part -> Int? in
            guard !part.isEmpty, part.count == 1 || part.first != "0",
                  part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        guard pieces.count == 3, numbers.count == 3 else { return nil }
        let identifiers = components.count == 2 ? components[1].split(separator: ".", omittingEmptySubsequences: false) : []
        guard identifiers.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            }
        }) else { return nil }
        return (numbers, identifiers)
    }
}
