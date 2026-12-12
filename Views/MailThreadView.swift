import SwiftUI
import QuickLook

/// An email conversation shown like a chat: AI summary on top, earlier messages as
/// compact cards (yours on the right), the opened email in full, and a reply box.
struct MailThreadView: View {
    @Environment(MailStore.self) private var store
    let id: String
    let showMenu: Bool
    let onMenu: () -> Void
    let onClose: () -> Void
    var menuIcon = "line.3.horizontal"
    /// "Ask AI about this" jumps to the chat.
    var onOpenChat: (() -> Void)? = nil

    @State private var reply = ""
    /// Last text the AI put in the reply box (so we only learn from the user's own writing).
    @State private var aiDraft = ""
    @State private var isSending = false
    @State private var isDrafting = false
    @State private var draftStatus = ""
    @State private var draftDone = 0
    @State private var confirmSend = false
    @State private var sendError: String?
    @State private var showFullEmail = false
    @State private var showRemoteImages = false
    @State private var showAllEarlier = false
    @State private var expanded: Set<String> = []
    @State private var previewURL: URL?
    @State private var loadingAttachment: String?
    @State private var richReply: RichComposeView.Mode?
    @FocusState private var focused: Bool
    @Environment(TriageStore.self) private var triage

    var body: some View {
        VStack(spacing: 0) {
            TopBar(showMenu: showMenu, onMenu: onMenu, menuIcon: menuIcon) {
                Text(store.message(id)?.senderName ?? L("Mail")).font(.headline).lineLimit(1)
            } trailing: {
                if let m = store.message(id) {
                    Menu {
                        Button(L("Mark as unread"), systemImage: "envelope.badge") {
                            Task { await store.setRead(false, id: id) }
                        }
                        Button(L("Copy text"), systemImage: "doc.on.doc") { Clipboard.copy(m.cleanBody) }
                        Button(L("Delete"), systemImage: "trash", role: .destructive) {
                            Task { await store.delete(id); onClose() }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 18, weight: .medium)).frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let m = store.message(id) {
                content(m)
            } else {
                ContentUnavailableView(L("Message not available"), systemImage: "envelope",
                                       description: Text(L("It may have been moved or deleted.")))
            }
        }
        .task(id: id) {
            triage.noteOpened(id)
            await store.open(id)
        }
        .quickLookPreview($previewURL)
        .sheet(isPresented: Binding(get: { richReply != nil }, set: { if !$0 { richReply = nil } })) {
            if let mode = richReply {
                RichComposeView(mode: mode, initialText: reply, fromAI: !aiDraft.isEmpty && reply == aiDraft)
            }
        }
        .alert(L("Couldn't send"), isPresented: Binding(get: { sendError != nil }, set: { if !$0 { sendError = nil } })) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(sendError ?? "")
        }
    }

    // MARK: Layout

    @ViewBuilder
    private func content(_ m: MailMessage) -> some View {
        let thread = store.thread(for: m)
        let index = thread.firstIndex(where: { $0.id == m.id }) ?? thread.count - 1
        let earlier = Array(thread.prefix(index))
        let later = Array(thread.suffix(from: min(index + 1, thread.count)))

        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m.displaySubject)
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                    if thread.count > 1 {
                        Label(LF("%@ messages in this conversation", thread.count), systemImage: "bubble.left.and.bubble.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    summaryCard(m)
                        .padding(.vertical, 6)

                    earlierMessages(earlier)

                    currentMessage(m, inThread: thread.count > 1)
                        .id("current")

                    ForEach(later) { threadCard($0) }

                    ForEach(Array((store.sentReplies[id] ?? []).enumerated()), id: \.offset) { _, text in
                        myBubble(text: text, footer: L("Reply sent"))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.vertical, 12, for: .scrollContent)
            .softEdges(top: 26, bottom: 26)
            .onChange(of: thread.count) {
                if !earlier.isEmpty { proxy.scrollTo("current", anchor: .top) }
            }
        }

        if !store.folder.showsRecipients {
            if reply.isEmpty, (store.sentReplies[m.id] ?? []).isEmpty, triage.duty(ofMessage: m.id) == .decision,
               let nudge = BenisVoice.opened(triage.openCounts[m.id] ?? 0, name: m.from?.firstName ?? L("They"), tone: store.memory.tone) {
                Button { draft(.general, for: m) } label: {
                    Label(nudge, systemImage: "sparkles")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.top, 6)
            }
            quickReplies(m)
            ComposerBar(text: $reply, placeholder: LF("Reply to %@", m.from?.firstName ?? L("sender")),
                        leadingIcon: "sparkles", leadingAction: { draft(.general, for: m) },
                        isBusy: isSending || isDrafting,
                        aiWorking: isDrafting,
                        aiStatus: draftStatus,
                        focus: $focused) {
                confirmSend = true
            }
            .sensoryFeedback(.success, trigger: draftDone)
            .confirmationDialog(L("Send this reply?"), isPresented: $confirmSend, titleVisibility: .visible) {
                Button(LF("Reply to %@", m.senderName)) { send(replyAll: false) }
                if !m.cc.isEmpty || m.to.count > 1 {
                    Button(L("Reply all")) { send(replyAll: true) }
                }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text(reply.snippet(140))
            }
        }
    }

    /// Long threads: show first + last earlier message, collapse the middle.
    @ViewBuilder
    private func earlierMessages(_ earlier: [MailMessage]) -> some View {
        if earlier.count > 3 && !showAllEarlier {
            threadCard(earlier[0])
            Button {
                withAnimation(.snappy) { showAllEarlier = true }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                    Text(LF("%@ earlier messages", earlier.count - 2))
                }
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            threadCard(earlier[earlier.count - 1])
        } else {
            ForEach(earlier) { threadCard($0) }
        }
    }

    // MARK: Thread cards

    @ViewBuilder
    private func threadCard(_ t: MailMessage) -> some View {
        let text = t.uniqueText ?? t.body ?? t.preview   // cleaned once when the thread loaded
        let isOpen = expanded.contains(t.id)
        if store.isMine(t) {
            myBubble(text: isOpen ? text : text.snippet(220), footer: LF("You · %@", t.received.mailTimestamp))
                .onTapGesture { toggle(t.id) }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Avatar(address: t.from, size: 28)
                    Text(t.senderName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if t.hasAttachments { Image(systemName: "paperclip").font(.caption).foregroundStyle(.secondary) }
                    Text(t.received.mailTimestamp).font(.caption).foregroundStyle(.secondary)
                }
                Text(isOpen ? text : text.snippet(220))
                    .font(.callout)
                    .foregroundStyle(isOpen ? .primary : .secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.1)))
            .contentShape(Rectangle())
            .onTapGesture { toggle(t.id) }
        }
    }

    private func myBubble(text: String, footer: String) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(text)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .textSelection(.enabled)
            Text(footer).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 40)
    }

    private func toggle(_ id: String) {
        withAnimation(.snappy) {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        }
    }

    // MARK: The opened email

    private func currentMessage(_ m: MailMessage, inThread: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header(m)
            if !m.visibleAttachments.isEmpty {
                attachmentsRow(m)
            }
            emailBody(m, inThread: inThread)
        }
    }

    @ViewBuilder
    private func emailBody(_ m: MailMessage, inThread: Bool) -> some View {
        if m.body == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Loading message…")).foregroundStyle(.secondary)
            }
        } else {
            let fullHTML = store.renderedHTML[m.id] ?? m.htmlBody
            let uniqueHTML = store.renderedUniqueHTML[m.id] ?? m.uniqueHTML
            // In a thread, show only the new part (the rest is above). "Show full email" reveals quotes.
            let useUnique = inThread && !showFullEmail
            let html = useUnique ? (uniqueHTML ?? fullHTML) : fullHTML
            let allowRemote = store.loadRemoteImages || showRemoteImages

            if let html {
                if !allowRemote && ((useUnique && uniqueHTML != nil ? store.remoteImagesUnique[m.id] : store.remoteImages[m.id]) ?? false) {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash").foregroundStyle(.secondary)
                        Text(L("Images hidden for privacy")).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Show images")) { showRemoteImages = true }
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                }
                EmailHTMLView(html: html, allowRemote: allowRemote)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.1)))
            } else {
                let text = useUnique ? (m.uniqueText ?? m.body ?? "") : (m.body ?? m.preview)
                Text(text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if inThread && (uniqueHTML != nil || m.uniqueText != nil) {
                Button(L(showFullEmail ? "Hide quoted text" : "Show full email")) {
                    withAnimation(.snappy) { showFullEmail.toggle() }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func header(_ m: MailMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(address: m.from, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(m.senderName).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(m.received.text(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let email = m.from?.email, !email.isEmpty {
                    Text(email).font(.caption).foregroundStyle(.secondary)
                }
                let to = m.to.isEmpty ? m.displayTo : m.to.map(\.display).joined(separator: ", ")
                if !to.isEmpty {
                    Text(LF("To: %@", to)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !m.cc.isEmpty {
                    Text(LF("Cc: %@", m.cc.map(\.display).joined(separator: ", ")))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    // MARK: Attachments

    private func attachmentsRow(_ m: MailMessage) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(m.visibleAttachments) { a in
                    Button { open(a) } label: {
                        MailAttachmentTile(attachment: a, thumbnail: store.attachmentThumbs[a.id],
                                           isLoading: loadingAttachment == a.id)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(L("Open"), systemImage: "eye") { open(a) }
                        if a.isImage || a.isPDF {
                            Button(L("Ask AI about this"), systemImage: "sparkles") { askAI(a, m) }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .task(id: m.id) {
            for a in m.visibleAttachments where a.isImage {
                await store.loadThumbnail(a)
            }
        }
    }

    private func open(_ a: MailAttachment) {
        loadingAttachment = a.id
        Task {
            do {
                previewURL = try await store.attachmentFile(a)
            } catch {
                store.banner = "Couldn't open “\(a.name)”: \(error.localizedDescription)"
            }
            loadingAttachment = nil
        }
    }

    private func askAI(_ a: MailAttachment, _ m: MailMessage) {
        loadingAttachment = a.id
        Task {
            do {
                try await store.askAI(about: a, in: m)
                (onOpenChat ?? onClose)() // jump to the assistant chat
            } catch {
                store.banner = error.localizedDescription
            }
            loadingAttachment = nil
        }
    }

    // MARK: AI

    private func summaryCard(_ m: MailMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                    Text(L("Summary"))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AIGlow.linear)
                Spacer()
                PriorityChip(priority: store.priority(of: m))
                PlaceholderBadge()
            }
            if let summary = store.summaries[id] {
                Text(summary)
                    .font(.callout)
                    .textSelection(.enabled)
                    .transition(.opacity)
            } else {
                Text(L("Reading this email for you, one moment please…"))
                    .font(.callout)
                    .redacted(reason: .placeholder)
            }
        }
        .padding(14)
        .aiGlowBorder()
        .animation(.easeOut(duration: 0.3), value: store.summaries[id])
    }

    private func quickReplies(_ m: MailMessage) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    richReply = .reply(id: m.id, name: m.senderName, replyAll: false)
                } label: {
                    Label(L("Rich reply"), systemImage: "sparkles")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AIGlow.linear)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .aiGlowBorder(cornerRadius: 999)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 4)
                ForEach(ReplyIntent.allCases) { intent in
                    Button { draft(intent, for: m) } label: {
                        Text(intent.label)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .overlay(Capsule().stroke(Color.primary.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 6)
    }

    private func draft(_ intent: ReplyIntent, for m: MailMessage) {
        let notes = aiDraft.isEmpty || reply != aiDraft ? reply.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        draftStatus = LF(notes.isEmpty ? "%@ is writing a reply…" : "%@ is polishing your text…", store.memory.assistantName)
        isDrafting = true
        Task {
            do {
                let text = try await store.assistant.draftReply(to: m, intent: intent, notes: notes)
                withAnimation(.easeInOut(duration: 0.35)) { reply = text }
                aiDraft = text
                draftDone += 1
                focused = true
            } catch {
                store.banner = error.localizedDescription
            }
            isDrafting = false
        }
    }

    private func send(replyAll: Bool) {
        let text = reply
        isSending = true
        Task {
            do {
                try await store.reply(to: id, text: text, replyAll: replyAll)
                // Learn the user's style only from text they wrote themselves.
                if aiDraft.isEmpty || !text.contains(aiDraft.prefix(40)) {
                    let original = store.message(id)
                    store.learnFromSent(text, replyingTo: original, recipient: original?.from?.email)
                }
                reply = ""
                aiDraft = ""
            } catch {
                sendError = error.localizedDescription
            }
            isSending = false
        }
    }
}

/// An attachment: photo thumbnail for images, icon + name + size for files.
struct MailAttachmentTile: View {
    let attachment: MailAttachment
    let thumbnail: Data?
    let isLoading: Bool

    var body: some View {
        Group {
            if let thumbnail, let cg = AttachmentBuilder.cgImage(thumbnail) {
                Image(decorative: cg, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 120, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                HStack(spacing: 10) {
                    Image(systemName: attachment.icon)
                        .font(.title3)
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(attachment.name).font(.footnote.weight(.medium)).lineLimit(1)
                        Text(attachment.sizeText).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 150, alignment: .leading)
                }
                .padding(8)
                .frame(height: 90 / 1.6)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.12)))
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
                    .padding(8)
                    .background(.regularMaterial, in: Circle())
            }
        }
    }
}
