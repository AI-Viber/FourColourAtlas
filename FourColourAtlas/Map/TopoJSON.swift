import Foundation

/// A TopoJSON topology reduced to what the atlas needs: decoded arcs and each
/// country's polygons as lists of arc indices.
struct RawTopology {
    struct Geometry {
        let name: String
        /// polygon → ring → arc index (a negative index ~i means arc i reversed)
        let polygons: [[[Int]]]
    }
    let arcs: [[LonLat]]
    let geometries: [Geometry]
}

enum TopoJSONError: LocalizedError {
    case notATopology
    case missingCountries
    case badArcs

    var errorDescription: String? {
        switch self {
        case .notATopology: return "The map data file isn’t a TopoJSON topology."
        case .missingCountries: return "The map data file has no countries in it."
        case .badArcs: return "The map data file’s outlines couldn’t be read."
        }
    }
}

/// Reads a world-atlas file (for example countries-50m.json).
func parseTopology(_ data: Data) throws -> RawTopology {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          (root["type"] as? String) == "Topology" else { throw TopoJSONError.notATopology }
    guard let objects = root["objects"] as? [String: Any],
          let countries = objects["countries"] as? [String: Any],
          let geometries = countries["geometries"] as? [Any] else { throw TopoJSONError.missingCountries }
    guard let rawArcs = root["arcs"] as? [Any] else { throw TopoJSONError.badArcs }

    var sx = 1.0, sy = 1.0, tx = 0.0, ty = 0.0
    var quantized = false
    if let t = root["transform"] as? [String: Any],
       let s = t["scale"] as? [Double], let tr = t["translate"] as? [Double],
       s.count == 2, tr.count == 2 {
        sx = s[0]; sy = s[1]; tx = tr[0]; ty = tr[1]
        quantized = true
    }

    var arcs: [[LonLat]] = []
    arcs.reserveCapacity(rawArcs.count)
    for entry in rawArcs {
        guard let points = entry as? [[Double]] else { throw TopoJSONError.badArcs }
        var out: [LonLat] = []
        out.reserveCapacity(points.count)
        var x = 0.0, y = 0.0
        for p in points where p.count >= 2 {
            if quantized {
                x += p[0]; y += p[1]
                out.append(LonLat(x * sx + tx, y * sy + ty))
            } else {
                out.append(LonLat(p[0], p[1]))
            }
        }
        arcs.append(out)
    }

    var result: [RawTopology.Geometry] = []
    result.reserveCapacity(geometries.count)
    for entry in geometries {
        guard let g = entry as? [String: Any] else { continue }
        let props = g["properties"] as? [String: Any]
        let name = (props?["name"] as? String) ?? "Unnamed"
        var polygons: [[[Int]]] = []
        switch g["type"] as? String {
        case "Polygon":
            if let rings = g["arcs"] as? [[Int]] { polygons = [rings] }
        case "MultiPolygon":
            if let polys = g["arcs"] as? [[[Int]]] { polygons = polys }
        default:
            break
        }
        result.append(.init(name: name, polygons: polygons))
    }
    guard !result.isEmpty else { throw TopoJSONError.missingCountries }
    return RawTopology(arcs: arcs, geometries: result)
}
