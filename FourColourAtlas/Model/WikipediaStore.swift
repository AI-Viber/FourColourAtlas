import Foundation
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// The opening of a Wikipedia article, as the Wikipedia REST API gives it.
struct WikiSummary: Codable, Equatable {
    let title: String
    let description: String?
    let extract: String
    let pageURL: URL?
    let thumbnailURL: URL?
    let fetched: Date
}

enum WikiError: LocalizedError, Equatable {
    case notFound
    case server(Int)
    case unexpected

    var errorDescription: String? {
        switch self {
        case .notFound: return "Wikipedia has no summary for this place."
        case .server(let code): return "Wikipedia answered with error \(code)."
        case .unexpected: return "Wikipedia’s answer couldn’t be read."
        }
    }
}

/// Fetches article summaries from Wikipedia and keeps them on the device, so a summary
/// you have seen once (or saved with "Save all") is there with no connection.
/// Summaries older than about four months are refreshed when you're online.
final class WikipediaStore: @unchecked Sendable {
    static let shared = WikipediaStore()
    static let refreshAge: TimeInterval = 120 * 24 * 60 * 60

    private let directory: URL
    private let session: URLSession
    private let lock = NSLock()
    private var memory: [String: WikiSummary] = [:]

    private init() {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        directory = base.appendingPathComponent("FourColourAtlas/Wikipedia", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.default
        // Wikimedia asks apps to say who they are.
        config.httpAdditionalHeaders = ["User-Agent": "FourColourAtlas/1.0 (personal atlas app for iPhone, iPad and Mac)"]
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    // MARK: Files

    private func fileKey(_ title: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let encoded = title.addingPercentEncoding(withAllowedCharacters: safe) ?? title
        return encoded.replacingOccurrences(of: "%", with: "+")
    }
    private func summaryFile(_ title: String) -> URL { directory.appendingPathComponent(fileKey(title) + ".json") }
    private func imageFile(_ title: String) -> URL { directory.appendingPathComponent(fileKey(title) + ".image") }

    /// The saved summary, if any, without going online.
    func cached(_ title: String) -> WikiSummary? {
        lock.lock()
        let hit = memory[title]
        lock.unlock()
        if let hit { return hit }
        guard let data = try? Data(contentsOf: summaryFile(title)),
              let summary = try? JSONDecoder().decode(WikiSummary.self, from: data) else { return nil }
        lock.lock()
        memory[title] = summary
        lock.unlock()
        return summary
    }

    func cachedImage(for summary: WikiSummary) -> Data? {
        try? Data(contentsOf: imageFile(summary.title))
    }

    func savedCount(of titles: [String]) -> Int {
        titles.reduce(0) { $0 + (cached($1) != nil ? 1 : 0) }
    }

    // MARK: Network

    /// A fresh enough saved copy, or a new download (falling back to an old copy when offline).
    func summary(_ title: String) async throws -> WikiSummary {
        if let saved = cached(title), Date().timeIntervalSince(saved.fetched) < Self.refreshAge { return saved }
        do {
            return try await download(title)
        } catch {
            if let saved = cached(title) { return saved }
            throw error
        }
    }

    /// The article's small picture (often a flag for a country), saved after the first download.
    func image(for summary: WikiSummary) async -> Data? {
        if let data = cachedImage(for: summary) { return data }
        guard let url = summary.thumbnailURL,
              let result = try? await session.data(from: url),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        try? result.0.write(to: imageFile(summary.title), options: .atomic)
        return result.0
    }

    @discardableResult
    func download(_ title: String) async throws -> WikiSummary {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/" + path) else { throw WikiError.unexpected }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw WikiError.unexpected }
        if http.statusCode == 404 { throw WikiError.notFound }
        guard (200..<300).contains(http.statusCode) else { throw WikiError.server(http.statusCode) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let extract = object["extract"] as? String, !extract.isEmpty else { throw WikiError.unexpected }
        if (object["type"] as? String) == "disambiguation" { throw WikiError.notFound }
        let thumbnail = (object["thumbnail"] as? [String: Any])?["source"] as? String
        let page = ((object["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String
        let summary = WikiSummary(
            title: (object["title"] as? String) ?? title,
            description: object["description"] as? String,
            extract: extract,
            pageURL: page.flatMap { URL(string: $0) },
            thumbnailURL: thumbnail.flatMap { URL(string: $0) },
            fetched: Date())
        if let encoded = try? JSONEncoder().encode(summary) {
            try? encoded.write(to: summaryFile(title), options: .atomic)
        }
        lock.lock()
        memory[title] = summary
        lock.unlock()
        return summary
    }

    /// Downloads every summary that's missing or old, four at a time. Stops early if the
    /// connection seems to have gone. Returns how many are now saved.
    func saveAll(_ titles: [String], progress: @escaping @Sendable (Int, Int) -> Void) async -> Int {
        let todo = titles.filter { t in
            guard let saved = cached(t) else { return true }
            return Date().timeIntervalSince(saved.fetched) > Self.refreshAge
        }
        var done = titles.count - todo.count
        progress(done, titles.count)
        var failuresInARow = 0
        var index = 0
        while index < todo.count, !Task.isCancelled {
            let batch = Array(todo[index..<min(index + 4, todo.count)])
            index += batch.count
            let succeeded = await withTaskGroup(of: Bool.self) { group -> Int in
                for title in batch {
                    group.addTask { (try? await self.download(title)) != nil }
                }
                var count = 0
                for await ok in group where ok { count += 1 }
                return count
            }
            done += succeeded
            failuresInARow = succeeded == 0 ? failuresInARow + batch.count : 0
            progress(done, titles.count)
            if failuresInARow >= 12 { break }
        }
        return savedCount(of: titles)
    }
}
