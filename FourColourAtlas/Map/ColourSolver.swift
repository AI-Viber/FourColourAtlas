import Foundation

/// Colours a map so that no two countries sharing a land border get the same colour.
///
/// It uses DSatur with backtracking (always colour the country with the most
/// differently-coloured neighbours next). Countries with pieces in separate places
/// (exclaves such as Kaliningrad) mean the four-colour theorem doesn't strictly apply,
/// but the real world map still four-colours easily. Afterwards a light clean-up pass
/// tries to give countries that face each other across narrow water different colours
/// too, and evens out how often each colour is used.
enum ColourSolver {
    static func solve(neighbours: [[Int]], nearby: [[Int]], colours k: Int) -> [Int] {
        let n = neighbours.count
        guard n > 0, k > 0 else { return [] }
        let stepLimit = 30_000

        for seed in 1..<60 {
            var random = SplitMix64(seed: UInt64(seed))
            let tie: [Double] = (0..<n).map { _ in random.nextDouble() * 0.5 }
            var colour = [Int](repeating: -1, count: n)
            var used = [Int](repeating: 0, count: k)
            var steps = 0

            func taken(_ v: Int) -> Int {
                var m = 0
                for u in neighbours[v] where colour[u] >= 0 { m |= 1 << colour[u] }
                return m
            }
            func nearbyClashes(_ v: Int, _ c: Int) -> Int {
                var s = 0
                for u in nearby[v] where colour[u] == c { s += 1 }
                return s
            }
            func next() -> Int {
                var best = -1, bestSaturation = -1
                var bestDegree = -1.0
                for v in 0..<n where colour[v] < 0 {
                    let saturation = taken(v).nonzeroBitCount
                    var degree = tie[v]
                    for u in neighbours[v] where colour[u] < 0 { degree += 1 }
                    if saturation > bestSaturation || (saturation == bestSaturation && degree > bestDegree) {
                        best = v; bestSaturation = saturation; bestDegree = degree
                    }
                }
                return best
            }
            func search() -> Bool {
                let v = next()
                if v < 0 { return true }
                steps += 1
                if steps > stepLimit { return false }
                let m = taken(v)
                var options: [Int] = []
                for c in 0..<k where m & (1 << c) == 0 { options.append(c) }
                options.sort { nearbyClashes(v, $0) < nearbyClashes(v, $1) }
                for c in options {
                    colour[v] = c; used[c] += 1
                    if search() { return true }
                    colour[v] = -1; used[c] -= 1
                    if steps > stepLimit { return false }
                }
                return false
            }

            guard search() else { continue }

            for _ in 0..<8 {
                var changed = false
                for v in 0..<n {
                    let m = taken(v)
                    var best = colour[v]
                    var bestCost = nearbyClashes(v, best)
                    for c in 0..<k where m & (1 << c) == 0 {
                        let cost = nearbyClashes(v, c)
                        if cost < bestCost || (cost == bestCost && used[c] < used[best] - 1) {
                            best = c; bestCost = cost
                        }
                    }
                    if best != colour[v] {
                        used[colour[v]] -= 1; colour[v] = best; used[best] += 1
                        changed = true
                    }
                }
                if !changed { break }
            }
            return colour
        }
        // Not expected to happen with real map data.
        return (0..<n).map { $0 % k }
    }
}

/// Small deterministic random number generator, so the map looks the same every launch.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextDouble() -> Double {
        Double(next() >> 11) / Double(UInt64(1) << 53)
    }
}
