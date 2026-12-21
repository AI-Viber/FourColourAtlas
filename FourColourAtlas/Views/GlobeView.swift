import SwiftUI
import SceneKit
import simd
#if os(iOS)
import UIKit
#endif

/// Which way the globe faces and how far away the camera is (in Earth radii from the centre).
struct GlobePose: Equatable {
    var lon: Double
    var lat: Double
    var distance: Double
}

/// Owns the SceneKit scene: a sphere wearing a picture of the coloured map.
@MainActor
final class GlobeController: ObservableObject {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let earth = SCNNode()
    private let camera = SCNCamera()

    @Published var pose = GlobePose(lon: 0, lat: 12, distance: 3.6) { didSet { apply() } }
    var size: CGSize = .zero { didSet { apply() } }

    static let fieldOfView: Double = 40
    static let homeDistance: Double = 3.6
    static let distanceRange: ClosedRange<Double> = 1.12...6

    private var flight: Task<Void, Never>?
    private var painting: Task<Void, Never>?
    private var paintedKey = ""

    init() {
        camera.fieldOfView = CGFloat(Self.fieldOfView)
        camera.zNear = 0.01
        camera.zFar = 50
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)

        let material = SCNMaterial()
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.diffuse.contents = PlatformColor(red: 0.81, green: 0.9, blue: 0.93, alpha: 1)
        material.diffuse.mipFilter = .linear
        material.diffuse.minificationFilter = .linear
        material.diffuse.magnificationFilter = .linear
        let sphere = Self.makeSphere()
        sphere.materials = [material]
        earth.geometry = sphere
        scene.rootNode.addChildNode(earth)

