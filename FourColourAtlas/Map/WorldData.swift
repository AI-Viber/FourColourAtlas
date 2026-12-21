import Foundation
import SwiftUI
import simd

/// One country or territory, ready to draw.
struct Country {
    let index: Int
    let name: String
    /// polygon → ring → points (lon/lat degrees). The first ring of each polygon is its outline, the rest are holes.
    let polygons: [[[LonLat]]]
    /// Outline on the flat map, in map units.
    let path: Path
    let bounds: CGRect
    /// Bounds of the largest piece (for countries spread around the world, such as Fiji or the USA).
    let largestBounds: CGRect
    /// Longitude/latitude bounding box, for quick rejection when hit-testing on the globe.
    let geoBox: (minLon: Double, minLat: Double, maxLon: Double, maxLat: Double)
    let labelLonLat: LonLat
    let labelPoint: CGPoint
    /// Width of the largest piece on the flat map, in map units; decides whether its name fits.
    let labelWidth: Double
    /// Area on the unit sphere (steradians).
    let area: Double
    var neighbours: [Int]

    var areaKm2: Double { area * 6371.0088 * 6371.0088 }
}

/// A border or coastline stroke.
struct BorderLine {
    let points: [LonLat]
    let path: Path
    let bounds: CGRect
}

struct WorldData {
    let countries: [Country]
    /// Land borders between two different countries.
    let interior: [BorderLine]
    /// Coastlines (outline segments used by only one country).
    let coast: [BorderLine]
    let byName: [String: Int]
    /// Country indices, largest first: the order names are placed in.
    let labelOrder: [Int]
    /// Pairs of countries that do not touch but sit close together across water.
    let nearby: [[Int]]

    func country(named name: String) -> Country? {
        guard let i = byName[name] else { return nil }
        return countries[i]
    }

    /// The country under a point on the flat map (map units).
    func countryAt(mapPoint p: CGPoint) -> Country? {
        guard EqualEarth.outline.contains(p) else { return nil }
        for c in countries where c.bounds.contains(p) {
            if c.path.contains(p, eoFill: true) { return c }
        }
        return nil
    }

    /// The country at a geographic position.
    func countryAt(lonLat p: LonLat) -> Country? {
        for c in countries {
            let b = c.geoBox
            guard p.y >= b.minLat, p.y <= b.maxLat else { continue }
            // Shapes that cross 180° may use longitudes past ±180, so try the point both ways round too.
            for shift in [0.0, 360.0, -360.0] {
                let q = LonLat(p.x + shift, p.y)
                guard q.x >= b.minLon, q.x <= b.maxLon else { continue }
                if Geo.contains(c.polygons, q) { return c }
            }
        }
        return nil
    }

    // MARK: - Building

