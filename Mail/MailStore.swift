import Foundation
import Observation
import UniformTypeIdentifiers

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    var attachments: [ChatAttachment] = []
    var mailIDs: [String] = []
    var isStreaming = false
    /// An email the AI wrote (opens in the editor).
    var draft: EmailDraft?
    /// Facts saved to memory during this answer.
    var remembered: [String] = []

    /// Text without the AI's <remember>/<email> tags.
    var visibleText: String { role == .assistant ? ChatTags.visible(text) : text }
}

struct LogLine: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
}

@Observable @MainActor
final class MailStore {
    enum Phase { case loading, signedOut, signedIn }

    var phase: Phase = .loading
    private(set) var account: ExchangeAccount?
    private(set) var folder: MailFolder = .inbox
    private(set) var messages: [MailMessage] = []
    private(set) var unreadInbox = 0
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    private(set) var log: [LogLine] = []
    private(set) var summaries: [String: String] = [:]
    /// Whether an email has internet images (checked once, in the background).
    private(set) var remoteImages: [String: Bool] = [:]
    private(set) var remoteImagesUnique: [String: Bool] = [:]
    private(set) var sentReplies: [String: [String]] = [:]
    /// Conversation id → all its emails, oldest first.
    private(set) var threads: [String: [MailMessage]] = [:]
    /// Email HTML with inline (cid:) images embedded.
    private(set) var renderedHTML: [String: String] = [:]
    private(set) var renderedUniqueHTML: [String: String] = [:]
    /// Small JPEG previews of image attachments.
    private(set) var attachmentThumbs: [String: Data] = [:]
    @ObservationIgnored private var attachmentFiles: [String: URL] = [:]

    /// Remote images can track when you open an email, so they're off by default.
    var loadRemoteImages: Bool = UserDefaults.standard.bool(forKey: "loadRemoteImages") {
        didSet { UserDefaults.standard.set(loadRemoteImages, forKey: "loadRemoteImages") }
    }
    var banner: String?

    var chat: [ChatMessage] = []
    private(set) var isAnswering = false

    /// Your private AI server. nil = placeholder AI.
    private(set) var aiAccount: AIServerAccount?
    private(set) var aiClient: AIServerClient?

    var assistant: any MailAssistant {
        if let aiClient {
            ServerAssistant(client: aiClient.with(model: writingModel), fast: sortingClient, memory: memory)
        } else { PlaceholderAssistant() }
    }

    /// Summary already made by background sorting (set by TriageStore).
    @ObservationIgnored var knownSummary: ((String) -> String?)?