        // Start facing the longitude of this device's time zone (roughly "your side of the world").
        let tzLongitude = Double(TimeZone.current.secondsFromGMT()) / 240
        pose.lon = max(-180, min(180, tzLongitude))
        apply()
    }

    // MARK: Geometry

    private var orientation: simd_quatd {
        simd_quatd(angle: pose.lat * Geo.deg, axis: SIMD3<Double>(1, 0, 0))
            * simd_quatd(angle: -pose.lon * Geo.deg, axis: SIMD3<Double>(0, 1, 0))
    }

    private func apply() {
        let q = orientation
        earth.simdOrientation = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
        cameraNode.simdPosition = SIMD3<Float>(0, 0, Float(pose.distance))
        // Make the field of view apply to the screen's shorter side, so the globe always fits.
        camera.projectionDirection = size.width < size.height ? .horizontal : .vertical
    }

    /// Screen points per unit of distance at the camera's focal plane.
    private var focal: Double {
        let short = Double(min(size.width, size.height))
        return (short / 2) / tan(Self.fieldOfView / 2 * Geo.deg)
    }

    /// Screen points per radian of rotation near the middle of the globe.
    var pointsPerRadian: Double { focal / max(0.05, pose.distance - 1) }

    /// Where a place appears on screen, or nil when it's round the back.
    /// `facing` is 1 in the middle of the globe and falls towards 0 at the edge.
    func project(_ p: LonLat) -> (point: CGPoint, facing: Double)? {
        let v = orientation.act(Geo.unitVector(p))
        let d = pose.distance
        guard v.z > 1 / d else { return nil }
        let s = focal / (d - v.z)
        return (CGPoint(x: Double(size.width) / 2 + v.x * s, y: Double(size.height) / 2 - v.y * s), v.z)
    }

    /// The place under a screen point, or nil when the point is off the globe.
    func lonLat(at screen: CGPoint) -> LonLat? {
        let f = focal
        let nx = (Double(screen.x) - Double(size.width) / 2) / f
        let ny = (Double(size.height) / 2 - Double(screen.y)) / f
        let dir = simd_normalize(SIMD3<Double>(nx, ny, -1))
        let origin = SIMD3<Double>(0, 0, pose.distance)
        let b = simd_dot(origin, dir)
        let disc = b * b - (simd_dot(origin, origin) - 1)
        guard disc >= 0 else { return nil }
        let hit = origin + (-b - sqrt(disc)) * dir
        return Geo.lonLat(orientation.inverse.act(hit))
    }

    // MARK: Movement

    func rotate(byPoints dx: Double, _ dy: Double) {
        cancelFlight()
        let r = pointsPerRadian
        var p = pose
        p.lon = Self.wrap(p.lon - dx / r / Geo.deg)
        p.lat = max(-85, min(85, p.lat + dy / r / Geo.deg))
        pose = p
    }

    func zoom(by factor: Double) {
        cancelFlight()
        var p = pose
        p.distance = Self.clampDistance(1 + (p.distance - 1) / factor)
        pose = p
    }

    func cancelFlight() {
        flight?.cancel()
        flight = nil
    }

    func fly(to target: GlobePose, duration: Double = 1.0) {
        cancelFlight()
        let start = pose
        var deltaLon = (target.lon - start.lon).truncatingRemainder(dividingBy: 360)
        if deltaLon > 180 { deltaLon -= 360 }
        if deltaLon < -180 { deltaLon += 360 }
        let endDistance = Self.clampDistance(target.distance)
        guard duration > 0 else {
            pose = GlobePose(lon: Self.wrap(start.lon + deltaLon), lat: target.lat, distance: endDistance)
            return
        }
        flight = Task { [weak self] in
            let began = Date()
            while !Task.isCancelled {
                let t = min(1, Date().timeIntervalSince(began) / duration)
                let e = easeInOut(t)
                guard let self else { return }
                let altitude = (start.distance - 1) * pow((endDistance - 1) / (start.distance - 1), e)
                self.pose = GlobePose(lon: Self.wrap(start.lon + deltaLon * e),
                                      lat: start.lat + (target.lat - start.lat) * e,
                                      distance: 1 + altitude)
                if t >= 1 { break }
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
        }
    }

    static func wrap(_ lon: Double) -> Double {
        var l = lon.truncatingRemainder(dividingBy: 360)
        if l > 180 { l -= 360 }
        if l < -180 { l += 360 }
        return l
    }

    static func clampDistance(_ d: Double) -> Double {
        min(max(d, distanceRange.lowerBound), distanceRange.upperBound)
    }

    // MARK: Picture

    /// Repaints the globe's map picture in the background when colours, theme or data change.
    func paint(world: WorldData, fills: [String: RGB], theme: MapTheme, grid: Bool, key: String) {
        scene.background.contents = theme.background.platformColor
        guard key != paintedKey else { return }
        paintedKey = key
        painting?.cancel()
        let width = Self.textureWidth
        painting = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                GlobeController.renderTexture(world: world, fills: fills, theme: theme, grid: grid, width: width)
            }.value
            guard !Task.isCancelled, let self, let image else { return }
            self.earth.geometry?.firstMaterial?.diffuse.contents = image
        }
    }

    private static var textureWidth: Int {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone ? 4096 : 6144
        #else
        return 8192
        #endif
    }

    /// Draws the coloured map in an equirectangular (longitude × latitude) picture, the shape a sphere's texture needs.
    nonisolated static func renderTexture(world: WorldData, fills: [String: RGB], theme: MapTheme, grid: Bool, width: Int) -> CGImage? {
        let height = width / 2
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sx = Double(width) / 360, sy = Double(height) / 180
        let px = Double(width) / 8192
        // Core Graphics puts y = 0 at the bottom, so north ends up at the top of the picture.
        func point(_ p: LonLat) -> CGPoint { CGPoint(x: (p.x + 180) * sx, y: (p.y + 90) * sy) }

        ctx.setFillColor(theme.sea.cgColor())
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if grid {
            ctx.setStrokeColor(theme.gridRGB.cgColor(alpha: theme.gridAlpha))
            ctx.setLineWidth(1.6 * px)
            for lon in stride(from: -180.0, through: 180.0, by: 10) {
                ctx.move(to: point(LonLat(lon, -90)))
                ctx.addLine(to: point(LonLat(lon, 90)))
            }
            for lat in stride(from: -80.0, through: 80.0, by: 10) {
                ctx.move(to: point(LonLat(-180, lat)))
                ctx.addLine(to: point(LonLat(180, lat)))
            }
            ctx.strokePath()
        }

        let fallback = RGB(hex: 0xCCCCCC)
        for c in world.countries {
            ctx.beginPath()
            for polygon in c.polygons {
                for ring in polygon where ring.count > 2 {
                    for copy in Geo.wrappedCopies(ring) {
                        ctx.addLines(between: copy.map(point))
                        ctx.closePath()
                    }
                }
            }
            ctx.setFillColor((fills[c.name] ?? fallback).cgColor())
            ctx.fillPath(using: .evenOdd)
        }

        func stroke(_ lines: [BorderLine], colour: RGB, width: Double) {
            ctx.beginPath()
            for line in lines where line.points.count > 1 { ctx.addLines(between: line.points.map(point)) }
            ctx.setStrokeColor(colour.cgColor())
            ctx.setLineWidth(width * px)
            ctx.strokePath()
        }
        stroke(world.coast, colour: theme.coast, width: 2.2)
        stroke(world.interior, colour: theme.border, width: 3.2)
        return ctx.makeImage()
    }

    /// A unit sphere whose texture coordinates follow longitude and latitude exactly,
    /// so the map picture lands in the right place.
    private static func makeSphere(lonSegments: Int = 180, latSegments: Int = 90) -> SCNGeometry {
        var positions: [Float] = []
        var uvs: [Float] = []
        var indices: [UInt32] = []
        positions.reserveCapacity((lonSegments + 1) * (latSegments + 1) * 3)
        for i in 0...latSegments {
            let v = Double(i) / Double(latSegments)
            for j in 0...lonSegments {
                let u = Double(j) / Double(lonSegments)
                let p = Geo.unitVector(LonLat(-180 + 360 * u, 90 - 180 * v))
                positions.append(contentsOf: [Float(p.x), Float(p.y), Float(p.z)])
                uvs.append(contentsOf: [Float(u), Float(v)])
            }
        }
        let row = UInt32(lonSegments + 1)
        for i in 0..<UInt32(latSegments) {
            for j in 0..<UInt32(lonSegments) {
                let a = i * row + j, b = a + row
                indices.append(contentsOf: [a, b, a + 1, a + 1, b, b + 1])
            }
        }
        let positionData = positions.withUnsafeBufferPointer { Data(buffer: $0) }
        let uvData = uvs.withUnsafeBufferPointer { Data(buffer: $0) }
        let indexData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let vertexCount = positions.count / 3
        let vertices = SCNGeometrySource(data: positionData, semantic: .vertex, vectorCount: vertexCount,
                                         usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                         dataOffset: 0, dataStride: 12)
        let normals = SCNGeometrySource(data: positionData, semantic: .normal, vectorCount: vertexCount,
                                        usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                        dataOffset: 0, dataStride: 12)
        let texcoords = SCNGeometrySource(data: uvData, semantic: .texcoord, vectorCount: uvs.count / 2,
                                          usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4,
                                          dataOffset: 0, dataStride: 8)
        let element = SCNGeometryElement(data: indexData, primitiveType: .triangles,
                                         primitiveCount: indices.count / 3, bytesPerIndex: 4)
        return SCNGeometry(sources: [vertices, normals, texcoords], elements: [element])
    }
}

