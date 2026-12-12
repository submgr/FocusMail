import SwiftUI

struct SettingsView: View {
    @Environment(MailStore.self) private var store
    @Environment(ChatStore.self) private var chats
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSignOut = false
    @State private var showWrapped = false
    @State private var showOnboarding = false

    var body: some View {
        NavigationStack {
            List {
                if let a = store.account {
                    Section(L("Account")) {
                        LabeledContent(L("Email"), value: a.email)
                        LabeledContent(L("Username"), value: a.username)
                        LabeledContent(L("Server"), value: a.serverURL.host ?? "")
                    }
                }

                Section {
                    Toggle(L("Add signature"), isOn: Binding(get: { store.signatureEnabled }, set: { store.signatureEnabled = $0 }))
                    if store.signatureEnabled {
                        TextField(L("Your signature"), text: Binding(get: { store.signature }, set: { store.signature = $0 }), axis: .vertical)
                            .lineLimit(3...8)
                    }
                } header: {
                    Text(L("Signature"))
                } footer: {
                    Text(L("Added at the end of every email and reply you send, including rich emails."))
                }

                Section(L("Language")) {
                    Picker(L("App language"), selection: Binding(
                        get: { AppLanguage.shared.code },
                        set: { AppLanguage.shared.code = $0 }
                    )) {
                        Text(L("Same as device")).tag("")
                        Text(verbatim: "English").tag("en")
                        Text(verbatim: "Русский").tag("ru")
                    }
                }

                Section(L("AI")) {
                    NavigationLink {
                        MrBenisView()
                    } label: {
                        HStack {
                            Label(store.memory.assistantName, systemImage: "person.crop.circle.badge.checkmark")
                            Spacer()
                            if !store.memory.onboardingDone {
                                Text(L("Teach your style")).foregroundStyle(.secondary)
                            }
                        }
                    }
                    NavigationLink {
                        AIAccountView()
                    } label: {
                        HStack {
                            Label(L("Account"), systemImage: "sparkles")
                            Spacer()
                            Text(L(store.aiAccount == nil ? "Not connected" : "Connected"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Button { showWrapped = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "gift.fill")
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(AIGlow.diagonal, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Inbox Wrapped").font(.body.weight(.semibold))
                                Text(L("Your week in email, ready to share")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section {
                    Button { showOnboarding = true } label: {
                        Label(L("Replay onboarding"), systemImage: "play.rectangle.on.rectangle")
                    }
                } header: {
                    Text(L("Demo"))
                } footer: {
                    Text(L("Shows the welcome screens again. Nothing is reset."))
                }

                Section {
                    Toggle(isOn: Binding(get: { chats.enabled }, set: { chats.enabled = $0 })) {
                        Label(L("Encrypted chats"), systemImage: "lock.bubble")
                    }
                } header: {
                    Text(L("Experimental"))
                } footer: {
                    Text(L("Adds a Chats tab: a messenger for people who use Focus Mail. Messages travel as emails through your mail server but are end-to-end encrypted, so the server sees who and when, not what. Check your company's rules first: some companies must archive and scan all email."))
                }

                Section {
                    Toggle(L("Load remote images"), isOn: Binding(
                        get: { store.loadRemoteImages },
                        set: { store.loadRemoteImages = $0 }
                    ))
                } header: {
                    Text(L("Privacy"))
                } footer: {
                    Text(L("Images from the internet can tell the sender when you opened an email. When off, tap “Show images” in an email to load them once."))
                }

                Section(L("Status")) {
                    LabeledContent(L("Unread in Inbox"), value: "\(store.unreadInbox)")
                    LabeledContent(L("Last update"),
                                   value: store.lastRefresh?.text(date: .omitted, time: .standard) ?? L("Never"))
                    Button(L("Refresh now")) { Task { await store.refresh() } }
                    Text(L("While the app is open, mail is checked every minute."))
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section {
                    if store.log.isEmpty {
                        Text(L("No activity yet")).foregroundStyle(.secondary)
                    }
                    ForEach(store.log.suffix(60).reversed()) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.text).font(.caption.monospaced())
                            Text(line.date.text(date: .omitted, time: .standard))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    HStack {
                        Text(L("Connection log"))
                        Spacer()
                        Button(L("Copy")) {
                            Clipboard.copy(store.log.map { "\($0.date.text(date: .omitted, time: .standard)) \($0.text)" }
                                .joined(separator: "\n"))
                        }
                        .font(.caption)
                    }
                }

                Section {
                    Button(L("Sign out"), role: .destructive) { confirmSignOut = true }
                }
            }
            .wrappedPresentation(isPresented: $showWrapped)
            .onboardingReplay(isPresented: $showOnboarding)
            .navigationTitle(L("Settings"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Done")) { dismiss() }
                }
            }
            .confirmationDialog(L("Sign out of this mailbox?"), isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button(L("Sign out"), role: .destructive) {
                    dismiss()
                    store.signOut()
                }
            }
        }
    }
}

private extension View {
    /// Plays the first-launch onboarding again, full screen, for demos.
    func onboardingReplay(isPresented: Binding<Bool>) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) { OnboardingView { isPresented.wrappedValue = false } }
        #else
        sheet(isPresented: isPresented) {
            OnboardingView { isPresented.wrappedValue = false }.frame(minWidth: 440, minHeight: 760)
        }
        #endif
    }
}
