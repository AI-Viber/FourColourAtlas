import SwiftUI

/// Where the flat map is: screen = map units × k + (tx, ty).
struct FlatCamera: Equatable {
    var k: CGFloat
    var tx: CGFloat
    var ty: CGFloat

    func mapPoint(_ screen: CGPoint) -> CGPoint {
        CGPoint(x: (screen.x - tx) / k, y: (screen.y - ty) / k)
    }

    /// Blends two cameras by moving the view's centre and zooming smoothly (in log scale).
    static func blend(_ a: FlatCamera, _ b: FlatCamera, _ t: CGFloat, size: CGSize) -> FlatCamera {
        let w = size.width / 2, h = size.height / 2
        let ax = (w - a.tx) / a.k, ay = (h - a.ty) / a.k
        let bx = (w - b.tx) / b.k, by = (h - b.ty) / b.k
        let k = exp(log(a.k) + (log(b.k) - log(a.k)) * t)
        let cx = ax + (bx - ax) * t, cy = ay + (by - ay) * t
        return FlatCamera(k: k, tx: w - cx * k, ty: h - cy * k)
    }
}

private struct Flight {
    let from: FlatCamera
    let to: FlatCamera
    let start: Date
    let duration: Double
    let size: CGSize
    let gentle: Bool
    let id = UUID()
}

/// The flat (Equal Earth) map: pinch or scroll to zoom, drag to pan, tap a country to select it.
struct FlatMapView: View {
    @ObservedObject var model: MapModel

    @State private var cam = FlatCamera(k: 1, tx: 0, ty: 0)
    @State private var viewSize: CGSize = .zero
    @State private var touched = false
    @State private var flight: Flight?
    @State private var lastDrag: CGSize = .zero
    @State private var lastMagnification: CGFloat = 1
    @State private var hoverPoint: CGPoint?
    @State private var hoverName: String?
    @State private var hoverCapital: Capital?
    @State private var labels = LabelCache()

    private let mapW = CGFloat(EqualEarth.width), mapH = CGFloat(EqualEarth.height)

