import Foundation

struct WriterRelease: Decodable, Sendable {
    let tag_name: String
    let html_url: URL
    let draft: Bool
    let prerelease: Bool
}

enum ReleaseUpdater {
    private static let endpoint = URL(string: "https://api.github.com/repos/kongxiangruihello/KongWriter/releases?per_page=30")!

    static func available(includingPrerelease: Bool = true) async throws -> WriterRelease? {
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let result = response as? HTTPURLResponse, result.statusCode == 200,
              result.url?.host == "api.github.com", data.count < 2_000_000 else {
            throw URLError(.badServerResponse)
        }
        let current = Bundle.main.object(forInfoDictionaryKey: "KongWriterReleaseTag") as? String ?? "v0.1.0-alpha.2"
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
