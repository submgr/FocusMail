import SwiftUI

enum Route: Hashable {
    case assistant
    case mail(String)
}

struct ContentView: View {
    @Environment(MailStore.self) private var store
    @Environment(TriageStore.self) private var triage
    @Environment(ChatStore.self) private var chats
    /// First launch shows the onboarding before anything else.
    @AppStorage("onboardingSeen") private var onboardingSeen = false

    var body: some View {
        ZStack {
            if onboardingSeen {
                Group {
                    switch store.phase {
                    case .loading: ProgressView()
                    case .signedOut: LoginView()
                    case .signedIn: MainShell()
                    }
                }
                .transition(.opacity)
            } else {
                OnboardingView {
                    withAnimation(.easeInOut(duration: 0.5)) { onboardingSeen = true }
                }
                .transition(.opacity.combined(with: .scale(scale: 1.04)))
            }
        }
        .onChange(of: store.phase) {
            if store.phase == .signedOut { triage.reset(); chats.reset() }
            if store.phase == .signedIn { chats.load() }
        }
    }
}

enum AppTab: Hashable { case mail, chats, home, calendar }

/// Three tabs: Mail (left) · Home with the agent (center) · Calendar planner (right).
struct MainShell: View {
    @Environment(MailStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(TriageStore.self) private var triage
    @Environment(ChatStore.self) private var chats
    @Environment(\.colorScheme) private var colorScheme
    @State private var tab: AppTab = .home
    /// Email opened in the Mail tab.
    @State private var mailID: String?
    /// Email opened from Home (cards / chat).
    @State private var homeMailID: String?
    @State private var showCompose = false
    @State private var showSettings = false

    var body: some View {
        TabView(selection: $tab) {
            Tab(L("Mail"), systemImage: "tray", value: AppTab.mail) {
                mailTab
            }
            .badge(store.unreadInbox)

            if chats.enabled {
                Tab(L("Chats"), systemImage: "bubble.left.and.bubble.right", value: AppTab.chats) {
                    ChatsTab()
                }
                .badge(chats.unreadTotal)
            }

            Tab(L("Home"), systemImage: "sparkles", value: AppTab.home) {
                homeTab
            }

            Tab(L("Calendar"), systemImage: "calendar", value: AppTab.calendar) {
                PlannerView()
                    .background(.background)
            }
        }
        .overlay(alignment: .top) { banner }
        .sheet(isPresented: $showCompose) { RichComposeView(mode: .new) }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .task { await store.autoRefreshLoop() }
        .task { await triage.sync() }
        .task { await chats.loop() }
        .onChange(of: tab) { chats.tabVisible = tab == .chats }
        .onChange(of: chats.enabled) {
            if chats.enabled { Task { await chats.sync() } } else if tab == .chats { tab = .home }
        }
        // Sort new emails after each refresh (only unseen ones go to AI).
        .onChange(of: store.lastRefresh) { Task { await triage.sync() } }
        .onChange(of: store.aiAccount) { Task { await triage.sync() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await store.refresh(silent: true) }
                chats.wake()
            }
        }
    }

    // MARK: Mail: list, or list + email side by side when wide

    private var mailTab: some View {
        GeometryReader { geo in
            if geo.size.width >= 760 {
                HStack(spacing: 0) {
                    mailList.frame(width: 340)
                    Divider()
                    Group {
                        if let id = mailID {
                            MailThreadView(id: id, showMenu: false, onMenu: {}, onClose: { mailID = nil },
                                           onOpenChat: openChat)
                                .id(id)
                        } else {
                            ContentUnavailableView(L("Pick an email"), systemImage: "envelope.open",
                                                   description: Text(L("Or go Home and let the assistant tell you what matters.")))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let id = mailID {
                MailThreadView(id: id, showMenu: true, onMenu: back, onClose: back,
                               menuIcon: "chevron.left", onOpenChat: openChat)
                    .id(id)
                    .background(.background)
                    .transition(.move(edge: .trailing))
                    .simultaneousGesture(backSwipe(back))
            } else {
                mailList.transition(.move(edge: .leading))
            }
        }
    }

    private var mailList: some View {
        SidebarView(
            route: mailID.map { .mail($0) } ?? .assistant,
            onSelect: { r in
                switch r {
                case .assistant: tab = .home
                case .mail(let id): withAnimation(.snappy) { mailID = id }
                }
            },
            onCompose: { showCompose = true },
            onSettings: { showSettings = true }
        )
        .background(.background)
    }

    private func back() { withAnimation(.snappy) { mailID = nil } }

    // MARK: Home: agent + cards

    @ViewBuilder
    private var homeTab: some View {
        Group {
            if let id = homeMailID {
                let close = { withAnimation(.snappy) { homeMailID = nil } }
                MailThreadView(id: id, showMenu: true, onMenu: close, onClose: close, menuIcon: "chevron.left")
                    .id(id)
                    .transition(.move(edge: .trailing))
                    .simultaneousGesture(backSwipe(close))
            } else {
                AssistantView(showMenu: true, onMenu: { showSettings = true }, menuIcon: "gearshape",
                              onCompose: { showCompose = true },
                              onOpenMail: { id in withAnimation(.snappy) { homeMailID = id } },
                              onOpenCalendar: { tab = .calendar })
                    // Photo background: Home always uses light-on-dark text.
                    .environment(\.systemColorScheme, colorScheme)
                    .environment(\.colorScheme, .dark)
                    .background { HomeBackground() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private func openChat() {
        mailID = nil
        homeMailID = nil
        tab = .home
    }

    /// Swipe right from the left side to go back.
    private func backSwipe(_ action: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 25).onEnded { v in
            guard v.startLocation.x < 60, v.translation.width > 80,
                  abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
            action()
        }
    }

    @ViewBuilder
    private var banner: some View {
        if let text = store.banner {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                Button { store.banner = nil } label: { Image(systemName: "xmark").font(.footnote.bold()) }
                    .buttonStyle(.plain)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task(id: text) {
                try? await Task.sleep(for: .seconds(8))
                if store.banner == text { store.banner = nil }
            }
        }
    }
}