    var body: some View {
        GeometryReader { geo in
            let snap = model.snapshot
            TimelineView(.animation(minimumInterval: nil, paused: flight == nil)) { timeline in
                let c = camera(at: timeline.date)
                Canvas { ctx, size in
                    render(&ctx, size: size, cam: c, snap: snap)
                }
            }
            .overlay(alignment: .topLeading) { tooltip }
            .contentShape(Rectangle())
            .gesture(panAndZoom)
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
                viewSize = geo.size
                cam = fitCamera()
                if let s = model.selection { flyTo(s, animated: false) }
            }
            .onChange(of: geo.size) { _, newSize in resize(to: newSize) }
            .onChange(of: model.command) { _, command in
                if let command { handle(command) }
            }
        }
    }

    // MARK: Drawing

    private func render(_ ctx: inout GraphicsContext, size: CGSize, cam: FlatCamera, snap: RenderSnapshot) {
        let theme = snap.theme
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.background.color))

        var map = ctx
        map.translateBy(x: cam.tx, y: cam.ty)
        map.scaleBy(x: cam.k, y: cam.k)
        // Everything on the map stays inside the map's outline (shapes crossing 180° poke past it).
        map.clip(to: EqualEarth.outline)
        map.fill(EqualEarth.outline, with: .color(theme.sea.color))
        if snap.showGrid {
            map.stroke(EqualEarth.graticule, with: .color(theme.grid), lineWidth: 0.8 / cam.k)
        }

        let k0 = baseScale(size)
        let zoom = max(1, cam.k / k0)
        guard let world = snap.world(zoom: zoom) else { return }
        let visible = CGRect(x: -cam.tx / cam.k, y: -cam.ty / cam.k, width: size.width / cam.k, height: size.height / cam.k)

        for c in world.countries where c.bounds.intersects(visible) {
            map.fill(c.path, with: .color(snap.fill(c.name)), style: FillStyle(eoFill: true))
        }
        if let h = hoverName, let c = world.country(named: h) {
            map.fill(c.path, with: .color(theme.hover), style: FillStyle(eoFill: true))
        }

        var coast = Path()
        for line in world.coast where line.bounds.intersects(visible) { coast.addPath(line.path) }
        map.stroke(coast, with: .color(theme.coast.color),
                   style: StrokeStyle(lineWidth: min(1.5, 0.7 + 0.18 * log2(zoom)) / cam.k, lineCap: .round, lineJoin: .round))

        var borders = Path()
        for line in world.interior where line.bounds.intersects(visible) { borders.addPath(line.path) }
        map.stroke(borders, with: .color(theme.border.color),
                   style: StrokeStyle(lineWidth: min(2.4, 0.95 + 0.32 * log2(zoom)) / cam.k, lineCap: .round, lineJoin: .round))

        if let s = snap.selection, let c = world.country(named: s) ?? snap.standard?.country(named: s) {
            map.stroke(c.path, with: .color(theme.accent.color),
                       style: StrokeStyle(lineWidth: 3 / cam.k, lineCap: .round, lineJoin: .round))
        }

        let placed = placedCapitals(cam: cam, size: size, snap: snap)
        var taken = CapitalPainter.dotBoxes(placed)
        if snap.showLabels {
            taken = LabelPainter.draw(in: &ctx, world: world, theme: theme, cache: labels, size: size, avoid: taken) { c in
                (CGPoint(x: c.labelPoint.x * cam.k + cam.tx, y: c.labelPoint.y * cam.k + cam.ty), CGFloat(c.labelWidth) * cam.k)
            }
        }
        CapitalPainter.draw(in: &ctx, placed: placed, selected: snap.selectedCapital, theme: theme,
                            names: snap.showLabels && zoom >= 2.6, taken: taken)
    }

    /// Capitals on screen: main capitals always, second seats of government once zoomed in a little.
    private func placedCapitals(cam: FlatCamera, size: CGSize, snap: RenderSnapshot) -> [PlacedCapital] {
        guard snap.showCapitals else { return [] }
        let zoom = cam.k / baseScale(size)
        var out: [PlacedCapital] = []
        for c in snap.capitals where c.primary || zoom >= 2 || c.id == snap.selectedCapital {
            let p = CGPoint(x: c.mapPoint.x * cam.k + cam.tx, y: c.mapPoint.y * cam.k + cam.ty)
            if p.x > -10, p.x < size.width + 10, p.y > -10, p.y < size.height + 10 {
                out.append(PlacedCapital(capital: c, point: p,
                                         radius: CapitalPainter.radius(primary: c.primary, zoom: zoom)))
            }
        }
        return out
    }

    @ViewBuilder private var tooltip: some View {
        if let p = hoverPoint, let text = tooltipText {
            Text(text)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .fixedSize()
                .offset(x: p.x + 16, y: p.y + 16)
                .allowsHitTesting(false)
        }
    }

    private var tooltipText: String? {
        if let c = hoverCapital { return "\(c.name) · \(MapModel.displayName(c.country))" }
        return hoverName.map(MapModel.displayName)
    }

    // MARK: Camera

    private func baseScale(_ size: CGSize) -> CGFloat {
        min(size.width / mapW, size.height / mapH) * 0.94
    }

    private var minScale: CGFloat { baseScale(viewSize) * 0.85 }
    private var maxScale: CGFloat { baseScale(viewSize) * 260 }

    private func fitCamera() -> FlatCamera {
        let k0 = baseScale(viewSize)
        // On tall screens, start a little closer in so the map isn't a thin strip.
        let k = min(k0 * 1.3, max(k0, viewSize.height * 0.5 / mapH))
        return FlatCamera(k: k, tx: (viewSize.width - mapW * k) / 2, ty: (viewSize.height - mapH * k) / 2)
    }

    private func clamped(_ c: FlatCamera) -> FlatCamera {
        var c = c
        c.k = min(max(c.k, minScale), maxScale)
        let w = viewSize.width / 2, h = viewSize.height / 2
        let cx = min(max((w - c.tx) / c.k, -0.05 * mapW), 1.05 * mapW)
        let cy = min(max((h - c.ty) / c.k, -0.05 * mapH), 1.05 * mapH)
        c.tx = w - cx * c.k
        c.ty = h - cy * c.k
        return c
    }

    private func camera(at date: Date) -> FlatCamera {
        guard let f = flight else { return cam }
        let t = date.timeIntervalSince(f.start) / f.duration
        let e = f.gentle ? easeOut(t) : easeInOut(t)
        return FlatCamera.blend(f.from, f.to, CGFloat(e), size: f.size)
    }

    private func stopFlight() {
        if flight != nil {
            cam = camera(at: Date())
            flight = nil
        }
    }

    private func fly(to target: FlatCamera, duration: Double = 0.9, gentle: Bool = false) {
        let from = camera(at: Date())
        let to = clamped(target)
        guard duration > 0 else { flight = nil; cam = to; return }
        let f = Flight(from: from, to: to, start: Date(), duration: duration, size: viewSize, gentle: gentle)
        flight = f
        cam = to
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) {
            if flight?.id == f.id { flight = nil }
        }
    }

    private func zoom(by factor: CGFloat, at p: CGPoint) {
        let k = min(max(cam.k * factor, minScale), maxScale)
        let f = k / cam.k
        cam = clamped(FlatCamera(k: k, tx: p.x - (p.x - cam.tx) * f, ty: p.y - (p.y - cam.ty) * f))
    }

    private func zoomAnimated(by factor: CGFloat, at p: CGPoint) {
        let c = camera(at: Date())
        let k = min(max(c.k * factor, minScale), maxScale)
        let f = k / c.k
        fly(to: FlatCamera(k: k, tx: p.x - (p.x - c.tx) * f, ty: p.y - (p.y - c.ty) * f), duration: 0.3)
    }

    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        stopFlight()
        let old = viewSize
        viewSize = size
        if !touched || old.width <= 0 {
            cam = fitCamera()
        } else {
            // Keep the same place in the middle of the screen.
            let cx = (old.width / 2 - cam.tx) / cam.k, cy = (old.height / 2 - cam.ty) / cam.k
            cam = clamped(FlatCamera(k: cam.k, tx: size.width / 2 - cx * cam.k, ty: size.height / 2 - cy * cam.k))
        }
    }

    private func handle(_ command: MapCommand) {
        let centre = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        switch command.kind {
        case .zoomIn: touched = true; zoomAnimated(by: 1.6, at: centre)
        case .zoomOut: touched = true; zoomAnimated(by: 1 / 1.6, at: centre)
        case .home: touched = false; fly(to: fitCamera(), duration: 0.7)
        case .flyTo(let name): touched = true; flyTo(name, animated: true)
        }
    }

    private func flyTo(_ name: String, animated: Bool) {
        guard let c = model.country(named: name)?.country else { return }
        var b = c.bounds
        if b.width > mapW * 0.35 { b = c.largestBounds }
        // Leave room for the country card.
        let compact = viewSize.width <= 600
        let cardHeight: CGFloat = compact ? 300 : 0
        let cardWidth: CGFloat = !compact && viewSize.width > 800 ? 370 : 0
        let availableW = viewSize.width - cardWidth
        let availableH = max(120, viewSize.height - cardHeight)
        let k0 = baseScale(viewSize)
        let fit = min(availableW / max(b.width, 0.4), availableH / max(b.height, 0.4)) * 0.62
        let k = min(max(fit, k0), k0 * 120)
        let target = FlatCamera(k: k, tx: cardWidth + availableW / 2 - b.midX * k, ty: availableH / 2 - b.midY * k)
        fly(to: target, duration: animated ? 0.9 : 0)
    }

    // MARK: Input

    private var panAndZoom: some Gesture {
        let drag = DragGesture(minimumDistance: 2)
            .onChanged { value in
                stopFlight()
                touched = true
                let dx = value.translation.width - lastDrag.width
                let dy = value.translation.height - lastDrag.height
                lastDrag = value.translation
                cam = clamped(FlatCamera(k: cam.k, tx: cam.tx + dx, ty: cam.ty + dy))
            }
            .onEnded { value in
                lastDrag = .zero
                // Let a flick carry on for a moment.
                let dx = (value.predictedEndTranslation.width - value.translation.width) * 0.5
                let dy = (value.predictedEndTranslation.height - value.translation.height) * 0.5
                if hypot(dx, dy) > 30 {
                    fly(to: FlatCamera(k: cam.k, tx: cam.tx + dx, ty: cam.ty + dy), duration: 0.5, gentle: true)
                }
            }
        let pinch = MagnifyGesture()
            .onChanged { value in
                stopFlight()
                touched = true
                let factor = value.magnification / lastMagnification
                lastMagnification = value.magnification
                zoom(by: factor, at: value.startLocation)
            }
            .onEnded { _ in lastMagnification = 1 }
        return drag.simultaneously(with: pinch)
    }

    private var taps: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                touched = true
                zoomAnimated(by: 2, at: value.location)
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
        guard let p = hoverPoint else { return false }
        stopFlight()
        touched = true
        if input.precise && !input.command {
            cam = clamped(FlatCamera(k: cam.k, tx: cam.tx + input.dx, ty: cam.ty + input.dy))
        } else {
            let step: CGFloat = input.precise ? 1.01 : 1.12
            zoom(by: pow(step, input.dy), at: p)
        }
        return true
    }

    private func capitalAt(_ screen: CGPoint) -> Capital? {
        CapitalPainter.hit(placedCapitals(cam: camera(at: Date()), size: viewSize, snap: model.snapshot), at: screen)
    }

    private func countryName(at screen: CGPoint) -> String? {
        let c = camera(at: Date())
        let snap = model.snapshot
        guard let world = snap.world(zoom: c.k / baseScale(viewSize)) else { return nil }
        return world.countryAt(mapPoint: c.mapPoint(screen))?.name
    }
}
