import Foundation

/// Where the country boundaries come from, and keeping them up to date.
///
/// The app ships with the world-atlas data (Natural Earth boundaries) inside its bundle,
/// so it works with no internet connection at all. About once a week, when a connection
/// happens to be available, it asks the npm registry which world-atlas releases exist.
/// Only if there is a newer release in the same major version does it download the two
/// files, check that they read correctly, and keep them in Application Support. Nothing
/// is downloaded otherwise.
struct MapDataFiles {
    enum Source: String {
        case bundled = "built into the app"
        case downloaded = "downloaded update"
    }
    let version: String
    let source: Source
    let standard: URL
    let detailed: URL?
}

enum MapDataError: LocalizedError {
    case server(Int)
    case unexpectedResponse
    case noRelease
    case invalidData

    var errorDescription: String? {
        switch self {
        case .server(let code): return "The server answered with error \(code)."
        case .unexpectedResponse: return "The server’s answer couldn’t be read."
        case .noRelease: return "No compatible map data release was found."
        case .invalidData: return "The downloaded map data didn’t look right, so it wasn’t used."
        }
    }
}

final class MapDataStore {
    static let packageName = "world-atlas"
    /// Releases with a different major version may change the file format, so they're ignored.
    static let supportedMajorVersion = 2
    static let fileNames = (standard: "countries-50m.json", detailed: "countries-10m.json")
    private static let checkInterval: TimeInterval = 7 * 24 * 60 * 60

    private let defaults = UserDefaults.standard
    private let versionKey = "mapData.downloadedVersion"
    private let checkedKey = "mapData.lastChecked"

    private var cacheRoot: URL {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("FourColourAtlas/MapData", isDirectory: true)
    }

    var lastChecked: Date? { defaults.object(forKey: checkedKey) as? Date }

    var checkIsDue: Bool {
        guard let last = lastChecked else { return true }
        return Date().timeIntervalSince(last) > Self.checkInterval
    }

    func bundled() -> MapDataFiles? {
        guard let standard = Bundle.main.url(forResource: "countries-50m", withExtension: "json") else { return nil }
        let detailed = Bundle.main.url(forResource: "countries-10m", withExtension: "json")
        var version = "2.0.2"
        if let manifest = Bundle.main.url(forResource: "map-data-manifest", withExtension: "json"),
           let data = try? Data(contentsOf: manifest),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let v = object["version"] as? String {
            version = v
        }
        return MapDataFiles(version: version, source: .bundled, standard: standard, detailed: detailed)
    }

    func downloaded() -> MapDataFiles? {
        guard let version = defaults.string(forKey: versionKey) else { return nil }
        let dir = cacheRoot.appendingPathComponent(version, isDirectory: true)
        let standard = dir.appendingPathComponent(Self.fileNames.standard)
        let detailed = dir.appendingPathComponent(Self.fileNames.detailed)
        let fm = FileManager.default
        guard fm.fileExists(atPath: standard.path) else { return nil }
        return MapDataFiles(version: version, source: .downloaded, standard: standard,
                            detailed: fm.fileExists(atPath: detailed.path) ? detailed : nil)
    }

    /// The newest data on this device: a downloaded update if it's newer than the bundled copy.
    func best() -> MapDataFiles? {
        let b = bundled(), d = downloaded()
        if let b, let d { return Version.isNewer(d.version, than: b.version) ? d : b }
        return d ?? b
    }

    /// Asks the npm registry for the newest release with the supported major version.
    func latestRelease() async throws -> String {
        guard let url = URL(string: "https://registry.npmjs.org/\(Self.packageName)") else { throw MapDataError.unexpectedResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        // The abbreviated document is much smaller and lists every version.
        request.setValue("application/vnd.npm.install-v1+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let versions = object["versions"] as? [String: Any] else { throw MapDataError.unexpectedResponse }
        defaults.set(Date(), forKey: checkedKey)
        let candidates = versions.keys
            .compactMap { Version($0) }
            .filter { $0.major == Self.supportedMajorVersion && !$0.isPrerelease }
        guard let newest = candidates.max() else { throw MapDataError.noRelease }
        return newest.text
    }

    /// Downloads one release, checks it parses, and only then makes it the current data.
    func download(version: String) async throws -> MapDataFiles {
        let fm = FileManager.default
        let dir = cacheRoot.appendingPathComponent(version, isDirectory: true)
        let staging = cacheRoot.appendingPathComponent("incoming-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for name in [Self.fileNames.standard, Self.fileNames.detailed] {
            guard let url = URL(string: "https://cdn.jsdelivr.net/npm/\(Self.packageName)@\(version)/\(name)") else {
                throw MapDataError.unexpectedResponse
            }
            let (data, response) = try await URLSession.shared.data(from: url)
            try Self.check(response)
            let topology = try parseTopology(data)
            guard topology.geometries.count > 100 else { throw MapDataError.invalidData }
            try data.write(to: staging.appendingPathComponent(name), options: .atomic)
        }

        if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
        try fm.moveItem(at: staging, to: dir)

        let previous = defaults.string(forKey: versionKey)
        defaults.set(version, forKey: versionKey)
        if let previous, previous != version {
            try? fm.removeItem(at: cacheRoot.appendingPathComponent(previous, isDirectory: true))
        }
        guard let files = downloaded() else { throw MapDataError.invalidData }
        return files
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw MapDataError.unexpectedResponse }
        guard (200..<300).contains(http.statusCode) else { throw MapDataError.server(http.statusCode) }
    }
}

/// A semantic version such as 2.0.2 (or 3.0.0-beta.1).
struct Version: Comparable {
    let numbers: [Int]
    let isPrerelease: Bool
    let text: String

    init?(_ text: String) {
        let pieces = text.split(separator: "-", maxSplits: 1)
        guard let main = pieces.first else { return nil }
        let numbers = main.split(separator: ".").compactMap { Int($0) }
        guard !numbers.isEmpty else { return nil }
        self.numbers = numbers
        self.isPrerelease = pieces.count > 1
        self.text = text
    }

    var major: Int { numbers.first ?? 0 }

    static func < (a: Version, b: Version) -> Bool {
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        return a.isPrerelease && !b.isPrerelease
    }

    static func == (a: Version, b: Version) -> Bool { !(a < b) && !(b < a) }

    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = Version(a), let y = Version(b) else { return false }
        return y < x
    }
}
