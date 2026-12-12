import Foundation

struct MailAddress: Hashable, Codable {
    var name: String
    var email: String

    var display: String { name.isEmpty ? email : name }
    var firstName: String { display.split(separator: " ").first.map(String.init) ?? display }
    var initials: String {
        let parts = display.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" }).prefix(2)
        let s = parts.compactMap(\.first).map(String.init).joined().uppercased()
        return s.isEmpty ? "?" : s
    }
}

enum MailFolder: String, CaseIterable, Identifiable {
    case inbox, sentitems, drafts, junkemail, deleteditems

    var id: String { rawValue }
    var title: String {
        switch self {
        case .inbox: L("Inbox")
        case .sentitems: L("Sent")
        case .drafts: L("Drafts")
        case .junkemail: L("Junk")
        case .deleteditems: L("Deleted")
        }
    }
    var icon: String {
        switch self {
        case .inbox: "tray"
        case .sentitems: "paperplane"
        case .drafts: "doc"
        case .junkemail: "xmark.bin"
        case .deleteditems: "trash"
        }
    }
    /// Folders where "the other person" is the recipient, not the sender.
    var showsRecipients: Bool { self == .sentitems || self == .drafts }
}

struct MailMessage: Identifiable, Hashable {
    let id: String
    var changeKey: String
    var subject: String
    var from: MailAddress?
    var displayTo: String
    var to: [MailAddress] = []
    var cc: [MailAddress] = []
    var received: Date
    var isRead: Bool
    var hasAttachments: Bool
    var importance: String
    var preview: String
    /// nil until the full message is loaded.
    var body: String?
    var conversationId: String = ""
    /// Original HTML of the email (nil for plain-text emails).
    var htmlBody: String? = nil
    /// Only the new part of the email, without quoted history (for threads).
    var uniqueHTML: String? = nil
    var uniqueText: String? = nil
    var attachments: [MailAttachment] = []

    /// Attachments to list (inline images are shown inside the email).
    var visibleAttachments: [MailAttachment] { attachments.filter { !$0.isInline || !$0.isImage } }

    var displaySubject: String { subject.isEmpty ? "(no subject)" : subject }
    var senderName: String { from?.display ?? L("Unknown sender") }

    var cleanBody: String {
        (body ?? preview).cleanedMailText
    }
}

struct MailAttachment: Identifiable, Hashable {
    let id: String
    var name: String
    var contentType: String
    var size: Int
    var isInline: Bool
    var contentId: String?
    /// An attached email (.eml) rather than a file.
    var isItem: Bool

    var isImage: Bool { contentType.lowercased().hasPrefix("image/") }
    var isPDF: Bool { contentType.lowercased() == "application/pdf" || name.lowercased().hasSuffix(".pdf") }
    var icon: String {
        if isItem { return "envelope" }
        if isImage { return "photo" }
        if isPDF { return "doc.richtext" }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "doc", "docx", "pages", "txt", "rtf": return "doc.text"
        case "xls", "xlsx", "numbers", "csv": return "tablecells"
        case "ppt", "pptx", "key": return "rectangle.on.rectangle"
        case "zip", "rar", "7z": return "doc.zipper"
        default: return "paperclip"
        }
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

extension String {
    /// Rough HTML → readable text (for AI, previews and plain display).
    var htmlToPlainText: String {
        var s = self
        s = s.replacingOccurrences(of: "(?is)<(style|script|head)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|tr|li|h[1-6]|blockquote|table)>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<li[^>]*>", with: "• ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v, options: .caseInsensitive) }
        // Numeric entities like &#8217; / &#x2019;
        while let r = s.range(of: "&#(x?)([0-9a-fA-F]+);", options: .regularExpression) {
            let token = s[r].dropFirst(2).dropLast()
            let isHex = token.hasPrefix("x") || token.hasPrefix("X")
            let scalar = UInt32(isHex ? String(token.dropFirst()) : String(token), radix: isHex ? 16 : 10).flatMap(Unicode.Scalar.init)
            s.replaceSubrange(r, with: scalar.map { String(Character($0)) } ?? "")
        }
        s = s.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
        s = s.replacingOccurrences(of: "[ \t]+\n", with: "\n", options: .regularExpression)
        return s.cleanedMailText
    }

    var cleanedMailText: String {
        self.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n[ \t]*\n([ \t]*\n)+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Single-line, whitespace-collapsed snippet.
    func snippet(_ max: Int) -> String {
        let flat = split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }
}

extension Date {
    var mailTimestamp: String {
        let cal = Calendar.current
        if cal.isDateInToday(self) { return text(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(self) { return L("Yesterday") }
        if let days = cal.dateComponents([.day], from: self, to: .now).day, days < 7 {
            return formatted(.dateTime.locale(AppLanguage.shared.locale).weekday(.wide))
        }
        return formatted(.dateTime.locale(AppLanguage.shared.locale).day().month(.abbreviated))
    }
}
