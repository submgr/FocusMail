import Foundation

/// What a conversation means for you. Reading an email doesn't resolve anything.
enum Duty: String, Codable, CaseIterable {
    case decision   // needs your reply / decision / action
    case promised   // you committed to something
    case waiting    // you asked, they haven't answered
    case later      // might become relevant
    case resolved   // was something, now done
    case nothing    // never needed anything

    var title: String {
        switch self {
        case .decision: L("Needs your decision")
        case .promised: L("You promised something")
        case .waiting: L("Waiting for someone")
        case .later: L("Might become relevant")
        case .resolved: L("Resolved")
        case .nothing: L("Nothing to do")
        }
    }
    var subtitle: String {
        switch self {
        case .decision: L("Only you can decide what happens next.")
        case .promised: L("Commitments from your own emails.")
        case .waiting: L("I'll nudge you when it's time.")
        case .later: L("No action needed right now.")
        case .resolved: L("You can safely forget about these.")
        case .nothing: L("FYI, automated, done.")
        }
    }
    var icon: String {
        switch self {
        case .decision: "arrow.triangle.branch"
        case .promised: "hand.raised"
        case .waiting: "hourglass"
        case .later: "bookmark"
        case .resolved: "checkmark.circle"
        case .nothing: "moon.zzz"
        }
    }
}

/// AI (or rule) verdict for one email. Saved on the device, made once.
struct TriageResult: Codable, Equatable {
    var duty: Duty
    var action: String = ""
    var summary: String = ""
    var deadline: Date?
    var sortedAt = Date()
}

/// One conversation on the Home dashboard.
struct TrackedItem: Identifiable {
    let id: String          // conversation key
    let message: MailMessage
    let duty: Duty
    let action: String
    let summary: String
    let deadline: Date?
    let byAI: Bool

    var person: String {
        message.from?.firstName ?? message.to.first?.firstName ?? message.displayTo
    }
}

/// Background sorting: free rules first, then a few batched AI requests for what's new.
/// Every result is saved, so opening Home costs zero AI calls.
@Observable @MainActor
final class TriageStore {
    @ObservationIgnored weak var mail: MailStore?

    private(set) var results: [String: TriageResult] = [:]
    /// Conversations you marked done (key → when). A newer email reopens them.
    private(set) var doneOverrides: [String: Date] = [:]
    private(set) var inbox: [MailMessage] = []
    private(set) var sent: [MailMessage] = []
    private(set) var items: [TrackedItem] = []
    /// Newsletters / notifications sorted away for free.
    private(set) var handled: [MailMessage] = []
    private(set) var isSorting = false
    private(set) var lastError: String?
    /// How often each email was opened (for Benis's "you opened this 4 times").
    private(set) var openCounts: [String: Int] = UserDefaults.standard.dictionary(forKey: "openCounts") as? [String: Int] ?? [:]

    @ObservationIgnored private var lastSentFetch = Date.distantPast
    @ObservationIgnored private var syncing = false

    static let batchSize = 20
    static let maxBatchesPerSync = 3
    static let dailyRequestCap = 80
    static let window: TimeInterval = 14 * 86400

    init(mail: MailStore) {
        self.mail = mail
        load()
        mail.knownSummary = { [weak self] id in self?.results[id]?.summary }
    }

    // MARK: Sync

    /// Called after every mail refresh. Cheap: AI only sees emails it hasn't seen yet.
    func sync() async {
        guard let mail, mail.phase == .signedIn, !syncing else { return }
        syncing = true
        defer { syncing = false }
        if let fresh = try? await mail.fetch(.inbox, limit: 60) { inbox = fresh }
        if Date().timeIntervalSince(lastSentFetch) > 300, let fresh = try? await mail.fetch(.sentitems, limit: 40) {
            sent = fresh
            lastSentFetch = .now
        }
        rebuild()
        await sortNew()
    }

    /// Replaces the mail being sorted and rebuilds the dashboard, with no server or AI.
    /// Unit tests use this to feed in synthetic emails.
    func replaceMail(inbox: [MailMessage], sent: [MailMessage]) {
        self.inbox = inbox
        self.sent = sent
        rebuild()
    }

    private func sortNew() async {
        guard let mail, let client = mail.sortingClient, !isSorting else { return }
        let cutoff = Date().addingTimeInterval(-Self.window)
        let sentIDs = Set(sent.map(\.id))
        let pending = (inbox + sent)
            .filter { $0.received > cutoff && results[$0.id] == nil && Self.ruleDuty($0, isSent: sentIDs.contains($0.id)) == nil }
            .sorted { $0.received > $1.received }
        guard !pending.isEmpty else { return }

        isSorting = true
        defer { isSorting = false }
        for start in stride(from: 0, to: min(pending.count, Self.batchSize * Self.maxBatchesPerSync), by: Self.batchSize) {
            guard Self.useBudget() else { lastError = L("Daily AI sorting limit reached. Continuing tomorrow."); return }
            let batch = Array(pending[start..<min(start + Self.batchSize, pending.count)])
            do {
                let answer = try await client.complete(Self.prompt(batch, sentIDs: sentIDs, me: mail.account.map { MailAddress(name: "", email: $0.email) }))
                for (i, r) in Self.parse(answer, count: batch.count) { results[batch[i].id] = r }
                // Emails the AI skipped: don't retry forever.
                for m in batch where results[m.id] == nil { results[m.id] = TriageResult(duty: .nothing) }
                lastError = nil
                save()
                rebuild()
            } catch {
                lastError = error.localizedDescription
                return
            }
        }
    }

