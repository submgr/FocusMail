import Foundation

/// How the user writes to someone.
enum WritingStyle: String, Codable, CaseIterable, Identifiable {
    case formal, casual
    var id: String { rawValue }
    var title: String { L(self == .formal ? "Official" : "Friendly") }
    var emoji: String { self == .formal ? "👔" : "😎" }

    /// Rough guess from text (used when learning from sent emails).
    static func guess(_ text: String) -> WritingStyle {
        let t = text.lowercased()
        let formalMarkers = ["dear ", "regards", "sincerely", "kind regards", "уважаем", "с уважением", "здравствуйте", "добрый день"]
        return formalMarkers.contains(where: t.contains) ? .formal : .casual
    }
}

/// A real piece of the user's writing, used as a style example.
struct WritingSample: Codable, Identifiable, Equatable {
    var id = UUID()
    var style: WritingStyle
    /// What they were replying to (short), for context.
    var context: String
    var text: String
    var recipient: String?
    var date = Date()
    /// Onboarding samples are kept forever; learned ones rotate.
    var pinned = false
}

struct MemoryFact: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var date = Date()
    var learned = false
}

/// Everything Mr. Benis knows about the user. Stored as JSON on the device.
struct AIMemory: Codable, Equatable {
    var assistantName = "Mr. Benis"
    var instructions = ""
    var samples: [WritingSample] = []
    var facts: [MemoryFact] = []
    /// email (lowercased) → style. Missing = AI decides.
    var contactStyles: [String: WritingStyle] = [:]
    var learnFromSentEmails = true
    var learnFacts = true
    var onboardingDone = false
    /// "" = system language.
    var dictationLocale = ""
    /// 0 = strictly professional, 0.5 = calm and kind, 1 = playful and sarcastic.
    var playfulness = 0.75

    init() {}

