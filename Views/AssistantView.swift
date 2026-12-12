import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The "new chat" home screen: ask the (placeholder) AI about your mail.
struct AssistantView: View {
    @Environment(MailStore.self) private var store
    let showMenu: Bool
    let onMenu: () -> Void
    var menuIcon = "line.3.horizontal"
    let onCompose: () -> Void
    let onOpenMail: (String) -> Void
    var onOpenCalendar: () -> Void = {}

    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var attachments: [ChatAttachment] = []
    @State private var preparing = 0
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFiles = false
    @Environment(TriageStore.self) private var triage
    @State private var sheet: DutySheet?
    @Environment(\.systemColorScheme) private var systemScheme

    private let suggestions: [(title: String, subtitle: String)] = [
        ("What's urgent?", "show what needs me first"),
        ("Summarize my inbox", "a quick overview"),
        ("Who's waiting on me?", "emails asking me something"),
        ("Plan my email time", "small steps, no overwhelm"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            homeHeader
            if store.chat.isEmpty {
                home
            } else {
                transcript
            }

            if store.chat.isEmpty {
                suggestionCards
            }

            ComposerBar(text: $draft, placeholder: LF("Ask %@", store.memory.assistantName), leadingIcon: "plus",
                        leadingAction: onCompose, isBusy: store.isAnswering,
                        onStop: { store.stopAnswering() }, focus: $focused,
                        leadingMenu: AnyView(attachMenu),
                        attachments: attachments,
                        isPreparingAttachment: preparing > 0,
                        onRemoveAttachment: { id in attachments.removeAll { $0.id == id } }) {
                store.ask(draft, attachments: attachments)
                draft = ""
                attachments = []
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 5, matching: .images)
        .onChange(of: photoItems) {
            let items = photoItems
            photoItems = []
            for item in items {
                addAttachment(name: "Photo", type: .image) { try await item.loadTransferable(type: Data.self) }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                addAttachment(name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension)) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }
            }
        }
    }

    private var attachMenu: some View {
        Menu {
            Button(L("Photos"), systemImage: "photo.on.rectangle") { showPhotos = true }
            Button(L("Files (PDF, images)"), systemImage: "folder") { showFiles = true }
            Button(L("Paste image or PDF"), systemImage: "doc.on.clipboard") { paste() }
            Divider()
            Button(L("New email"), systemImage: "square.and.pencil", action: onCompose)
        } label: {
            CircleIcon(systemName: "plus")
        }
        .buttonStyle(.plain)
    }

    private func paste() {
        guard let file = Clipboard.pastedFile() else {
            store.banner = L("There's no image or PDF on the clipboard.")
            return
        }
        addAttachment(name: file.name, type: file.type) { file.data }
    }

    /// Loads + prepares (downscales images, reads PDF text) off the main thread.
    private func addAttachment(name: String, type: UTType?, load: @escaping @Sendable () async throws -> Data?) {
        guard attachments.count + preparing < 10 else {
            store.banner = "Up to 10 attachments per message."
            return
        }
        preparing += 1
        Task {
            do {
                guard let data = try await load() else { throw AttachmentError.unreadable(name) }
                let attachment = try await Task.detached { try AttachmentBuilder.make(data: data, name: name, type: type) }.value
                attachments.append(attachment)
            } catch {
                store.banner = error.localizedDescription
            }
            preparing -= 1
        }
    }

    // MARK: Home: what needs you, at a glance (built from saved sorting: no AI calls)

    private var me: MailAddress? {
        guard let account = store.account else { return nil }
        let name = triage.sent.first?.from?.name ?? ""
        return MailAddress(name: name, email: account.email)
    }

    private var homeHeader: some View {
        HStack(spacing: 8) {
            // Account lives here now: tap your avatar for account & settings.
            Button(action: onMenu) {
                Avatar(address: me, size: 34)
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            Spacer()
            // No title on the home screen; in a chat, the assistant's name opens the menu.
            if !store.chat.isEmpty {
                Menu {
                    Button(L("New chat"), systemImage: "square.and.pencil") { store.newChat() }
                    Button(L("Refresh mail"), systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.memory.assistantName).font(.headline)
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
                Spacer()
            }
            IconButton(systemName: "square.and.pencil", action: onCompose)
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: .now)
        let base = L(h < 5 ? "Hi, night owl" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening")
        let first = me.map(\.name).flatMap { $0.isEmpty ? nil : $0.split(separator: " ").first.map(String.init) }
        return first.map { "\(base), \($0)" } ?? base
    }

    private var home: some View {
        let needs = triage.items(.decision)
        let waiting = triage.items(.waiting)
        let promised = triage.items(.promised)
        let calm = triage.items(.nothing).count + triage.items(.resolved).count + triage.handled.count

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(greeting).font(.title2.weight(.bold))
                    Text(BenisVoice.greeting(needs: needs.count, waiting: waiting.count, promised: promised.count, tone: store.memory.tone))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                MeetingLine(onTap: onOpenCalendar)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    counter(needs.count, L("Needs you"), .duty(.decision))
                    counter(waiting.count, L("Waiting on others"), .duty(.waiting))
                    counter(triage.deadlines.count, L("Deadlines"), .deadlines)
                    counter(calm, L("Nothing to do"), .duty(.resolved))
                }

                if !triage.today.isEmpty {
                    todaySection
                }
                trackerSection
                if !triage.handled.isEmpty {
                    handledCard
                }
                sortingStatus
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.top, 14, for: .scrollContent)
        .contentMargins(.bottom, 20, for: .scrollContent)
        .softEdges(top: 28, bottom: 30)
        .refreshable { await store.refresh() }
        .sheet(item: $sheet) { which in
            DutyListView(sheet: which) { id in
                sheet = nil
                onOpenMail(id)
            }
            .environment(\.colorScheme, systemScheme)
        }
    }

    private func counter(_ n: Int, _ label: String, _ target: DutySheet) -> some View {
        Button { sheet = target } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(n)").font(.system(size: 26, weight: .bold)).monospacedDigit()
                Text(label).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("What to do today")).font(.headline).padding(.bottom, 6)
            ForEach(triage.today) { item in
                TodayRow(item: item) { onOpenMail(item.message.id) }
                if item.id != triage.today.last?.id { Divider().padding(.leading, 34) }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var trackerSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LF("Things %@ is keeping track of", store.memory.assistantName))
                .font(.headline)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 4)
            ForEach([Duty.decision, .promised, .waiting, .later, .resolved], id: \.self) { duty in
                Button { sheet = .duty(duty) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: duty.icon).font(.body).foregroundStyle(.secondary).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(duty.title).font(.subheadline.weight(.semibold))
                            Text(duty.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text("\(triage.items(duty).count)").font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if duty != .resolved { Divider().padding(.leading, 48) }
            }
        }
        .padding(.bottom, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.primary.opacity(0.12)))
    }

    private var handledCard: some View {
        let unread = triage.handled.filter { !$0.isRead }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("✨"))
                Text(LF("Handled by %@", store.memory.assistantName)).font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(triage.handled.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(BenisVoice.handled(triage.handled.count, tone: store.memory.tone))
                .font(.subheadline).foregroundStyle(.secondary)
            if !unread.isEmpty {
                Button {
                    let ids = unread.map(\.id)
                    Task { await store.markAllRead(ids); await triage.sync() }
                } label: {
                    Label(LF("Mark %@ as read", unread.count), systemImage: "checkmark.circle")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .aiGlowBorder(cornerRadius: 20)
    }

    @ViewBuilder
    private var sortingStatus: some View {
        if triage.isSorting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L("Sorting new emails…"))
            }
            .font(.caption).foregroundStyle(.secondary)
        } else if let error = triage.lastError {
            Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
        } else if store.aiAccount == nil {
            Text(L("Using simple rules. Connect your AI server for smarter sorting."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var suggestionCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions, id: \.title) { s in
                    Button { store.ask(L(s.title)) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L(s.title)).font(.subheadline.weight(.semibold))
                            Text(L(s.subtitle)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
        .softEdges(leading: 12, trailing: 24)
        .padding(.bottom, 8)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(store.chat) { msg in
                        ChatRow(message: msg, onOpenMail: onOpenMail).id(msg.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.vertical, 14, for: .scrollContent)
            .softEdges(top: 28, bottom: 30)
            .onChange(of: store.chat.last?.text) {
                proxy.scrollTo(store.chat.last?.id, anchor: .bottom)
            }
        }
    }
}

struct ChatRow: View {
    @Environment(MailStore.self) private var store
    let message: ChatMessage
    let onOpenMail: (String) -> Void
    @State private var openDraft = false
    @Environment(\.systemColorScheme) private var systemScheme

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { a in
                            AttachmentThumbnail(attachment: a, size: message.attachments.count == 1 ? 140 : 72)
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 60)
        case .assistant:
            VStack(alignment: .leading, spacing: 12) {
                let visible = message.visibleText
                if visible.isEmpty && message.draft == nil {
                    TypingDot()
                } else if !visible.isEmpty {
                    Text(markdown(visible))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let draft = message.draft {
                    DraftCard(draft: draft) { openDraft = true }
                        .sheet(isPresented: $openDraft) { composer(for: draft).environment(\.colorScheme, systemScheme) }
                }
                if !message.remembered.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(message.remembered, id: \.self) { fact in
                            Label(LF("Remembered: %@", fact), systemImage: "brain")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color.primary.opacity(0.05), in: Capsule())
                        }
                    }
                }
                let mails = message.mailIDs.compactMap(store.message)
                if !mails.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(mails) { m in
                            MailCard(message: m) { onOpenMail(m.id) }
                            if m.id != mails.last?.id { Divider().padding(.leading, 56) }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.12)))
                }
                if !message.isStreaming {
                    HStack(spacing: 14) {
                        Button { Clipboard.copy(message.visibleText) } label: { Image(systemName: "doc.on.doc") }
                        Button { } label: { Image(systemName: "hand.thumbsup") }
                        Button { } label: { Image(systemName: "hand.thumbsdown") }
                        PlaceholderBadge()
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

extension ChatRow {
    @ViewBuilder
    func composer(for draft: EmailDraft) -> some View {
        if let id = draft.replyToID, let original = store.message(id) {
            RichComposeView(mode: .reply(id: id, name: original.senderName, replyAll: false),
                            initialText: draft.body, fromAI: true)
        } else {
            RichComposeView(mode: .new, initialText: draft.body, initialTo: draft.to,
                            initialSubject: draft.subject, fromAI: true)
        }
    }
}

/// An email the AI wrote in chat.
struct DraftCard: View {
    @Environment(MailStore.self) private var store
    let draft: EmailDraft
    let open: () -> Void

    private var recipients: String {
        if let id = draft.replyToID, let m = store.message(id) { return LF("Reply to %@", m.senderName) }
        let names = draft.to.map { $0.name.isEmpty ? $0.email : $0.name }
        return names.isEmpty ? L("No recipient yet") : LF("To %@", names.joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "envelope").foregroundStyle(.secondary)
                Text(recipients).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
            }
            if !draft.subject.isEmpty {
                Text(draft.subject).font(.subheadline.weight(.medium))
            }
            Text(draft.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(8)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button(action: open) {
                    Label(L("Open in editor"), systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .foregroundStyle(.background)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                Button { Clipboard.copy(draft.body) } label: {
                    Image(systemName: "doc.on.doc").font(.subheadline).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.12)))
    }
}

struct MailCard: View {
    @Environment(MailStore.self) private var store
    let message: MailMessage
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Avatar(address: message.from, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(message.senderName).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(message.received.mailTimestamp).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(message.displaySubject).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Home pieces

enum DutySheet: Identifiable, Hashable {
    case duty(Duty)
    case deadlines
    var id: String { switch self { case .duty(let d): d.rawValue; case .deadlines: "deadlines" } }
}

/// One concrete action on Home, with a tick to mark it done.
struct TodayRow: View {
    @Environment(TriageStore.self) private var triage
    let item: TrackedItem
    let open: () -> Void

    private var icon: String {
        switch item.duty {
        case .promised: "hand.raised"
        case .waiting: "clock"
        default: "arrowshape.turn.up.left"
        }
    }

    private var title: String {
        if !item.action.isEmpty { return item.action }
        switch item.duty {
        case .promised: return LF("Do what you promised %@", item.person)
        case .waiting: return LF("Follow up with %@", item.person)
        default: return LF("Reply to %@", item.person)
        }
    }

    private var detail: String {
        if item.duty == .waiting {
            let days = Calendar.current.dateComponents([.day], from: item.message.received, to: .now).day ?? 0
            return days >= 1 ? LF("No reply for %@", countText(days, ("day", "days"), ("день", "дня", "дней"))) : LF("Sent %@", item.message.received.mailTimestamp)
        }
        return item.summary.isEmpty ? "\(item.message.senderName) · \(item.message.displaySubject)" : item.summary
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.body).foregroundStyle(.secondary).frame(width: 22).padding(.top, 2)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    if let due = item.deadline {
                        Text(LF("Due %@", due.formatted(.dateTime.locale(AppLanguage.shared.locale).weekday(.abbreviated).day().month(.abbreviated))))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(due < Date().addingTimeInterval(86400) ? Color.red : Color.orange)
                            .padding(.top, 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                withAnimation(.snappy) { triage.markDone(item) }
            } label: {
                Image(systemName: "circle").font(.title3).foregroundStyle(Color.primary.opacity(0.3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Mark done"))
        }
        .padding(.vertical, 10)
    }
}

/// Everything in one category, with Done / Bring back.
struct DutyListView: View {
    @Environment(TriageStore.self) private var triage
    @Environment(\.dismiss) private var dismiss
    let sheet: DutySheet
    let onOpenMail: (String) -> Void

    private var title: String { if case .duty(let d) = sheet { d.title } else { L("Deadlines") } }
    private var items: [TrackedItem] {
        switch sheet {
        case .duty(.resolved): triage.items(.resolved) + triage.items(.nothing)
        case .duty(let d): triage.items(d)
        case .deadlines: triage.deadlines
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty {
                    Text(L("Nothing here 🌿")).foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    Button { onOpenMail(item.message.id) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            SenderLogo(address: item.message.from, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.person).font(.footnote).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.message.received.mailTimestamp).font(.footnote).foregroundStyle(.secondary)
                                }
                                Text(item.action.isEmpty ? item.message.displaySubject : item.action)
                                    .font(.subheadline.weight(.semibold))
                                if !item.summary.isEmpty {
                                    Text(item.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        if item.duty == .resolved || item.duty == .nothing {
                            Button(L("Bring back")) { triage.reopen(item) }.tint(.orange)
                        } else {
                            Button(L("Done")) { triage.markDone(item) }.tint(.green)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } }
            }
        }
    }
}

/// Thin line on Home: "Standup in 12 min" / "Now: Design review · until 15:00".
struct MeetingLine: View {
    @Environment(PlannerStore.self) private var planner
    var onTap: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let e = planner.upcoming(now: context.date) {
                line(e, now: context.date)
            }
        }
        .task {
            // Today's calendar, refreshed every 10 minutes while Home is visible.
            while !Task.isCancelled {
                await planner.load(weekOf: .now, force: true)
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    private func line(_ e: CalendarEvent, now: Date) -> some View {
        let minutes = Int(ceil(e.start.timeIntervalSince(now) / 60))
        let running = minutes <= 0
        let urgent = !running && minutes <= 10
        let time = e.start.text(date: .omitted, time: .shortened)
        let text: String = running
            ? LF("Now: %@ · until %@", e.title, e.end.text(date: .omitted, time: .shortened))
            : minutes < 60 ? LF("%@ in %@ min", e.title, minutes) : LF("%@ at %@", e.title, time)

        return HStack(spacing: 8) {
            Capsule().fill(e.color.swiftUI).frame(width: 3, height: 14)
            Image(systemName: running ? "dot.radiowaves.left.and.right" : "calendar")
                .font(.caption.weight(.semibold))
                .foregroundStyle(urgent ? .orange : .secondary)
            Text(text)
                .font(.footnote.weight(urgent || running ? .semibold : .regular))
                .lineLimit(1)
                .foregroundStyle(urgent ? .orange : .primary)
            Spacer(minLength: 4)
            if let url = e.joinURL {
                Link(L("Join"), destination: url)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.brand)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture(perform: onTap)
        .transition(.opacity)
    }
}
