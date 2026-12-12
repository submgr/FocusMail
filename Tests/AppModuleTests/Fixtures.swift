import Foundation
@testable import AppModule

/// Synthetic test data only: no real people, addresses or mail.
enum Fixtures {
    static let me = MailAddress(name: "Test User", email: "me@example.com")
    static let anna = MailAddress(name: "Anna Petrova", email: "anna@example.com")
    static let shop = MailAddress(name: "Shop", email: "noreply@shop.example.com")

    static func mail(
        _ id: String,
        subject: String,
        preview: String = "",
        from: MailAddress? = anna,
        to: [MailAddress] = [],
        hoursAgo: Double = 1,
        conversation: String? = nil,
        importance: String = "Normal"
    ) -> MailMessage {
        MailMessage(
            id: id,
            changeKey: "ck-\(id)",
            subject: subject,
            from: from,
            displayTo: to.first?.display ?? "",
            to: to,
            received: Date().addingTimeInterval(-hoursAgo * 3600),
            isRead: false,
            hasAttachments: false,
            importance: importance,
            preview: preview,
            conversationId: conversation ?? "conv-\(id)"
        )
    }

    /// An email the user sent (from me to Anna).
    static func sent(_ id: String, subject: String, preview: String = "", hoursAgo: Double = 1, conversation: String? = nil) -> MailMessage {
        mail(id, subject: subject, preview: preview, from: me, to: [anna], hoursAgo: hoursAgo, conversation: conversation)
    }
}
