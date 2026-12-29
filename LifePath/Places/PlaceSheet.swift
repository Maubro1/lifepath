import Core
import MapKit
import SwiftUI

/// A learned place on its map: its name, which appears under the pin while you type, and how much of your life it holds.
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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let pin = place.pin { map(CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon)) }
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 6) {
                        TextField("Name", text: $name, prompt: Text("Name this place"))
                            .font(.display(26, relativeTo: .title)).foregroundStyle(Color.ink)
                            .submitLabel(.done).autocorrectionDisabled()
                            .accessibilityLabel("Place name")
                            .focused($typing)
                            .onSubmit { dismiss() }
                        Rectangle().fill(typing ? Color.satsuma : Color.inset).frame(height: 2)
                    }
                    FactGrid(facts: [("Time spent", Duration.seconds(time ?? place.totalSeconds).formatted(.units(allowed: [.days, .hours], width: .wide))),
                                     ("Days visited", days.map(String.init) ?? "…"),
                                     ("First visit", firstVisit?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"),
                                     ("Last visit", place.lastVisit.formatted(date: .abbreviated, time: .omitted))])
                    Button("Delete pin", role: .destructive) { confirming = true }.frame(minHeight: 44)
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.page)
        .overlay(alignment: .topTrailing) {
            Button("Done") { dismiss() }.font(.headline).buttonStyle(.glass).controlSize(.large).padding(14).accessibilityLabel("Save and close")
        }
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
        .onDisappear(perform: save)   // a swipe-down keeps the edit too
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func map(_ at: CLLocationCoordinate2D) -> some View {
        Map(initialPosition: .region(MKCoordinateRegion(center: at, latitudinalMeters: 700, longitudinalMeters: 700)), interactionModes: [.pan, .zoom]) {
            Annotation(name.trimmingCharacters(in: .whitespaces), coordinate: at) { PinDot(colour: name.trimmingCharacters(in: .whitespaces).isEmpty ? .muted : .satsuma) }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .frame(height: 260)
        .accessibilityLabel("Map of this place")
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

/// A place on a small map: a coloured dot with a white edge.
struct PinDot: View {
    let colour: Color
    var body: some View {
        Circle().fill(colour).stroke(.white, lineWidth: 3).frame(width: 20, height: 20).shadow(color: .black.opacity(0.28), radius: 4, y: 1)
            .animation(.snappy, value: colour)
    }
}
