import Core
import SwiftUI

/// A learned place: its name (editable) and how much of the owner's life it holds.
struct PlaceSheet: View {
    let place: Place
    @State private var name: String
    @State private var days: Int?   // different days visited, over your whole life
    @State private var time: TimeInterval?
    @State private var confirming = false
    @State private var deleted = false
    @State private var failed = false
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    init(place: Place) {
        self.place = place
        _name = State(initialValue: place.name ?? "")
    }

    private var firstVisit: Date? {   // visitDays are local day numbers
        place.visitDays.min().map { Date(timeIntervalSince1970: Double($0) * 86_400 - Double(TimeZone.current.secondsFromGMT())) }
    }

    var body: some View {
        NavigationStack {
            PaperList {
                Section { TextField("Name", text: $name, prompt: Text("Name this place"))
                    .accessibilityLabel("Place name")
                    .focused($typing)
                    .onSubmit(save) }
                Section {
                    InfoPair(InfoRow("Time spent", value: Duration.seconds(time ?? place.totalSeconds).formatted(.units(allowed: [.days, .hours], width: .wide))),
                             InfoRow("Days visited", value: days.map(String.init) ?? "…"))
                    InfoPair(InfoRow("First visit", value: firstVisit?.formatted(date: .abbreviated, time: .omitted) ?? "unknown"),
                             InfoRow("Last visit", value: place.lastVisit.formatted(date: .abbreviated, time: .omitted)))
                }
                Section { Button("Delete pin", role: .destructive) { confirming = true } }
            }
            .navigationTitle(place.name ?? "Place")
            .task {
                typing = place.name == nil && place.kept == true   // just made: ready for its name
                let id = place.id
                guard let diary = Recorder.shared.readDiary else { return }
                let visits = await Task.detached { ((try? diary.stayVisits()) ?? []).filter { $0.placeId == id } }.value
                days = Places.daysVisited(visits, placeId: id, calendar: .current)
                time = visits.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
            }
            .confirmationDialog("Delete this pin?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Delete pin", role: .destructive) {
                    Task { if await PlaceService.deletePin(place.id) { deleted = true; dismiss() } else { failed = true } }
                }
            } message: { Text("Its name goes too. Your lines and the time you spent here stay.") }
            .alert("The pin couldn't be deleted. Try again in a moment.", isPresented: $failed) { Button("OK") {} }
            .toolbar { Button("Done") { dismiss() }.accessibilityLabel("Save and close") }
            .onDisappear(perform: save)   // a swipe-down keeps the edit too
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        let new = name.trimmingCharacters(in: .whitespaces)
        guard !deleted, new != (place.name ?? "") else { return }
        do {
            try Recorder.shared.readDiary?.renamePlace(place.id, to: new.isEmpty ? nil : new)
            if let i = PlaceService.shared.places.firstIndex(where: { $0.id == place.id }) {   // the map reads this copy
                PlaceService.shared.places[i].name = new.isEmpty ? nil : new
            }
        } catch {
            Recorder.shared.log("rename", "failed")
        }
    }
}
