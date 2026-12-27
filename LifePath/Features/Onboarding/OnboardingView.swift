import CoreMotion
import SwiftUI
import UserNotifications

struct OnboardingView: View {
    let settings = AppSettings()
    @State private var page = Int(DemoData.argument("-page") ?? "0") ?? 0
    /// Decided once: an empty diary (a fresh install) is offered a restore; never re-checked, so the page can't vanish mid-restore.
    @State private var offerRestore: Bool?

    var body: some View {
        let o = offerRestore == true ? 1 : 0
        TabView(selection: $page) {
            step("point.topleft.down.to.point.bottomright.curvepath", "What LifePath does",
                 "LifePath keeps a private diary of where you go. Everything stays on this iPhone; nothing is sent anywhere.", nil).tag(0)
            if offerRestore == true {
                screen("archivebox.fill", "Used LifePath before?",
                       "Restore your diary from a backup file in Files or iCloud Drive. You can also do this later in Settings.") {
                    RestoreButton(title: "Restore from a backup", pill: PillButton(main: true))
                }.tag(1)
            }
            step("location.fill", "Location while using",
                 "First allow location while you use the app.", ("Allow While Using", { Recorder.shared.requestWhenInUse() })).tag(1 + o)
            step("location.fill.viewfinder", "Location always",
                 "Then choose Always, so LifePath can keep recording with the app closed.", ("Allow Always", { Recorder.shared.requestAlways() })).tag(2 + o)
            step("hand.raised.fill", "Keep it running",
                 "Please don't swipe LifePath away in the app switcher. That stops it recording.", nil).tag(3 + o)
            step("figure.walk.motion", "Motion and notifications",
                 "Motion & Fitness lets LifePath notice when you set off and save battery while you're still. Notifications remind you weekly to refresh the app's signing and tell you when recording has stopped. Both are optional.",
                 ("Allow Motion and Notifications", {
                     CMMotionActivityManager().queryActivityStarting(from: .now.addingTimeInterval(-60), to: .now, to: .main) { _, _ in }
                     UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
                 })).tag(4 + o)
            step("checkmark", "Ready", "LifePath is set up.", ("Start", { settings.onboarded = true; Recorder.shared.start(); SigningReminder.schedule() })).tag(5 + o)
        }
        .tabViewStyle(.page)
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .background(Color.page)
        .onAppear { if offerRestore == nil { offerRestore = (try? Recorder.shared.diaryForImport()?.lastPoint()) == nil } }
    }

    private func step(_ symbol: String, _ title: String, _ text: String, _ action: (String, () -> Void)?) -> some View {
        screen(symbol, title, text) { if let action { Button(action.0, action: action.1).buttonStyle(PillButton(main: true)) } }
    }

    private func screen<Control: View>(_ symbol: String, _ title: String, _ text: String, @ViewBuilder _ control: () -> Control) -> some View {
        let control = control()
        return GeometryReader { g in
            ScrollView {   // at accessibility sizes the page scrolls, the button included
                VStack(spacing: 14) {
                    Image(systemName: symbol).font(.system(size: 40, weight: .semibold)).foregroundStyle(Color.satsuma)
                        .frame(width: 92, height: 92)
                        .background(Color.satsuma.opacity(0.14), in: .rect(cornerRadius: 26, style: .continuous))
                        .padding(.bottom, 12)
                        .accessibilityHidden(true)
                    Text(title).font(.display(28, relativeTo: .title)).foregroundStyle(Color.ink).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    Text(text).foregroundStyle(Color.muted).multilineTextAlignment(.center)
                    control.padding(.top, 14)
                }
                .padding(.horizontal, 28).padding(.bottom, 60)   // clear of the page dots
                .frame(maxWidth: .infinity, minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
