import Foundation
import CryptoKit

struct ChatPeer: Codable, Identifiable, Equatable {
    enum State: String, Codable { case invitedByMe, incoming, active }
    var email: String
    var name: String
    var publicKey: String?
    var state: State
    var verified = false
    /// Their key changed since you last verified (new device, or someone in between).
    var keyChanged = false
    var lastRead = Date.distantPast
    var id: String { email }
    var address: MailAddress { MailAddress(name: name, email: email) }
    var display: String { name.isEmpty ? email : name }
}

struct ChatFile: Codable, Hashable {
    var name: String
    var type: String
    var size: Int
    /// File name inside the app's chat folder.
    var localName: String
    var isImage: Bool { type.hasPrefix("image/") }
}

struct ChatLine: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case sending, sent, failed, undecryptable }
    var id: String
    var peer: String
    var mine: Bool
    var text: String
    var files: [ChatFile] = []
    var date: Date
    var status: Status = .sent
}

/// Experimental encrypted messenger on top of Exchange.
/// Messages are emails with an encrypted body, kept in a hidden folder.
@Observable @MainActor
final class ChatStore {
    @ObservationIgnored weak var mail: MailStore?

    var enabled = UserDefaults.standard.bool(forKey: "chatsEnabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "chatsEnabled") }
    }
    private(set) var peers: [String: ChatPeer] = [:]
    private(set) var lines: [ChatLine] = []
    private(set) var isSyncing = false
    private(set) var setupError: String?
    /// The server rule moves chat emails out of the Inbox for us.
    private(set) var ruleActive = false

    /// Conversation on screen → check every few seconds.
    var openPeer: String? {
        didSet { if openPeer != nil && openPeer != oldValue { wake() } }
    }
    var tabVisible = false {
        didSet { if tabVisible && !oldValue { wake() } }
    }

    @ObservationIgnored private var seenItemIDs = Set<String>()
    @ObservationIgnored private var seenEnvelopes = Set<String>()
    @ObservationIgnored private var folderID: String?
    @ObservationIgnored private var pendingBodies: [String: (email: String, body: String)] = [:]
    @ObservationIgnored private var wakeRequested = false
    @ObservationIgnored private var lastSync = Date.distantPast

    static let maxAttachmentBytes = 4_000_000

    init(mail: MailStore) {
        self.mail = mail
        load()
        mail.onChatMail = { [weak self] in self?.wake() }
    }

    private var me: String? { mail?.account?.email.lowercased() }

    private func identity() throws -> Curve25519.KeyAgreement.PrivateKey {
        guard let me else { throw EWSError.badResponse }
        return try ChatCrypto.identity(for: me)
    }

    // MARK: Lists

    var conversations: [ChatPeer] {
        let last = Dictionary(lines.map { ($0.peer, $0.date) }, uniquingKeysWith: max)
        return peers.values.sorted { (last[$0.email] ?? .distantPast) > (last[$1.email] ?? .distantPast) }
    }

    func lines(with peer: String) -> [ChatLine] { lines.filter { $0.peer == peer } }

    func lastLine(_ peer: String) -> ChatLine? { lines.last { $0.peer == peer } }

    func unread(_ peer: String) -> Int {
        let since = peers[peer]?.lastRead ?? .distantPast
        return lines.filter { $0.peer == peer && !$0.mine && $0.date > since }.count
    }

    var unreadTotal: Int {
        peers.keys.reduce(0) { $0 + unread($1) } + peers.values.filter { $0.state == .incoming }.count
    }

    func markRead(_ peer: String) {
        guard var p = peers[peer] else { return }
        p.lastRead = .now
        peers[peer] = p
        save()
    }

    func fingerprint(_ peer: ChatPeer) -> String? {
        guard let theirs = peer.publicKey, let mine = try? identity() else { return nil }
        return ChatCrypto.fingerprint(ChatCrypto.publicString(mine), theirs)
    }