    /// Email signature, added to every email and reply you send (plain text, can be several lines).
    var signature = UserDefaults.standard.string(forKey: "mailSignature") ?? "" {
        didSet { UserDefaults.standard.set(signature, forKey: "mailSignature") }
    }
    var signatureEnabled = UserDefaults.standard.object(forKey: "mailSignatureOn") as? Bool ?? true {
        didSet { UserDefaults.standard.set(signatureEnabled, forKey: "mailSignatureOn") }
    }
    /// The signature that will actually be added ("" = none).
    nonisolated static var signatureText: String {
        let d = UserDefaults.standard
        guard d.object(forKey: "mailSignatureOn") as? Bool ?? true else { return "" }
        return (d.string(forKey: "mailSignature") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Adds the signature to plain text (skips it if the text already ends with it).
    static func signed(_ text: String) -> String {
        let sig = signatureText
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sig.isEmpty, !body.hasSuffix(sig) else { return text }
        return body + "\n\n" + sig
    }

    /// Cheap model for background sorting and summaries.
    var sortingModel = UserDefaults.standard.string(forKey: "aiSortingModel") ?? "qwen/qwen3.8-flash" {
        didSet { UserDefaults.standard.set(sortingModel, forKey: "aiSortingModel") }
    }
    /// Smart model for writing emails and chat.
    var writingModel = UserDefaults.standard.string(forKey: "aiWritingModel") ?? "google/gemini-3.8-flash" {
        didSet { UserDefaults.standard.set(writingModel, forKey: "aiWritingModel") }
    }
    var sortingClient: AIServerClient? { aiClient?.with(model: sortingModel, noThinking: true) }

    /// What Mr. Benis knows: facts, instructions, writing samples. Saved on every change.
    var memory = AIMemory.load() {
        didSet { if memory != oldValue { memory.save() } }
    }

    /// Learn the user's style from what they actually wrote (not AI text).
    func learnFromSent(_ text: String, replyingTo original: MailMessage?, recipient: String?) {
        memory.learn(sample: text, replyingTo: original.map { "\($0.displaySubject): \($0.cleanBody.snippet(150))" } ?? "new email",
                     recipient: recipient)
    }

    func markAllRead(_ ids: [String]) async {
        for id in ids { await setRead(true, id: id) }
    }

    @ObservationIgnored private var client: EWSClient?
    @ObservationIgnored private var answerTask: Task<Void, Never>?
    @ObservationIgnored private let accountKey = "exchangeAccount"
    @ObservationIgnored private let aiAccountKey = "aiServerAccount"
    @ObservationIgnored private let aiKeychainKey = "ai-server-token"

    init() {
        restoreAI()
        restoreSession()
    }

    // MARK: AI server account

    private func restoreAI() {
        guard let data = UserDefaults.standard.data(forKey: aiAccountKey),
              let saved = try? JSONDecoder().decode(AIServerAccount.self, from: data),
              let token = Keychain.load(account: aiKeychainKey) else { return }
        aiAccount = saved
        aiClient = AIServerClient(url: saved.url, token: token, streaming: saved.streaming)
    }

    /// Tests the URL + token, then saves them.
    func connectAI(url input: String, token: String, streaming: Bool) async throws {
        guard let url = AIServerClient.normalizedURL(input) else { throw AIServerError.invalidURL }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let newClient = AIServerClient(url: url, token: token, streaming: streaming)
        let model = try await newClient.ping()
        let account = AIServerAccount(url: url, streaming: streaming, model: model)
        try Keychain.save(token, account: aiKeychainKey)
        UserDefaults.standard.set(try JSONEncoder().encode(account), forKey: aiAccountKey)
        aiAccount = account
        aiClient = newClient
        summaries = [:]
    }

    func setAIStreaming(_ on: Bool) {
        guard var account = aiAccount, let client = aiClient else { return }
        account.streaming = on
        aiAccount = account
        aiClient = AIServerClient(url: client.url, token: client.token, streaming: on)
        if let data = try? JSONEncoder().encode(account) { UserDefaults.standard.set(data, forKey: aiAccountKey) }
    }

    func disconnectAI() {
        Keychain.delete(account: aiKeychainKey)
        UserDefaults.standard.removeObject(forKey: aiAccountKey)
        aiAccount = nil
        aiClient = nil
        summaries = [:]
    }

    // MARK: Session

    private func keychainKey(_ a: ExchangeAccount) -> String { "\(a.username)@\(a.serverURL.host ?? "")" }

    private func restoreSession() {
        guard let data = UserDefaults.standard.data(forKey: accountKey),
              let saved = try? JSONDecoder().decode(ExchangeAccount.self, from: data),
              let password = Keychain.load(account: keychainKey(saved)) else {
            phase = .signedOut
            return
        }
        account = saved
        client = makeClient(saved, password: password)
        phase = .signedIn
        Task { await refresh() }
    }

    private func makeClient(_ account: ExchangeAccount, password: String) -> EWSClient {
        EWSClient(account: account, password: password) { [weak self] line in
            Task { @MainActor in self?.appendLog(line) }
        }
    }

    func appendLog(_ text: String) {
        log.append(LogLine(text: text))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    func signIn(email: String, username: String, server: String, password: String) async throws {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = ExchangeAccount.ewsURL(from: server) else { throw EWSError.invalidServerAddress }
        let newAccount = ExchangeAccount(email: email, username: user.isEmpty ? email : user, serverURL: url)
        if newAccount.isExchangeOnline { throw EWSError.exchangeOnlineNeedsOAuth }

        appendLog("Connecting to \(url.absoluteString) as \(newAccount.username)")
        let newClient = makeClient(newAccount, password: password)
        let unread = try await newClient.unreadCount(in: .inbox)
        appendLog("Connected ✓ (\(unread) unread in Inbox)")

        try Keychain.save(password, account: keychainKey(newAccount))
        UserDefaults.standard.set(try JSONEncoder().encode(newAccount), forKey: accountKey)
        account = newAccount
        client = newClient
        unreadInbox = unread
        phase = .signedIn
        await refresh()
    }

    func signOut() {
        if let account { Keychain.delete(account: keychainKey(account)) }
        UserDefaults.standard.removeObject(forKey: accountKey)
        answerTask?.cancel()
        account = nil; client = nil
        messages = []; chat = []; summaries = [:]; sentReplies = [:]; remoteImages = [:]; remoteImagesUnique = [:]
        threads = [:]; renderedHTML = [:]; renderedUniqueHTML = [:]; attachmentThumbs = [:]; attachmentFiles = [:]
        unreadInbox = 0; folder = .inbox
        phase = .signedOut
    }

    // MARK: Mailbox

    func message(_ id: String) -> MailMessage? { messages.first { $0.id == id } }
    @ObservationIgnored private var priorityCache: [String: (subject: String, priority: MailPriority)] = [:]

    /// Cached: rows, counters and the chat all ask for this many times per second.
    func priority(of m: MailMessage) -> MailPriority {
        if let hit = priorityCache[m.id], hit.subject == m.subject { return hit.priority }
        let p = assistant.priority(of: m)
        priorityCache[m.id] = (m.subject, p)
        return p
    }
    var urgentUnreadCount: Int { messages.filter { !$0.isRead && priority(of: $0) == .urgent }.count }

    func selectFolder(_ f: MailFolder) async {
        guard f != folder else { return }
        folder = f
        messages = []
        await refresh()
    }

    func refresh(silent: Bool = false) async {
        guard let client, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let requested = folder
        do {
            var fetched = try await client.findMessages(in: requested)
            guard requested == folder else { return }
            // Encrypted chat emails belong to the Chats tab, not the mail list.
            if fetched.contains(where: { ChatCrypto.isChatSubject($0.subject) }) {
                fetched.removeAll { ChatCrypto.isChatSubject($0.subject) }
                onChatMail?()
            }
            // Keep already-downloaded bodies/attachments.
            let loaded = Dictionary(messages.filter { $0.body != nil }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            messages = fetched.map { m in
                guard let old = loaded[m.id] else { return m }
                var m = m
                m.body = old.body
                m.htmlBody = old.htmlBody
                m.uniqueHTML = old.uniqueHTML
                m.uniqueText = old.uniqueText
                m.attachments = old.attachments
                m.to = old.to
                m.cc = old.cc
                return m
            }
            unreadInbox = (try? await client.unreadCount(in: .inbox)) ?? unreadInbox
            lastRefresh = .now
        } catch {
            if !silent { banner = error.localizedDescription }
        }
    }

    func autoRefreshLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            if Task.isCancelled { break }
            if phase == .signedIn { await refresh(silent: true) }
        }
    }

    /// Loads the full body, marks as read, and creates the (placeholder) summary.
    func open(_ id: String) async {
        guard let client else { return }
        if message(id)?.body == nil {
            do {
                var full = try await client.getMessage(id: id)
                // Clean the text once, in the background (not on every redraw).
                let cleanBody = await Task.detached(priority: .userInitiated) { (full.body ?? "").cleanedMailText }.value
                full.body = cleanBody
                let wasRead = message(id)?.isRead ?? true
                // One list update for body + read state (each update redraws the list).
                update(id) { m in
                    let preview = m.preview
                    m = full
                    m.isRead = true
                    m.preview = preview.isEmpty ? cleanBody.snippet(200) : preview
                }
                if !wasRead { markReadOnServer(id) }
                await renderInlineImages(full)
            } catch {
                banner = error.localizedDescription
            }
        } else if let m = message(id) {
            if !m.isRead { update(id) { $0.isRead = true }; markReadOnServer(id) }
            if renderedHTML[id] == nil && m.htmlBody != nil { await renderInlineImages(m) }
        }
        if let m = message(id) {
            await loadThread(m.conversationId)
        }
        if summaries[id] == nil, let known = knownSummary?(id), !known.isEmpty {
            summaries[id] = known   // already summarized while sorting: no extra AI call
        } else if summaries[id] == nil, let m = message(id), m.body != nil {
            do {
                summaries[id] = try await assistant.summary(of: m)
            } catch {
                summaries[id] = "Couldn't summarize: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Directory (used by ContactsStore)

    func searchDirectory(_ query: String) async -> [MailAddress] {
        guard let client else { return [] }
        return (try? await client.resolveNames(query)) ?? []
    }

    /// For the encrypted chats feature.
    var ewsClient: EWSClient? { client }
    /// Called when a chat email shows up in a mail folder (ChatStore checks right away).
    @ObservationIgnored var onChatMail: (() -> Void)?

    /// Any folder, without changing what the Mail tab shows.
    func fetch(_ folder: MailFolder, limit: Int) async throws -> [MailMessage] {
        guard let client else { return [] }
        if folder == self.folder, messages.count >= min(limit, 20) { return messages }
        // Chat emails never go to the mail list or to AI sorting.
        return try await client.findMessages(in: folder, limit: limit).filter { !ChatCrypto.isChatSubject($0.subject) }
    }

    func calendarEvents(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard let client else { return [] }
        return try await client.calendarEvents(from: start, to: end)
    }

    func exchangePhoto(_ email: String) async -> Data? {
        guard let client else { return nil }
        return try? await client.userPhoto(email: email)
    }

    /// People you've exchanged email with, most frequent first.
    var recentPeople: [MailAddress] {
        var counts: [String: (MailAddress, Int)] = [:]
        let mine = account?.email.lowercased()
        let all = messages + threads.values.flatMap { $0 }
        for m in all {
            for a in [m.from].compactMap({ $0 }) + m.to + m.cc where a.email.contains("@") && a.email.lowercased() != mine {
                let key = a.email.lowercased()
                let best = (counts[key]?.0.name.isEmpty ?? true) ? a : counts[key]!.0
                counts[key] = (best, (counts[key]?.1 ?? 0) + 1)
            }
        }
        return counts.values.sorted { $0.1 > $1.1 }.map(\.0)
    }

    // MARK: Threads

    /// The email's conversation, oldest first (just the email itself if no thread is available).
    func thread(for m: MailMessage) -> [MailMessage] {
        guard !m.conversationId.isEmpty, var items = threads[m.conversationId], !items.isEmpty else { return [m] }
        if !items.contains(where: { $0.id == m.id }) {
            items.append(m)
            items.sort { $0.received < $1.received }
        }
        return items
    }

    func isMine(_ m: MailMessage) -> Bool {
        guard let mine = account?.email.lowercased(), let from = m.from?.email.lowercased() else { return false }
        return mine == from
    }

    func loadThread(_ conversationId: String, force: Bool = false) async {
        guard let client, !conversationId.isEmpty, force || threads[conversationId] == nil else { return }
        do {
            let list = try await client.conversation(id: conversationId)
            threads[conversationId] = await Task.detached(priority: .userInitiated) {
                list.map { t in
                    var t = t
                    t.uniqueText = (t.uniqueText ?? t.body ?? t.preview).cleanedMailText
                    return t
                }
            }.value
        } catch {
            appendLog("Thread not available: \(error.localizedDescription)")
            if threads[conversationId] == nil { threads[conversationId] = [] }
        }
    }

    // MARK: Email HTML + attachments

    /// Replaces cid: references with the actual inline images.
    private func renderInlineImages(_ m: MailMessage) async {
        guard let client else { return }
        var files: [(cid: String, type: String, data: Data)] = []
        if let h = m.htmlBody, h.localizedCaseInsensitiveContains("cid:") {
            for a in m.attachments where a.isInline && a.contentId != nil && a.size < 5_000_000 {
                guard let cid = a.contentId, h.contains(cid),
                      let file = try? await client.getAttachment(id: a.id) else { continue }
                files.append((cid, file.contentType, file.data))
            }
        }
        let original = m.htmlBody, originalUnique = m.uniqueHTML
        // Base64 + string replacement + the remote-image scan on big HTML: background.
        let result = await Task.detached(priority: .userInitiated) {
            var html = original, unique = originalUnique
            for f in files {
                let uri = "data:\(f.type);base64,\(f.data.base64EncodedString())"
                html = html?.replacingOccurrences(of: "cid:\(f.cid)", with: uri)
                unique = unique?.replacingOccurrences(of: "cid:\(f.cid)", with: uri)
            }
            return (html, unique,
                    original.map(EmailHTMLView.hasRemoteImages) ?? false,
                    originalUnique.map(EmailHTMLView.hasRemoteImages) ?? false)
        }.value
        renderedHTML[m.id] = result.0
        renderedUniqueHTML[m.id] = result.1
        remoteImages[m.id] = result.2
        remoteImagesUnique[m.id] = result.3
    }

    /// Downloads an attachment to a temporary file (cached) for Quick Look / sharing.
    func attachmentFile(_ a: MailAttachment) async throws -> URL {
        if let url = attachmentFiles[a.id], FileManager.default.fileExists(atPath: url.path) { return url }
        guard let client else { throw EWSError.badResponse }
        let file = try await client.getAttachment(id: a.id)
        let folder = String(String.UnicodeScalarView(a.id.unicodeScalars.filter(CharacterSet.alphanumerics.contains)).suffix(32))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Attachments/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = (a.isItem ? file.name : a.name).replacingOccurrences(of: "/", with: "-")
        if name.isEmpty { name = "attachment" }
        let url = dir.appendingPathComponent(name)
        try file.data.write(to: url, options: .atomic)
        attachmentFiles[a.id] = url
        return url
    }

    func loadThumbnail(_ a: MailAttachment) async {
        guard a.isImage, a.size < 10_000_000, attachmentThumbs[a.id] == nil,
              let url = try? await attachmentFile(a) else { return }
        let thumb = await Task.detached { () -> Data? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return AttachmentBuilder.downscaledJPEG(data, maxPixel: 360)
        }.value
        if let thumb { attachmentThumbs[a.id] = thumb }
    }

    /// Sends an email attachment (image / PDF) to the AI chat.
    func askAI(about a: MailAttachment, in m: MailMessage) async throws {
        let url = try await attachmentFile(a)
        let name = a.name
        let type = UTType(filenameExtension: url.pathExtension) ?? UTType(mimeType: a.contentType)
        let attachment = try await Task.detached {
            try AttachmentBuilder.make(data: Data(contentsOf: url), name: name, type: type)
        }.value
        ask("What's in this attachment from \(m.senderName) (“\(m.displaySubject)”)? What do I need to do?", attachments: [attachment])
    }

    /// The list already shows it as read; tell the server in the background.
    private func markReadOnServer(_ id: String) {
        if folder == .inbox { unreadInbox = max(0, unreadInbox - 1) }
        guard let client else { return }
        Task {
            if let key = try? await client.setRead(true, id: id) { update(id) { $0.changeKey = key } }
        }
    }

    func setRead(_ read: Bool, id: String) async {
        guard let client, let m = message(id), m.isRead != read else { return }
        update(id) { $0.isRead = read }
        if folder == .inbox { unreadInbox = max(0, unreadInbox + (read ? -1 : 1)) }
        do {
            if let key = try await client.setRead(read, id: id) { update(id) { $0.changeKey = key } }
        } catch {
            update(id) { $0.isRead = !read }
            appendLog("Couldn't change read state: \(error.localizedDescription)")
        }
    }

    func delete(_ id: String) async {
        guard let client, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let removed = messages.remove(at: index)
        do {
            try await client.delete(id: id)
        } catch {
            messages.insert(removed, at: min(index, messages.count))
            banner = error.localizedDescription
        }
    }

    func reply(to id: String, text: String, replyAll: Bool) async throws {
        guard let client, let m = message(id) else { return }
        try await client.reply(to: id, changeKey: m.changeKey, body: Self.signed(text), replyAll: replyAll)
        sentReplies[id, default: []].append(text)
        // Pick up the sent reply into the thread once Exchange has filed it.
        let conversation = m.conversationId
        let before = threads[conversation]?.count ?? 0
        Task {
            try? await Task.sleep(for: .seconds(4))
            await loadThread(conversation, force: true)
            if (threads[conversation]?.count ?? 0) > before { sentReplies[id] = nil }
        }
    }

    func send(to: [String], cc: [String], bcc: [String] = [], subject: String, body: String) async throws {
        guard let client else { return }
        try await client.send(to: to, cc: cc, bcc: bcc, subject: subject, body: Self.signed(body))
    }

    /// Sends a rich (block) email: renders HTML + chart images, then sends or replies.
    func sendRich(blocks: [EmailBlock], to: [String], cc: [String], bcc: [String] = [], subject: String, replyTo replyID: String?, replyAll: Bool) async throws {
        guard let client else { return }
        var blocks = blocks
        let sig = Self.signatureText
        if !sig.isEmpty, !(blocks.last.map { $0.text.contains(sig) } ?? false) {
            var b = EmailBlock(type: .paragraph, text: sig)
            b.tone = .secondary
            blocks.append(b)
        }
        let rendered = EmailRenderer.render(blocks, images: .cid)
        if let replyID, let m = message(replyID) {
            try await client.reply(to: replyID, changeKey: m.changeKey, body: rendered.html, replyAll: replyAll,
                                   html: true, images: rendered.images)
            sentReplies[replyID, default: []].append(blocks.map(\.summary).joined(separator: "\n"))
        } else {
            try await client.send(to: to, cc: cc, bcc: bcc, subject: subject, body: rendered.html, html: true, images: rendered.images)
        }
    }

    private func update(_ id: String, _ change: (inout MailMessage) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[i])
    }

    // MARK: Assistant chat

    func ask(_ prompt: String, attachments: [ChatAttachment] = []) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty || !attachments.isEmpty, !isAnswering else { return }
        let history = chat
        chat.append(ChatMessage(role: .user, text: prompt, attachments: attachments))
        let reply = ChatMessage(role: .assistant, text: "", isStreaming: true)
        chat.append(reply)
        isAnswering = true
        var chatAssistant = assistant
        if var server = chatAssistant as? ServerAssistant {
            server.people = recentPeople
            chatAssistant = server
        }
        let stream = chatAssistant.answer(prompt, attachments: attachments, history: history, inbox: messages)

        answerTask = Task {
            do {
                for try await event in stream {
                    switch event {
                    case .text(let piece): updateChat(reply.id) { $0.text += piece }
                    case .mails(let ids): updateChat(reply.id) { $0.mailIDs = ids }
                    case .draft(let draft): updateChat(reply.id) { $0.draft = draft }
                    case .remembered(let facts):
                        for fact in facts { memory.remember(fact, learned: true) }
                        updateChat(reply.id) { $0.remembered = facts }
                    }
                }
            } catch is CancellationError {
            } catch {
                updateChat(reply.id) {
                    $0.text += ($0.text.isEmpty ? "" : "\n\n") + "⚠️ \(error.localizedDescription)"
                }
            }
            updateChat(reply.id) { $0.isStreaming = false }
            isAnswering = false
        }
    }

    func stopAnswering() { answerTask?.cancel() }

    func newChat() {
        answerTask?.cancel()
        chat = []
        isAnswering = false
    }

    private func updateChat(_ id: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let i = chat.firstIndex(where: { $0.id == id }) else { return }
        change(&chat[i])
    }
}
