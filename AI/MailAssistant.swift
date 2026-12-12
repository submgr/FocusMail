import Foundation

// The AI layer. Everything goes through `MailAssistant`, so the placeholder
// can later be swapped for Apple's on-device Foundation Models (or a cloud model)
// without touching the UI.

enum MailPriority: String {
    case urgent, normal, later

    var title: String {
        switch self {
        case .urgent: L("Urgent")
        case .normal: L("Normal")
        case .later: L("Can wait")
        }
    }
    var icon: String {
        switch self {
        case .urgent: "flame.fill"
        case .normal: "circle"
        case .later: "moon.zzz"
        }
    }
}

enum ReplyIntent: String, CaseIterable, Identifiable {
    case general, thanks, moreTime, decline
    var id: String { rawValue }
    var label: String {
        switch self {
        case .general: L("Draft a reply")
        case .thanks: L("Say thanks")
        case .moreTime: L("Ask for more time")
        case .decline: L("Politely decline")
        }
    }
}

struct AssistantAnswer {
    var text: String
    var mailIDs: [String] = []
}

enum AssistantEvent: Sendable {
    case text(String)        // a piece of the reply (streamed)
    case mails([String])     // emails to show as cards under the reply
    case draft(EmailDraft)   // an email the AI wrote, to open in the editor
    case remembered([String]) // facts the AI saved to memory
}

protocol MailAssistant: Sendable {
    var isPlaceholder: Bool { get }
    func priority(of message: MailMessage) -> MailPriority
    func summary(of message: MailMessage) async throws -> String
    /// `notes` = what the user already typed or dictated; the reply must be built from it.
    func draftReply(to message: MailMessage, intent: ReplyIntent, notes: String) async throws -> String
    func draftNewMessage(subject: String) async throws -> String
    func answer(_ prompt: String, attachments: [ChatAttachment], history: [ChatMessage], inbox: [MailMessage]) -> AsyncThrowingStream<AssistantEvent, Error>
    /// Returns an edited version of the whole email (the user reviews each change).
    func editEmail(_ blocks: [EmailBlock], mode: EmailEditMode, subject: String, recipient: MailAddress?) async throws -> [EmailBlock]
    /// Rewrites one block following the user's instruction.
    func reviseBlock(_ block: EmailBlock, instruction: String, email: [EmailBlock]) async throws -> [EmailBlock]
}

/// Fake AI: simple keyword rules + canned text. Used when no AI server is connected.
struct PlaceholderAssistant: MailAssistant {
    var isPlaceholder: Bool { true }

