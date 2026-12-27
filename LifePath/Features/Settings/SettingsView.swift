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
    @State private var exportingTracks = DemoData.argument("-sheet") == "export"
    @State private var deletingDays = DemoData.argument("-sheet") == "delete"
    @AppStorage("lastBackup") private var lastBackup: Double = 0   // seconds since 1970; 0 = never
    @AppStorage("lastBackupSize") private var lastBackupSize = 0      // bytes; 0 = made before 0.9.56, which did not keep it
    @State private var backupSize = 0                                // of the one being saved: it counts once it is in Files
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
            List {
                Group { statusSection(s) }.listRowBackground(Color.card)
                Section("Light or dark") {
                    Picker("Light or dark", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .withoutCard()
                }
                Group {
                Section { LineWidthRows() } header: { Text("Line thickness") }
                recordingSections
                mapSections
                dataSection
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
                    Color.clear.sheet(isPresented: .constant(DemoData.argument("-sheet") == "place")) { if let p = PlaceService.shared.places.first { PlaceSheet(place: p) } }
                    Color.clear.sheet(isPresented: .constant(DemoData.argument("-sheet") == "city")) { PlaceCard(cityId: 1) { _ in } }
                    Color.clear.fileExporter(isPresented: $exporting, document: report, contentType: .plainText, defaultFilename: filename) { _ in }
                    Color.clear.fileMover(isPresented: $movingBackup, file: backup) { result in
                        switch result {
                        case .success: lastBackup = Date().timeIntervalSince1970; lastBackupSize = backupSize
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

    // MARK: sections: how it is going, how it looks, recording, maps, your data, help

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
            .fullSeparator()
            .accessibilityElement(children: .combine)
            let motionOff = ["Off", "Not set up"].contains(MotionService.stepCounting)
            if motionOff { Text("Steps are not counted. Allow Motion & Fitness for LifePath.") }
            if motionOff || recorder.authorization != .always || !recorder.preciseLocation {   // only shown when it needs fixing
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Toggle("Pause recording", isOn: settings.$paused)
            InfoRow("Refresh in SideStore before", value: expiry.map { time($0) } ?? "unknown")
        }
    }

    @ViewBuilder private var recordingSections: some View {
        Section {
            Picker("Recording detail", selection: settings.$quality) {
                ForEach(Quality.allCases, id: \.self) { Text(Self.label($0)).tag($0) }
            }
            .listRowSeparator(.hidden, edges: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                DetailDrawing(quality: settings.quality)
                if settings.quality == .precise || settings.quality == .max { note("One step lower while your phone is hot or in Low Power Mode.") }
            }
            .fullSeparator()
            Toggle("Save extra battery", isOn: settings.$deepSleep).listRowSeparator(.hidden, edges: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                ChecksDrawing(saving: settings.deepSleep)
                note(settings.deepSleep ? "The first minutes of a trip can be missed."
                     : "Turns on by itself when your battery is low, your phone is warm, in Low Power Mode, and at night at your places.")
            }
            .fullSeparator()
            Toggle("Show blue location bar", isOn: settings.$showsIndicator).listRowSeparator(.hidden, edges: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                BlueBarDrawing(shown: settings.showsIndicator)
                note(settings.showsIndicator ? "The bar helps your iPhone keep LifePath running." : "Recording may stop more often without the bar.")
            }
        } header: { Text("Recording") }
    }

    private func note(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(Color.muted) }

    @ViewBuilder private var dataSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "archivebox.fill").font(.title3).foregroundStyle(Color.satsuma)
                        .frame(width: 48, height: 48)
                        .background(Color.satsuma.opacity(0.14), in: .rect(cornerRadius: 14, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: backupOld ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color.card, backupOld ? Color.satsuma : Color(UIColor(Palette.mode(.bike))))
                                .background(Color.card, in: Circle().inset(by: -2))
                                .offset(x: 5, y: 5)
                        }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lastBackup == 0 ? "No backup yet" : backupOld ? "Time for a new backup" : "Your diary is backed up").font(.headline).foregroundStyle(Color.ink)
                        Text(backupLine).font(.subheadline).foregroundStyle(Color.muted).contentTransition(.numericText())
                    }
                }
                .accessibilityElement(children: .combine)
                ViewThatFits(in: .horizontal) {   // side by side, or below each other with large text
                    HStack(spacing: 10) { backupButtons }
                    VStack(spacing: 10) { backupButtons }
                }
            }
            .padding(.vertical, 6)
            .animation(.snappy, value: lastBackup)
            .id("data")
        } header: { Text("Your data") } footer: {
            Text("Deleting LifePath deletes your diary too. Only a backup brings it back. Updating keeps everything.")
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
            Text("Puts your lines on the real streets and rails. LifePath only asks for pieces of the map, for train rides roughly where they start and end, and for districts which town.")
        }
        Section {
            Toggle("Count cycling in Streets walked", isOn: settings.$countCycling).listRowSeparator(.hidden)
            CountsDrawing(cycling: settings.countCycling)
        } footer: {
            Text("Districts are complete for the Netherlands only, with official borders from Statistics Netherlands (CBS). Elsewhere you see those the map has.")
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
            InfoRow("Version", value: version).id("end")
        } header: { Text("About") } footer: {
            Text("To update, install the new version over this one. Your diary stays.")
        }
    }

    @ViewBuilder private var backupButtons: some View {
        Button {
            savingBackup = true
            Task {
                do {
                    let file = try await recorder.backup()
                    backupSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    backup = file; movingBackup = true
                } catch { backupError = error.localizedDescription }
                savingBackup = false
            }
        } label: {
            if savingBackup { HStack(spacing: 8) { ProgressView().tint(Color.page); Text("Saving…") } } else { Text("Save a backup") }
        }
        .buttonStyle(PillButton(main: true))
        .disabled(savingBackup)
        RestoreButton(title: "Restore", pill: PillButton(main: false))
            .disabled(savingBackup)
    }

    private var backupLine: String {
        if savingBackup { return "This can take a minute." }
        if lastBackup == 0 { return "Save a copy of your diary in Files." }
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true
        return f.string(from: Date(timeIntervalSince1970: lastBackup)) + (lastBackupSize > 0 ? " · " + MapStore.size(Int64(lastBackupSize)) : "")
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
    @AppStorage("lineWidth") private var once = LineLook.once
    @AppStorage("lineWidthOften") private var often = LineLook.often
    private var usual: Bool { abs(once - LineLook.once) < 0.01 && abs(often - LineLook.often) < 0.01 }

    var body: some View {
        LinesDrawing(once: once, often: often)
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12)).listRowSeparator(.hidden).id("lines")
        VStack(spacing: 4) {
            WidthSlider(once: $once, often: $often)
            HStack(alignment: .top) { Text("Rarely taken"); Spacer(); Text("Often taken").multilineTextAlignment(.trailing) }
                .font(.footnote).foregroundStyle(Color.muted).accessibilityHidden(true)   // the handles say it
        }
        if !usual { Button("Back to standard") { withAnimation { once = LineLook.once; often = LineLook.often } } }
    }
}

