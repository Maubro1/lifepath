import Core
import SwiftUI

/// One day: a big map with the day as one bar under it. Slide along the bar and the dot goes where you were (owner, 29 Dec).
struct DayPage: View {
    let day: Date
    @State private var data: DayData?
    @State private var at = 12.0
    @State private var renaming: Place?
    @State private var confirmingDelete = false
    @State private var deleteFailed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("countCycling") private var countCycling = false

    var body: some View {
        Group {
            if textSize.isAccessibilitySize {   // the largest text needs more than a screen
                ScrollView { VStack(spacing: -Self.overlap) { map.frame(height: 420); panel } }.ignoresSafeArea(edges: .top)
            } else { VStack(spacing: -Self.overlap) { map.ignoresSafeArea(edges: .top); panel } }
        }
        .background(Color.page)
        .navigationTitle(Format.dayTitle(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(Format.dayTitle(day)).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                    .padding(.horizontal, 18).frame(minHeight: 44).glassEffect()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Show on the map", systemImage: "map") { AppNav.shared.showDay = day; AppNav.shared.tab = 0; dismiss() }
                    Button("Delete this day", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("More")
            }
        }
        .alert(DeletePeriodSheet.failed, isPresented: $deleteFailed) { Button("OK") {} }
        .confirmationDialog("Delete \(DeletePeriodSheet.label(day, day))?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { if await DeleteData.days(day, day) != nil { dismiss() } else { deleteFailed = true } } }
        } message: {
            Text("Everything recorded on this day goes: its lines, places you stayed, steps. This cannot be undone.")
        }
        .task { await load() }
        .sheet(item: $renaming, onDismiss: { Task { await load() } }) { PlaceSheet(place: $0) }
    }

    private static let overlap: CGFloat = 26   // the panel's round corners lie over the map

    @ViewBuilder private var map: some View {
        if let data { DayMap(data: data, at: at, below: Self.overlap) { at = $0 } } else { Color.inset.overlay { ProgressView() } }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let data {
                DayBar(data: data, at: $at) { stay in
                    Task { renaming = await PlaceService.pin(lat: stay.lat, lon: stay.lon, placeId: stay.placeId) }
                }
                let columns = textSize.isAccessibilitySize ? 1 : 3
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns), alignment: .leading, spacing: 12) {
                    fact(Format.distance(data.distance), "moved")
                    if let s = data.steps { fact(s.formatted(), "steps") }
                    fact("+\(data.streets)", data.streets == 1 ? "new street" : "new streets", accent: data.streets > 0)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .top)
        .background { UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous).fill(Color.page).ignoresSafeArea(edges: .bottom) }
    }

    private func fact(_ value: String, _ caption: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.display(22, relativeTo: .title2)).foregroundStyle(accent ? Color.satsuma : Color.ink).lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.caption).foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        let first = data == nil
        guard let d = await DayData.load(day, bike: countCycling, places: PlaceService.shared.places) else { return }
        if first {   // today opens at now, another day at its longest stay, away from where the day began if there is one
            let later = d.stays.filter { $0.hours.lowerBound > 0 }
            let long = (later.isEmpty ? d.stays : later).max { $0.hours.upperBound - $0.hours.lowerBound < $1.hours.upperBound - $1.hours.lowerBound }
            at = d.parts.end < 24 ? d.parts.end : long.map { ($0.hours.lowerBound + $0.hours.upperBound) / 2 } ?? 12
        }
        data = d
    }
}
