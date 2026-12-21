import Foundation
import CoreGraphics

/// A capital city (or the main town of a territory).
struct Capital: Identifiable, Equatable {
    let country: String
    let name: String
    let lonLat: LonLat
    /// English Wikipedia article title.
    let wiki: String?
    /// False for a second seat of government, such as Cape Town or The Hague.
    let primary: Bool
    /// What kind of capital it is, when that needs saying ("Judicial capital").
    let role: String?
    /// Position on the flat map, in map units.
    let mapPoint: CGPoint

    var id: String { country + "|" + name }

    static func == (a: Capital, b: Capital) -> Bool { a.id == b.id }
}

/// Capitals and Wikipedia article titles, bundled with the app in places.json.
///
/// Capitals come from Natural Earth's populated places (public domain), checked by hand,
/// with territory capitals added from Wikidata. Each one was matched to its country by the
/// country outline it lies in. Article titles come from Wikidata, so "Georgia" leads to the
/// country rather than the US state.
struct PlaceIndex {
    let capitals: [Capital]
    let countryWiki: [String: String]
    private let byCountry: [String: [Capital]]
    private let byID: [String: Capital]

    static let empty = PlaceIndex(capitals: [], countryWiki: [:])

    init(capitals: [Capital], countryWiki: [String: String]) {
        self.capitals = capitals
        self.countryWiki = countryWiki
        var grouped: [String: [Capital]] = [:]
        for c in capitals { grouped[c.country, default: []].append(c) }
        for key in grouped.keys { grouped[key]?.sort { $0.primary && !$1.primary } }
        byCountry = grouped
        var ids: [String: Capital] = [:]
        for c in capitals { ids[c.id] = c }
        byID = ids
    }

    /// The country's capitals, the main one first.
    func capitals(of country: String) -> [Capital] { byCountry[country] ?? [] }

    func capital(id: String) -> Capital? { byID[id] }

    /// Every article the app may show, for saving them all for offline use.
    var allArticleTitles: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in countryWiki.values.sorted() + capitals.compactMap(\.wiki) where !seen.contains(t) {
            seen.insert(t)
            out.append(t)
        }
        return out
    }

    private struct File: Decodable {
        struct CountryEntry: Decodable { let wiki: String? }
        struct CapitalEntry: Decodable {
            let country: String
            let name: String
            let lat: Double
            let lon: Double
            let wiki: String?
            let primary: Bool
            let role: String?
        }
        let countries: [String: CountryEntry]
        let capitals: [CapitalEntry]
    }

    static func loadBundled() -> PlaceIndex {
        guard let url = Bundle.main.url(forResource: "places", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return .empty }
        let capitals = file.capitals.map { c -> Capital in
            let p = LonLat(c.lon, c.lat)
            return Capital(country: c.country, name: c.name, lonLat: p, wiki: c.wiki, primary: c.primary,
                           role: c.role, mapPoint: EqualEarth.project(p))
        }
        var wiki: [String: String] = [:]
        for (name, entry) in file.countries { if let w = entry.wiki { wiki[name] = w } }
        return PlaceIndex(capitals: capitals, countryWiki: wiki)
    }
}
