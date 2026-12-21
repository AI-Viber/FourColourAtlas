import Foundation
import CoreGraphics
import SwiftUI
import simd

/// A geographic position in degrees: `x` is longitude, `y` is latitude.
typealias LonLat = SIMD2<Double>

enum Geo {
    static let deg = Double.pi / 180

    /// Point on the unit sphere. Longitude 0, latitude 0 faces +z; east is +x; north is +y.
    static func unitVector(_ p: LonLat) -> SIMD3<Double> {
        let lon = p.x * deg, lat = p.y * deg
        return SIMD3<Double>(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
    }

    static func lonLat(_ v: SIMD3<Double>) -> LonLat {
        let n = simd_normalize(v)
        return LonLat(atan2(n.x, n.z) / deg, asin(max(-1, min(1, n.y))) / deg)
    }

    /// Approximate area of a ring on the unit sphere (steradians), always positive.
    /// Works for rings that wrap a pole, such as Antarctica's.
    static func ringArea(_ ring: [LonLat]) -> Double {
        guard ring.count > 2 else { return 0 }
        var total = 0.0
        for i in 0..<ring.count {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            total += (b.x - a.x) * deg * (2 + sin(a.y * deg) + sin(b.y * deg))
        }
        return abs(total / 2)
    }

    static func polygonArea(_ rings: [[LonLat]]) -> Double {
        guard let outer = rings.first else { return 0 }
        var area = ringArea(outer)
        for hole in rings.dropFirst() { area -= ringArea(hole) }
        return max(0, area)
    }

    /// Makes longitudes continuous along a ring that crosses the 180° meridian (Fiji, Chukotka…),
    /// so it doesn't jump across the whole map; such a ring may then reach past ±180°.
    /// Rings that go right round a pole are left as they are.
    static func unwrap(_ ring: [LonLat]) -> [LonLat] {
        guard ring.count > 1 else { return ring }
        var out: [LonLat] = [ring[0]]
        out.reserveCapacity(ring.count)
        var offset = 0.0
        var crossed = false
        for i in 1..<ring.count {
            let d = ring[i].x - ring[i - 1].x
            if d > 180 { offset -= 360; crossed = true }
            else if d < -180 { offset += 360; crossed = true }
            out.append(LonLat(ring[i].x + offset, ring[i].y))
        }
        if !crossed || abs(offset) > 0.5 { return ring }
        let mean = out.reduce(0.0) { $0 + $1.x } / Double(out.count)
        if mean > 180 { return out.map { LonLat($0.x - 360, $0.y) } }
        if mean < -180 { return out.map { LonLat($0.x + 360, $0.y) } }
        return out
    }

    /// The ring, plus a copy shifted by 360° if it pokes past one edge of the map,
    /// so both halves get drawn (the map's outline clips off what's beyond the edge).
    static func wrappedCopies(_ ring: [LonLat]) -> [[LonLat]] {
        var minLon = Double.infinity, maxLon = -Double.infinity
        for p in ring { minLon = min(minLon, p.x); maxLon = max(maxLon, p.x) }
        var out = [ring]
        if maxLon > 180 { out.append(ring.map { LonLat($0.x - 360, $0.y) }) }
        if minLon < -180 { out.append(ring.map { LonLat($0.x + 360, $0.y) }) }
        return out
    }

    /// Splits a line where it crosses the 180° meridian, ending each piece exactly on the edge.
    static func splitAtAntimeridian(_ pts: [LonLat]) -> [[LonLat]] {
        var parts: [[LonLat]] = []
        var current: [LonLat] = []
        for (i, p) in pts.enumerated() {
            if i > 0 {
                let q = pts[i - 1]
                let d = p.x - q.x
                if abs(d) > 180 {
                    let px = d > 0 ? p.x - 360 : p.x + 360
                    let edge = q.x > 0 ? 180.0 : -180.0
                    let t = px != q.x ? (edge - q.x) / (px - q.x) : 0
                    let lat = q.y + (p.y - q.y) * t
                    current.append(LonLat(edge, lat))
                    if current.count > 1 { parts.append(current) }
                    current = [LonLat(-edge, lat)]
                }
            }
            current.append(p)
        }
        if current.count > 1 { parts.append(current) }
        return parts
    }

    /// Even-odd point-in-polygon test in longitude/latitude space.
    static func contains(_ polygons: [[[LonLat]]], _ p: LonLat) -> Bool {
        var inside = false
        for polygon in polygons {
            for ring in polygon where ring.count > 2 {
                var j = ring.count - 1
                for i in 0..<ring.count {
                    let a = ring[i], b = ring[j]
                    if (a.y > p.y) != (b.y > p.y) {
                        let x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                        if p.x < x { inside.toggle() }
                    }
                    j = i
                }
            }
        }
        return inside
    }
}

/// The Equal Earth projection (Šavrič, Patterson & Jenny, 2018), scaled so the
/// whole map is 1000 units wide with its top-left corner at the origin.
enum EqualEarth {
    private static let A1 = 1.340264, A2 = -0.081106, A3 = 0.000893, A4 = 0.003796
    private static let M = sqrt(3.0) / 2

    private static func raw(_ lon: Double, _ lat: Double) -> (x: Double, y: Double) {
        let l = lon * Geo.deg, p = lat * Geo.deg
        let t = asin(M * sin(p)), t2 = t * t, t6 = t2 * t2 * t2
        let x = l * cos(t) / (M * (A1 + 3 * A2 * t2 + t6 * (7 * A3 + 9 * A4 * t2)))
        let y = t * (A1 + A2 * t2 + t6 * (A3 + A4 * t2))
        return (x, y)
    }

    private static let rawMaxX = raw(180, 0).x
    private static let rawMaxY = raw(0, 90).y

    static let width: Double = 1000
    static let scale: Double = width / (2 * rawMaxX)
    static let height: Double = 2 * rawMaxY * scale
    /// Map units per radian of longitude along the equator.
    static let unitsPerRadian: Double = width / (2 * Double.pi)

    static func project(_ p: LonLat) -> CGPoint {
        let r = raw(p.x, p.y)
        return CGPoint(x: (r.x + rawMaxX) * scale, y: (rawMaxY - r.y) * scale)
    }

    /// The outline of the whole world (the edge of the map).
    static let outline: Path = {
        var pts: [CGPoint] = []
        for lat in stride(from: -90.0, through: 90.0, by: 1) { pts.append(project(LonLat(-180, lat))) }
        for lat in stride(from: 90.0, through: -90.0, by: -1) { pts.append(project(LonLat(180, lat))) }
        var path = Path()
        path.addLines(pts)
        path.closeSubpath()
        return path
    }()

    /// Lines of longitude and latitude every 10°.
    static let graticule: Path = {
        var path = Path()
        for lon in stride(from: -180.0, through: 180.0, by: 10) {
            let limit = lon.truncatingRemainder(dividingBy: 90) == 0 ? 90.0 : 80.0
            var pts: [CGPoint] = []
            for lat in stride(from: -limit, through: limit, by: 2) { pts.append(project(LonLat(lon, lat))) }
            path.addLines(pts)
        }
        for lat in stride(from: -80.0, through: 80.0, by: 10) {
            var pts: [CGPoint] = []
            for lon in stride(from: -180.0, through: 180.0, by: 2) { pts.append(project(LonLat(lon, lat))) }
            path.addLines(pts)
        }
        return path
    }()
}