    static func build(from topo: RawTopology, findNearby: Bool = true) -> WorldData {
        let arcs = topo.arcs

        func ring(_ indices: [Int]) -> [LonLat] {
            var out: [LonLat] = []
            for i in indices {
                let k = i >= 0 ? i : ~i
                guard k >= 0, k < arcs.count else { continue }
                let pts: [LonLat] = i >= 0 ? arcs[k] : Array(arcs[k].reversed())
                if !out.isEmpty { out.removeLast() }
                out.append(contentsOf: pts)
            }
            return out
        }

        // Which countries use each arc: shared arcs are land borders, unshared ones are coastline.
        var users = Array(repeating: [Int](), count: arcs.count)
        for (g, geometry) in topo.geometries.enumerated() {
            for polygon in geometry.polygons {
                for r in polygon {
                    for i in r {
                        let k = i >= 0 ? i : ~i
                        guard k >= 0, k < arcs.count else { continue }
                        if !users[k].contains(g) { users[k].append(g) }
                    }
                }
            }
        }
        var neighbourSets = Array(repeating: Set<Int>(), count: topo.geometries.count)
        for u in users where u.count >= 2 {
            for a in u { for b in u where a != b { neighbourSets[a].insert(b) } }
        }

        var countries: [Country] = []
        countries.reserveCapacity(topo.geometries.count)
        for (g, geometry) in topo.geometries.enumerated() {
            let polygons: [[[LonLat]]] = geometry.polygons.map { rings in rings.map { Geo.unwrap(ring($0)) } }
            var path = Path()
            var minLon = 180.0, minLat = 90.0, maxLon = -180.0, maxLat = -90.0
            var area = 0.0
            var largest: [[LonLat]] = []
            var largestArea = -1.0
            for polygon in polygons {
                for r in polygon where r.count > 2 {
                    for copy in Geo.wrappedCopies(r) {
                        path.addLines(copy.map(EqualEarth.project))
                        path.closeSubpath()
                    }
                    for p in r {
                        minLon = min(minLon, p.x); maxLon = max(maxLon, p.x)
                        minLat = min(minLat, p.y); maxLat = max(maxLat, p.y)
                    }
                }
                let a = Geo.polygonArea(polygon)
                area += a
                if a > largestArea { largestArea = a; largest = polygon }
            }
            let outer = largest.first ?? []
            var largestPath = Path()
            if outer.count > 2 { largestPath.addLines(outer.map(EqualEarth.project)) }
            var sum = SIMD3<Double>(0, 0, 0)
            for p in outer { sum += Geo.unitVector(p) }
            let labelLonLat = simd_length(sum) > 1e-9 ? Geo.lonLat(sum) : (outer.first ?? LonLat(0, 0))
            let largestBounds = largestPath.boundingRect
            countries.append(Country(
                index: g,
                name: geometry.name,
                polygons: polygons,
                path: path,
                bounds: path.boundingRect,
                largestBounds: largestBounds,
                geoBox: (minLon, minLat, maxLon, maxLat),
                labelLonLat: labelLonLat,
                labelPoint: EqualEarth.project(labelLonLat),
                labelWidth: Double(largestBounds.width),
                area: area,
                neighbours: neighbourSets[g].sorted()
            ))
        }

        func line(_ pts: [LonLat]) -> BorderLine {
            var p = Path()
            p.addLines(pts.map(EqualEarth.project))
            return BorderLine(points: pts, path: p, bounds: p.boundingRect)
        }
        var interior: [BorderLine] = []
        var coast: [BorderLine] = []
        for (k, u) in users.enumerated() where !u.isEmpty && arcs[k].count > 1 {
            let pieces = Geo.splitAtAntimeridian(arcs[k])
            if u.count >= 2 {
                for piece in pieces { interior.append(line(piece)) }
            } else {
                // Leave out the straight cuts the source data makes along the 180° meridian and the South Pole.
                for piece in pieces { for part in splitAtCuts(piece) { coast.append(line(part)) } }
            }
        }

        var byName: [String: Int] = [:]
        for c in countries where byName[c.name] == nil { byName[c.name] = c.index }
        let order = countries.indices.sorted { countries[$0].area > countries[$1].area }
        let nearby = findNearby ? nearbyPairs(countries) : Array(repeating: [], count: countries.count)
        return WorldData(countries: countries, interior: interior, coast: coast, byName: byName, labelOrder: order, nearby: nearby)
    }

    private static func splitAtCuts(_ pts: [LonLat]) -> [[LonLat]] {
        var parts: [[LonLat]] = []
        var current: [LonLat] = []
        for (i, p) in pts.enumerated() {
            if i > 0 {
                let q = pts[i - 1]
                let onCut = (abs(q.x) > 179.99 && abs(p.x) > 179.99) || (q.y < -89.99 && p.y < -89.99)
                if onCut {
                    if current.count > 1 { parts.append(current) }
                    current = [p]
                    continue
                }
            }
            current.append(p)
        }
        if current.count > 1 { parts.append(current) }
        return parts
    }

    /// Countries that don't share a border but come within a few kilometres of each other across water.
    /// The colouring tries (without insisting) to give these different colours too.
    private static func nearbyPairs(_ countries: [Country]) -> [[Int]] {
        let pad: CGFloat = 7
        let samples: [[CGPoint]] = countries.map { c in
            var all: [LonLat] = []
            for polygon in c.polygons { for r in polygon { all.append(contentsOf: r) } }
            let step = max(1, all.count / 140)
            var out: [CGPoint] = []
            var i = 0
            while i < all.count { out.append(EqualEarth.project(all[i])); i += step }
            return out
        }
        var result = Array(repeating: [Int](), count: countries.count)
        for i in 0..<countries.count {
            let a = countries[i].bounds.insetBy(dx: -pad, dy: -pad)
            let touching = Set(countries[i].neighbours)
            for j in (i + 1)..<max(i + 1, countries.count) where !touching.contains(j) {
                guard a.intersects(countries[j].bounds) else { continue }
                var near = false
                outer: for p in samples[i] {
                    for q in samples[j] {
                        let dx = p.x - q.x, dy = p.y - q.y
                        if dx * dx + dy * dy < pad * pad { near = true; break outer }
                    }
                }
                if near { result[i].append(j); result[j].append(i) }
            }
        }
        return result
    }
}
