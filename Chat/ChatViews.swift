import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Chats tab: list + conversation (side by side when wide).
struct ChatsTab: View {
    @Environment(ChatStore.self) private var chats
    @State private var selected: String?
    @State private var showNew = false

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 760 {
                HStack(spacing: 0) {
                    ChatListView(selected: $selected, showNew: $showNew).frame(width: 340)
                    Divider()
                    Group {
                        if let selected {
                            ConversationView(peerEmail: selected, onBack: nil).id(selected)
                        } else {
                            ContentUnavailableView(L("Pick a chat"), systemImage: "lock.bubble",
                                                   description: Text(L("Messages are end-to-end encrypted.")))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let selected {
                ConversationView(peerEmail: selected, onBack: { withAnimation(.snappy) { self.selected = nil } })
                    .id(selected)
                    .transition(.move(edge: .trailing))
            } else {
                ChatListView(selected: $selected, showNew: $showNew)
                    .transition(.move(edge: .leading))
            }
        }
        .background(.background)
        .sheet(isPresented: $showNew) {
            NewChatSheet { email in selected = email }
        }
    }
}

// MARK: - List

struct ChatListView: View {
    @Environment(ChatStore.self) private var chats
    @Binding var selected: String?
    @Binding var showNew: Bool
    /// Spinner only for syncs that take a while (quick ones would make the title flicker).
    @State private var showSpinner = false

    private func titleRow(_ style: Font.TextStyle) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(L("Chats"))
            Text(L("End-to-end encrypted"))
                .italic()
                .foregroundStyle(Color.primary.opacity(0.35))
                .opacity(showSpinner ? 0 : 1)
                .blur(radius: showSpinner ? 6 : 0)
                .overlay(alignment: .leading) {
                    ProgressView()
                        .controlSize(.regular)
                        .opacity(showSpinner ? 1 : 0)
                        .scaleEffect(showSpinner ? 1 : 0.6)
                }
        }
        .font(.system(style, weight: .bold))
        .lineLimit(1)
        .fixedSize()
        .animation(.easeInOut(duration: 0.35), value: showSpinner)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                // "Chats  End-to-end encrypted" on one line, same size; the second part turns into a spinner while loading.
                ViewThatFits(in: .horizontal) {
                    titleRow(.largeTitle)
                    titleRow(.title)
                    titleRow(.title2)
                }
                Spacer()
                IconButton(systemName: "square.and.pencil") { showNew = true }
            }
            .padding(.leading, 20)
            .padding(.trailing, 10)
            .padding(.top, 10)
            .task(id: chats.isSyncing) {
                if chats.isSyncing {
                    try? await Task.sleep(for: .milliseconds(600))
                    if chats.isSyncing { showSpinner = true }
                } else if showSpinner {
                    try? await Task.sleep(for: .milliseconds(500))
                    showSpinner = false
                }
            }