    func answer(_ prompt: String, attachments: [ChatAttachment], history: [ChatMessage], inbox: [MailMessage]) -> AsyncThrowingStream<AssistantEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var answer = await cannedAnswer(prompt, inbox: inbox)
                let p = prompt.lowercased()
                if ["code", "python", "javascript", "swift", "html", "код", "программ"].contains(where: p.contains) {
                    answer = .init(text: "I only help with email and communication, so I can't help with code. Want me to check what's urgent in your inbox instead?")
                } else if ["write", "draft", "напиши", "ответь", "письмо"].contains(where: p.contains) {
                    continuation.yield(.text("Here's a draft (placeholder AI):"))
                    continuation.yield(.draft(EmailDraft(to: [], subject: "", body: "Hi,\n\n\(prompt)\n\nBest regards", replyToID: nil)))
                    continuation.finish()
                    return
                }
                if !attachments.isEmpty {
                    let names = attachments.map { "“\($0.name)”" }.joined(separator: ", ")
                    answer = .init(text: "I got \(names), but I can't read files yet because the AI is a placeholder. Connect your AI server in Settings → AI → Account and I'll be able to read images and PDFs.")
                }
                var first = true
                // Fake streaming, word by word.
                for word in answer.text.split(separator: " ", omittingEmptySubsequences: false) {
                    if Task.isCancelled { break }
                    continuation.yield(.text((first ? "" : " ") + word))
                    first = false
                    try? await Task.sleep(for: .milliseconds(25))
                }
                if !Task.isCancelled { continuation.yield(.mails(answer.mailIDs)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private let urgentWords = ["urgent", "asap", "immediately", "deadline", "action required", "today", "срочно"]
    private let laterWords = ["unsubscribe", "newsletter", "noreply", "no-reply", "notification", "digest", "promo"]

    func priority(of m: MailMessage) -> MailPriority {
        let text = "\(m.subject) \(m.preview) \(m.from?.email ?? "")".lowercased()
        if laterWords.contains(where: text.contains) { return .later }
        if m.importance == "High" || urgentWords.contains(where: text.contains) { return .urgent }
        return .normal
    }

    func summary(of m: MailMessage) async -> String {
        try? await Task.sleep(for: .milliseconds(600))
        let text = m.cleanBody
        guard !text.isEmpty else { return "This email has no text." }
        return "AI summary will appear here. For now, it starts with: “\(text.snippet(170))”"
    }

    func draftReply(to m: MailMessage, intent: ReplyIntent, notes: String) async -> String {
        try? await Task.sleep(for: .milliseconds(500))
        if !notes.isEmpty { return notes }
        let name = m.from?.firstName ?? "there"
        let middle = switch intent {
        case .general: L("Thanks for your email. I'll look into this and get back to you shortly.")
        case .thanks: L("Thank you, got it!")
        case .moreTime: L("Could I have a bit more time on this? I'll follow up by the end of the week.")
        case .decline: L("Thanks for thinking of me. Unfortunately I can't take this on right now.")
        }
        return "Hi \(name),\n\n\(middle)\n\nBest regards"
    }

    func draftNewMessage(subject: String) async -> String {
        try? await Task.sleep(for: .milliseconds(500))
        let about = subject.isEmpty ? "" : " about \(subject)"
        return "Hi,\n\nI'm writing\(about). [AI draft placeholder]\n\nBest regards"
    }

    private func cannedAnswer(_ prompt: String, inbox: [MailMessage]) async -> AssistantAnswer {
        try? await Task.sleep(for: .milliseconds(400))
        let p = prompt.lowercased()
        let unread = inbox.filter { !$0.isRead }
        let urgent = unread.filter { priority(of: $0) == .urgent }
        let later = inbox.filter { priority(of: $0) == .later }
        let note = "\n\n_Placeholder answer. Connect your AI server in Settings → AI → Account._"

        if p.contains("urgent") || p.contains("important") || p.contains("срочн") {
            if urgent.isEmpty {
                return .init(text: "Nothing unread looks urgent right now. You can breathe. 🌿" + note)
            }
            return .init(text: "**\(urgent.count) unread email\(urgent.count == 1 ? "" : "s") look urgent.** Start with these:" + note,
                         mailIDs: urgent.prefix(5).map(\.id))
        }
        if p.contains("summar") || p.contains("overview") || p.contains("today") {
            let today = inbox.filter { Calendar.current.isDateInToday($0.received) }
            return .init(text: """
                Here's your inbox at a glance:

                • **\(unread.count)** unread
                • **\(urgent.count)** look urgent
                • **\(today.count)** arrived today
                • **\(later.count)** can probably wait (newsletters, notifications)
                """ + note, mailIDs: unread.prefix(3).map(\.id))
        }
        if p.contains("wait") || p.contains("reply") || p.contains("respond") {
            let asking = unread.filter { priority(of: $0) != .later && ($0.subject + $0.preview).contains("?") }
            if asking.isEmpty {
                return .init(text: "I don't see anyone clearly waiting on an answer from you." + note)
            }
            return .init(text: "These people seem to be asking you something:" + note, mailIDs: asking.prefix(5).map(\.id))
        }
        if p.contains("plan") || p.contains("focus") || p.contains("start") {
            return .init(text: """
                Here's a gentle plan:

                1. **5 min**: handle the \(urgent.count) urgent one\(urgent.count == 1 ? "" : "s")
                2. **10 min**: answer quick questions
                3. **Later**: skim or delete \(later.count) newsletters

                One step at a time. You've got this.
                """ + note, mailIDs: urgent.prefix(3).map(\.id))
        }
        return .init(text: "I can't really think yet, because the AI is a placeholder for now. Soon I'll be able to answer “\(prompt)” using your mailbox. Meanwhile, here are your latest unread emails:" + note,
                     mailIDs: unread.prefix(3).map(\.id))
    }
}
