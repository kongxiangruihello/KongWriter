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
        assets.first { $0.name.hasSuffix("-macos-arm64.dmg") && $0.digest != nil }
    }
}

enum ReleaseUpdater {
    private static let endpoint = URL(string: "https://api.github.com/repos/kongxiangruihello/KongWriter/releases?per_page=30")!

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "KongWriterReleaseTag") as? String ?? "v0.1.0-alpha.3"
    }

    static func available(includingPrerelease: Bool = true) async throws -> WriterRelease? {
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let result = response as? HTTPURLResponse, result.statusCode == 200,
              result.url?.host == "api.github.com", data.count < 2_000_000 else {
            throw URLError(.badServerResponse)
        }
        let current = currentVersion
        let releases = try JSONDecoder().decode([WriterRelease].self, from: data)
        return releases.filter {
            !$0.draft && (includingPrerelease || !$0.prerelease) && isReleaseURL($0.html_url) &&
                precedes(current, $0.tag_name)
        }.max { precedes($0.tag_name, $1.tag_name) }
    }

    static func isReleaseURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "github.com" &&
            url.path.hasPrefix("/kongxiangruihello/KongWriter/releases/tag/") && url.user == nil
    }

    static func download(_ asset: WriterRelease.Asset, tag: String,
                         progress: @MainActor @Sendable (Double) -> Void = { _ in }) async throws -> Data {
        let url = asset.browser_download_url
        let root = "/kongxiangruihello/KongWriter/releases/download/"
        guard asset.name == "KongWriter-\(tag)-macos-arm64.dmg",
              url.scheme == "https", url.host == "github.com", url.user == nil,
              url.path == root + tag + "/" + asset.name,
              asset.size > 0, asset.size <= 256 * 1024 * 1024,
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw URLError(.unsupportedURL)
        }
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
        let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:" + actual else { throw URLError(.cannotDecodeContentData) }
        return bytes
    }

    static func precedes(_ a: String, _ b: String) -> Bool {
        func parts(_ version: String) -> ([Int], [Substring])? {
            let components = version.drop(while: { $0 == "v" }).split(separator: "-", maxSplits: 1)
            guard let first = components.first else { return nil }
            let digits = first.split(separator: ".").compactMap { Int($0) }
            guard digits.count == 3 else { return nil }
            return (digits, components.count > 1 ? components[1].split(separator: ".") : [])
        }
        guard let lhs = parts(a), let rhs = parts(b) else { return false }
        if lhs.0 != rhs.0 { return lhs.0.lexicographicallyPrecedes(rhs.0) }
        if lhs.1.isEmpty != rhs.1.isEmpty { return !lhs.1.isEmpty }
        for (x, y) in zip(lhs.1, rhs.1) where x != y {
            switch (Int(x), Int(y)) {
            case (let n?, let m?): return n < m
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return x < y
            }
        }
        return lhs.1.count < rhs.1.count
    }
}
