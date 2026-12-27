import Core
import SwiftUI

/// Deleting the records of chosen days, from a day page or Settings.
@MainActor enum DeleteData {
    /// Deletes local days `first...last` (whole days); returns the points removed, nil when nothing was deleted.
    static func days(_ first: Date, _ last: Date) async -> Int? {
        guard let diary = Recorder.shared.readDiary, !ImportService.shared.merging else { return nil }
        let cal = Calendar.current, a = cal.startOfDay(for: min(first, last))
        let b = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(first, last)))!
        var keys: [String] = [], d = a
        while d < b { keys.append(Days.key(d, .current)); d = cal.date(byAdding: .day, value: 1, to: d)! }
        // Points still in memory, or a run that has already read these days, would bring them back.
        Recorder.shared.flush()
        await SmoothingService.stop()
        defer { SmoothingService.start() }
        let n = await Task.detached(priority: .userInitiated) { [keys] in try? diary.deleteRecords(from: a, to: b, days: keys) }.value
        guard n != nil else { Recorder.shared.log("delete", "failed"); return nil }
        PlaceService.shared.places = (try? diary.places()) ?? PlaceService.shared.places
        Recorder.shared.log("delete", "\(keys.count) days")
        for name in [SmoothingService.linesChanged, DayService.changed, PlaceService.changed] { NotificationCenter.default.post(name: name, object: nil) }
        return n
    }
}

/// Settings: choose a period and delete it, after a clear confirmation.
struct DeletePeriodSheet: View {
    static let failed = "These days couldn't be deleted. Nothing was changed. Try again in a moment."
    @State private var from = Calendar.current.startOfDay(for: Date())
    @State private var to = Calendar.current.startOfDay(for: Date())
    @State private var confirming = false
    @State private var done: Int?
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date)
                    DatePicker("To", selection: $to, in: ...Date(), displayedComponents: .date)
                }
                Section {
                    Label("Your lines and distances", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    Label("The places you stayed", systemImage: "mappin")
                    Label("Your steps", systemImage: "figure.walk")
                } header: { Text("What goes") } footer: {
                    Text("Places you only visited on these days are forgotten too. This cannot be undone.")
                }
                }
                .listRowBackground(Color.card)
                Section {
                    Button(count == 1 ? "Delete 1 day" : "Delete \(count.formatted()) days", role: .destructive) { confirming = true }
                        .buttonStyle(PillButton(main: true, danger: true))
                        .withoutCard()
                } footer: {
                    if failed { Text(Self.failed) } else if let done { Text("Deleted. \(done.formatted()) saved locations removed.") }
                }
            }
            .scrollContentBackground(.hidden)
            .closeToTitle()
            .background(Color.page)
            .navigationTitle("Delete days")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Delete \(Self.label(from, to))?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { done = await DeleteData.days(from, to); failed = done == nil } }
            } message: {
                Text("This cannot be undone. A backup you saved earlier still holds these days.")
            }
        }
        .presentationDetents([.large])   // what goes and the button on one screen
    }

    private var count: Int {
        let cal = Calendar.current
        return 1 + abs(cal.dateComponents([.day], from: cal.startOfDay(for: from), to: cal.startOfDay(for: to)).day ?? 0)
    }

    static func label(_ a: Date, _ b: Date) -> String {
        let f = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
        return Calendar.current.isDate(a, inSameDayAs: b) ? a.formatted(f) : "\(min(a, b).formatted(f)) – \(max(a, b).formatted(f))"
    }
}