    // MARK: Free rules

    private static let autoWords = ["unsubscribe", "newsletter", "noreply", "no-reply", "donotreply", "do-not-reply",
                                    "notification", "digest", "promo", "mailer-daemon", "рассылк", "отписаться"]

    /// Non-nil = decided without AI.
    static func ruleDuty(_ m: MailMessage, isSent: Bool) -> Duty? {
        if isSent { return nil }
        let text = "\(m.from?.email ?? "") \(m.subject) \(m.preview)".lowercased()
        return autoWords.contains(where: text.contains) ? .nothing : nil
    }

    /// Rough guess when no AI is connected (not saved).
    private static func guess(_ m: MailMessage, isSent: Bool) -> TriageResult {
        let text = (m.subject + " " + m.preview).lowercased()
        let asks = text.contains("?") || ["urgent", "asap", "please", "срочно", "прошу", "пожалуйста"].contains(where: text.contains)
        if isSent { return TriageResult(duty: asks ? .waiting : .nothing) }
        return TriageResult(duty: asks ? .decision : .later)
    }

    // MARK: Conversations → dashboard

    func rebuild() {
        let me = mail?.account?.email.lowercased()
        let sentIDs = Set(sent.map(\.id))
        func isMine(_ m: MailMessage) -> Bool { sentIDs.contains(m.id) || (me != nil && m.from?.email.lowercased() == me) }
        func result(_ m: MailMessage) -> (TriageResult, Bool) {
            if let r = results[m.id] { return (r, true) }
            if let d = Self.ruleDuty(m, isSent: isMine(m)) { return (TriageResult(duty: d), false) }
            return (Self.guess(m, isSent: isMine(m)), false)
        }

        let cutoff = Date().addingTimeInterval(-Self.window)
        var seen = Set<String>()
        var all = (inbox + sent).filter { m in seen.insert(m.id).inserted && m.received > cutoff }
        all.sort { $0.received > $1.received }
        var groups: [String: [MailMessage]] = [:]
        var order: [String] = []
        for m in all {
            let key = m.conversationId.isEmpty ? m.id : m.conversationId
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(m)
        }

        var built: [TrackedItem] = []
        var auto: [MailMessage] = []
        for key in order {
            let msgs = groups[key]!   // newest first
            let lastIn = msgs.first { !isMine($0) }
            let lastOut = msgs.first(where: isMine)
            let newest = msgs[0]

            if let done = doneOverrides[key], newest.received <= done {
                built.append(item(key, newest, .resolved, result(newest)))
                continue
            }
            let answered = lastIn != nil && lastOut != nil && lastOut!.received > lastIn!.received
            let inResult = lastIn.map(result)
            let outResult = lastOut.map(result)

            if let lastIn, let inResult, !answered, inResult.0.duty == .decision {
                built.append(item(key, lastIn, .decision, inResult))
            } else if let lastOut, let outResult, outResult.0.duty == .promised {
                built.append(item(key, lastOut, .promised, outResult))
            } else if let lastOut, let outResult, outResult.0.duty == .waiting, lastIn == nil || lastOut.received > lastIn!.received {
                built.append(item(key, lastOut, .waiting, outResult))
            } else if let lastIn, let inResult, !answered, inResult.0.duty == .later {
                built.append(item(key, lastIn, .later, inResult))
            } else if let lastIn, Self.ruleDuty(lastIn, isSent: false) != nil, lastOut == nil {
                auto.append(lastIn)
            } else {
                built.append(item(key, newest, lastOut != nil && lastIn != nil ? .resolved : .nothing, result(newest)))
            }
        }
        items = built
        handled = auto
    }

    private func item(_ key: String, _ m: MailMessage, _ duty: Duty, _ r: (TriageResult, Bool)) -> TrackedItem {
        TrackedItem(id: key, message: m, duty: duty, action: r.0.action, summary: r.0.summary, deadline: r.0.deadline, byAI: r.1)
    }

    // MARK: Dashboard queries (no AI)

    func items(_ duty: Duty) -> [TrackedItem] { items.filter { $0.duty == duty } }

