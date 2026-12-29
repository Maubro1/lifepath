import Core
import SwiftUI

/// The map's less frequent options: the map style, how your lines are coloured, and the names.
struct LayersSheet: View {
    @Binding var colour: LineColour
    @Binding var satellite: Bool
    @Binding var labels: MapLabels
    @Binding var period: TimeFilter
    @Binding var showSlow: Bool
    @Binding var showFast: Bool
    @Binding var whiteSpots: Bool
    var chooseDates: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Map") {
                    Picker("Map style", selection: $satellite) {
                        Text("Standard").tag(false)
                        Text("Satellite").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .withoutCard()
                }
                Group {
                Section {
                    Picker("Show date", selection: $period) {
                        ForEach(TimeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if period == .custom { Button("Choose dates", action: chooseDates) }
                    Picker("Colour", selection: $colour) {
                        ForEach(LineColour.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    legend
                    // Always shown: the choice holds for lines, Fog and Heat alike. Switching off the last side switches the other on,
                    // so the map never goes blank and no toggle looks greyed out.
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top speed in km/h").accessibilityHidden(true)   // the switches say it
                        ViewThatFits(in: .horizontal) {   // below each other only when large text needs it
                            HStack(spacing: 24) { speeds }
                            VStack(spacing: 10) { speeds }
                        }
                    }
                } footer: {
                    Text("Also for Fog and Heat. Heat is warmest where you go most and stay longest.")
                }
                Section {
                    Toggle("White spots", isOn: $whiteSpots)
                } footer: {
                    Text("Bits near your places you went all the way around, but never into.")
                }
                Section("Names on the map") {
                    Picker("Labels", selection: $labels) {
                        ForEach(MapLabels.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .listRowSeparator(.hidden, edges: .bottom)
                    LabelsDrawing(labels: labels, satellite: satellite)
                }
                }
                .listRowBackground(Color.card)   // paper cards, as everywhere in LifePath
            }
            .scrollContentBackground(.hidden)
            .closeToTitle()
            .background(Color.page)
            .navigationTitle("Layers")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents(DemoData.argument("-layers") == "2" ? [.large] : [.medium, .large])   // 2: the whole panel in a screenshot
    }

    @ViewBuilder private var speeds: some View {
        speed("Under 40", "figure.walk", "Trips with a top speed under 40 kilometres per hour", Binding(get: { showSlow }, set: { showSlow = $0; if !$0 { showFast = true } }))
        speed("Over 40", "tram.fill", "Trips with a top speed of 40 kilometres per hour or more", Binding(get: { showFast }, set: { showFast = $0; if !$0 { showSlow = true } }))
    }

    private func speed(_ title: String, _ symbol: String, _ spoken: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(Color.muted).frame(width: 18)
                Text(title).font(.subheadline).lineLimit(1).fixedSize()
            }
        }
        .accessibilityLabel(spoken)
    }

    @ViewBuilder private var legend: some View {
        if colour == .date {
            HStack(spacing: 10) {   // the whole age range as one bar, sampled from the same ramp the lines use
                Text("Oldest").font(.footnote).foregroundStyle(Color.ink)
                LinearGradient(colors: stride(from: 0.0, through: 1, by: 0.125).map { f in
                    let r = Palette.dateRamp(1 - f); return Color(UIColor(Hex(light: r.light, dark: r.dark)))
                }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 12)
                .clipShape(.capsule)
                Text("Newest").font(.footnote).foregroundStyle(Color.ink)
            }
            .frame(minHeight: 32)
        }
        if colour == .speed {
            HStack {   // the unit once, so four swatches fit a phone's width
                ForEach([5.0, 25, 80, 160], id: \.self) { k in swatch(ramp(k), k == 160 ? "160+" : "\(Int(k))") }
                Text("km/h").font(.footnote).foregroundStyle(Color.muted)
            }
        }
    }

    private func ramp(_ kmh: Double) -> Hex { let r = Palette.speedRamp(kmh); return Hex(light: r.light, dark: r.dark) }

    private func swatch(_ h: Hex, _ label: String) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color(UIColor(h))).frame(width: 12, height: 12)
            Text(label).font(.footnote).foregroundStyle(Color.ink)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 32)
        .background(Color.inset, in: .rect(cornerRadius: 12, style: .continuous))
    }
}
