import Core
import Diary
import SwiftUI

enum ExportService {
    /// Streams the trips from `from` to `to` into a file in the temporary folder, a month at a time.
    /// Nil (and no file) when no trip was written; on a throw or cancel the file is deleted.
    static func write(_ diary: Diary, _ f: ExportFormat, from: Date, to: Date, progress: @escaping @Sendable (Int) -> Void) throws -> URL? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        let name = from == .distantPast ? "LifePath-tracks-\(day.string(from: Date()))"
            : "LifePath-tracks-\(day.string(from: from))-to-\(day.string(from: to.addingTimeInterval(-1)))"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).\(f.rawValue)")
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        var written = 0
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            func put(_ s: String) throws { try handle.write(contentsOf: Data(s.utf8)) }
            func putTrips(_ trips: [Trip]) throws {
                for trip in trips {
                    let s = Export.trip(trip, f, first: written == 0)
                    if !s.isEmpty { try put(s); written += 1 }
                }
            }
            try put(Export.head(f))
            let month: TimeInterval = 30 * 86_400
            var after = from.addingTimeInterval(-0.001), carry: [FilteredPoint] = []   // reads are `t > after`
            // The cleaned lines the map draws, up to where cleaning has reached (owner, 30 Nov: export the clean points), a month at a
            // time; trips not cleaned yet follow as recorded, resuming where the cleaned ones end, exactly like the map (MapLoader).
            if let until = try diary.tripLinesUntil(), let since = try diary.tripLinesSince(), until > from {
                let stop = min(until, to)
                var m = max(from, since), lastEnd = after, firstChunk = true
                while m < stop {
                    try Task.checkCancellation()
                    let next = min(stop, m.addingTimeInterval(month))
                    // a line overlapping two months is read twice: written with the month it starts in (the first takes overlaps)
                    for l in try diary.tripLines(from: m, to: next) where firstChunk || l.start >= m {
                        let s = Export.line(l, f, first: written == 0)
                        if !s.isEmpty { try put(s); written += 1 }
                        lastEnd = max(lastEnd, l.end)
                    }
                    progress(written)
                    m = next; firstChunk = false
                }
                after = max(after, stop, lastEnd).addingTimeInterval(-0.001)   // from the last cleaned point itself, so the lines join
            }
            // The loop of SmoothingService.run: a month at a time (empty stretches skipped), the open trip carried across edges.
            while let first = try diary.points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: after, to: to, limit: 1).first {
                try Task.checkCancellation()
                let chunk = try diary.points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: after, to: min(to, first.t.addingTimeInterval(month)), limit: Int.max)
                try putTrips(Trips.split(chunk: chunk, carry: &carry))
                after = chunk[chunk.count - 1].t
                progress(written)
            }
            try putTrips(Trips.split(carry))
            try put(Export.tail(f))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        if written == 0 { try? FileManager.default.removeItem(at: url); return nil }
        return url
    }
}

/// Trips as GPX, GeoJSON or KML for all history or a period, handed to the system file mover.
struct ExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormat") private var format = ExportFormat.gpx   // remembered, like every choice in LifePath
    @AppStorage("exportAllHistory") private var allHistory = true
    @State private var from = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var to = Date()
    @State private var task: Task<Void, Never>?
    @State private var trips = 0
    @State private var file: URL?
    @State private var moving = false
    @State private var message: String?
    @State private var firstDay = Date.distantPast   // the first recorded day: nothing to export before it

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Format", selection: $format) {
                        ForEach(ExportFormat.allCases, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .withoutCard()
                } footer: { Text(Self.use(format)) }
                Group { Section {
                    Toggle("All history", isOn: $allHistory)
                    if !allHistory {
                        DatePicker("From", selection: $from, in: firstDay...Date(), displayedComponents: .date)
                        DatePicker("To", selection: $to, in: min(max(firstDay, from), Date())...Date(), displayedComponents: .date)
                    }
                } footer: {
                    Text("Your trips as the map draws them, with start and end times. The newest may still be as recorded. Places you stayed are not included; a backup keeps those.")
                }
                    if task != nil || message != nil {
                        Section {
                            if task != nil { ProgressView("Saving your trips… \(trips.formatted()) done") }
                            if let message { Text(message) }
                        }
                    }
                }
                .listRowBackground(Color.card)
                Section {
                    Button("Export") { start() }
                        .buttonStyle(PillButton(main: true))
                        .disabled(task != nil)
                        .accessibilityHint("Writes the trips to a file and asks where to save it")
                        .withoutCard()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.page)
            .task {
                let first = Recorder.shared.readDiary.flatMap { try? $0.firstPointTime() } ?? Date()
                firstDay = Calendar.current.startOfDay(for: min(first, Date()))
            }
            .navigationTitle("Export your trips")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .fileMover(isPresented: $moving, file: file) { result in
                if case .failure = result, let file { try? FileManager.default.removeItem(at: file) }   // cancelled: no copy left in tmp
            }
        }
        .onDisappear { task?.cancel() }
    }

    private static func label(_ f: ExportFormat) -> String {
        switch f {
        case .gpx: "GPX"
        case .geojson: "GeoJSON"
        case .kml: "KML"
        }
    }

    private static func use(_ f: ExportFormat) -> String {
        switch f {
        case .gpx: "For most fitness and hiking apps"
        case .geojson: "For map tools on a computer"
        case .kml: "For Google Earth"
        }
    }

    private func start() {
        guard let diary = Recorder.shared.readDiary else {
            message = "The diary can't be opened right now. Unlock the iPhone and try again."
            return
        }
        let cal = Calendar.current
        let range = allHistory ? (from: Date.distantPast, to: Date())
            : (from: cal.startOfDay(for: from), to: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: to)) ?? to)
        let f = format
        message = nil
        trips = 0
        task = Task {
            let work = Task.detached(priority: .userInitiated) {
                try ExportService.write(diary, f, from: range.from, to: range.to) { n in Task { @MainActor in trips = n } }
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            task = nil
            if Task.isCancelled {   // the sheet closed: nothing to hand over
                if case .success(let url?) = result { try? FileManager.default.removeItem(at: url) }
                return
            }
            switch result {
            case .success(let url?): file = url; moving = true
            case .success(nil): message = "No trips in this period."
            case .failure(let error) where error is CancellationError: break
            case .failure(let error): message = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
