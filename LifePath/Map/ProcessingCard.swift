import Observation
import SwiftUI

/// What the background work is doing to your old trips, step by step, for the card on the map. Shown only when old trips are redone,
/// not for the few new ones of a normal day.
@MainActor @Observable final class Processing {
    enum Step: Int, CaseIterable {
        case rests, lines, places, days, match, download, totals
        var title: String {
            switch self {
            case .rests: "Correcting your diary"
            case .lines: "Redrawing your trips"
            case .places: "Updating your places"
            case .days: "Saving steps and distances"
            case .match: "Putting trips on streets and rails"
            case .download: "Downloading missing maps"
            case .totals: "Updating your totals"
            }
        }
    }
    /// `running` holds the share done, nil when it can't be told.
    enum State: Equatable { case waiting, running(Double?), done, paused }
    struct Row: Equatable { var state = State.waiting, detail = "" }

    static let shared = Processing()
    var rows: [Step: Row] = [:]
    var visible = false
    var redrawing = false   // old trips drawn or matched again, not only map downloads: the card then shows that the points stay
    var finished = false
    var dismissed = false   // swiped away: the work goes on, the card stays gone until the app starts again
    var goesOn = false      // iOS keeps the work going when you leave the app
    /// Where the last run was cut off: the card stays there while the quick steps before it are looked over again.
    private var held: Step?
    private static let place = "upgradePlace", build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    var borders: (text: String, share: Double?)?   // for the places in the You tab; without a share nothing is running

    var current: Step? { Step.allCases.first { if case .running = rows[$0]?.state { true } else { false } } }
    var paused: Row? { Step.allCases.compactMap { rows[$0] }.first { $0.state == .paused } }

    nonisolated static func begin() async {
        await MainActor.run {
            shared.rows = [:]; shared.finished = false; shared.visible = false; shared.redrawing = false; shared.held = nil
            guard let p = UserDefaults.standard.stringArray(forKey: place), p.count == 4, p[0] == build, let raw = Int(p[1]), let step = Step(rawValue: raw) else { return }
            for s in Step.allCases where s.rawValue < raw { shared.rows[s] = Row(state: .done) }
            shared.rows[step] = Row(state: .running(Double(p[2])), detail: p[3])
            shared.held = step; shared.visible = !shared.dismissed; shared.redrawing = step != .download
        }
    }
    /// Awaited, so updates land in order. `old`: this step redoes old trips, so the card appears.
    nonisolated static func set(_ step: Step, _ state: State, _ detail: String = "", old: Bool = false) async {
        await MainActor.run {
            if let held = shared.held {
                guard step.rawValue >= held.rawValue else { return }
                if case .running(nil) = state, step == held { return }   // it only begins
                if step != held { shared.rows[held]?.state = .done }
                shared.held = nil
            }
            shared.rows[step] = Row(state: state, detail: detail)
            if old, case .running(let share?) = state { UserDefaults.standard.set([build, String(step.rawValue), String(share), detail], forKey: place) }
            if old { shared.visible = !shared.dismissed; if step != .download { shared.redrawing = true } }
        }
    }
    nonisolated static func borders(_ text: String?, _ share: Double? = nil) async { await MainActor.run { shared.borders = text.map { ($0, share) } } }
    /// The step that was busy went wrong.
    nonisolated static func failed(_ fallback: Step) async {
        await MainActor.run {
            let step = shared.current ?? fallback; shared.held = nil
            shared.rows[step] = Row(state: .paused, detail: "Something went wrong. It tries again the next time you open LifePath.")
        }
    }
    /// The run ended: the card stays with its result until you close it.
    nonisolated static func end() async { await MainActor.run { shared.finished = true; UserDefaults.standard.removeObject(forKey: place) } }
    /// Cut off because the app left the screen; the next run shows it again.
    nonisolated static func hide() async { await MainActor.run { shared.visible = false } }

    /// The share of all steps done, for the drawing.
    var share: Double {
        guard let step = Step.allCases.last(where: { rows[$0] != nil }) else { return 0 }   // the furthest one begun, so the line never shrinks
        var part = 1.0
        if case .running(let p) = rows[step]?.state { part = min(max(p ?? 0, 0), 1) }
        return (Double(step.rawValue) + part) / Double(Step.allCases.count)
    }

