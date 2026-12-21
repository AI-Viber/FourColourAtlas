import SwiftUI

/// Remembers how wide each country name is, so labels aren't measured every frame.
final class LabelCache {
    var widths: [String: CGFloat] = [:]
}

enum LabelPainter {
    /// Draws country names, largest countries first, skipping any that don't fit inside
    /// their country or would overlap a name already drawn. A name that would cover a
    /// capital's dot moves just above or below it instead.
    /// `place` returns the label's screen position and the width available for it.
    /// Returns the areas now taken, so capital names can avoid them.
    @discardableResult
    static func draw(in ctx: inout GraphicsContext, world: WorldData, theme: MapTheme, cache: LabelCache,
                     size: CGSize, avoid: [CGRect] = [],
                     place: (Country) -> (point: CGPoint, room: CGFloat)?) -> [CGRect] {
        var boxes: [CGRect] = avoid
        var items: [(GraphicsContext.ResolvedText, CGPoint)] = []
        let ink = theme.ink.color

        func text(_ name: String, _ fontSize: CGFloat) -> Text {
            Text(name).font(.system(size: fontSize, weight: .semibold)).foregroundColor(ink)
        }

        for i in world.labelOrder {
            let c = world.countries[i]
            guard let placed = place(c) else { continue }
            let p = placed.point, room = placed.room
            if room < 24 || p.x < -80 || p.x > size.width + 80 || p.y < -20 || p.y > size.height + 20 { continue }
            let fontSize: CGFloat = room > 320 ? 15 : (room > 150 ? 13 : 11.5)
            let key = "\(fontSize)|\(c.name)"
            var resolved: GraphicsContext.ResolvedText?
            let width: CGFloat
            if let w = cache.widths[key] {
                width = w
            } else {
                let r = ctx.resolve(text(c.name, fontSize))
                width = r.measure(in: CGSize(width: 2000, height: 200)).width
                cache.widths[key] = width
                resolved = r
            }
            if width > room * 0.95 { continue }
            for dy in [0, fontSize * 1.25, -fontSize * 1.25] {
                let q = CGPoint(x: p.x, y: p.y + dy)
                let box = CGRect(x: q.x - width / 2 - 4, y: q.y - fontSize * 0.75, width: width + 8, height: fontSize * 1.5)
                if boxes.contains(where: { $0.intersects(box) }) { continue }
                boxes.append(box)
                items.append((resolved ?? ctx.resolve(text(c.name, fontSize)), q))
                break
            }
            if items.count >= 240 { break }
        }

        drawWithHalo(in: &ctx, theme: theme) { layer in
            for (t, p) in items { layer.draw(t, at: p, anchor: .center) }
        }
        return boxes
    }

    /// Draws text with a soft halo that keeps it readable over borders.
    static func drawWithHalo(in ctx: inout GraphicsContext, theme: MapTheme, _ body: (inout GraphicsContext) -> Void) {
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: theme.halo, radius: 1.2))
            layer.addFilter(.shadow(color: theme.halo, radius: 1.2))
            body(&layer)
        }
    }
}

/// A capital as placed on screen for one frame.
struct PlacedCapital {
    let capital: Capital
    let point: CGPoint
    let radius: CGFloat
}

enum CapitalPainter {
    /// Dot size for a zoom level (1 = whole world): small when zoomed out, growing as you zoom in.
    static func radius(primary: Bool, zoom: CGFloat) -> CGFloat {
        let r = min(3.6, max(1.6, 1.6 + 0.8 * log2(max(1, zoom))))
        return primary ? r : r * 0.75
    }

    /// The space around each dot, which country names keep clear of.
    static func dotBoxes(_ placed: [PlacedCapital]) -> [CGRect] {
        placed.map { p in
            let r = p.radius + 1.5
            return CGRect(x: p.point.x - r, y: p.point.y - r, width: 2 * r, height: 2 * r)
        }
    }

