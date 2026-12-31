import SwiftUI
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// The Hub's own pages, shared with the Mac app. They show the paired computer's Hub, or this device's own when there is none.
enum HubPage: String, CaseIterable, Identifiable {
    case today, calendar, workouts, progress, coach, community, exercises, archive, food, exports
    var id: String { rawValue }
    var title: String { self == .exercises ? "Notes" : self == .exports ? "Files" : self == .coach ? "Plan" : rawValue.capitalized }
    var icon: String {
        switch self {
        case .today: "sun.max.fill"
        case .calendar: "calendar"
        case .workouts: "dumbbell.fill"
        case .progress: "chart.line.uptrend.xyaxis"
        case .coach: "list.bullet.clipboard.fill"
        case .community: "person.2.fill"
        case .exercises: "note.text"
        case .archive: "archivebox.fill"
        case .food: "fork.knife"
        case .exports: "square.and.arrow.up"
        }
    }
}

/// Nothing to do on a phone. See the Mac app.
struct QuitsWhileOpen: View { var body: some View { Color.clear } }

/// The way in from the Dashboard: whether Speediance is signed in, and every page.
struct HubLinks<Nearby: View>: View {
    let remote: Remote
    @ViewBuilder let nearby: Nearby
    @State private var signingOut = false
    @ObservedObject private var hub = HubModel.shared
    @State private var page: HubPage?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 14) {
            if hub.loaded("account"), !hub.connected {
                GMCard {
                    SectionTitle("Sign in to Speediance", "person.crop.circle.badge.exclamationmark", color: GMTheme.amber)
                    Text(hub.onPhone ? "Your workouts, calendar and history, right on this device. No computer is needed."
                         : "Your computer isn’t signed in to Speediance yet. Sign in here once, and both are signed in.")
                        .font(.subheadline).foregroundStyle(GMTheme.textMuted)
                    BigBtn("Sign in", GMTheme.green) { hub.signingIn = true }.accessibilityIdentifier("speedianceSignIn")
                }
            }
            nearby
            GMCard {
                SectionTitle("Your training", "square.grid.2x2.fill")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: size.isAccessibilitySize ? 1 : 2), spacing: 10) {
                    ForEach(HubPage.allCases) { p in
                        Button { page = p } label: {
                            HStack(spacing: 10) {
                                Image(systemName: p.icon).foregroundStyle(GMTheme.green).frame(width: 24)
                                Text(p.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12).frame(minHeight: 50).background(GMTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("hub-\(p.rawValue)")
                    }
                }
                if hub.onPhone, hub.connected {
                    Button("Sign out of Speediance") { signingOut = true }.font(.footnote.bold()).foregroundStyle(GMTheme.textMuted).frame(minHeight: 44)
                        .accessibilityIdentifier("speedianceSignOut")
                }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            await hub.attempt { try await hub.refreshAccount() }
            await remote.shareSignIn()
            await catchUp()
            await hub.watchForSignIn()
        }
        .onChange(of: hub.connected) { was, now in if now, !was { Task { await remote.signedIn(); await catchUp() } } }
        .alert("Sign out of Speediance?", isPresented: $signingOut) {
            Button("Sign out", role: .destructive) { Task { await remote.signOutOfPhone() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your notes, food and records stay on this device.") }
        .sheet(isPresented: Binding(get: { hub.signingIn && page == nil }, set: { hub.signingIn = $0 })) { HubSheet { SignInSheet(hub: hub) } }
        .fullScreenCover(item: $page) { HubScreen(page: $0) }
    }
}

private extension HubLinks {
    /// Brings in finished workouts once, so the Dashboard's numbers are right without opening Progress first.
    func catchUp() async {
        guard hub.connected else { return }
        await hub.attempt { try await hub.syncHistory(again: false) { await remote.refreshDashboard() } }
    }
}

/// Gives a shared Hub view the phone's colors and layout, and hides it in the app switcher.
struct HubSheet<Content: View>: View {
    @Environment(\.scenePhase) private var phase
    @ViewBuilder let content: Content
    var body: some View {
        content
            .environment(\.gmCompact, UIDevice.current.userInterfaceIdiom == .phone).environment(\.gmPalette, .original)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(AppBackgroundPalette.original.detailBackground.ignoresSafeArea())
            .tint(AppBackgroundPalette.original.accent).preferredColorScheme(.dark).privacySensitive()
            .overlay { if phase == .background { GMTheme.bg.ignoresSafeArea() } }
    }
}

struct HubScreen: View {
    @State var page: HubPage
    @ObservedObject private var hub = HubModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HubSheet {
            NavigationStack {
                Group {
                    switch page {
                    case .today: TodaySection(hub: hub, open: open)
                    case .calendar: CalendarSection(hub: hub, open: open)
                    case .workouts: WorkoutsSection(hub: hub, open: open)
                    case .progress: ProgressSection(hub: hub)
                    case .coach: CoachSection(hub: hub)
                    case .community: CommunitySection(hub: hub)
                    case .exercises: ExercisesSection(hub: hub)
                    case .archive: ArchiveSection(hub: hub)
                    case .food: FoodSection(hub: hub)
                    case .exports: Page { ExportsCard(hub: hub); VoiceCheckCard(hub: hub) }
                    }
                }
                .id(hub.generation)
                .background(AppBackgroundPalette.original.detailBackground)
                .safeAreaInset(edge: .bottom) { if !hub.notice.isEmpty { notice } }
                .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { if page != .workouts || hub.draft == nil || hub.draft == hub.savedDraft || hub.confirmClosingEditor("Close") { dismiss() } }
                            .accessibilityIdentifier("closeHub")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 14) {
                            if hub.working > 0 { ProgressView() }
                            Menu {
                                ForEach(HubPage.allCases) { p in Button { go(p) } label: { Label(p.title, systemImage: p.icon) } }
                            } label: { Image(systemName: "square.grid.2x2") }.accessibilityLabel("Other pages").accessibilityIdentifier("hubPages")
                        }
                    }
                }
            }
        }
        .task { if !hub.loaded("account") { await hub.attempt { try await hub.refreshAccount() } } }
        .sheet(isPresented: $hub.signingIn) { HubSheet { SignInSheet(hub: hub) } }
        .sheet(isPresented: Binding(get: { hub.shared != nil }, set: { if !$0, let file = hub.shared { try? FileManager.default.removeItem(at: file); hub.shared = nil } })) {
            if let file = hub.shared { ShareSheet(url: file) }
        }
        .alert(hub.question?.title ?? "", isPresented: Binding(get: { hub.question != nil }, set: { if !$0 { hub.question = nil } }), presenting: hub.question) { q in
            Button(q.button, role: .destructive) { hub.run(q.action) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func open(_ name: String) { if let p = HubPage(rawValue: name) { go(p) } }
    private func go(_ p: HubPage) { hub.notice = ""; page = p }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(hub.notice, systemImage: hub.noticeIsBad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout.weight(.medium)).foregroundStyle(hub.noticeIsBad ? MacTheme.amber : MacTheme.green)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hub.noticeIsBad, hub.notice.contains("Speediance"), hub.notice.localizedCaseInsensitiveContains("sign") { SignInButton(hub: hub) }
        }
        .padding(14).background(AppBackgroundPalette.original.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.bottom, 8).accessibilityIdentifier("hubNotice")
    }
}