/// One slider with two handles, the two ends of one scale: every street lies between them, by how often it was taken (owner, 27 Dec).
/// The handles never pass each other; at the same thickness they stand side by side, so either can still be taken.
private struct WidthSlider: View {
    @Binding var once: Double
    @Binding var often: Double
    private let handle: CGFloat = 28

    var body: some View {
        GeometryReader { g in
            let room = g.size.width - 2 * handle, y = g.size.height / 2
            let left = handle / 2 + room * LineLook.place(once), right = handle * 1.5 + room * LineLook.place(often)
            ZStack(alignment: .topLeading) {
                Wedge().fill(Color.inset)
                Wedge().fill(Color.tripLine).mask(alignment: .leading) { Rectangle().frame(width: max(0, right - left)).offset(x: left) }
                knob("Thickness of streets you rarely take", $once, LineLook.range.lowerBound...max(once, often)) { LineLook.width(at: ($0 - handle / 2) / room) }
                    .position(x: left, y: y)
                knob("Thickness of streets you often take", $often, min(once, often)...LineLook.range.upperBound) { LineLook.width(at: ($0 - handle * 1.5) / room) }
                    .position(x: right, y: y)
            }
            .coordinateSpace(.named("width"))
        }
        .frame(height: 44)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func knob(_ name: String, _ value: Binding<Double>, _ limits: ClosedRange<Double>, at width: @escaping (CGFloat) -> Double) -> some View {
        Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 3, y: 1.5)
            .frame(width: handle, height: handle)
            .frame(width: handle, height: 44).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("width")).onChanged {
                value.wrappedValue = max(limits.lowerBound, min(limits.upperBound, width($0.location.x)))
            })
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue("\(Int((value.wrappedValue / LineLook.once * 100).rounded())) percent")
            .accessibilityAdjustableAction { way in
                let next = LineLook.width(at: LineLook.place(value.wrappedValue) + (way == .increment ? 0.05 : -0.05))
                value.wrappedValue = max(limits.lowerBound, min(limits.upperBound, next))
            }
    }
}

/// The track: a line that goes from thin to thick.
private struct Wedge: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 1, y: r.midY - 1))
        p.addLine(to: CGPoint(x: r.maxX - 9, y: r.midY - 9))
        p.addArc(center: CGPoint(x: r.maxX - 9, y: r.midY), radius: 9, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX + 1, y: r.midY + 1))
        p.addArc(center: CGPoint(x: r.minX + 1, y: r.midY), radius: 1, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        return p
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
                InfoPair(InfoRow("Saved today", value: pointsToday.formatted()), InfoRow("Saved in total", value: stored?.formatted() ?? "…"))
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
