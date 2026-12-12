import Foundation

/// Real AI through your private server (PrivateServer/Chat.php).
struct ServerAssistant: MailAssistant {
    let client: AIServerClient
    /// Cheaper model for summaries (falls back to `client`).
    var fast: AIServerClient? = nil
    /// What the user taught Mr. Benis: facts, instructions, writing style.
    var memory = AIMemory()
    /// People the user emails (so "write to Anna" finds Anna's address).
    var people: [MailAddress] = []
    private let rules = PlaceholderAssistant()

    var isPlaceholder: Bool { false }

    private var persona: String {
        """
        You are \(memory.assistantName), the assistant inside "Focus Mail", an email app for people who get overwhelmed by email. \
        \(memory.tone.prompt) Be brief. Lead with what matters and what action is needed. \
        Use short paragraphs or short bullet lists. Don't use markdown headings. \
        Answer in the user's language\(AppLanguage.shared.isRussian ? " (the app is set to Russian, so default to Russian)" : "").
        """
    }

    /// Chat is only for email & communication.
    private let scope = """
        You ONLY help with: the user's email and inbox, writing/replying/translating/summarizing messages, \
        communication with people (tone, what to say, follow-ups, meetings mentioned in emails), \
        and the user's own preferences and memory for this app. \
        If asked for anything else (code, homework, general knowledge, math, stories, etc.), \
        politely decline in one short sentence and offer email help instead.
        """

    /// Priority stays rule-based for now (an AI call per email would be slow).
    func priority(of message: MailMessage) -> MailPriority {
        rules.priority(of: message)
    }

    func summary(of m: MailMessage) async throws -> String {
        try await (fast ?? client).complete([
            .init(role: "system", content: persona + " Summarize the email in 1–2 short sentences. If the sender needs something, say what and by when. Write in the email's language."),
            .init(role: "user", content: Self.emailText(m)),
        ])
    }

    func draftReply(to m: MailMessage, intent: ReplyIntent, notes: String) async throws -> String {
        let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let intentGoal = switch intent {
        case .general: "Write a helpful reply."
        case .thanks: "Write a short thank-you reply."
        case .moreTime: "Write a reply politely asking for more time."
        case .decline: "Write a reply politely declining."
        }
        let goal = notes.isEmpty ? intentGoal : """
            The user already wrote (or dictated) what they want to say. Turn it into a finished reply: \
            keep ALL their points, decisions, facts, numbers and dates, and their intent. Don't add new promises or facts, \
            don't change their answer. Fix grammar, punctuation and dictation mistakes, structure it, add a greeting \
            and a closing if fitting. Write in the language the user wrote in.
            """
        var user = Self.emailText(m)
        if !notes.isEmpty {
            user = "The email I'm replying to:\n\(user)\n\n---\nMy reply, in my own words (rough, may contain dictation mistakes):\n\(notes)"
        }
        let signed = !MailStore.signatureText.isEmpty
        return try await client.complete([
            .init(role: "system", content: """
                You write email replies on behalf of the user. \(goal) \(notes.isEmpty ? "Reply in the language of the email." : "") \
                Output only the reply text: no subject line and no quoted original.\(signed ? " End with a short closing line only; don't sign with a name, the app adds the signature." : "")

                \(memory.promptContext(for: m.from))
                """),
            .init(role: "user", content: user),
        ])
    }

    func draftNewMessage(subject: String) async throws -> String {
        try await client.complete([
            .init(role: "system", content: "You write short, clear emails on behalf of the user. Output only the email body.\n\n\(memory.promptContext(for: nil))"),
            .init(role: "user", content: subject.isEmpty ? "Write a short friendly email draft." : "Write an email about: \(subject)"),
        ])
    }