    /// Missing keys keep their defaults, so adding a setting never wipes saved memory.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AIMemory()
        assistantName = try c.decodeIfPresent(String.self, forKey: .assistantName) ?? d.assistantName
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? d.instructions
        samples = (try? c.decodeIfPresent([WritingSample].self, forKey: .samples)) ?? d.samples
        facts = (try? c.decodeIfPresent([MemoryFact].self, forKey: .facts)) ?? d.facts
        contactStyles = (try? c.decodeIfPresent([String: WritingStyle].self, forKey: .contactStyles)) ?? d.contactStyles
        learnFromSentEmails = try c.decodeIfPresent(Bool.self, forKey: .learnFromSentEmails) ?? d.learnFromSentEmails
        learnFacts = try c.decodeIfPresent(Bool.self, forKey: .learnFacts) ?? d.learnFacts
        onboardingDone = try c.decodeIfPresent(Bool.self, forKey: .onboardingDone) ?? d.onboardingDone
        dictationLocale = try c.decodeIfPresent(String.self, forKey: .dictationLocale) ?? d.dictationLocale
        playfulness = try c.decodeIfPresent(Double.self, forKey: .playfulness) ?? d.playfulness
    }

    var tone: BenisTone { BenisTone(playfulness) }

    static let maxLearnedSamples = 24
    static let maxFacts = 200

    // MARK: Persistence

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ai-memory.json")
    }

    static func load() -> AIMemory {
        guard let data = try? Data(contentsOf: fileURL),
              let memory = try? JSONDecoder().decode(AIMemory.self, from: data) else { return AIMemory() }
        return memory
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }

    // MARK: Learning

    mutating func learn(sample text: String, replyingTo context: String, recipient: String?) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard learnFromSentEmails, clean.count >= 15 else { return }
        let style = recipient.flatMap { contactStyles[$0.lowercased()] } ?? WritingStyle.guess(clean)
        samples.append(WritingSample(style: style, context: context.snippet(200), text: String(clean.prefix(800)), recipient: recipient?.lowercased()))
        // Keep pinned (onboarding) + the newest learned ones.
        let learned = samples.filter { !$0.pinned }
        if learned.count > Self.maxLearnedSamples, let oldest = learned.first {
            samples.removeAll { $0.id == oldest.id }
        }
    }

    mutating func remember(_ fact: String, learned: Bool) {
        let clean = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !facts.contains(where: { $0.text.caseInsensitiveCompare(clean) == .orderedSame }) else { return }
        facts.append(MemoryFact(text: clean, learned: learned))
        if facts.count > Self.maxFacts { facts.removeFirst(facts.count - Self.maxFacts) }
    }

    // MARK: Prompt

    /// Personal context for every AI request: facts, instructions, writing style.
    func promptContext(for recipient: MailAddress?) -> String {
        var parts: [String] = []
        if !facts.isEmpty {
            parts.append("What you know about the user:\n" + facts.suffix(60).map { "- \($0.text)" }.joined(separator: "\n"))
        }
        if !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("The user's instructions for you (always follow):\n\(instructions)")
        }

        let key = recipient?.email.lowercased()
        let knownStyle = key.flatMap { contactStyles[$0] }
        var styleLine = "When writing emails for the user, write exactly like the user does, so it reads as written by a human, not AI: match their tone, length, greetings, sign-offs, punctuation and typical phrases. Avoid AI clichés (\"I hope this email finds you well\", \"I wanted to reach out\", \"delve\", lots of em-dashes, over-polite filler)."
        if let knownStyle {
            styleLine += " For this recipient use the user's \(knownStyle.title.lowercased()) style."
        } else if recipient != nil {
            styleLine += " Pick the user's official style for formal, external or senior contacts and their friendly style for close colleagues, based on how the other person writes."
        }
        parts.append(styleLine)

        // Examples: same recipient first, then matching style, newest first.
        let ranked = samples.sorted { a, b in
            let aScore = (a.recipient == key && key != nil ? 4 : 0) + (knownStyle == a.style ? 2 : 0) + (a.pinned ? 1 : 0)
            let bScore = (b.recipient == key && key != nil ? 4 : 0) + (knownStyle == b.style ? 2 : 0) + (b.pinned ? 1 : 0)
            return aScore != bScore ? aScore > bScore : a.date > b.date
        }
        let examples = ranked.prefix(5)
        if !examples.isEmpty {
            parts.append("Real examples of the user's writing (copy the style, never the content):\n" + examples.map {
                "[\($0.style.title)] replying to \"\($0.context)\":\n\"\"\"\n\($0.text)\n\"\"\""
            }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - Tags the AI can use in chat

enum ChatTags {
    /// <remember>fact</remember> → saved to memory.
    static func facts(in text: String) -> [String] {
        text.matches(of: /<remember>([\s\S]*?)<\/remember>/).map { String($0.1).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// <email>{json}</email> → a draft the user can open in the editor.
    static func draftJSON(in text: String) -> String? {
        text.firstMatch(of: /<email>([\s\S]*?)<\/email>/).map { String($0.1) }
    }

    /// Text without tags (also hides a tag that is still streaming in).
    static func visible(_ text: String) -> String {
        var t = text.replacing(/<remember>[\s\S]*?<\/remember>/, with: "")
        t = t.replacing(/<email>[\s\S]*?<\/email>/, with: "")
        if let open = t.range(of: "<remember>") ?? t.range(of: "<email>") {
            t = String(t[..<open.lowerBound])
        }
        // A partially streamed "<rem…" at the very end.
        if let lt = t.lastIndex(of: "<"), t.distance(from: lt, to: t.endIndex) < 10, !t[lt...].contains(">") {
            t = String(t[..<lt])
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// An email the AI drafted in chat.
struct EmailDraft: Equatable, Sendable {
    var to: [MailAddress]
    var subject: String
    var body: String
    /// Set when it's a reply to an email in the inbox.
    var replyToID: String?

    static func parse(_ json: String, inbox: [MailMessage]) -> EmailDraft? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let to: [MailAddress] = (obj["to"] as? [Any] ?? []).compactMap { item in
            if let s = item as? String { return s.contains("@") ? MailAddress(name: "", email: s) : nil }
            if let d = item as? [String: Any], let e = d["email"] as? String, e.contains("@") {
                return MailAddress(name: d["name"] as? String ?? "", email: e)
            }
            return nil
        }
        var replyID: String?
        if let ref = obj["replyTo"] as? String, let n = Int(ref.filter(\.isNumber)), n >= 1, n <= inbox.count {
            replyID = inbox[n - 1].id
        }
        let body = obj["body"] as? String ?? ""
        guard !body.isEmpty else { return nil }
        return EmailDraft(to: to, subject: obj["subject"] as? String ?? "", body: body, replyToID: replyID)
    }
}
