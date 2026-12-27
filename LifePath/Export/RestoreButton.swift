import Core
import SwiftUI
import UniformTypeIdentifiers

/// Picks a backup file, previews it and merges it into the diary, with progress in a sheet.
struct RestoreButton: View {
    let title: String
    var pill: PillButton?   // styled here: from outside, the style would reach the buttons in the sheet too
    @State private var picking = false
    private var service: ImportService { ImportService.shared }

    var body: some View {
        button
            .accessibilityHint("Pick a LifePath backup file to add to your diary")
            .task {   // screenshots of the preview, with the demo diary's own backup
                guard DemoData.argument("-restore") != nil, service.phase == .idle else { return }
                if let url = try? await Recorder.shared.backup(Backups.Name(date: Date(), automatic: false)) { await service.read(url) }
            }
            // All files: the backup is checked by reading it, no file type is declared.
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
                if case .success(let url) = result { Task { await service.read(url) } }
            }
            .sheet(isPresented: Binding { service.phase != .idle } set: { if !$0 { service.cancel() } }) {
                NavigationStack { content.navigationTitle("Restore").navigationBarTitleDisplayMode(.inline) }
                    .interactiveDismissDisabled(service.phase == .reading || service.phase == .merging)
            }
    }

    @ViewBuilder private var button: some View {
        if let pill { Button(title) { picking = true }.buttonStyle(pill) } else { Button(title) { picking = true } }
    }

    @ViewBuilder private var content: some View {
        switch service.phase {
        case .idle: EmptyView()
        case .reading:
            PaperList { ProgressView("Checking the backup…") }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { service.cancel() } } }
        case .ready(let s, _):
            PaperList {
                if s.points > 0 { FlowDrawing.restore }
                Section {
                    InfoRow("Saved locations", value: s.points.formatted())
                    InfoPair(InfoRow("From", value: s.first?.formatted(date: .abbreviated, time: .omitted) ?? "–"),
                             InfoRow("To", value: s.last?.formatted(date: .abbreviated, time: .omitted) ?? "–"))
                } footer: {
                    Text(s.points == 0 ? "This backup is empty."
                         : "Nothing in your diary is removed. LifePath keeps a copy of it first.")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { service.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore") { Task { await service.merge() } }
                        .disabled(s.points == 0)
                        .accessibilityHint("Adds the backup's points to your diary")
                }
            }
        case .merging: PaperList { ProgressView("Adding the backup to your diary…") }
        case .rebuilding:
            PaperList {
                Section {
                    ProgressView("Drawing your map again…")
                } footer: {
                    Text("The backup is safely added. This can take a few minutes; if you leave, it goes on next time.")
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { service.cancel() } } }
        case .done(let n):
            PaperList { Text("Restored. \(n.formatted()) saved locations added.") }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { service.cancel() } } }
        case .failed(let message):
            PaperList { Label(message, systemImage: "exclamationmark.triangle") }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { service.cancel() } } }
        }
    }
}