/// The globe: drag to spin, pinch or scroll to zoom, tap a country to select it.
struct GlobeView: View {
    @ObservedObject var model: MapModel
    @StateObject private var globe = GlobeController()

    @State private var lastDrag: CGSize = .zero
    @State private var lastMagnification: CGFloat = 1
    @State private var hoverPoint: CGPoint?
    @State private var hoverName: String?
    @State private var hoverCapital: Capital?
    @State private var labels = LabelCache()

    var body: some View {
        GeometryReader { geo in
            let snap = model.snapshot
            ZStack {
                // SwiftUI handles all touches and clicks; SceneKit only draws.
                SceneView(scene: globe.scene, pointOfView: globe.cameraNode, options: [],
                          preferredFramesPerSecond: 60, antialiasingMode: .multisampling4X)
                    .allowsHitTesting(false)
                Canvas { ctx, size in
                    drawOverlay(&ctx, size: size, snap: snap, pose: globe.pose)
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) { tooltip }
            .contentShape(Rectangle())
            .gesture(spinAndZoom)
            .simultaneousGesture(taps)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hoverPoint = p
                    let capital = capitalAt(p)
                    if capital != hoverCapital { hoverCapital = capital }
                    let name = capital == nil ? countryName(at: p) : nil
                    if name != hoverName { hoverName = name }
                case .ended:
                    hoverPoint = nil
                    hoverName = nil
                    hoverCapital = nil
                }
            }
            .onScrollWheel(handleScroll)
            .onAppear {
                globe.size = geo.size
                repaint()
                if let s = model.selection { centre(on: s, animated: false) }
            }
            .onChange(of: geo.size) { _, newSize in globe.size = newSize }
            .onChange(of: model.textureVersion) { repaint() }
            .onChange(of: model.isDark) { repaint() }
            .onChange(of: model.command) { _, command in
                if let command { handle(command) }
            }
        }
    }

    private func repaint() {
        guard let world = model.standard else { return }
        let key = "\(model.textureVersion)-\(model.isDark)-\(model.showGrid)-\(model.dataInfo.version)"
        globe.paint(world: world, fills: model.fillsByName, theme: model.theme, grid: model.showGrid, key: key)
    }

    // MARK: Overlay: selection outline, hover outline and names

    private func drawOverlay(_ ctx: inout GraphicsContext, size: CGSize, snap: RenderSnapshot, pose: GlobePose) {
        guard let world = snap.standard else { return }
        let theme = snap.theme

        func outline(_ c: Country) -> Path {
            var path = Path()
            for polygon in c.polygons {
                for ring in polygon {
                    var drawing = false
                    for p in ring {
                        if let s = globe.project(p) {
                            if drawing { path.addLine(to: s.point) } else { path.move(to: s.point); drawing = true }
                        } else {
                            drawing = false
                        }
                    }
                }
            }
            return path
        }

        if let h = hoverName, let c = world.country(named: h) {
            ctx.stroke(outline(c), with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        if let s = snap.selection, let c = world.country(named: s) {
            ctx.stroke(outline(c), with: .color(theme.accent.color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        let placed = placedCapitals(snap: snap)
        var taken = CapitalPainter.dotBoxes(placed)
        if snap.showLabels {
            let scale = globe.pointsPerRadian / EqualEarth.unitsPerRadian
            taken = LabelPainter.draw(in: &ctx, world: world, theme: theme, cache: labels, size: size, avoid: taken) { c in
                guard let s = globe.project(c.labelLonLat), s.facing > 0.45 else { return nil }
                return (s.point, CGFloat(c.labelWidth * scale * s.facing))
            }
        }
        CapitalPainter.draw(in: &ctx, placed: placed, selected: snap.selectedCapital, theme: theme,
                            names: snap.showLabels && pose.distance < 2.3, taken: taken)
    }

    /// Capitals on the side of the globe facing you; second seats of government once zoomed in.
    private func placedCapitals(snap: RenderSnapshot) -> [PlacedCapital] {
        guard snap.showCapitals else { return [] }
        let close = globe.pose.distance < 2.6
        // Zoom relative to the whole-globe view, as on the flat map.
        let zoom = CGFloat((GlobeController.homeDistance - 1) / max(0.05, globe.pose.distance - 1))
        var out: [PlacedCapital] = []
        for c in snap.capitals where c.primary || close || c.id == snap.selectedCapital {
            if let s = globe.project(c.lonLat), s.facing > 0.12 {
                out.append(PlacedCapital(capital: c, point: s.point,
                                         radius: CapitalPainter.radius(primary: c.primary, zoom: zoom)))
            }
        }
        return out
    }

    @ViewBuilder private var tooltip: some View {
        if let p = hoverPoint, let c = hoverCapital {
            Text("\(c.name) · \(MapModel.displayName(c.country))")
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .fixedSize()
                .offset(x: p.x + 16, y: p.y + 16)
                .allowsHitTesting(false)
        }
    }

    // MARK: Input

    private var spinAndZoom: some Gesture {
        let drag = DragGesture(minimumDistance: 2)
            .onChanged { value in
                let dx = value.translation.width - lastDrag.width
                let dy = value.translation.height - lastDrag.height
                lastDrag = value.translation
                globe.rotate(byPoints: Double(dx), Double(dy))
            }
            .onEnded { _ in lastDrag = .zero }
        let pinch = MagnifyGesture()
            .onChanged { value in
                let factor = value.magnification / lastMagnification
                lastMagnification = value.magnification
                globe.zoom(by: Double(factor))
            }
            .onEnded { _ in lastMagnification = 1 }
        return drag.simultaneously(with: pinch)
    }

    private var taps: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                var target = globe.pose
                if let p = globe.lonLat(at: value.location) { target.lon = p.x; target.lat = p.y }
                target.distance = 1 + (target.distance - 1) / 2
                globe.fly(to: target, duration: 0.45)
            }
            .exclusively(before: SpatialTapGesture(count: 1).onEnded { value in
                if let capital = capitalAt(value.location) {
                    model.select(capital: capital)
                } else {
                    model.select(countryName(at: value.location))
                }
            })
    }

    private func handleScroll(_ input: ScrollInput) -> Bool {
        guard hoverPoint != nil else { return false }
        if input.precise && !input.command {
            globe.rotate(byPoints: Double(input.dx), Double(input.dy))
        } else {
            globe.zoom(by: pow(input.precise ? 1.01 : 1.12, Double(input.dy)))
        }
        return true
    }

    private func handle(_ command: MapCommand) {
        switch command.kind {
        case .zoomIn:
            var p = globe.pose; p.distance = 1 + (p.distance - 1) / 1.6
            globe.fly(to: p, duration: 0.3)
        case .zoomOut:
            var p = globe.pose; p.distance = 1 + (p.distance - 1) * 1.6
            globe.fly(to: p, duration: 0.3)
        case .home:
            var p = globe.pose; p.lat = 12; p.distance = GlobeController.homeDistance
            globe.fly(to: p, duration: 0.7)
        case .flyTo(let name):
            centre(on: name, animated: true)
        }
    }

    private func centre(on name: String, animated: Bool) {
        guard let c = model.country(named: name)?.country else { return }
        // Zoom so the country takes up about a third of the screen.
        let angularSize = min(1.2, sqrt(c.area / .pi) * 1.3 + 0.02)
        let short = Double(min(globe.size.width, globe.size.height))
        let focal = (short / 2) / tan(GlobeController.fieldOfView / 2 * Geo.deg)
        let distance = 1 + angularSize * focal / max(1, short * 0.3)
        let target = GlobePose(lon: c.labelLonLat.x, lat: max(-85, min(85, c.labelLonLat.y)),
                               distance: min(distance, GlobeController.homeDistance))
        globe.fly(to: target, duration: animated ? 1.0 : 0)
    }

    private func capitalAt(_ screen: CGPoint) -> Capital? {
        CapitalPainter.hit(placedCapitals(snap: model.snapshot), at: screen)
    }

    private func countryName(at screen: CGPoint) -> String? {
        guard let p = globe.lonLat(at: screen) else { return nil }
        return model.standard?.countryAt(lonLat: p)?.name
    }
}
