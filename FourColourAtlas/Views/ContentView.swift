import SwiftUI

struct ContentView: View {
    @StateObject private var model = MapModel()
    @Environment(\.colorScheme) private var colorScheme
    @State private var showSettings = false

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 600
            ZStack {
                model.theme.background.color.ignoresSafeArea()

                Group {
                    if model.mode == .flat {
                        FlatMapView(model: model)
                    } else {
                        GlobeView(model: model)
                    }
                }
                .ignoresSafeArea()

                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        SearchBox(model: model)
                            .frame(maxWidth: 380)
                        Spacer(minLength: 0)
                        settingsButton
                    }
                    Spacer(minLength: 0)
                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 10) {
                            if let name = model.selection {
                                CountryCard(model: model, name: name,
                                            maxHeight: max(160, geo.size.height * (compact ? 0.32 : 0.45)))
                                    .frame(maxWidth: compact ? .infinity : 360, alignment: .leading)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            LegendChip(model: model, compact: compact) { showSettings = true }
                        }
                        Spacer(minLength: 0)
                        ZoomControls(model: model)
                    }
                }
                .padding(12)
                .animation(.easeOut(duration: 0.2), value: model.selection)

                LoadingCard(model: model)
            }
        }
        .task { await model.start() }
        .onAppear { model.setDark(colorScheme == .dark) }
        .onChange(of: colorScheme) { _, scheme in model.setDark(scheme == .dark) }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 480)
        #endif
    }

    private var settingsButton: some View {
        Button {
            showSettings.toggle()
        } label: {
            Image(systemName: "paintpalette")
                .font(.title3)
                .frame(width: 46, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .help("Colours and settings")
        .accessibilityLabel("Colours and settings")
        .popover(isPresented: $showSettings, arrowEdge: .top) {
            SettingsView(model: model)
                .frame(minWidth: 320, idealWidth: 340, minHeight: 420)
                .presentationDetents([.medium, .large])
        }
    }
}

// MARK: - Search

struct SearchBox: View {
    @ObservedObject var model: MapModel
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let results = model.searchAll(query)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search countries and capitals", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .onSubmit { if let first = results.first { choose(first) } }
                    .onKeyPress(.escape) {
                        query = ""
                        focused = false
                        return .handled
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 14).padding(.trailing, 6)
            .frame(height: 46)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 2))
            .background(
                // ⌘F jumps to the search box.
                Button("Search") { focused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            )

            if !query.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if results.isEmpty {
                        Text("No country matches “\(query)”")
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                    ForEach(results) { hit in
                        Button { choose(hit) } label: {
                            HStack(spacing: 10) {
                                if hit.kind == .capital {
                                    Image(systemName: "smallcircle.filled.circle")
                                        .font(.caption)
                                        .frame(width: 14)
                                } else {
                                    Swatch(color: model.fillColour(hit.country))
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(hit.title).foregroundStyle(.primary)
                                    if let sub = hit.subtitle {
                                        Text(sub).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func choose(_ hit: SearchHit) {
        query = ""
        focused = false
        if hit.kind == .capital, let capital = model.places.capital(id: hit.key) {
            model.select(capital: capital, fly: true)
        } else {
            model.select(hit.key, fly: true)
        }
    }
}

// MARK: - Country card

struct CountryCard: View {
    @ObservedObject var model: MapModel
    let name: String
    var maxHeight: CGFloat = 420

    var body: some View {
        let info = model.details(for: name)
        let capitals = model.places.capitals(of: name)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Swatch(color: model.fillColour(name), size: 20)
                    .padding(.top, 5)
                Text(info.title)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { model.select(nil) } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }
            Text(info.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !capitals.isEmpty {
                Picker("Show", selection: $model.cardTab) {
                    Text("Country").tag(CardTab.country)
                    Text(capitals.count > 1 ? "Capitals" : "Capital").tag(CardTab.capital)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            ViewThatFits(in: .vertical) {
                details(info, capitals)
                ScrollView { details(info, capitals) }
            }
            .frame(maxHeight: maxHeight)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func details(_ info: CountryDetails, _ capitals: [Capital]) -> some View {
        if model.cardTab == .capital, !capitals.isEmpty {
            capitalDetails(capitals)
        } else {
            countryDetails(info, capitals)
        }
    }

    private func countryDetails(_ info: CountryDetails, _ capitals: [Capital]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !capitals.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(capitals.count > 1 ? "Capitals" : "Capital")
                        .font(.subheadline.weight(.semibold))
                    FlowLayout(spacing: 6) {
                        ForEach(capitals) { c in
                            Button { model.select(capital: c) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "smallcircle.filled.circle").font(.caption)
                                    Text(c.name)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(.quaternary))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if let title = model.wikiTitle(forCountry: name) {
                WikiSummaryView(title: title)
            }
            if !info.neighbourHeading.isEmpty {
                Text(info.neighbourHeading)
                    .font(.subheadline.weight(.semibold))
            }
            if !info.neighbours.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(info.neighbours, id: \.self) { n in
                        Button { model.select(n, fly: true) } label: {
                            HStack(spacing: 6) {
                                Swatch(color: model.fillColour(n))
                                Text(MapModel.displayName(n))
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(.quaternary))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func capitalDetails(_ capitals: [Capital]) -> some View {
        let current = model.selectedCapital.flatMap { id in capitals.first { $0.id == id } } ?? capitals[0]
        return VStack(alignment: .leading, spacing: 10) {
            if capitals.count > 1 {
                FlowLayout(spacing: 6) {
                    ForEach(capitals) { c in
                        Button { model.select(capital: c) } label: {
                            Text(c.name)
                                .font(.subheadline.weight(c == current ? .semibold : .regular))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(c == current ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(HierarchicalShapeStyle.quaternary)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(current.name).font(.headline)
                Text(current.role ?? "Capital of \(MapModel.displayName(current.country))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let title = current.wiki {
                WikiSummaryView(title: title)
            }
        }
    }
}

/// The opening of a Wikipedia article: saved copy straight away, fresh copy when online.
struct WikiSummaryView: View {
    let title: String
    @State private var summary: WikiSummary?
    @State private var image: PlatformImage?
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = summary {
                HStack(alignment: .top, spacing: 10) {
                    if let image {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 76, maxHeight: 64, alignment: .topLeading)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.1), lineWidth: 1))
                    }
                    if let d = s.description, !d.isEmpty {
                        Text(d.prefix(1).uppercased() + d.dropFirst())
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(s.extract)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    if let url = s.pageURL {
                        Link(destination: url) {
                            Label("Read more on Wikipedia", systemImage: "arrow.up.right.square")
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    Spacer(minLength: 0)
                    Text("Wikipedia, CC BY-SA 4.0")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Getting the summary from Wikipedia…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: title) { await load() }
    }

    private func load() async {
        let store = WikipediaStore.shared
        summary = store.cached(title)
        image = summary.flatMap { store.cachedImage(for: $0) }.flatMap { PlatformImage(data: $0) }
        problem = nil
        loading = summary == nil
        do {
            let fresh = try await store.summary(title)
            summary = fresh
            loading = false
            if image == nil, let data = await store.image(for: fresh) { image = PlatformImage(data: data) }
        } catch {
            loading = false
            if summary == nil {
                problem = (error as? WikiError) == .notFound
                    ? "Wikipedia has no summary for this place."
                    : "This summary isn’t saved on this device yet. It will appear when you’re next online."
            }
        }
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

// MARK: - Small pieces

struct Swatch: View {
    let color: Color
    var size: CGFloat = 14

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28)
            .fill(color)
            .frame(width: size, height: size)
            .overlay(RoundedRectangle(cornerRadius: size * 0.28).strokeBorder(.black.opacity(0.22), lineWidth: 1))
    }
}

struct LegendChip: View {
    @ObservedObject var model: MapModel
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("Four-Colour Atlas").font(.subheadline.weight(.bold))
                HStack(spacing: 3) {
                    ForEach(0..<model.colourCount, id: \.self) { i in Swatch(color: model.fillColour(at: i)) }
                }
                if !compact && model.countryCount > 0 {
                    Text("\(model.countryCount) countries and territories · no two neighbours share a colour")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ZoomControls: View {
    @ObservedObject var model: MapModel

    var body: some View {
        VStack(spacing: 0) {
            control("plus", "Zoom in") { model.send(.zoomIn) }
                .keyboardShortcut("=", modifiers: .command)
            control("minus", "Zoom out") { model.send(.zoomOut) }
                .keyboardShortcut("-", modifiers: .command)
            Divider().frame(width: 28).padding(.vertical, 2)
            control("arrow.up.left.and.arrow.down.right", "Show the whole world") { model.send(.home) }
                .keyboardShortcut("0", modifiers: .command)
            control(model.showCapitals ? "mappin.and.ellipse" : "mappin.slash",
                    model.showCapitals ? "Hide capital cities" : "Show capital cities") {
                model.showCapitals.toggle()
            }
            .foregroundStyle(model.showCapitals ? Color.accentColor : Color.secondary)
            .keyboardShortcut("k", modifiers: .command)
            control(model.mode == .flat ? "globe" : "map",
                    model.mode == .flat ? "Switch to globe" : "Switch to flat map") {
                model.mode = model.mode == .flat ? .globe : .flat
            }
            .keyboardShortcut("g", modifiers: .command)
        }
        .padding(2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 46, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct LoadingCard: View {
    @ObservedObject var model: MapModel

    var body: some View {
        switch model.state {
        case .ready:
            EmptyView()
        case .loading(let message):
            VStack(spacing: 12) {
                ProgressView()
                Text(message).font(.headline)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.title)
                Text("The map couldn’t be opened").font(.headline)
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try again") { Task { await model.retry() } }
                    .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

/// Lays out views left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
