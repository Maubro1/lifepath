import Core
import SwiftUI
import UniformTypeIdentifiers

/// A row with a small picture in front, its title and what it is set to underneath.
struct IconRow: View {
    let icon: String, title: String
    var value: String?
    var danger = false
    @ScaledMetric private var width = 26.0   // grows with the text
    private var cherry: Color? { danger ? Color(UIColor(Palette.cherry)) : nil }
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).foregroundStyle(cherry ?? .satsuma).frame(width: width).accessibilityHidden(true)
            if let value { InfoRow(title, value: value) } else { Text(title).foregroundStyle(cherry ?? .ink) }
        }
    }
}

/// A choice of a few numbers, its answer under the title like every value in LifePath.
struct IconMenu: View {
    let icon: String, title: String
    @Binding var choice: Int
    let options: [(Int, String)]
    var body: some View {
        Menu {
            Picker(title, selection: $choice) { ForEach(options.indices, id: \.self) { Text(options[$0].1).tag(options[$0].0) } }
        } label: {
            HStack {
                IconRow(icon: icon, title: title, value: options.first { $0.0 == choice }?.1 ?? "\(choice)")
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color.satsuma).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .fullSeparator()
    }
}

/// A round button for one row.
private struct RoundButton: View {
    let icon: String, label: String
    var danger = false
    let action: () -> Void
    var body: some View {
        Button(label, systemImage: icon, role: danger ? .destructive : nil, action: action).buttonStyle(RoundStyle(danger: danger))
    }
}

private struct RoundStyle: ButtonStyle {
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly).font(.subheadline.weight(.semibold))
            .foregroundStyle(danger ? Color(UIColor(Palette.cherry)) : Color.ink)
            .frame(width: 40, height: 40).background(Color.inset, in: .circle)
            .frame(minWidth: 44, minHeight: 44).contentShape(.circle)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A place backups are kept, with the one thing to do about it at the end of the row.
private struct PlaceRow: View {
    let icon: String, title: String, value: String, busy: Bool, button: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            IconRow(icon: icon, title: title, value: value)
            if busy { ProgressView() } else { Button(button, action: action).buttonStyle(.borderless).fixedSize() }
        }
        .fullSeparator()
    }
}

/// Settings: where backups live, how they are kept, and the backups themselves.
struct BackupsScreen: View {
    private var store: BackupStore { .shared }
    private var drive: DriveStore { .shared }
    @AppStorage("autoBackup") private var automatic = true
    @AppStorage("autoBackupKeep") private var keep = 8
    @AppStorage("backupApp") private var keepsApp = true
    @State private var picking = false
    @State private var showingTrash = false