    /// Draws the dots, and (when `names` is true) each capital's name beside its dot where there's room.
    static func draw(in ctx: inout GraphicsContext, placed: [PlacedCapital], selected: String?, theme: MapTheme,
                     names: Bool, taken: [CGRect]) {
        let ring = theme.border.color
        let fill = Color.white
        for p in placed {
            let r = p.radius
            let dot = Path(ellipseIn: CGRect(x: p.point.x - r, y: p.point.y - r, width: 2 * r, height: 2 * r))
            ctx.fill(dot, with: .color(fill))
            ctx.stroke(dot, with: .color(ring), lineWidth: max(0.8, r * 0.38))
            if p.capital.id == selected {
                let halo = Path(ellipseIn: CGRect(x: p.point.x - r - 3.5, y: p.point.y - r - 3.5, width: 2 * r + 7, height: 2 * r + 7))
                ctx.stroke(halo, with: .color(theme.accent.color), lineWidth: 2.4)
            }
        }
        guard names || selected != nil else { return }
        var boxes = taken
        var items: [(GraphicsContext.ResolvedText, CGPoint, UnitPoint)] = []
        // The selected capital gets its name first, then main capitals, then the rest.
        let order = placed.sorted { a, b in
            if (a.capital.id == selected) != (b.capital.id == selected) { return a.capital.id == selected }
            return a.capital.primary && !b.capital.primary
        }
        for p in order where names || p.capital.id == selected {
            let t = ctx.resolve(Text(p.capital.name)
                .font(.system(size: 11.5, weight: p.capital.id == selected ? .bold : .medium))
                .italic()
                .foregroundColor(theme.ink.color))
            let w = t.measure(in: CGSize(width: 1000, height: 100)).width
            let gap = p.radius + 4
            let right = CGRect(x: p.point.x + gap, y: p.point.y - 8, width: w + 2, height: 16)
            let left = CGRect(x: p.point.x - gap - w - 2, y: p.point.y - 8, width: w + 2, height: 16)
            if !boxes.contains(where: { $0.intersects(right) }) {
                boxes.append(right)
                items.append((t, CGPoint(x: right.minX, y: p.point.y), .leading))
            } else if !boxes.contains(where: { $0.intersects(left) }) {
                boxes.append(left)
                items.append((t, CGPoint(x: left.maxX, y: p.point.y), .trailing))
            }
        }
        LabelPainter.drawWithHalo(in: &ctx, theme: theme) { layer in
            for (t, point, anchor) in items { layer.draw(t, at: point, anchor: anchor) }
        }
    }

    /// The capital whose dot is under (or very near) a point on screen.
    static func hit(_ placed: [PlacedCapital], at point: CGPoint, within distance: CGFloat = 14) -> Capital? {
        var best: Capital?
        var bestDistance = distance * distance
        for p in placed {
            let dx = p.point.x - point.x, dy = p.point.y - point.y
            let d = dx * dx + dy * dy
            if d <= bestDistance { bestDistance = d; best = p.capital }
        }
        return best
    }
}

/// A scroll-wheel or trackpad-scroll event (Mac only).
struct ScrollInput {
    var dx: CGFloat
    var dy: CGFloat
    /// True for trackpads and Magic Mouse (smooth, pixel deltas); false for a clicky wheel.
    var precise: Bool
    var command: Bool
}

#if os(macOS)
import AppKit

private struct ScrollWheelModifier: ViewModifier {
    let handler: (ScrollInput) -> Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    let input = ScrollInput(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                            precise: event.hasPreciseScrollingDeltas,
                                            command: event.modifierFlags.contains(.command))
                    return handler(input) ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}
#endif

extension View {
    /// Calls `handler` for scroll-wheel events on the Mac; return true to consume the event.
    /// Does nothing on iPhone and iPad, where pinch and drag do the same jobs.
    @ViewBuilder
    func onScrollWheel(_ handler: @escaping (ScrollInput) -> Bool) -> some View {
        #if os(macOS)
        modifier(ScrollWheelModifier(handler: handler))
        #else
        self
        #endif
    }
}

/// Ease in and out, for camera flights.
func easeInOut(_ t: Double) -> Double {
    let t = min(1, max(0, t))
    return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
}

func easeOut(_ t: Double) -> Double {
    let t = min(1, max(0, t))
    return 1 - pow(1 - t, 3)
}
