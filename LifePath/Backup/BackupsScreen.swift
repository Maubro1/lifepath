import Core
import SwiftUI
import UniformTypeIdentifiers

/// A row with a small picture in front, its title and what it is set to underneath.
struct IconRow: View {
    let icon: String, title: String
    var value: String?
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).foregroundStyle(Color.satsuma).frame(width: 26).accessibilityHidden(true)
            if let value { InfoRow(title, value: value) } else { Text(title).foregroundStyle(Color.ink) }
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
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        Image(systemName: store.folder.kind == .iCloud ? "icloud.fill" : store.folder.kind == .own ? "folder.fill" : "iphone")
                            .font(.title3).foregroundStyle(Color.satsuma)
                            .frame(width: 48, height: 48).background(Color.satsuma.opacity(0.14), in: .rect(cornerRadius: 14, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.folder.name).font(.headline).foregroundStyle(Color.ink)
                            Text(safety).font(.subheadline).foregroundStyle(Color.muted)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Button { picking = true } label: {
                        if store.moving { HStack(spacing: 8) { ProgressView(); Text("Moving your backups…") } }
                        else { Text(store.folder.kind == .app ? "Choose a safer folder" : "Change folder") }
                    }
                    .buttonStyle(PillButton(main: store.folder.kind == .app))
                    .disabled(store.moving || store.saving)
                }
                .padding(.vertical, 6)
            } footer: {
                if let problem = store.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                else if store.folder.kind == .app { Text("A folder in iCloud Drive stays when LifePath or your iPhone is gone.") }
            }
            if drive.available {
                Section {
                    HStack {
                        IconRow(icon: "externaldrive.badge.icloud", title: "Google Drive", value: driveLine)
                        Spacer(minLength: 8)
                        if drive.busy { ProgressView() } else if drive.account != nil {
                            Button("Disconnect") { drive.disconnect() }.buttonStyle(.borderless)
                        } else {
                            Button("Connect") { Task { await drive.connect() } }.buttonStyle(.borderless)
                        }
                    }
                } footer: { if let problem = drive.problem { Label(problem, systemImage: "exclamationmark.triangle") } }
            }
            if store.items.isEmpty {
                Section { IconRow(icon: "archivebox", title: store.saving ? "Making a backup…" : "No backups here yet") }
            } else {
                Section {
                    ForEach(store.items) { item in
                        HStack(spacing: 6) {
                            IconRow(icon: item.name.automatic ? "clock.arrow.circlepath" : "archivebox", title: Self.date(item.name.date),
                                    value: MapStore.size(item.bytes) + (item.name.automatic ? " · automatic" : ""))
                            ShareLink(item: item.url).buttonStyle(RoundStyle()).accessibilityLabel("Share this backup")
                            RoundButton(icon: "trash", label: "Delete this backup", danger: true) { Task { await store.throwAway(item) } }
                        }
                        .fullSeparator()
                    }
                } header: { Text(count(store.items.count) + ", " + MapStore.size(store.items.reduce(0) { $0 + $1.bytes })) }
            }
            Section {
                IconMenu(icon: "square.stack", title: "Keep automatic backups", choice: $keep,
                         options: [(4, "The newest 4"), (8, "The newest 8"), (26, "The newest 26"), (0, "All of them")])
                    .disabled(!automatic)
                Toggle(isOn: $keepsApp) { IconRow(icon: "shippingbox", title: "Keep the app too", value: appLine) }.fullSeparator()
            } footer: { Text("Older ones go to the trashcan. The app comes with its source code, updated with your backups.") }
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
                    IconMenu(icon: "timer", title: "Delete for good", choice: $days,
                             options: [(1, "After a day"), (7, "After a week"), (30, "After a month"), (0, "Only when you empty it")])
                }
                if store.trash.isEmpty {
                    Section { IconRow(icon: "checkmark", title: "The trashcan is empty") }
                } else {
                    Section {
                        ForEach(store.trash) { item in
                            HStack(spacing: 6) {
                                IconRow(icon: item.name.automatic ? "clock.arrow.circlepath" : "archivebox", title: BackupsScreen.date(item.name.date), value: left(item))
                                RoundButton(icon: "arrow.uturn.backward", label: "Put this backup back") { Task { await store.putBack(item) } }
                            }
                            .fullSeparator()
                        }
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
        return hours == 1 ? "Gone in an hour" : hours < 48 ? "Gone in \(hours) hours" : "Gone in \(hours / 24) days"
    }
}