    /// For screenshots (`-progress 1` opened, `-progress 2` closed).
    func sample() {
        rows = [.rests: Row(state: .done, detail: "1,204 rest points corrected"), .lines: Row(state: .done, detail: "428 trips redrawn"),
                .places: Row(state: .done), .days: Row(state: .done),
                .match: Row(state: .running(0.62), detail: "Trip 265 of 428, from 12 March")]
        visible = true; redrawing = true
        borders = ("Getting the borders of your places, 12 of 40", 0.3)
    }
}

/// One line with a bar; tap it for every step.
struct ProcessingCard: View {
    @State private var open = DemoData.argument("-progress") == "1"
    @State private var steps: CGFloat = 340   // how tall the list of steps is
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulled: CGFloat = 0
    private let work = Processing.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { withAnimation(reduceMotion ? nil : .snappy) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                            if !subtitle.isEmpty, open || work.finished { Text(subtitle).font(.footnote).foregroundStyle(Color.muted).monospacedDigit() }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        if !open, !work.finished, let step = work.current { Text("\(step.rawValue + 1) of \(Processing.Step.allCases.count)").font(.footnote).foregroundStyle(Color.muted).monospacedDigit() }
                        Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Hides the steps" : "Shows every step")
                if work.finished {
                    Button { work.visible = false } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }
            if work.redrawing, !work.finished {
                RedrawDrawing(share: work.share, height: open ? 36 : 22)
                if open { Text(work.goesOn ? "You can leave LifePath, this keeps going. Just don't swipe it away." : "Your saved points are safe. Close or update LifePath any time, no backup needed.")
                    .font(.footnote).foregroundStyle(Color.muted) }
            } else if !open, let step = work.current { bar(step) }
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Processing.Step.allCases, id: \.self) { row($0) }
                        if !work.finished, !work.redrawing {
                            Text("You can keep using LifePath or close it. It continues where it left off the next time you open it.")
                                .font(.footnote).foregroundStyle(Color.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { steps = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(steps, 340))   // a scroll view by itself takes all it may, also when the steps are few
            }
        }
        .offset(y: pulled)
        .opacity(1 - min(pulled / 160, 0.7))
        .contentShape(.rect)
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { v in if !open { pulled = max(0, v.translation.height) } }.onEnded { v in
            guard !open else { return }
            let away = v.translation.height > 40 || abs(v.predictedEndTranslation.width) > 160 || v.predictedEndTranslation.height > 120
            withAnimation(reduceMotion ? nil : .snappy) { if away { hide() } else { pulled = 0 } }
        })
        .accessibilityAction(named: "Hide") { hide() }
    }

    private func hide() { work.dismissed = true; work.visible = false }

    private var title: String {
        if work.finished { return work.paused == nil ? "Your old trips are up to date" : "Your old trips are almost done" }
        return work.current?.title ?? "Updating your old trips"
    }
    private var subtitle: String {
        if work.finished { return work.paused?.detail ?? "" }
        guard let step = work.current else { return "" }
        return "Step \(step.rawValue + 1) of \(Processing.Step.allCases.count)"
    }

    @ViewBuilder private func bar(_ step: Processing.Step) -> some View {
        if case .running(let share?) = work.rows[step]?.state {
            ProgressView(value: min(max(share, 0), 1)).tint(Color.satsuma)
                .accessibilityLabel(step.title)
        }
    }

    private func row(_ step: Processing.Step) -> some View {
        let r = work.rows[step] ?? Processing.Row()
        return HStack(alignment: .top, spacing: 10) {
            icon(r.state).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(step.title).font(.subheadline).foregroundStyle(r.state == .waiting ? Color.muted : Color.ink)
                    Spacer(minLength: 8)
                    if case .running(let share?) = r.state {
                        Text(min(max(share, 0), 1).formatted(.percent.precision(.fractionLength(0)))).font(.footnote).foregroundStyle(Color.muted).monospacedDigit()
                    }
                }
                bar(step)
                if !r.detail.isEmpty { Text(r.detail).font(.footnote).foregroundStyle(Color.muted).monospacedDigit() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(spoken(r.state))
    }

    @ViewBuilder private func icon(_ state: Processing.State) -> some View {
        switch state {
        case .waiting: Image(systemName: "circle").foregroundStyle(Color.muted)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.satsuma)
        case .paused: Image(systemName: "pause.circle").foregroundStyle(Color.ink)
        }
    }
    private func spoken(_ state: Processing.State) -> String {
        switch state { case .waiting: "Waiting"; case .running: "Busy"; case .done: "Done"; case .paused: "Paused" }
    }
}