    var deadlines: [TrackedItem] {
        let soon = Date().addingTimeInterval(7 * 86400)
        return items.filter { [.decision, .promised, .waiting].contains($0.duty) && ($0.deadline.map { $0 <= soon } ?? false) }
            .sorted { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
    }

    /// "What you should do today": up to 5 concrete actions.
    var today: [TrackedItem] {
        let decisions = items(.decision).sorted { a, b in
            switch (a.deadline, b.deadline) {
            case let (x?, y?): x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.message.received > b.message.received
            }
        }
        let promises = items(.promised)
        let stale = items(.waiting).filter { $0.message.received < Date().addingTimeInterval(-3 * 86400) }
        return Array((Array(decisions.prefix(3)) + promises.prefix(2) + stale.prefix(2) + decisions.dropFirst(3)).prefix(5))
    }

    func duty(ofMessage id: String) -> Duty? {
        items.first { $0.message.id == id || $0.id == (inbox + sent).first { $0.id == id }?.conversationId }?.duty
    }

    // MARK: User actions

    func markDone(_ item: TrackedItem) {
        doneOverrides[item.id] = max(.now, item.message.received)
        save(); rebuild()
    }

    func reopen(_ item: TrackedItem) {
        doneOverrides[item.id] = nil
        if results[item.message.id]?.duty == .nothing || results[item.message.id]?.duty == .later {
            results[item.message.id]?.duty = .decision
        }
        save(); rebuild()
    }

    func noteOpened(_ id: String) {
        openCounts[id, default: 0] += 1
        if openCounts.count > 300 { openCounts = openCounts.filter { $0.value > 1 } }
        UserDefaults.standard.set(openCounts, forKey: "openCounts")
    }

    // MARK: AI request

    static func prompt(_ batch: [MailMessage], sentIDs: Set<String>, me: MailAddress?) -> [AIChatMessage] {
        let today = Date.now.formatted(.iso8601.year().month().day())
        let system = """
            You sort emails for a busy person who is easily overwhelmed by email\(me.map { " (\($0.email))" } ?? ""). Today is \(today).
            Reply with JSON only: {"items":[{"id":1,"duty":"…","action":"…","summary":"…","deadline":"YYYY-MM-DD or null"}]}
            RECEIVED emails, duty: "decision" = the user must reply, decide, approve, send or do something; \
            "later" = useful info that may matter later; "nothing" = FYI, automated, thanks, already handled.
            SENT emails (written by the user), duty: "promised" = the user committed to do something; \
            "waiting" = the user asked something and expects an answer; "nothing" = otherwise.
            action: imperative, max 8 words, in \(AppLanguage.shared.isRussian ? "Russian" : "English"), concrete (e.g. "Confirm Q4 numbers to Anna"). "" if duty is nothing.
            summary: one short sentence: what it's about and what they want. In \(AppLanguage.shared.isRussian ? "Russian" : "English").
            deadline: only if a date is stated or clearly implied.
            """
        let lines = batch.enumerated().map { i, m -> String in
            let isSent = sentIDs.contains(m.id)
            let who = isSent ? "SENT to: \(m.to.first?.display ?? m.displayTo)" : "RECEIVED from: \(m.from.map { "\($0.display) <\($0.email)>" } ?? "?")"
            let text = (m.uniqueText ?? m.body ?? m.preview).cleanedMailText.snippet(400)
            return "#\(i + 1) \(who) · \(m.received.formatted(.iso8601.year().month().day())) · Subject: \(m.displaySubject)\n\(text)"
        }
        return [.init(role: "system", content: system), .init(role: "user", content: lines.joined(separator: "\n\n"))]
    }

    /// Lenient: tolerates ```json fences and extra text.
    static func parse(_ answer: String, count: Int) -> [(Int, TriageResult)] {
        guard let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"),
              let obj = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [String: Any],
              let list = obj["items"] as? [[String: Any]] else { return [] }
        let dateFormat = Date.ISO8601FormatStyle().year().month().day()
        return list.compactMap { d in
            let n = (d["id"] as? Int) ?? Int("\(d["id"] ?? "")".filter(\.isNumber)) ?? 0
            guard n >= 1, n <= count, let duty = Duty(rawValue: (d["duty"] as? String ?? "").lowercased()) else { return nil }
            let deadline = (d["deadline"] as? String).flatMap { try? Date(String($0.prefix(10)), strategy: dateFormat) }
            return (n - 1, TriageResult(duty: duty, action: d["action"] as? String ?? "", summary: d["summary"] as? String ?? "", deadline: deadline))
        }
    }

    // MARK: Budget & storage

    /// Hard daily cap on sorting requests, so a bug can never burn tokens.
    private static func useBudget() -> Bool {
        let key = "triageBudget", day = Date.now.formatted(.iso8601.year().month().day())
        var state = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        if state.keys.first != day { state = [day: 0] }
        guard state[day, default: 0] < dailyRequestCap else { return false }
        state[day, default: 0] += 1
        UserDefaults.standard.set(state, forKey: key)
        return true
    }

    private struct Saved: Codable {
        var results: [String: TriageResult]
        var done: [String: Date]
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("triage.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        results = saved.results
        doneOverrides = saved.done
    }

    private func save() {
        // Forget anything older than 30 days.
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        results = results.filter { $0.value.sortedAt > cutoff }
        doneOverrides = doneOverrides.filter { $0.value > cutoff }
        if let data = try? JSONEncoder().encode(Saved(results: results, done: doneOverrides)) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }

    /// Sign-out / account switch.
    func reset() {
        results = [:]; doneOverrides = [:]; inbox = []; sent = []; items = []; handled = []
        try? FileManager.default.removeItem(at: Self.fileURL)
    }
}
