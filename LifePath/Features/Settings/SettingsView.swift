import Core
import SwiftUI
import UniformTypeIdentifiers

struct ReportDocument: FileDocument {
    static let readableContentTypes = [UTType.plainText]
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

struct SettingsView: View {
    let recorder = Recorder.shared
    let settings = AppSettings()
    @State private var now = Date()
    @State private var pointsToday = 0
    @State private var report = ReportDocument(text: "")
    @State private var exporting = false
    @State private var backup: URL?
    @State private var movingBackup = false
    @State private var backupError: String?
    @State private var savingBackup = false   // shown while the copy is written, so a long wait never looks like nothing
    @State private var exportingTracks = false
    @State private var deletingDays = false
    @AppStorage("lastBackup") private var lastBackup: Double = 0   // seconds since 1970; 0 = never
    @AppStorage("appearance") private var appearance: Appearance = .system
    @Environment(\.scenePhase) private var scenePhase

    private var expiry: Date? { SigningReminder.expiry }
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }
    private var filename: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return "LifePath-health-\(f.string(from: Date()))"
    }

    private func time(_ d: Date?) -> String { d?.formatted(date: .abbreviated, time: .shortened) ?? "none yet" }

    var body: some View {
        let s = TrackingStatus.evaluate(
            authorization: recorder.authorization, preciseLocation: recorder.preciseLocation, state: recorder.state,
            stillSince: recorder.stillSince, lastCheckIn: recorder.lastCheckIn, notSavingSince: recorder.notSavingSince,
            signingExpiry: expiry, now: now, paused: recorder.paused)
        Group {   // pushed from the You tab, inside its navigation stack
            ScrollViewReader { proxy in
            List { Group {
                statusSection(s)
                recordingSections
                dataSection
                mapSections
                Section("Your lines") { LineWidthRows() }
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                moreSections
                }
                .listRowBackground(Color.card)   // paper cards, as everywhere in LifePath
            }
            .task {   // screenshots of the lower parts, once the list has settled
                guard let id = DemoData.argument("-scroll") else { return }
                try? await Task.sleep(for: .seconds(1))
                proxy.scrollTo(id, anchor: .top)
            }
            }
            .scrollContentBackground(.hidden)
            .background(Color.page)
            .navigationTitle("Settings")
            .refreshable { refresh() }
            .onAppear { refresh() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
            .background {   // each file dialog on its own leaf: nested file modifiers silently cancel each other
                ZStack {
                    Color.clear.fileExporter(isPresented: $exporting, document: report, contentType: .plainText, defaultFilename: filename) { _ in }
                    Color.clear.fileMover(isPresented: $movingBackup, file: backup) { result in
                        switch result {
                        case .success: lastBackup = Date().timeIntervalSince1970
                        case .failure(let error):
                            if let backup { try? FileManager.default.removeItem(at: backup) }   // no copy left in tmp
                            // Cancelling is no failure; anything else is shown with the system's own words, so it can be fixed.
                            if (error as? CocoaError)?.code != .userCancelled { backupError = "Moving the backup to Files failed: \(error.localizedDescription)" }
                        }
                    }
                }
            }
            .alert("Backup failed", isPresented: Binding { backupError != nil } set: { if !$0 { backupError = nil } }) {} message: {
                Text(backupError ?? "")
            }
        }
    }

    // MARK: sections, what matters most first

    @ViewBuilder private func statusSection(_ s: TrackingStatus) -> some View {
        let colour: Color = s.level == .problem ? Color(UIColor(Palette.cherry)) : s.level == .resting ? Color.muted : Color(UIColor(Palette.mode(.bike)))   // as the You pill
        let symbol: String = s.level == .problem ? "exclamationmark" : recorder.paused ? "pause.fill" : s.level == .resting ? "moon.fill" : "checkmark"
        Section {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3.weight(.bold)).foregroundStyle(Color.page)
                    .frame(width: 44, height: 44).background(colour, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.headline).font(.headline).foregroundStyle(Color.ink)
                    Text(s.hint ?? (recorder.paused ? "Your trips are not recorded." : "Last checked where you are: \(time(recorder.lastCheckIn))"))
                        .font(.subheadline).foregroundStyle(Color.muted)
                }
            }
            .accessibilityElement(children: .combine)
            let motionOff = ["Off", "Not set up"].contains(MotionService.stepCounting)
            if motionOff { Text("Steps are not counted. Allow Motion & Fitness for LifePath.") }
            if motionOff || recorder.authorization != .always || !recorder.preciseLocation {   // only shown when it needs fixing
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Toggle("Pause recording", isOn: settings.$paused)
        }
    }

    @ViewBuilder private var recordingSections: some View {
        Section {
            Picker("Recording detail", selection: settings.$quality) {
                ForEach(Quality.allCases, id: \.self) { Text(Self.label($0)).tag($0) }
            }
            .listRowSeparator(.hidden)
            DetailDrawing(quality: settings.quality)
        } header: { Text("Recording") } footer: {
            Text("Precise and Maximum go one step lower while your phone is hot or in Low Power Mode.")
        }
        Section {
            Toggle("Save extra battery", isOn: settings.$deepSleep).listRowSeparator(.hidden)
            ChecksDrawing(saving: settings.deepSleep)
        } footer: {
            Text(settings.deepSleep ? "The first minutes of a trip can be missed."
                 : "Turns on by itself when your battery is low, your phone is warm, in Low Power Mode, and at night at your places.")
        }
        Section {
            Toggle("Show blue location bar", isOn: settings.$showsIndicator).listRowSeparator(.hidden)
            BlueBarDrawing(shown: settings.showsIndicator)
        } footer: {
            Text(settings.showsIndicator ? "The bar helps your iPhone keep LifePath running." : "Recording may stop more often without the bar.")
        }
    }

    @ViewBuilder private var dataSection: some View {
        Section {
            FlowDrawing.backup.listRowSeparator(.hidden).id("data")
            HStack(spacing: 10) {
                Image(systemName: backupOld ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(backupOld ? Color.satsuma : Color(UIColor(Palette.mode(.bike))))
                    .accessibilityHidden(true)
                InfoRow("Last backup", value: lastBackup == 0 ? "never" : time(Date(timeIntervalSince1970: lastBackup)))
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(backupOld ? "A new backup is recommended" : "")
            if savingBackup {
                HStack { ProgressView(); Text("Saving a backup… this can take a minute").foregroundStyle(Color.muted) }
            } else {
                Button("Save a backup") {
                    savingBackup = true
                    Task {
                        do { backup = try await recorder.backup(); movingBackup = true } catch { backupError = error.localizedDescription }
                        savingBackup = false
                    }
                }
            }
        } header: { Text("Your data") } footer: {
            Label("Deleting LifePath deletes your diary too. Only a backup brings it back.", systemImage: "exclamationmark.triangle")
        }
        Section {
            FlowDrawing.restore.listRowSeparator(.hidden)
            RestoreButton(title: "Restore from a backup")
        } footer: {
            Text("For after reinstalling LifePath. You don't need it after an update.")
        }
        Section {
            Button("Export your trips") { exportingTracks = true }
                .accessibilityHint("For other map and fitness apps")
                .sheet(isPresented: $exportingTracks) { ExportSheet() }
            Button("Delete days…", role: .destructive) { deletingDays = true }
                .sheet(isPresented: $deletingDays) { DeletePeriodSheet() }
        }
    }

    @ViewBuilder private var mapSections: some View {
        Section {
            MapRows()
            Toggle("Download street maps", isOn: settings.$downloadStreets).id("map")
            Toggle("Also on mobile data", isOn: settings.$streetsOnCellular).disabled(!settings.downloadStreets)
        } header: { Text("Map") } footer: {
            Text("Puts your lines on the real streets and rails. LifePath only asks for pieces of the map, and for train rides roughly where they start and end.")
        }
        Section {
            Toggle("Count cycling in Streets walked", isOn: settings.$countCycling).listRowSeparator(.hidden)
            CountsDrawing(cycling: settings.countCycling)
        }
    }

    @ViewBuilder private var moreSections: some View {
        Section {
            Button("Save health report") { report = ReportDocument(text: recorder.healthReport()); exporting = true }
            NavigationLink("Behind the scenes") { DiagnosticsView(pointsToday: pointsToday) }
        } header: { Text("If something seems off") } footer: {
            Text("The report is a text file about the last 3 days that helps find the cause.")
        }
        Section {
            InfoRow("Version", value: version)
            InfoRow("Refresh in SideStore before", value: expiry.map { time($0) } ?? "unknown").id("end")
        } header: { Text("About") } footer: {
            Text("To update, install the new version over this one. Your diary stays.")
        }
    }

    /// Never saved, or more than 30 days ago.
    private var backupOld: Bool { Date().timeIntervalSince1970 - lastBackup > 30 * 86_400 }

    private static func label(_ q: Quality) -> String {
        switch q {
        case .saver: "Battery saver"
        case .balanced: "Balanced"
        case .precise: "Precise"
        case .max: "Maximum"
        }
    }

    private func refresh() {
        now = Date()
        pointsToday = recorder.pointsToday()
    }
}

/// How thick the lines on the map are, shown on a small piece of map while you slide.
private struct LineWidthRows: View {
    @AppStorage("lineWidth") private var width = Bundles.usualWidth
    @AppStorage("thickerLines") private var thicker = true
    private var usual: Bool { abs(width - Bundles.usualWidth) < 0.01 }

    var body: some View {
        LinesDrawing(width: width, thicker: thicker)
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12)).listRowSeparator(.hidden).id("lines")
        VStack(spacing: 6) {
            HStack {
                Text("Thickness").foregroundStyle(Color.ink)
                Spacer()
                Button("Reset") { withAnimation { width = Bundles.usualWidth } }
                    .buttonStyle(.borderless).opacity(usual ? 0 : 1).disabled(usual).accessibilityHidden(usual)
            }
            Slider(value: $width, in: Bundles.widths, step: 0.05) { Text("Line thickness") } minimumValueLabel: { mark(2) } maximumValueLabel: { mark(9) }
                .tint(Color.satsuma)
                .accessibilityValue(usual ? "Standard" : width < Bundles.usualWidth ? "Thinner than standard" : "Thicker than standard")
        }
    }

    private func mark(_ height: CGFloat) -> some View {
        Capsule().fill(Color.tripLine).frame(width: 20, height: height).accessibilityHidden(true)
    }
}

/// For checking the tracking: the line as recorded, and how many points are stored.
private struct DiagnosticsView: View {
    let pointsToday: Int
    @AppStorage("recordedLine") private var recordedLine = false
    @State private var stored: Int?

    var body: some View {
        List { Group {
            Section {
                Toggle("Show trips as recorded", isOn: $recordedLine)
            } footer: {
                Text("Draws the raw points your phone saved, not yet tidied up or put on the streets.")
            }
            Section {
                InfoRow("Last location saved", value: Recorder.shared.lastPoint?.formatted(date: .abbreviated, time: .shortened) ?? "none yet")
                InfoRow("Locations saved today", value: pointsToday.formatted())
                InfoRow("Locations saved in total", value: stored?.formatted() ?? "…")
            }
            }
            .listRowBackground(Color.card)   // paper cards, as everywhere in LifePath
        }
        .scrollContentBackground(.hidden)
        .background(Color.page)
        .navigationTitle("Behind the scenes")
        .task {
            guard let diary = Recorder.shared.readDiary else { return }
            stored = await Task.detached(priority: .utility) { try? diary.lifeStats().points }.value
        }
    }
}
