import SwiftUI

enum MapMode: String {
    case flat, globe
}

enum LoadState: Equatable {
    case loading(String)
    case ready
    case failed(String)
}

/// A request from the controls to whichever map (flat or globe) is showing.
struct MapCommand: Equatable {
    enum Kind: Equatable {
        case zoomIn, zoomOut, home
        case flyTo(String)
    }
    let kind: Kind
    let id = UUID()
}

enum CardTab: Hashable {
    case country, capital
}

/// One line in the search results: a country, or a capital city.
struct SearchHit: Identifiable {
    enum Kind { case country, capital }
    let kind: Kind
    /// The country's name, or the capital's id.
    let key: String
    let title: String
    let subtitle: String?
    let country: String
    var id: String { (kind == .country ? "c:" : "k:") + key }
}

struct DataInfo {
    var version = "–"
    var source = ""
    var lastChecked: Date?
}

struct CountryDetails {
    let title: String
    let subtitle: String
    let neighbourHeading: String
    let neighbours: [String]
}

/// Everything a map view needs to draw one frame, copied out of the model.
struct RenderSnapshot {
    let standard: WorldData?
    let detailed: WorldData?
    let colourOf: [String: Int]
    let fills: [Color]
    let theme: MapTheme
    let showLabels: Bool
    let showGrid: Bool
    let selection: String?
    let capitals: [Capital]
    let showCapitals: Bool
    let selectedCapital: String?

    func fill(_ name: String) -> Color {
        let i = colourOf[name] ?? 0
        return i < fills.count ? fills[i] : .gray
    }

    /// The detailed outlines once you have zoomed in far enough (and they've loaded).
    func world(zoom relative: CGFloat) -> WorldData? {
        relative > 2.8 ? (detailed ?? standard) : standard
    }
}

@MainActor
final class MapModel: ObservableObject {
    @Published private(set) var standard: WorldData?
    @Published private(set) var detailed: WorldData?
    @Published private(set) var colourOf: [String: Int] = [:]
    @Published private(set) var state: LoadState = .loading("Opening the atlas…")
    @Published private(set) var fills: [RGB] = []
    @Published private(set) var fillColours: [Color] = []
    @Published private(set) var isDark = false
    /// Goes up whenever the globe's picture needs redrawing.
    @Published private(set) var textureVersion = 0
    @Published private(set) var dataInfo = DataInfo()
    @Published private(set) var checking = false
    @Published private(set) var updateStatus: String?

    @Published var selection: String?
    /// The capital picked on the map or in the card (its id), if any.
    @Published var selectedCapital: String?
    @Published var cardTab: CardTab = .country
    @Published var command: MapCommand?
    @Published private(set) var wikiSaved = 0
    @Published private(set) var wikiTotal = 0
    @Published private(set) var wikiSaving = false

    let places = PlaceIndex.loadBundled()

    @Published var paletteID = "atlas" {
        didSet { defaults.set(paletteID, forKey: "paletteID"); refreshFills() }
    }
    @Published var colourCount = 4 {
        didSet { defaults.set(colourCount, forKey: "colourCount"); recolour() }
    }
    @Published var showLabels = true {
        didSet { defaults.set(showLabels, forKey: "showLabels") }
    }
    @Published var showGrid = true {
        didSet { defaults.set(showGrid, forKey: "showGrid"); textureVersion += 1 }
    }
    @Published var mode: MapMode = .flat {
        didSet { defaults.set(mode.rawValue, forKey: "mode") }
    }
    @Published var showCapitals = true {
        didSet { defaults.set(showCapitals, forKey: "showCapitals") }
    }
    @Published var saveSummariesOffline = true {
        didSet {
            defaults.set(saveSummariesOffline, forKey: "saveSummariesOffline")
            if saveSummariesOffline { saveSummaries(force: false) }
        }
    }
    private var wikiTask: Task<Void, Never>?

    private let defaults = UserDefaults.standard
    private let store = MapDataStore()

    init() {
        paletteID = defaults.string(forKey: "paletteID") ?? "atlas"
        let k = defaults.integer(forKey: "colourCount")
        colourCount = (4...6).contains(k) ? k : 4
        showLabels = defaults.object(forKey: "showLabels") as? Bool ?? true
        showGrid = defaults.object(forKey: "showGrid") as? Bool ?? true
        mode = MapMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .flat
        showCapitals = defaults.object(forKey: "showCapitals") as? Bool ?? true
        saveSummariesOffline = defaults.object(forKey: "saveSummariesOffline") as? Bool ?? true
        dataInfo.lastChecked = store.lastChecked
        refreshFills()
    }