    var body: some View {
        PaperList {
            Section {
                PlaceRow(icon: store.folder.kind == .iCloud ? "icloud" : store.folder.kind == .own ? "folder" : "iphone", title: store.folder.name,
                         value: store.moving ? "Moving your backups…" : safety, busy: store.moving, button: "Change") { picking = true }
                    .disabled(store.moving || store.saving)
                if drive.available {
                    PlaceRow(icon: "externaldrive", title: "Google Drive", value: driveLine, busy: drive.busy,
                             button: drive.account == nil ? "Sign in" : "Sign out") {
                        if drive.account == nil { Task { await drive.connect() } } else { drive.disconnect() }
                    }
                }
            } header: { Text("Saved in") } footer: {
                if let problem = store.problem ?? drive.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                else if store.folder.kind == .app { Text("Tip: a folder in iCloud Drive survives a lost iPhone.") }
            }
            if store.items.isEmpty {
                Section { Text(store.saving ? "Making a backup…" : "No backups here yet") }
            } else {
                Section {
                    ForEach(store.items) { item in
                        HStack(spacing: 6) {
                            InfoRow(Self.date(item.name.date),
                                    value: MapStore.size(item.bytes) + (item.name.automatic ? " · automatic" : ""))
                            ShareLink(item: item.url).buttonStyle(RoundStyle()).accessibilityLabel("Share this backup")
                            RoundButton(icon: "trash", label: "Delete this backup", danger: true) { Task { await store.throwAway(item) } }
                        }
                        .fullSeparator()
                    }
                } header: { Text(count(store.items.count) + ", " + MapStore.size(store.items.reduce(0) { $0 + $1.bytes })) }
            }
            Section {
                IconMenu(icon: "square.stack", title: "Automatic backups to keep", choice: $keep,
                         options: [(4, "Last 4"), (8, "Last 8"), (26, "Last 26"), (0, "All")])
                    .disabled(!automatic)
                Toggle(isOn: $keepsApp) { IconRow(icon: "shippingbox", title: "Include the app", value: appLine) }.fullSeparator()
            } footer: { Text("Older ones go to the trashcan. The app includes its source code.") }
        }
        .animation(.snappy, value: store.items)
        .navigationTitle("Your backups").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Trashcan", systemImage: "trash") { showingTrash = true }.badge(store.trash.count)
        }
        .sheet(isPresented: $showingTrash) { TrashSheet() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await store.choose(url) } }
        }
        .task {
            await store.refresh()
            if DemoData.argument("-backups") == "trash" { showingTrash = true }
        }
        .onChange(of: keepsApp) { store.updateApp() }
    }

    private var driveLine: String {
        guard let account = drive.account else { return "A second copy of every backup" }
        return drive.busy ? "Uploading…" : account + (drive.last.map { "\nNewest there: \(Self.date($0))" } ?? "")
    }
    private var safety: String {
        switch store.folder.kind {
        case .app: "Gone if you delete LifePath"
        case .own: "Stays if you delete LifePath"
        case .iCloud: "Safe if you lose your iPhone"
        }
    }
    private var appLine: String {
        store.fetchingApp ? "Downloading…" : store.appVersion.map { "Version \($0)" } ?? (keepsApp ? "Comes in once there is Wi-Fi" : "Off")
    }
    private func count(_ n: Int) -> String { n == 1 ? "1 backup" : "\(n) backups" }

    static func date(_ d: Date) -> String {
        let c = Calendar.current
        if !c.isDateInToday(d), !c.isDateInYesterday(d), c.isDate(d, equalTo: Date(), toGranularity: .year) {   // this year needs no year: it fits on one line
            return d.formatted(.dateTime.day().month().hour().minute())
        }
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true
        return f.string(from: d)
    }
}

/// Deleted backups, until they go for good.
private struct TrashSheet: View {
    private var store: BackupStore { .shared }
    @AppStorage("trashDays") private var days = 1
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PaperList {
                Section {
                    IconMenu(icon: "timer", title: "Keep for", choice: $days,
                             options: [(1, "1 day"), (7, "7 days"), (30, "30 days"), (0, "Until you empty it")])
                }
                if store.trash.isEmpty {
                    Section { Text("The trashcan is empty") }
                } else {
                    Section {
                        ForEach(store.trash) { item in
                            HStack(spacing: 6) {
                                InfoRow(BackupsScreen.date(item.name.date), value: left(item))
                                RoundButton(icon: "arrow.uturn.backward", label: "Put this backup back") { Task { await store.putBack(item) } }
                            }
                            .fullSeparator()
                        }
                    } footer: {
                        if DriveStore.shared.account != nil { Text("Copies in Google Drive go to Drive's own trashcan, for 30 days.") }
                    }
                    Section {
                        Button("Delete all permanently", systemImage: "trash", role: .destructive) { confirming = true }
                            .buttonStyle(PillButton(main: true, danger: true)).withoutCard()
                            .confirmationDialog("Delete these backups permanently?", isPresented: $confirming, titleVisibility: .visible) {
                                Button("Delete all permanently", role: .destructive) { Task { await store.emptyTrash() } }
                            } message: { Text("This cannot be undone. Your diary itself stays.") }
                    }
                }
            }
            .animation(.snappy, value: store.trash)
            .navigationTitle("Trashcan").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .onChange(of: days) { Task { await store.refresh() } }
    }

    private func left(_ item: BackupItem) -> String {
        guard let deleted = item.deleted, let s = Backups.left(deleted: deleted, days: days, now: Date()) else { return MapStore.size(item.bytes) }
        let hours = max(1, Int((s / 3600).rounded(.up)))
        return hours == 1 ? "1 hour left" : hours < 48 ? "\(hours) hours left" : "\(hours / 24) days left"
    }
}