            if let error = chats.setupError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .padding(.horizontal, 20).padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(chats.conversations.filter { $0.state == .incoming }) { peer in
                        InviteCard(peer: peer) { selected = peer.email }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    ForEach(chats.conversations.filter { $0.state != .incoming }) { peer in
                        Button { withAnimation(.snappy) { selected = peer.email } } label: {
                            ChatRowView(peer: peer, selected: selected == peer.email)
                        }
                        .buttonStyle(.plain)
                    }
                    if chats.peers.isEmpty {
                        emptyState
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
            }
            .contentMargins(.bottom, 20, for: .scrollContent)
            .softEdges(top: 24, bottom: 30)
            .refreshable { await chats.sync() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.bubble").font(.system(size: 44)).foregroundStyle(.secondary)
            Text(L("Private chats over your email")).font(.headline)
            Text(L("Messages travel through your mail server, but they're encrypted on your device. The server can see who you write to and when, never what. The other person needs Focus Mail too."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button { showNew = true } label: {
                Label(L("Start a chat"), systemImage: "plus")
                    .font(.headline)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .foregroundStyle(.white)
                    .background(Color.brand.gradient, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(30)
    }
}

struct ChatRowView: View {
    @Environment(ChatStore.self) private var chats
    let peer: ChatPeer
    let selected: Bool

    var body: some View {
        let last = chats.lastLine(peer.email)
        let unread = chats.unread(peer.email)
        HStack(alignment: .top, spacing: 12) {
            Avatar(address: peer.address, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(peer.display).font(.body.weight(unread > 0 ? .semibold : .regular)).lineLimit(1)
                    if peer.verified { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.green) }
                    Spacer()
                    if let last { Text(last.date.mailTimestamp).font(.footnote).foregroundStyle(.secondary) }
                }
                HStack(alignment: .top) {
                    Text(preview(last))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if unread > 0 {
                        Text("\(unread)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.blue, in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Color.primary.opacity(0.08) : .clear))
        .contentShape(Rectangle())
    }

    private func preview(_ last: ChatLine?) -> String {
        if peer.state == .invitedByMe { return L("Invite sent · waiting for them to accept") }
        guard let last else { return L("Say hi 👋") }
        let body = last.text.isEmpty ? (last.files.first.map { $0.isImage ? L("📷 Photo") : "📎 \($0.name)" } ?? "") : last.text
        return (last.mine ? L("You: ") : "") + body
    }
}

struct InviteCard: View {
    @Environment(ChatStore.self) private var chats
    @Environment(MailStore.self) private var store
    let peer: ChatPeer
    let onAccepted: () -> Void
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Avatar(address: peer.address, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(peer.display).font(.subheadline.weight(.semibold))
                    Text(L("wants to chat with you securely")).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button {
                    busy = true
                    Task {
                        do { try await chats.accept(peer); onAccepted() } catch { store.banner = error.localizedDescription }
                        busy = false
                    }
                } label: {
                    Text(L("Accept")).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(Color.brand, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                Button(L("Decline")) { chats.decline(peer) }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                if busy { ProgressView().controlSize(.small) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - New chat

struct NewChatSheet: View {
    @Environment(ChatStore.self) private var chats
    @Environment(TriageStore.self) private var triage
    @Environment(\.dismiss) private var dismiss
    let onOpen: (String) -> Void
    @State private var people: [MailAddress] = []
    @State private var pending = ""
    @State private var sending = false
    @State private var error: String?

    private var target: MailAddress? {
        people.first ?? (pending.contains("@") ? MailAddress(name: "", email: pending.trimmingCharacters(in: .whitespaces)) : nil)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                RecipientField(label: L("To"), recipients: $people, pending: $pending)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Label(L("They'll get an invite by email. Once they accept in Focus Mail, you can chat. Everything is encrypted on your devices."),
                          systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
                .padding(16)
                Spacer()
            }
            .navigationTitle(L("New chat"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L(chats.peers[target?.email.lowercased() ?? ""]?.state == .active ? "Open" : "Invite")) { go() }
                        .disabled(target == nil || sending)
                }
            }
        }
    }

    private func go() {
        guard let target else { return }
        let email = target.email.lowercased()
        if chats.peers[email] != nil {
            dismiss(); onOpen(email); return
        }
        sending = true
        Task {
            do {
                try await chats.invite(target, myName: triage.sent.first?.from?.name ?? "")
                dismiss()
                onOpen(email)
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}

// MARK: - Conversation

struct ConversationView: View {
    @Environment(ChatStore.self) private var chats
    @Environment(MailStore.self) private var store
    let peerEmail: String
    let onBack: (() -> Void)?

    @State private var text = ""
    @State private var files: [ChatCrypto.Payload.File] = []
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var showVerify = false
    @State private var previewURL: URL?
    @FocusState private var focused: Bool

    private var peer: ChatPeer? { chats.peers[peerEmail] }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let peer, peer.keyChanged {
                Button { showVerify = true } label: {
                    Label(LF("%@'s security key changed. Tap to verify it's really them.", peer.display), systemImage: "exclamationmark.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.orange.opacity(0.1))
                }
                .buttonStyle(.plain)
            }
            messages
            if let peer {
                switch peer.state {
                case .active: inputBar
                case .invitedByMe:
                    statusNote(LF("Waiting for %@ to accept your invite in Focus Mail.", peer.display))
                case .incoming:
                    InviteCard(peer: peer) {}.padding(12)
                }
            }
        }
        .onAppear {
            chats.openPeer = peerEmail
            chats.markRead(peerEmail)
        }
        .onDisappear { if chats.openPeer == peerEmail { chats.openPeer = nil } }
        .onChange(of: chats.lines(with: peerEmail).count) { chats.markRead(peerEmail) }
        .sheet(isPresented: $showVerify) {
            if let peer { VerifySheet(peer: peer) }
        }
        .quickLookPreview($previewURL)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 5, matching: .images)
        .onChange(of: photoItems) {
            let items = photoItems
            photoItems = []
            Task {
                for item in items {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                    let jpeg = await Task.detached { AttachmentBuilder.downscaledJPEG(data, maxPixel: 1600) }.value ?? data
                    add(ChatCrypto.Payload.File(name: "Photo.jpg", type: "image/jpeg", data: jpeg))
                }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { continue }
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                add(ChatCrypto.Payload.File(name: url.lastPathComponent, type: type, data: data))
            }
        }
    }

    private func add(_ file: ChatCrypto.Payload.File) {
        let total = files.reduce(0) { $0 + $1.data.count } + file.data.count
        guard total <= ChatStore.maxAttachmentBytes else {
            store.banner = L("Attachments are limited to 4 MB per message.")
            return
        }
        files.append(file)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let onBack {
                IconButton(systemName: "chevron.left", action: onBack)
            } else {
                Spacer().frame(width: 10)
            }
            Avatar(address: peer?.address ?? MailAddress(name: "", email: peerEmail), size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(peer?.display ?? peerEmail).font(.headline).lineLimit(1)
                Button { showVerify = true } label: {
                    Label(L(peer?.verified == true ? "Verified · encrypted" : "Encrypted · tap to verify"),
                          systemImage: peer?.verified == true ? "checkmark.seal.fill" : "lock.fill")
                        .font(.caption)
                        .foregroundStyle(peer?.verified == true ? Color.green : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(peer?.publicKey == nil)
            }
            Spacer()
        }
        .padding(.trailing, 10)
        .frame(height: 56)
    }

    private var messages: some View {
        let list = chats.lines(with: peerEmail)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, line in
                        if i == 0 || !Calendar.current.isDate(list[i - 1].date, inSameDayAs: line.date) {
                            Text(line.date.text(date: .abbreviated))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 10)
                        }
                        Bubble(line: line, onOpenFile: { previewURL = ChatStore.url(for: $0) },
                               onRetry: { Task { await chats.retry(line) } })
                            .id(line.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.vertical, 10, for: .scrollContent)
            .softEdges(top: 24, bottom: 24)
            .onChange(of: list.last?.id) {
                withAnimation(.snappy) { proxy.scrollTo(list.last?.id, anchor: .bottom) }
            }
        }
    }

    private func statusNote(_ text: String) -> some View {
        Label(text, systemImage: "hourglass")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(16)
    }

    private var inputBar: some View {
        VStack(spacing: 6) {
            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(files.enumerated()), id: \.offset) { i, f in
                            HStack(spacing: 4) {
                                Image(systemName: f.type.hasPrefix("image/") ? "photo" : "doc")
                                Text(f.name).lineLimit(1)
                                Button { files.remove(at: i) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain)
                            }
                            .font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button(L("Photos"), systemImage: "photo.on.rectangle") { showPhotos = true }
                    Button(L("Files"), systemImage: "folder") { showFiles = true }
                } label: {
                    CircleIcon(systemName: "plus")
                }
                .buttonStyle(.plain)
                TextField(L("Message"), text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .plainInput()
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .onSubmit(send)
                if text.isEmpty && files.isEmpty {
                    DictationButton(text: $text, size: 36)
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.blue, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .padding(.top, 6)
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !files.isEmpty else { return }
        let attached = files
        text = ""
        files = []
        Task { await chats.send(message, files: attached, to: peerEmail) }
    }
}

struct Bubble: View {
    let line: ChatLine
    let onOpenFile: (ChatFile) -> Void
    let onRetry: () -> Void

    var body: some View {
        HStack {
            if line.mine { Spacer(minLength: 50) }
            VStack(alignment: line.mine ? .trailing : .leading, spacing: 3) {
                ForEach(line.files, id: \.localName) { f in
                    Button { onOpenFile(f) } label: { FileView(file: f, mine: line.mine) }
                        .buttonStyle(.plain)
                }
                if !line.text.isEmpty {
                    Text(line.text)
                        .textSelection(.enabled)
                        .foregroundStyle(line.mine ? Color.white : (line.status == .undecryptable ? .secondary : .primary))
                        .italic(line.status == .undecryptable)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(line.mine ? AnyShapeStyle(Color.blue) : AnyShapeStyle(Color.primary.opacity(0.08)),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                HStack(spacing: 4) {
                    switch line.status {
                    case .sending: Image(systemName: "clock")
                    case .failed:
                        Button(action: onRetry) {
                            Label(L("Not sent · Retry"), systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    default: EmptyView()
                    }
                    Text(line.date.text(time: .shortened))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            if !line.mine { Spacer(minLength: 50) }
        }
    }
}

struct FileView: View {
    let file: ChatFile
    let mine: Bool
    @State private var image: CGImage?

    var body: some View {
        Group {
            if file.isImage {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        Color.primary.opacity(0.08)
                    }
                }
                .frame(width: 200, height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .task {
                    let url = ChatStore.url(for: file)
                    image = await Task.detached { (try? Data(contentsOf: url)).flatMap { AttachmentBuilder.downscaledJPEG($0, maxPixel: 600) }.flatMap(AttachmentBuilder.cgImage) }.value
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill").font(.title2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)).font(.caption)
                    }
                }
                .foregroundStyle(mine ? Color.white : .primary)
                .padding(12)
                .background(mine ? AnyShapeStyle(Color.blue) : AnyShapeStyle(Color.primary.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }
}

// MARK: - Verify

struct VerifySheet: View {
    @Environment(ChatStore.self) private var chats
    @Environment(\.dismiss) private var dismiss
    let peer: ChatPeer

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(.secondary).padding(.top, 20)
                Text(L("Compare these emojis")).font(.title2.weight(.bold))
                Text(chats.fingerprint(peer) ?? "—")
                    .font(.system(size: 34))
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Text(LF("Open this chat on %@'s phone (in person or on a call). If you both see the same emojis, nobody can read your messages in between, not even the mail server admin.", peer.display))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Spacer()
                Button {
                    chats.setVerified(peer.email)
                    dismiss()
                } label: {
                    Text(L("They match"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .foregroundStyle(.white)
                        .background(Color.green, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            .navigationTitle("")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } }
            }
        }
    }
}
