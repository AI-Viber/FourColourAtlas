import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: MapModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Palette") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(Palette.all) { palette in
                            paletteButton(palette)
                        }
                    }
                }

                section("Number of colours") {
                    Picker("Number of colours", selection: $model.colourCount) {
                        Text("4").tag(4)
                        Text("5").tag(5)
                        Text("6").tag(6)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                section("Show") {
                    Toggle("Country names", isOn: $model.showLabels)
                    Toggle("Capital cities", isOn: $model.showCapitals)
                    Toggle("Latitude and longitude lines", isOn: $model.showGrid)
                }

                section("Wikipedia summaries") {
                    Toggle("Save for offline use", isOn: $model.saveSummariesOffline)
                    Text(wikiStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if model.wikiSaving {
                        ProgressView(value: Double(model.wikiSaved), total: Double(max(1, model.wikiTotal)))
                    } else if model.wikiSaved < model.wikiTotal {
                        Button("Save all now") { model.saveSummaries(force: true) }
                    }
                    Text("Tap a country or a capital’s dot to read the opening of its Wikipedia article. Summaries are kept on this device; with saving turned on, all \(model.wikiTotal) are downloaded in the background (well under 1 MB) and refreshed every few months. Pictures are saved when you first see them.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                section("Map data") {
                    Text("world-atlas \(model.dataInfo.version), \(model.dataInfo.source)")
                    Text(lastCheckedText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button(model.checking ? "Checking…" : "Check for updates") {
                            Task { await model.checkForUpdates(userInitiated: true) }
                        }
                        .disabled(model.checking)
                        if model.checking { ProgressView().controlSize(.small) }
                    }
                    if let status = model.updateStatus {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text("The map works offline. About once a week, when you’re online, it checks whether newer boundaries have been published and downloads them only if they have.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Boundaries and capitals from Natural Earth (public domain) via the world-atlas package, with territory capitals from Wikidata. Disputed areas are drawn as Natural Earth shows them. Areas are approximate, measured from the outlines.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
        }
    }

    private var wikiStatus: String {
        if model.wikiTotal == 0 { return "" }
        if model.wikiSaving { return "Saving… \(model.wikiSaved) of \(model.wikiTotal)" }
        if model.wikiSaved >= model.wikiTotal { return "All \(model.wikiTotal) summaries are saved on this device." }
        return "\(model.wikiSaved) of \(model.wikiTotal) summaries saved on this device."
    }

    private var lastCheckedText: String {
        guard let date = model.dataInfo.lastChecked else { return "Not checked for updates yet" }
        return "Last checked \(date.formatted(.relative(presentation: .named)))"
    }

    private func paletteButton(_ palette: Palette) -> some View {
        let selected = palette.id == model.paletteID
        return Button {
            model.paletteID = palette.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(0..<model.colourCount, id: \.self) { i in
                        Swatch(color: palette.colours[i].color)
                    }
                }
                Text(palette.name).font(.subheadline)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}