    var theme: MapTheme { isDark ? .dark : .light }

    var snapshot: RenderSnapshot {
        RenderSnapshot(standard: standard, detailed: detailed, colourOf: colourOf, fills: fillColours,
                       theme: theme, showLabels: showLabels, showGrid: showGrid, selection: selection,
                       capitals: places.capitals, showCapitals: showCapitals, selectedCapital: selectedCapital)
    }

    // MARK: Loading

    func start() async {
        guard standard == nil else { return }
        state = .loading("Opening the atlas…")
        do {
            if let files = store.best() {
                try await load(files)
            } else {
                // Only happens if the app was built without running scripts/fetch-map-data.sh.
                state = .loading("Downloading map data. This happens once…")
                let version = try await store.latestRelease()
                try await load(try await store.download(version: version))
            }
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        wikiTotal = places.allArticleTitles.count
        wikiSaved = WikipediaStore.shared.savedCount(of: places.allArticleTitles)
        if saveSummariesOffline { saveSummaries(force: false) }
        if store.checkIsDue { await checkForUpdates(userInitiated: false) }
    }

    // MARK: Wikipedia

    /// Saves every country and capital summary for offline use, in the background.
    /// Done at most once a week unless asked for, and only what's missing or old is fetched.
    func saveSummaries(force: Bool) {
        guard standard != nil, wikiTask == nil else { return }
        let lastKey = "wiki.lastSaveAll"
        if !force, let last = defaults.object(forKey: lastKey) as? Date,
           Date().timeIntervalSince(last) < 7 * 24 * 60 * 60, wikiSaved >= wikiTotal { return }
        let titles = places.allArticleTitles
        wikiTotal = titles.count
        wikiSaving = true
        // The model lives as long as the app, so holding on to it here is fine.
        wikiTask = Task {
            let saved = await WikipediaStore.shared.saveAll(titles) { done, total in
                Task { @MainActor in
                    self.wikiSaved = done
                    self.wikiTotal = total
                }
            }
            self.wikiSaved = saved
            self.wikiSaving = false
            self.wikiTask = nil
            if saved >= titles.count { self.defaults.set(Date(), forKey: lastKey) }
        }
    }

    func wikiTitle(forCountry name: String) -> String? {
        places.countryWiki[name] ?? (Self.fullNames[name] ?? name)
    }

    func retry() async {
        state = .loading("Opening the atlas…")
        await start()
    }

    private func load(_ files: MapDataFiles) async throws {
        let url = files.standard
        let world = try await Task.detached(priority: .userInitiated) { () throws -> WorldData in
            WorldData.build(from: try parseTopology(try Data(contentsOf: url)))
        }.value
        standard = world
        detailed = nil
        dataInfo.version = files.version
        dataInfo.source = files.source.rawValue
        recolour()
        state = .ready

        if let detailedURL = files.detailed {
            Task { [weak self] in
                let world = try? await Task.detached(priority: .utility) { () throws -> WorldData in
                    WorldData.build(from: try parseTopology(try Data(contentsOf: detailedURL)), findNearby: false)
                }.value
                guard let self, let world else { return }
                self.detailed = world
                self.colourDetailedExtras()
            }
        }
    }

    /// Checks for newer boundaries and downloads them only if there are some.
    func checkForUpdates(userInitiated: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        if userInitiated { updateStatus = nil }
        do {
            let latest = try await store.latestRelease()
            dataInfo.lastChecked = store.lastChecked
            if Version.isNewer(latest, than: dataInfo.version) {
                updateStatus = "Downloading map data \(latest)…"
                let files = try await store.download(version: latest)
                try await load(files)
                updateStatus = "Map data updated to world-atlas \(latest)."
            } else if userInitiated {
                updateStatus = "You have the latest map data."
            }
        } catch {
            if userInitiated {
                updateStatus = "Couldn’t check for updates: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Colours

    func setDark(_ dark: Bool) {
        guard dark != isDark else { return }
        isDark = dark
        refreshFills()
    }

    private func refreshFills() {
        let palette = Palette.named(paletteID)
        let night = MapTheme.dark.sea
        fills = palette.colours.map { isDark ? $0.mixed(with: night, 0.26) : $0 }
        fillColours = fills.map(\.color)
        textureVersion += 1
    }

    func recolour() {
        guard let standard else { return }
        let result = ColourSolver.solve(neighbours: standard.countries.map(\.neighbours),
                                        nearby: standard.nearby, colours: colourCount)
        var map: [String: Int] = [:]
        for (i, c) in standard.countries.enumerated() where i < result.count { map[c.name] = result[i] }
        colourOf = map
        colourDetailedExtras()
        textureVersion += 1
    }

    /// The detailed data has a few extra small territories; give each a colour its neighbours aren't using.
    private func colourDetailedExtras() {
        guard let detailed else { return }
        var map = colourOf
        let k = colourCount
        for c in detailed.countries where map[c.name] == nil {
            var count = [Int](repeating: 0, count: k)
            for j in c.neighbours { if let x = map[detailed.countries[j].name], x < k { count[x] += 1 } }
            var best = 0, bestScore = Int.max
            for x in 0..<k {
                let score = count[x] * 100 + (x + c.index) % k
                if score < bestScore { bestScore = score; best = x }
            }
            map[c.name] = best
        }
        colourOf = map
    }

    func fillColour(_ name: String) -> Color {
        let i = colourOf[name] ?? 0
        return i < fillColours.count ? fillColours[i] : .gray
    }

    func fillColour(at index: Int) -> Color {
        index < fillColours.count ? fillColours[index] : .gray
    }

    /// Fill colour for every country, for drawing the globe's picture.
    var fillsByName: [String: RGB] {
        var out: [String: RGB] = [:]
        for (name, i) in colourOf where i < fills.count { out[name] = fills[i] }
        return out
    }

    // MARK: Selection and search

    func select(_ name: String?, fly: Bool = false) {
        if name != selection { cardTab = .country }
        selection = name
        selectedCapital = nil
        if fly, let name { command = MapCommand(kind: .flyTo(name)) }
    }

    /// Selects a capital: its country is selected too, and the card shows the city.
    func select(capital: Capital, fly: Bool = false) {
        selection = capital.country
        selectedCapital = capital.id
        cardTab = .capital
        if fly { command = MapCommand(kind: .flyTo(capital.country)) }
    }

    func send(_ kind: MapCommand.Kind) {
        command = MapCommand(kind: kind)
    }

    func country(named name: String) -> (world: WorldData, country: Country)? {
        if let standard, let c = standard.country(named: name) { return (standard, c) }
        if let detailed, let c = detailed.country(named: name) { return (detailed, c) }
        return nil
    }

    func details(for name: String) -> CountryDetails {
        guard let found = country(named: name) else {
            return CountryDetails(title: Self.displayName(name), subtitle: "", neighbourHeading: "", neighbours: [])
        }
        let world = found.world, c = found.country
        let index = colourOf[name] ?? 0
        let neighbours = Array(Set(c.neighbours.map { world.countries[$0].name }))
            .sorted { Self.displayName($0).localizedCompare(Self.displayName($1)) == .orderedAscending }
        let heading: String
        switch neighbours.count {
        case 0: heading = "No land borders"
        case 1: heading = "Land border with 1 neighbour"
        default: heading = "Land border with \(neighbours.count) neighbours"
        }
        return CountryDetails(
            title: Self.displayName(name),
            subtitle: "Colour \(index + 1) of \(colourCount) · about \(Self.formatArea(c.areaKm2)) km²",
            neighbourHeading: heading,
            neighbours: neighbours)
    }

    var countryCount: Int { standard?.countries.count ?? 0 }

    /// Countries and capitals matching what's typed, best matches first.
    func searchAll(_ query: String) -> [SearchHit] {
        let q = Self.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        var hits = search(query).map {
            SearchHit(kind: .country, key: $0, title: Self.displayName($0), subtitle: nil, country: $0)
        }
        let capitalMatches = places.capitals
            .filter { Self.fold($0.name).contains(q) }
            .sorted { a, b in
                let pa = Self.fold(a.name).hasPrefix(q), pb = Self.fold(b.name).hasPrefix(q)
                if pa != pb { return pa }
                return a.name.localizedCompare(b.name) == .orderedAscending
            }
        for c in capitalMatches.prefix(5) {
            let what = c.primary ? "Capital" : (c.role ?? "Capital")
            let hit = SearchHit(kind: .capital, key: c.id, title: c.name,
                                subtitle: "\(what) of \(Self.displayName(c.country))", country: c.country)
            // Put a capital that starts with the search above countries that only contain it.
            if Self.fold(c.name).hasPrefix(q), let i = hits.firstIndex(where: { !Self.fold($0.title).hasPrefix(q) }) {
                hits.insert(hit, at: i)
            } else {
                hits.append(hit)
            }
        }
        return Array(hits.prefix(10))
    }

    func search(_ query: String) -> [String] {
        let q = Self.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        var names = Set(standard?.countries.map(\.name) ?? [])
        if let detailed { for c in detailed.countries { names.insert(c.name) } }
        func rank(_ n: String) -> Int {
            let a = Self.fold(Self.displayName(n)), b = Self.fold(n)
            if a.hasPrefix(q) || b.hasPrefix(q) { return 0 }
            if a.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 1 }
            return 2
        }
        let matches = names.filter { Self.fold(Self.displayName($0)).contains(q) || Self.fold($0).contains(q) }
        let sorted = matches.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            return Self.displayName(a).localizedCompare(Self.displayName(b)) == .orderedAscending
        }
        return Array(sorted.prefix(8))
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    static func formatArea(_ km2: Double) -> String {
        if km2 < 10 { return "under 10" }
        let magnitude = pow(10, max(0, floor(log10(km2)) - 2))
        let rounded = (km2 / magnitude).rounded() * magnitude
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: rounded)) ?? "\(Int(rounded))"
    }

    /// world-atlas abbreviates some names to fit on a map; show them in full elsewhere.
    static func displayName(_ name: String) -> String { fullNames[name] ?? name }

    static let fullNames: [String: String] = [
        "Marshall Is.": "Marshall Islands", "N. Mariana Is.": "Northern Mariana Islands",
        "U.S. Virgin Is.": "U.S. Virgin Islands", "S. Geo. and the Is.": "South Georgia and the South Sandwich Islands",
        "Br. Indian Ocean Ter.": "British Indian Ocean Territory", "Pitcairn Is.": "Pitcairn Islands",
        "Falkland Is.": "Falkland Islands", "Cayman Is.": "Cayman Islands",
        "British Virgin Is.": "British Virgin Islands", "Turks and Caicos Is.": "Turks and Caicos Islands",
        "S. Sudan": "South Sudan", "Solomon Is.": "Solomon Islands",
        "St. Vin. and Gren.": "Saint Vincent and the Grenadines", "St. Kitts and Nevis": "Saint Kitts and Nevis",
        "Cook Is.": "Cook Islands", "W. Sahara": "Western Sahara",
        "St. Pierre and Miquelon": "Saint Pierre and Miquelon", "Wallis and Futuna Is.": "Wallis and Futuna",
        "Fr. Polynesia": "French Polynesia", "Fr. S. Antarctic Lands": "French Southern and Antarctic Lands",
        "Eq. Guinea": "Equatorial Guinea", "Dominican Rep.": "Dominican Republic",
        "Faeroe Is.": "Faroe Islands", "N. Cyprus": "Northern Cyprus",
        "Dem. Rep. Congo": "Democratic Republic of the Congo", "Central African Rep.": "Central African Republic",
        "Bosnia and Herz.": "Bosnia and Herzegovina", "Indian Ocean Ter.": "Australian Indian Ocean Territories",
        "Heard I. and McDonald Is.": "Heard Island and McDonald Islands", "Ashmore and Cartier Is.": "Ashmore and Cartier Islands",
        "Antigua and Barb.": "Antigua and Barbuda", "U.S. Minor Outlying Is.": "U.S. Minor Outlying Islands",
        "Coral Sea Is.": "Coral Sea Islands", "Spratly Is.": "Spratly Islands",
        "Clipperton I.": "Clipperton Island", "Cyprus U.N. Buffer Zone": "UN Buffer Zone in Cyprus",
        "USNB Guantanamo Bay": "Guantánamo Bay Naval Base",
    ]
}