    func setVerified(_ peer: String) {
        peers[peer]?.verified = true
        peers[peer]?.keyChanged = false
        save()
    }

    // MARK: Polling

    /// Runs while the app is open. Ticks every second, so opening a chat (or the app
    /// coming back) switches to fast checking right away instead of after a long sleep.
    func loop() async {
        while !Task.isCancelled {
            let interval: TimeInterval = openPeer != nil ? 4 : tabVisible ? 10 : 60
            if enabled, mail?.phase == .signedIn, wakeRequested || Date().timeIntervalSince(lastSync) >= interval {
                wakeRequested = false
                await sync()
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Check now (chat opened, app came back, a chat email showed up in the inbox).
    func wake() { wakeRequested = true }

    func sync() async {
        guard enabled, !isSyncing, let client = mail?.ewsClient, me != nil else { return }
        isSyncing = true
        lastSync = .now
        defer { isSyncing = false; lastSync = .now }
        do {
            let folder = try await ensureSetup(client)
            // Chat emails still in the Inbox: move them every time (cheap search).
            // If we find any although the rule exists, the rule isn't working on this server.
            let candidates = try await client.chatItemIDs(folderID: nil, subjectContains: ChatCrypto.subjects, limit: 50)
                .filter { !notChatIDs.contains($0) }
            if !candidates.isEmpty {
                // Only real chat emails (exact subject + encrypted block) leave the Inbox.
                let items = try await client.chatItems(ids: candidates)
                let stray = items.filter { ChatCrypto.isChatSubject($0.subject) && ChatCrypto.envelope(in: $0.body ?? "") != nil }.map(\.id)
                notChatIDs.formUnion(Set(candidates).subtracting(stray))
                if !stray.isEmpty {
                    ruleActive = false
                    try await client.moveItems(stray, toFolderID: folder)
                }
            }
            let ids = try await client.chatItemIDs(folderID: folder, limit: 150)
            let fresh = ids.filter { !seenItemIDs.contains($0) }
            var changed = false
            for start in stride(from: 0, to: fresh.count, by: 20) {
                let batch = Array(fresh[start..<min(start + 20, fresh.count)])
                for m in try await client.chatItems(ids: batch) { changed = handle(m) || changed }
                seenItemIDs.formUnion(batch)
            }
            setupError = nil
            if changed || !fresh.isEmpty { save() }
        } catch {
            setupError = error.localizedDescription
        }
    }

    /// Inbox emails that look like chats by subject but aren't (checked once).
    @ObservationIgnored private var notChatIDs: Set<String> = []

    private func ensureSetup(_ client: EWSClient) async throws -> String {
        if let folderID { return folderID }
        let id = try await client.chatFolderID()
        folderID = id
        ruleActive = await client.ensureChatRule(folderID: id, subjects: ChatCrypto.subjects, bodyMarker: ChatCrypto.bodyMarker)
        return id
    }

    // MARK: Incoming

    /// Returns true if something changed.
    private func handle(_ m: MailMessage) -> Bool {
        guard let me, let env = ChatCrypto.envelope(in: m.body ?? ""), !seenEnvelopes.contains(env.id) else { return false }
        seenEnvelopes.insert(env.id)
        let sender = env.from.lowercased()
        // The envelope must match the real sender of the email.
        if let real = m.from?.email.lowercased(), !real.isEmpty, real != sender { return false }
        let mine = sender == me
        let peerEmail = mine ? (m.to.first?.email.lowercased() ?? "") : sender
        guard !peerEmail.isEmpty, peerEmail != me else { return false }
        let peerName = mine ? (m.to.first?.name ?? "") : (m.from?.name ?? "")

        switch env.t {
        case .invite, .accept:
            if mine {
                if peers[peerEmail] == nil {
                    peers[peerEmail] = ChatPeer(email: peerEmail, name: peerName, publicKey: nil, state: .invitedByMe)
                }
                if env.t == .accept { peers[peerEmail]?.state = .active }
            } else {
                learnKey(env.pk, for: peerEmail, name: peerName)
                if env.t == .accept || peers[peerEmail]?.state == .invitedByMe {
                    peers[peerEmail]?.state = .active
                } else if peers[peerEmail]?.state != .active {
                    peers[peerEmail]?.state = .incoming
                }
            }
        case .msg:
            if !mine {
                learnKey(env.pk, for: peerEmail, name: peerName)
                if peers[peerEmail]?.state != .active { peers[peerEmail]?.state = .active }
            } else if peers[peerEmail] == nil {
                peers[peerEmail] = ChatPeer(email: peerEmail, name: peerName, publicKey: env.rpk, state: .active)
            }
            guard !lines.contains(where: { $0.id == env.id }) else { return true }
            lines.append(decrypt(env, mine: mine, peer: peerEmail, received: m.received))
            lines.sort { $0.date < $1.date }
        }
        return true
    }

    private func learnKey(_ key: String, for email: String, name: String) {
        if var p = peers[email] {
            if let old = p.publicKey, old != key {
                p.keyChanged = true
                p.verified = false
            }
            p.publicKey = key
            if p.name.isEmpty { p.name = name }
            peers[email] = p
        } else {
            peers[email] = ChatPeer(email: email, name: name, publicKey: key, state: .incoming)
        }
    }

    private func decrypt(_ env: ChatCrypto.Envelope, mine: Bool, peer: String, received: Date) -> ChatLine {
        do {
            let other = mine ? (env.rpk ?? "") : env.pk
            let key = try ChatCrypto.sharedKey(mine: identity(), theirs: other, emails: [me ?? "", peer])
            let payload = try ChatCrypto.open(env.ct ?? "", key: key)
            let files = payload.files.compactMap { storeFile($0.data, name: $0.name, type: $0.type) }
            return ChatLine(id: env.id, peer: peer, mine: mine, text: payload.text, files: files, date: payload.sent)
        } catch {
            return ChatLine(id: env.id, peer: peer, mine: mine, text: L("🔒 Couldn't decrypt this message (it was sent to another key)."),
                            date: received, status: .undecryptable)
        }
    }

    // MARK: Outgoing

    func invite(_ person: MailAddress, myName: String) async throws {
        guard let me, let client = mail?.ewsClient else { return }
        let email = person.email.lowercased()
        guard email != me else { return }
        let folder = try await ensureSetup(client)
        let env = ChatCrypto.Envelope(t: .invite, id: UUID().uuidString, from: me, pk: ChatCrypto.publicString(try identity()))
        seenEnvelopes.insert(env.id)
        try await client.sendChat(to: email, subject: ChatCrypto.subject, body: ChatCrypto.body(env, inviterName: myName), folderID: folder)
        if peers[email] == nil {
            peers[email] = ChatPeer(email: email, name: person.name, publicKey: nil, state: .invitedByMe)
        }
        save()
    }

    func accept(_ peer: ChatPeer) async throws {
        guard let me, let client = mail?.ewsClient else { return }
        let folder = try await ensureSetup(client)
        let env = ChatCrypto.Envelope(t: .accept, id: UUID().uuidString, from: me, pk: ChatCrypto.publicString(try identity()))
        seenEnvelopes.insert(env.id)
        try await client.sendChat(to: peer.email, subject: ChatCrypto.subject, body: ChatCrypto.body(env), folderID: folder)
        peers[peer.email]?.state = .active
        save()
    }

    func decline(_ peer: ChatPeer) {
        peers[peer.email] = nil
        lines.removeAll { $0.peer == peer.email }
        save()
    }

    /// Encrypts and sends. Shows up instantly; turns red with "Retry" if sending fails.
    func send(_ text: String, files: [ChatCrypto.Payload.File], to peerEmail: String) async {
        guard let me, let peer = peers[peerEmail], peer.state == .active, let theirs = peer.publicKey else { return }
        let id = UUID().uuidString
        let payload = ChatCrypto.Payload(text: text, files: files, sent: .now)
        do {
            let mine = try identity()
            let key = try ChatCrypto.sharedKey(mine: mine, theirs: theirs, emails: [me, peerEmail])
            let env = ChatCrypto.Envelope(t: .msg, id: id, from: me, pk: ChatCrypto.publicString(mine), rpk: theirs,
                                          ct: try ChatCrypto.seal(payload, key: key))
            seenEnvelopes.insert(id)
            let stored = files.compactMap { storeFile($0.data, name: $0.name, type: $0.type) }
            lines.append(ChatLine(id: id, peer: peerEmail, mine: true, text: text, files: stored, date: payload.sent, status: .sending))
            pendingBodies[id] = (peerEmail, ChatCrypto.body(env))
            save()
            await deliver(id)
        } catch {
            mail?.banner = error.localizedDescription
        }
    }

    func retry(_ line: ChatLine) async {
        guard pendingBodies[line.id] != nil else { return }
        setStatus(line.id, .sending)
        await deliver(line.id)
    }

    private func deliver(_ id: String) async {
        guard let (email, body) = pendingBodies[id], let client = mail?.ewsClient else { return }
        do {
            let folder = try await ensureSetup(client)
            try await client.sendChat(to: email, subject: ChatCrypto.subject, body: body, folderID: folder)
            pendingBodies[id] = nil
            setStatus(id, .sent)
        } catch {
            setStatus(id, .failed)
            mail?.banner = error.localizedDescription
        }
    }

    private func setStatus(_ id: String, _ status: ChatLine.Status) {
        if let i = lines.firstIndex(where: { $0.id == id }) { lines[i].status = status }
        save()
    }

    // MARK: Storage (decrypted chats stay on this device, protected by iOS file encryption)

    private struct Saved: Codable {
        var peers: [String: ChatPeer]
        var lines: [ChatLine]
        var seenItems: [String]
        var seenEnvelopes: [String]
    }

    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Chats")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func fileURL() -> URL? {
        guard let me else { return nil }
        let safe = String(me.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" })
        return Self.dir.appendingPathComponent("chats-\(safe).json")
    }

    static func url(for file: ChatFile) -> URL { dir.appendingPathComponent(file.localName) }

    private func storeFile(_ data: Data, name: String, type: String) -> ChatFile? {
        let local = UUID().uuidString + "-" + String(name.suffix(40)).replacingOccurrences(of: "/", with: "_")
        do {
            try data.write(to: Self.dir.appendingPathComponent(local), options: Self.writeOptions)
            return ChatFile(name: name, type: type, size: data.count, localName: local)
        } catch { return nil }
    }

    private static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        [.atomic]
        #endif
    }

    func load() {
        guard let url = fileURL(), let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        peers = saved.peers
        lines = saved.lines.map { var l = $0; if l.status == .sending { l.status = .failed }; return l }
        seenItemIDs = Set(saved.seenItems)
        seenEnvelopes = Set(saved.seenEnvelopes)
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// Coalesces bursts of changes and writes in the background (keeps scrolling smooth).
    private func save() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let url = fileURL() else { return }
            let saved = Saved(peers: peers, lines: lines, seenItems: Array(seenItemIDs.suffix(2000)), seenEnvelopes: Array(seenEnvelopes.suffix(4000)))
            let options = Self.writeOptions
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(saved) { try? data.write(to: url, options: options) }
            }.value
        }
    }

    /// Sign-out: forget this mailbox's chats on the device (encrypted copies stay on the server).
    func reset() {
        saveTask?.cancel()
        peers = [:]; lines = []; seenItemIDs = []; seenEnvelopes = []; folderID = nil; pendingBodies = [:]
    }
}