    func answer(_ prompt: String, attachments: [ChatAttachment], history: [ChatMessage], inbox: [MailMessage]) -> AsyncThrowingStream<AssistantEvent, Error> {
        let list = Array(inbox.prefix(40))
        let digest = list.enumerated().map { i, m in
            "[#\(i + 1)] \(m.isRead ? "" : "UNREAD · ")\(m.received.formatted(date: .abbreviated, time: .shortened)) · From: \(m.senderName) <\(m.from?.email ?? "")> · \"\(m.displaySubject)\"\(m.preview.isEmpty ? "" : " · \(m.preview.snippet(160))")"
        }.joined(separator: "\n")
        let contacts = people.prefix(40).map { "\($0.name.isEmpty ? $0.email : "\($0.name) <\($0.email)>")" }.joined(separator: ", ")
        let canLearn = memory.learnFacts

        var messages: [AIChatMessage] = [.init(role: "system", content: """
            \(persona)
            \(scope)
            Today is \(Date.now.formatted(date: .complete, time: .shortened)).

            \(memory.promptContext(for: nil))

            The user's current mailbox (newest first):
            \(digest.isEmpty ? "(empty)" : digest)

            People the user emails: \(contacts.isEmpty ? "(none yet)" : contacts)

            When you mention specific emails, cite them like [#3] so the app shows them as cards.
            When the user asks you to write or reply to an email, write it in the user's own style and put it at the end as:
            <email>{"to":[{"name":"…","email":"…"}],"subject":"…","replyTo":"#3 or empty","body":"plain text email"}</email>
            Use real addresses from the mailbox or people list; leave "to" empty if unknown. For replies set replyTo to the email's [#n].
            \(canLearn ? "If the user tells you a lasting fact about themselves, their work, people or preferences, save it with <remember>short fact</remember> (one tag per fact; don't mention the tag)." : "")
            """)]
        for m in history.suffix(12) where !m.text.isEmpty || !m.attachments.isEmpty {
            messages.append(m.role == .user
                ? Self.userMessage(m.text, m.attachments)
                : .init(role: "assistant", content: m.text))
        }
        messages.append(Self.userMessage(prompt, attachments))

        let stream = client.stream(messages)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var full = ""
                    for try await piece in stream {
                        full += piece
                        continuation.yield(.text(piece))
                    }
                    // Turn [#n] citations into email cards.
                    var ids: [String] = []
                    for match in full.matches(of: /\[#(\d+)\]/) {
                        if let n = Int(match.1), n >= 1, n <= list.count, !ids.contains(list[n - 1].id) {
                            ids.append(list[n - 1].id)
                        }
                    }
                    continuation.yield(.mails(ids))
                    if let json = ChatTags.draftJSON(in: full), let draft = EmailDraft.parse(json, inbox: list) {
                        continuation.yield(.draft(draft))
                    }
                    let facts = ChatTags.facts(in: full)
                    if canLearn && !facts.isEmpty {
                        continuation.yield(.remembered(facts))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Text + attachments → one user message. PDF text goes inline; images (and scanned PDF pages) as image parts.
    static func userMessage(_ text: String, _ attachments: [ChatAttachment]) -> AIChatMessage {
        var body = text
        for a in attachments {
            if let pdfText = a.text {
                body += "\n\n--- Attached PDF “\(a.name)” (\(a.pageCount ?? 0) pages) ---\n\(pdfText)\n--- End of PDF ---"
            } else if a.kind == .pdf {
                body += "\n\n(Attached scanned PDF “\(a.name)”: its pages are the images below.)"
            }
        }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body = "Please look at the attached file\(attachments.count == 1 ? "" : "s")."
        }
        var parts: [AIChatMessage.Part] = [.text(body)]
        for a in attachments { parts += a.images.map { .imageJPEG($0) } }
        return AIChatMessage(role: "user", parts: parts)
    }

    static func emailText(_ m: MailMessage) -> String {
        let to = m.to.isEmpty ? m.displayTo : m.to.map(\.display).joined(separator: ", ")
        return """
            From: \(m.senderName) <\(m.from?.email ?? "")>
            To: \(to)
            Date: \(m.received.formatted(date: .abbreviated, time: .shortened))
            Subject: \(m.displaySubject)

            \(String(m.cleanBody.prefix(8000)))
            """
    }
}
