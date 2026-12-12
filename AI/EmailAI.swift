import Foundation

enum EmailEditMode: Equatable {
    /// Better wording, same structure.
    case improve
    /// Turn plain text into cards / buttons / timelines / charts where it helps.
    case beautify
    /// Write / update the email from what the user said out loud.
    case fromSpeech(String)
}

enum EmailAIError: LocalizedError {
    case unreadable
    var errorDescription: String? { "The AI's answer couldn't be turned into an email. Try again." }
}

/// Describes the block JSON format to the AI.
let emailBlockSchema = """
An email is JSON: {"blocks":[ ... ]}. Block types and fields:
- {"type":"paragraph","text":"...","tone":"normal|secondary|small|success|error|warning"}
  Inline formatting inside text: **bold**, *italic*, ++underline++, ~~strike~~, `code`, [link text](https://url). Use "\\n" for line breaks.
- {"type":"heading","text":"..."}
- {"type":"quote","text":"..."}
- {"type":"divider"}
- {"type":"button","text":"Button label","url":"https://...","buttonKind":"primary|outline|plain|destructive","emoji":""}
- {"type":"card","emoji":"✉️","text":"Title","subtitle":"...","badge":"Active","badgeColor":"green",
   "items":[{"title":"Stat label","detail":"1 284","color":"green"}], "buttonTitle":"Open","url":"https://..."}
- {"type":"tiles","items":[{"emoji":"📅","title":"...","detail":"..."}]}   (2-column grid)
- {"type":"bars","text":"Title","total":100,"items":[{"title":"Label","value":60,"color":"blue"}]}   (progress bars)
- {"type":"chart","text":"Title","chartKind":"donut|pie","subtitle":"caption","items":[{"title":"Label","value":45,"color":"sky"}]}
- {"type":"timeline","items":[{"title":"Step","detail":"What happens"}]}
Colors: blue, sky, green, yellow, orange, red, purple, gray.
Rules: answer with JSON only. Keep the email's language. Never invent facts, numbers, links or dates that aren't in the email.
"""

extension EmailBlock {
    static func encodeForAI(_ blocks: [EmailBlock]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = (try? encoder.encode(["blocks": blocks])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Tolerant: accepts ```json fences, extra text around the JSON, or a bare array.
    static func decodeFromAI(_ text: String) throws -> [EmailBlock] {
        /// Skips blocks the app doesn't know instead of failing the whole answer.
        struct Lossy: Decodable {
            let block: EmailBlock?
            init(from decoder: Decoder) throws { block = try? EmailBlock(from: decoder) }
        }
        struct Wrapper: Decodable {
            let blocks: [EmailBlock]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                blocks = try c.decode([Lossy].self, forKey: .blocks).compactMap(\.block)
            }
            enum CodingKeys: String, CodingKey { case blocks }
        }
        let decoder = JSONDecoder()
        var candidates: [String] = [text]
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            candidates.append(String(text[start...end]))
        }
        if let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end {
            candidates.append(String(text[start...end]))
        }
        for c in candidates {
            let data = Data(c.utf8)
            if let w = try? decoder.decode(Wrapper.self, from: data) { return w.blocks }
            if let list = try? decoder.decode([Lossy].self, from: data) { return list.compactMap(\.block) }
        }
        throw EmailAIError.unreadable
    }
}

extension ServerAssistant {
    func editEmail(_ blocks: [EmailBlock], mode: EmailEditMode, subject: String, recipient: MailAddress?) async throws -> [EmailBlock] {
        let task = switch mode {
        case .fromSpeech(let spoken):
            "The user dictated what they want to say (speech-to-text, may have recognition mistakes, filler words, and spoken corrections like \"no wait, Friday\"). Write the email from it: understand the intent, apply their corrections, and keep it natural and short. If the email already has content, update or extend it accordingly.\nDictation: \"\(spoken)\""
        case .improve:
            "Improve this email: fix grammar and spelling, make it clearer, warmer and more concise. Keep the meaning, the language and the block structure. Only change blocks that really need it; leave good blocks exactly as they are."
        case .beautify:
            "Make this email beautiful and easy to scan, especially for someone who skims. Use headings, **bold** key facts, short paragraphs, and turn content into cards, buttons (for links), timelines (for steps/dates), tiles, progress bars or charts (only for real numbers in the email) where it genuinely helps. Don't overdo it. Keep all information."
        }
        let answer = try await client.complete([
            .init(role: "system", content: "You edit emails in a block format.\n\(emailBlockSchema)\n\n\(memory.promptContext(for: recipient))"),
            .init(role: "user", content: "\(task)\nSubject: \(subject)\nEmail:\n\(EmailBlock.encodeForAI(blocks))"),
        ])
        return try EmailBlock.decodeFromAI(answer)
    }

    func reviseBlock(_ block: EmailBlock, instruction: String, email: [EmailBlock]) async throws -> [EmailBlock] {
        let answer = try await client.complete([
            .init(role: "system", content: "You edit one block of an email.\n\(emailBlockSchema)\nReturn {\"blocks\":[...]} with the replacement for that one block (usually exactly one block)."),
            .init(role: "user", content: "Whole email for context:\n\(EmailBlock.encodeForAI(email))\n\nBlock to change:\n\(EmailBlock.encodeForAI([block]))\n\nInstruction: \(instruction)"),
        ])
        return try EmailBlock.decodeFromAI(answer)
    }
}

extension PlaceholderAssistant {
    /// Fake edits so the review flow can be tried without an AI server.
    func editEmail(_ blocks: [EmailBlock], mode: EmailEditMode, subject: String, recipient: MailAddress?) async throws -> [EmailBlock] {
        try? await Task.sleep(for: .milliseconds(700))
        switch mode {
        case .fromSpeech(let spoken):
            let existing = blocks.filter { !$0.summary.isEmpty }
            return existing + [EmailBlock(type: .paragraph, text: spoken)]
        case .improve:
            return blocks.map { b in
                guard b.type == .paragraph || b.type == .heading else { return b }
                var b = b
                var t = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
                t = t.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
                if let first = t.first, first.isLowercase { t = first.uppercased() + t.dropFirst() }
                if b.type == .paragraph, let last = t.last, !".!?:…)".contains(last) { t += "." }
                b.text = t
                return b
            }
        case .beautify:
            var result = blocks
            if let first = result.firstIndex(where: { $0.type == .paragraph && !$0.text.isEmpty }) {
                var heading = EmailBlock(type: .heading, text: subject.isEmpty ? "Hello" : subject)
                heading.tone = .normal
                result.insert(heading, at: first)
            }
            result.append(EmailBlock(type: .divider))
            var note = EmailBlock(type: .paragraph, text: "Formatted by placeholder AI. Connect your AI server for real formatting.")
            note.tone = .small
            result.append(note)
            return result
        }
    }

    func reviseBlock(_ block: EmailBlock, instruction: String, email: [EmailBlock]) async throws -> [EmailBlock] {
        try? await Task.sleep(for: .milliseconds(500))
        var b = block
        if !b.text.isEmpty { b.text += " (\(instruction))" }
        return [b]
    }
}
