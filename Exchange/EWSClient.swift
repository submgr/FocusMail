import Foundation

// MARK: - Account

struct ExchangeAccount: Codable, Equatable {
    var email: String
    var username: String
    var serverURL: URL

    /// Turns "mail.company.com" or a full URL into the EWS endpoint URL.
    static func ewsURL(from input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var comps = URLComponents(string: s), let host = comps.host, !host.isEmpty else { return nil }
        if comps.path.isEmpty || comps.path == "/" { comps.path = "/EWS/Exchange.asmx" }
        return comps.url
    }

    var isExchangeOnline: Bool {
        let host = serverURL.host?.lowercased() ?? ""
        return host.hasSuffix("office365.com") || host.hasSuffix("outlook.office.com") || host.hasSuffix("outlook.com")
    }
}

// MARK: - Errors

enum EWSError: LocalizedError {
    case invalidServerAddress
    case exchangeOnlineNeedsOAuth
    case authenticationFailed
    case needsModernAuth
    case forbidden
    case endpointNotFound(URL)
    case certificateProblem
    case serverUnreachable(String)
    case networkBlocked
    case notExchange
    case http(Int)
    case soapFault(String)
    case exchange(code: String, message: String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .invalidServerAddress:
            "That server address doesn't look right. Use something like mail.company.com."
        case .exchangeOnlineNeedsOAuth:
            "This is Microsoft 365 (Exchange Online). It needs Microsoft sign-in (OAuth), which isn't supported yet. On-premises Exchange works."
        case .authenticationFailed:
            "Exchange rejected the login. Check the password, and try the username as DOMAIN\\username or your full email (Advanced)."
        case .needsModernAuth:
            "Your server only accepts Microsoft sign-in (OAuth / modern authentication) for this connection, not a password. Support for that is needed."
        case .forbidden:
            "The server refused access (HTTP 403). Your admin may have disabled Exchange Web Services (EWS) for your account."
        case .endpointNotFound(let url):
            "No Exchange Web Services found at \(url.absoluteString). Check the server address."
        case .certificateProblem:
            "The server's security certificate isn't trusted by this device. If your company uses its own certificate, install its profile and enable it in Settings → General → About → Certificate Trust Settings."
        case .serverUnreachable(let detail):
            "Can't reach the server (\(detail)). If it's only available inside the company network, connect to VPN first."
        case .networkBlocked:
            "macOS blocked the network connection. The app needs the \"Outgoing Network Connections\" capability (in Package.swift, or App Settings → Capabilities in Playgrounds)."
        case .notExchange:
            "The server answered with a web page instead of Exchange data. It may be behind a sign-in portal or VPN gateway."
        case .http(let code):
            "The server returned an unexpected error (HTTP \(code))."
        case .soapFault(let message):
            "Exchange error: \(message)"
        case .exchange(let code, let message):
            message.isEmpty ? "Exchange error: \(code)" : "\(message) (\(code))"
        case .badResponse:
            "Couldn't read the server's response."
        }
    }

    var isVersionMismatch: Bool {
        switch self {
        case .soapFault(let m): m.contains("InvalidServerVersion")
        case .exchange(let code, _): code == "ErrorInvalidServerVersion"
        default: false
        }
    }

    static func from(_ error: URLError) -> EWSError {
        switch error.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRequired, .clientCertificateRejected:
            .certificateProblem
        case .userAuthenticationRequired, .userCancelledAuthentication:
            .authenticationFailed
        default:
            .serverUnreachable(error.localizedDescription)
        }
    }
}

// MARK: - Auth (NTLM / Negotiate / Basic)

private final class EWSAuthDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let username: String
    let password: String
    let log: @Sendable (String) -> Void

    init(username: String, password: String, log: @escaping @Sendable (String) -> Void) {
        self.username = username
        self.password = password
        self.log = log
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        let names = [NSURLAuthenticationMethodNTLM: "NTLM", NSURLAuthenticationMethodNegotiate: "Negotiate",
                     NSURLAuthenticationMethodHTTPBasic: "Basic", NSURLAuthenticationMethodHTTPDigest: "Digest"]
        guard let name = names[method] else { return (.performDefaultHandling, nil) }

        // Negotiate = Kerberos first, which only works inside the company network and can hang ~10 s.
        // If the server also offers a password method (NTLM / Basic), skip Negotiate and use that.
        if method == NSURLAuthenticationMethodNegotiate {
            let offered = ((challenge.failureResponse as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "WWW-Authenticate") ?? "").lowercased()
            if offered.contains("ntlm") || offered.contains("basic") {
                log("Skipping Negotiate (Kerberos), using password login instead")
                return (.rejectProtectionSpace, nil)
            }
        }

        // Send the password once per method per request. A second ask for the same method = wrong login.
        // (Don't use previousFailureCount: it also counts failures of *other* methods.)
        guard markTried(task.taskIdentifier, name) else {
            log("\(name) login was rejected")
            return (.performDefaultHandling, nil)
        }
        log("Logging in with \(name)")
        return (.useCredential, URLCredential(user: username, password: password, persistence: .forSession))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); tried[task.taskIdentifier] = nil; lock.unlock()
    }

    private let lock = NSLock()
    private var tried: [Int: Set<String>] = [:]

    /// Returns false if this method was already tried for this request.
    private func markTried(_ task: Int, _ method: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return tried[task, default: []].insert(method).inserted
    }
}

// MARK: - Client

/// Talks to on-premises Exchange via Exchange Web Services (SOAP over HTTPS).
actor EWSClient {
    static let modernVersion = "Exchange2013"     // Exchange 2013 / 2016 / 2019 / SE
    static let legacyVersion = "Exchange2010_SP2"  // fallback for older servers

    let account: ExchangeAccount
    private let session: URLSession
    private let auth: EWSAuthDelegate
    private let log: @Sendable (String) -> Void
    private var serverVersion = EWSClient.modernVersion

    init(account: ExchangeAccount, password: String, log: @escaping @Sendable (String) -> Void) {
        self.account = account
        self.log = log
        self.auth = EWSAuthDelegate(username: account.username, password: password, log: log)
        let config = URLSessionConfiguration.default
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config)
    }

    // MARK: Public API

    /// Also used as the connection test.
    func unreadCount(in folder: MailFolder) async throws -> Int {
        let root = try await call("GetFolder") { _ in
            """
            <m:GetFolder>
              <m:FolderShape><t:BaseShape>Default</t:BaseShape></m:FolderShape>
              <m:FolderIds><t:DistinguishedFolderId Id="\(folder.rawValue)"/></m:FolderIds>
            </m:GetFolder>
            """
        }
        return Int(root.first("UnreadCount")?.text ?? "") ?? 0
    }

    func findMessages(in folder: MailFolder, limit: Int = 60) async throws -> [MailMessage] {
        let root = try await call("FindItem") { modern in
            """
            <m:FindItem Traversal="Shallow">
              <m:ItemShape>
                <t:BaseShape>IdOnly</t:BaseShape>
                <t:AdditionalProperties>
                  <t:FieldURI FieldURI="item:Subject"/>
                  <t:FieldURI FieldURI="item:DateTimeReceived"/>
                  <t:FieldURI FieldURI="item:DisplayTo"/>
                  <t:FieldURI FieldURI="item:HasAttachments"/>
                  <t:FieldURI FieldURI="item:Importance"/>
                  <t:FieldURI FieldURI="message:From"/>
                  <t:FieldURI FieldURI="message:IsRead"/>
                  <t:FieldURI FieldURI="item:ConversationId"/>
                  \(modern ? #"<t:FieldURI FieldURI="item:Preview"/>"# : "")
                </t:AdditionalProperties>
              </m:ItemShape>
              <m:IndexedPageItemView MaxEntriesReturned="\(limit)" Offset="0" BasePoint="Beginning"/>
              <m:SortOrder>
                <t:FieldOrder Order="Descending"><t:FieldURI FieldURI="item:DateTimeReceived"/></t:FieldOrder>
              </m:SortOrder>
              <m:ParentFolderIds><t:DistinguishedFolderId Id="\(folder.rawValue)"/></m:ParentFolderIds>
            </m:FindItem>
            """
        }
        return root.first("Items")?.children.compactMap(Self.message(from:)) ?? []
    }

    /// Meetings and appointments between two dates (recurring ones expanded by the server).
    func calendarEvents(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        let iso = Date.ISO8601FormatStyle()
        let root = try await call("FindItem") { _ in
            """
            <m:FindItem Traversal="Shallow">
              <m:ItemShape>
                <t:BaseShape>IdOnly</t:BaseShape>
                <t:AdditionalProperties>
                  <t:FieldURI FieldURI="item:Subject"/>
                  <t:FieldURI FieldURI="calendar:Start"/>
                  <t:FieldURI FieldURI="calendar:End"/>
                  <t:FieldURI FieldURI="calendar:Location"/>
                  <t:FieldURI FieldURI="calendar:IsAllDayEvent"/>
                  <t:FieldURI FieldURI="calendar:LegacyFreeBusyStatus"/>
                  <t:FieldURI FieldURI="calendar:Organizer"/>
                  <t:FieldURI FieldURI="calendar:MyResponseType"/>
                  <t:FieldURI FieldURI="calendar:IsCancelled"/>
                  <t:FieldURI FieldURI="calendar:IsMeeting"/>
                </t:AdditionalProperties>
              </m:ItemShape>
              <m:CalendarView MaxEntriesReturned="300" StartDate="\(start.formatted(iso))" EndDate="\(end.formatted(iso))"/>
              <m:ParentFolderIds><t:DistinguishedFolderId Id="calendar"/></m:ParentFolderIds>
            </m:FindItem>
            """
        }
        return root.first("Items")?.children.compactMap(Self.event(from:)) ?? []
    }

    static func event(from node: EWSNode) -> CalendarEvent? {
        guard node.name == "CalendarItem", let id = node.child("ItemId")?.attributes["Id"],
              let start = node.value("Start").flatMap(parseDate),
              let end = node.value("End").flatMap(parseDate) else { return nil }
        return CalendarEvent(
            id: id + "|" + (node.value("Start") ?? ""),
            subject: node.value("Subject") ?? "",
            start: start,
            end: max(end, start),
            location: node.value("Location") ?? "",
            isAllDay: node.value("IsAllDayEvent") == "true",
            status: CalendarEvent.Status(rawValue: node.value("LegacyFreeBusyStatus") ?? "") ?? .busy,
            organizer: node.child("Organizer")?.child("Mailbox").map(address(from:)),
            response: node.value("MyResponseType") ?? "",
            isCancelled: node.value("IsCancelled") == "true",
            isMeeting: node.value("IsMeeting") == "true"
        )
    }

    // MARK: Encrypted chats (messages are emails kept in a hidden folder)

    static let chatFolderName = "ADHD Mail Chats"

    /// Finds or creates the hidden chats folder. Returns its FolderId.
    func chatFolderID() async throws -> String {
        let found = try await call("Chat FindFolder") { _ in
            """
            <m:FindFolder Traversal="Shallow">
              <m:FolderShape><t:BaseShape>IdOnly</t:BaseShape></m:FolderShape>
              <m:Restriction>
                <t:IsEqualTo>
                  <t:FieldURI FieldURI="folder:DisplayName"/>
                  <t:FieldURIOrConstant><t:Constant Value="\(Self.chatFolderName)"/></t:FieldURIOrConstant>
                </t:IsEqualTo>
              </m:Restriction>
              <m:ParentFolderIds><t:DistinguishedFolderId Id="msgfolderroot"/></m:ParentFolderIds>
            </m:FindFolder>
            """
        }
        if let id = found.first("FolderId")?.attributes["Id"] { return id }
        // PR_ATTR_HIDDEN (0x10F4) hides the folder in Outlook.
        let created = try await call("Chat CreateFolder") { _ in
            """
            <m:CreateFolder>
              <m:ParentFolderId><t:DistinguishedFolderId Id="msgfolderroot"/></m:ParentFolderId>
              <m:Folders>
                <t:Folder>
                  <t:FolderClass>IPF.Note</t:FolderClass>
                  <t:DisplayName>\(Self.chatFolderName)</t:DisplayName>
                  <t:ExtendedProperty>
                    <t:ExtendedFieldURI PropertyTag="0x10F4" PropertyType="Boolean"/>
                    <t:Value>true</t:Value>
                  </t:ExtendedProperty>
                </t:Folder>
              </m:Folders>
            </m:CreateFolder>
            """
        }
        guard let id = created.first("FolderId")?.attributes["Id"] else { throw EWSError.badResponse }
        return id
    }

    /// Server-side rule: chat emails go straight to the hidden folder, so Outlook never shows them.
    /// Returns false if the server refused (the app then moves them itself).
    func ensureChatRule(folderID: String, subjects: [String], bodyMarker: String) async -> Bool {
        let ruleName = "Encrypted Secure Chat"
        guard let rules = try? await call("Chat GetInboxRules", { _ in "<m:GetInboxRules/>" }) else { return false }
        if rules.all(where: { $0.name == "DisplayName" }).contains(where: { $0.text == ruleName }) { return true }
        let created = try? await call("Chat UpdateInboxRules") { _ in
            """
            <m:UpdateInboxRules>
              <m:RemoveOutlookRuleBlob>false</m:RemoveOutlookRuleBlob>
              <m:Operations>
                <t:CreateRuleOperation>
                  <t:Rule>
                    <t:DisplayName>\(ruleName)</t:DisplayName>
                    <t:Priority>1</t:Priority>
                    <t:IsEnabled>true</t:IsEnabled>
                    <t:Conditions>
                      <t:ContainsBodyStrings><t:String>\(bodyMarker.xmlEscaped)</t:String></t:ContainsBodyStrings>
                      <t:ContainsSubjectStrings>\(subjects.map { "<t:String>\($0.xmlEscaped)</t:String>" }.joined())</t:ContainsSubjectStrings>
                    </t:Conditions>
                    <t:Actions>
                      <t:MoveToFolder><t:FolderId Id="\(folderID)"/></t:MoveToFolder>
                    </t:Actions>
                  </t:Rule>
                </t:CreateRuleOperation>
              </m:Operations>
            </m:UpdateInboxRules>
            """
        }
        return created != nil
    }

    /// Item ids (newest first) in a folder; optional subject filter.
    func chatItemIDs(folderID: String?, subjectContains: [String] = [], limit: Int = 200) async throws -> [String] {
        let folder = folderID.map { #"<t:FolderId Id="\#($0)"/>"# } ?? #"<t:DistinguishedFolderId Id="inbox"/>"#
        let conditions = subjectContains.map {
            """
            <t:Contains ContainmentMode="Substring" ContainmentComparison="IgnoreCase">
              <t:FieldURI FieldURI="item:Subject"/>
              <t:Constant Value="\($0.xmlEscaped)"/>
            </t:Contains>
            """
        }
        let restriction = conditions.isEmpty ? "" :
            "<m:Restriction>" + (conditions.count == 1 ? conditions[0] : "<t:Or>\(conditions.joined())</t:Or>") + "</m:Restriction>"
        let root = try await call("Chat FindItem") { _ in
            """
            <m:FindItem Traversal="Shallow">
              <m:ItemShape><t:BaseShape>IdOnly</t:BaseShape></m:ItemShape>
              <m:IndexedPageItemView MaxEntriesReturned="\(limit)" Offset="0" BasePoint="Beginning"/>
              \(restriction)
              <m:SortOrder>
                <t:FieldOrder Order="Descending"><t:FieldURI FieldURI="item:DateTimeReceived"/></t:FieldOrder>
              </m:SortOrder>
              <m:ParentFolderIds>\(folder)</m:ParentFolderIds>
            </m:FindItem>
            """
        }
        return root.all { $0.name == "ItemId" }.compactMap { $0.attributes["Id"] }
    }

    /// Plain-text bodies of chat emails.
    func chatItems(ids: [String]) async throws -> [MailMessage] {
        guard !ids.isEmpty else { return [] }
        let root = try await call("Chat GetItem") { _ in
            """
            <m:GetItem>
              <m:ItemShape>
                <t:BaseShape>IdOnly</t:BaseShape>
                <t:BodyType>Text</t:BodyType>
                <t:AdditionalProperties>
                  <t:FieldURI FieldURI="item:Subject"/>
                  <t:FieldURI FieldURI="item:Body"/>
                  <t:FieldURI FieldURI="item:DateTimeReceived"/>
                  <t:FieldURI FieldURI="message:From"/>
                  <t:FieldURI FieldURI="message:ToRecipients"/>
                </t:AdditionalProperties>
              </m:ItemShape>
              <m:ItemIds>\(ids.map { #"<t:ItemId Id="\#($0)"/>"# }.joined())</m:ItemIds>
            </m:GetItem>
            """
        }
        return root.all { $0.name == "Message" }.compactMap(Self.message(from:))
    }

    func moveItems(_ ids: [String], toFolderID folderID: String) async throws {
        guard !ids.isEmpty else { return }
        _ = try await call("Chat MoveItem") { _ in
            """
            <m:MoveItem>
              <m:ToFolderId><t:FolderId Id="\(folderID)"/></m:ToFolderId>
              <m:ItemIds>\(ids.map { #"<t:ItemId Id="\#($0)"/>"# }.joined())</m:ItemIds>
            </m:MoveItem>
            """
        }
    }

    /// Sends a chat email; your copy is saved in the chats folder (not Sent Items).
    func sendChat(to email: String, subject: String, body: String, folderID: String) async throws {
        _ = try await call("Chat CreateItem") { _ in
            """
            <m:CreateItem MessageDisposition="SendAndSaveCopy">
              <m:SavedItemFolderId><t:FolderId Id="\(folderID)"/></m:SavedItemFolderId>
              <m:Items>
                <t:Message>
                  <t:Subject>\(subject.xmlEscaped)</t:Subject>
                  <t:Body BodyType="Text">\(body.xmlEscaped)</t:Body>
                  <t:ToRecipients><t:Mailbox><t:EmailAddress>\(email.xmlEscaped)</t:EmailAddress></t:Mailbox></t:ToRecipients>
                </t:Message>
              </m:Items>
            </m:CreateItem>
            """
        }
    }

    func getMessage(id: String) async throws -> MailMessage {
        let root = try await call("GetItem") { modern in
            """
            <m:GetItem>
              <m:ItemShape>
                <t:BaseShape>Default</t:BaseShape>
                <t:BodyType>HTML</t:BodyType>
                <t:AdditionalProperties>
                  <t:FieldURI FieldURI="item:ConversationId"/>
                  <t:FieldURI FieldURI="item:Attachments"/>
                  <t:FieldURI FieldURI="item:UniqueBody"/>
                  \(modern ? #"<t:FieldURI FieldURI="item:TextBody"/>"# : "")
                  <t:FieldURI FieldURI="item:DateTimeReceived"/>
                  <t:FieldURI FieldURI="item:DisplayTo"/>
                  <t:FieldURI FieldURI="item:Importance"/>
                  <t:FieldURI FieldURI="item:HasAttachments"/>
                  <t:FieldURI FieldURI="message:From"/>
                  <t:FieldURI FieldURI="message:IsRead"/>
                  <t:FieldURI FieldURI="message:ToRecipients"/>
                  <t:FieldURI FieldURI="message:CcRecipients"/>
                </t:AdditionalProperties>
              </m:ItemShape>
              <m:ItemIds><t:ItemId Id="\(id.xmlEscaped)"/></m:ItemIds>
            </m:GetItem>
            """
        }
        guard let node = root.first("Items")?.children.first, let message = Self.message(from: node) else {
            throw EWSError.badResponse
        }
        return message
    }

    /// All emails in a conversation (Inbox, Sent, other folders), oldest first.
    /// Needs Exchange 2013+; older servers throw and the app shows just the single email.
    func conversation(id: String) async throws -> [MailMessage] {
        let root = try await call("GetConversationItems") { _ in
            """
            <m:GetConversationItems>
              <m:ItemShape>
                <t:BaseShape>IdOnly</t:BaseShape>
                <t:BodyType>Text</t:BodyType>
                <t:AdditionalProperties>
                  <t:FieldURI FieldURI="item:Subject"/>
                  <t:FieldURI FieldURI="item:DateTimeReceived"/>
                  <t:FieldURI FieldURI="item:HasAttachments"/>
                  <t:FieldURI FieldURI="item:UniqueBody"/>
                  <t:FieldURI FieldURI="item:ConversationId"/>
                  <t:FieldURI FieldURI="message:From"/>
                  <t:FieldURI FieldURI="message:IsRead"/>
                </t:AdditionalProperties>
              </m:ItemShape>
              <m:FoldersToIgnore>
                <t:DistinguishedFolderId Id="deleteditems"/>
                <t:DistinguishedFolderId Id="drafts"/>
              </m:FoldersToIgnore>
              <m:SortOrder>DateOrderAscending</m:SortOrder>
              <m:Conversations>
                <t:Conversation><t:ConversationId Id="\(id.xmlEscaped)"/></t:Conversation>
              </m:Conversations>
            </m:GetConversationItems>
            """
        }
        var seen = Set<String>()
        let items = root.all(where: { $0.name == "ConversationNode" })
            .flatMap { $0.child("Items")?.children ?? [] }
            .compactMap(Self.message(from:))
            .filter { seen.insert($0.id).inserted }
        return items.sorted { $0.received < $1.received }
    }

    /// Downloads one attachment. Attached emails come back as .eml.
    func getAttachment(id: String) async throws -> (data: Data, name: String, contentType: String) {
        let root = try await call("GetAttachment") { _ in
            """
            <m:GetAttachment>
              <m:AttachmentShape><t:IncludeMimeContent>true</t:IncludeMimeContent></m:AttachmentShape>
              <m:AttachmentIds><t:AttachmentId Id="\(id.xmlEscaped)"/></m:AttachmentIds>
            </m:GetAttachment>
            """
        }
        if let file = root.first("FileAttachment"), let b64 = file.child("Content")?.text,
           let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
            return (data, file.value("Name") ?? "attachment", file.value("ContentType") ?? "application/octet-stream")
        }
        if let item = root.first("ItemAttachment"), let mime = item.first("MimeContent")?.text,
           let data = Data(base64Encoded: mime, options: .ignoreUnknownCharacters) {
            return (data, (item.value("Name") ?? "message") + ".eml", "message/rfc822")
        }
        throw EWSError.badResponse
    }

    /// Searches the company directory (Global Address List) and your Exchange contacts.
    func resolveNames(_ query: String) async throws -> [MailAddress] {
        let root: EWSNode
        do {
            root = try await call("ResolveNames") { _ in
                """
                <m:ResolveNames ReturnFullContactData="false" SearchScope="ActiveDirectoryContacts">
                  <m:UnresolvedEntry>\(query.xmlEscaped)</m:UnresolvedEntry>
                </m:ResolveNames>
                """
            }
        } catch EWSError.exchange(let code, _) where code == "ErrorNameResolutionNoResults" {
            return []
        }
        var seen = Set<String>()
        return root.all(where: { $0.name == "Resolution" }).compactMap { r -> MailAddress? in
            guard let box = r.child("Mailbox"), let email = box.value("EmailAddress"), email.contains("@") else { return nil }
            return MailAddress(name: box.value("Name") ?? "", email: email)
        }
        .filter { seen.insert($0.email.lowercased()).inserted }
    }

    /// The person's photo from Exchange/Active Directory (Exchange 2013+). nil = no photo.
    func userPhoto(email: String) async throws -> Data? {
        guard serverVersion == Self.modernVersion else { return nil }
        let root = try await call("GetUserPhoto") { _ in
            """
            <m:GetUserPhoto>
              <m:Email>\(email.xmlEscaped)</m:Email>
              <m:SizeRequested>HR96x96</m:SizeRequested>
            </m:GetUserPhoto>
            """
        }
        guard let b64 = root.first("PictureData")?.text,
              let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !data.isEmpty else { return nil }
        return data
    }

    /// Returns the item's new ChangeKey.
    @discardableResult
    func setRead(_ read: Bool, id: String) async throws -> String? {
        let root = try await call("UpdateItem") { _ in
            """
            <m:UpdateItem MessageDisposition="SaveOnly" ConflictResolution="AlwaysOverwrite">
              <m:ItemChanges>
                <t:ItemChange>
                  <t:ItemId Id="\(id.xmlEscaped)"/>
                  <t:Updates>
                    <t:SetItemField>
                      <t:FieldURI FieldURI="message:IsRead"/>
                      <t:Message><t:IsRead>\(read)</t:IsRead></t:Message>
                    </t:SetItemField>
                  </t:Updates>
                </t:ItemChange>
              </m:ItemChanges>
            </m:UpdateItem>
            """
        }
        return root.first("ItemId")?.attributes["ChangeKey"]
    }

    func delete(id: String) async throws {
        _ = try await call("DeleteItem") { _ in
            """
            <m:DeleteItem DeleteType="MoveToDeletedItems">
              <m:ItemIds><t:ItemId Id="\(id.xmlEscaped)"/></m:ItemIds>
            </m:DeleteItem>
            """
        }
    }

    /// Inline images (charts) referenced from the HTML as cid:…
    private static func attachmentsXML(_ images: [InlineImage]) -> String {
        guard !images.isEmpty else { return "" }
        return "<t:Attachments>" + images.map { img in
            """
            <t:FileAttachment>
              <t:Name>\(img.name.xmlEscaped)</t:Name>
              <t:ContentType>\(img.contentType)</t:ContentType>
              <t:ContentId>\(img.contentId.xmlEscaped)</t:ContentId>
              <t:IsInline>true</t:IsInline>
              <t:Content>\(img.data.base64EncodedString())</t:Content>
            </t:FileAttachment>
            """
        }.joined() + "</t:Attachments>"
    }

    func reply(to id: String, changeKey: String, body: String, replyAll: Bool,
               html: Bool = false, images: [InlineImage] = []) async throws {
        let tag = replyAll ? "ReplyAllToItem" : "ReplyToItem"
        let key = changeKey.isEmpty ? "" : #" ChangeKey="\#(changeKey.xmlEscaped)""#
        _ = try await call("CreateItem (\(tag))") { _ in
            """
            <m:CreateItem MessageDisposition="SendAndSaveCopy">
              <m:SavedItemFolderId><t:DistinguishedFolderId Id="sentitems"/></m:SavedItemFolderId>
              <m:Items>
                <t:\(tag)>
                  \(Self.attachmentsXML(images))
                  <t:ReferenceItemId Id="\(id.xmlEscaped)"\(key)/>
                  <t:NewBodyContent BodyType="\(html ? "HTML" : "Text")">\(body.xmlEscaped)</t:NewBodyContent>
                </t:\(tag)>
              </m:Items>
            </m:CreateItem>
            """
        }
    }

    func send(to: [String], cc: [String], bcc: [String] = [], subject: String, body: String,
              html: Bool = false, images: [InlineImage] = []) async throws {
        func mailboxes(_ list: [String]) -> String {
            list.map { "<t:Mailbox><t:EmailAddress>\($0.xmlEscaped)</t:EmailAddress></t:Mailbox>" }.joined()
        }
        _ = try await call("CreateItem (send)") { _ in
            """
            <m:CreateItem MessageDisposition="SendAndSaveCopy">
              <m:SavedItemFolderId><t:DistinguishedFolderId Id="sentitems"/></m:SavedItemFolderId>
              <m:Items>
                <t:Message>
                  <t:Subject>\(subject.xmlEscaped)</t:Subject>
                  <t:Body BodyType="\(html ? "HTML" : "Text")">\(body.xmlEscaped)</t:Body>
                  \(Self.attachmentsXML(images))
                  <t:ToRecipients>\(mailboxes(to))</t:ToRecipients>
                  \(cc.isEmpty ? "" : "<t:CcRecipients>\(mailboxes(cc))</t:CcRecipients>")
                  \(bcc.isEmpty ? "" : "<t:BccRecipients>\(mailboxes(bcc))</t:BccRecipients>")
                </t:Message>
              </m:Items>
            </m:CreateItem>
            """
        }
    }

    // MARK: Transport

    private func call(_ operation: String, _ makeBody: (_ modern: Bool) -> String) async throws -> EWSNode {
        do {
            return try await post(operation, makeBody(serverVersion == Self.modernVersion))
        } catch let error as EWSError where error.isVersionMismatch && serverVersion == Self.modernVersion {
            log("Server rejected \(serverVersion), retrying as \(Self.legacyVersion)")
            serverVersion = Self.legacyVersion
            return try await post(operation, makeBody(false))
        }
    }

    private func post(_ operation: String, _ body: String) async throws -> EWSNode {
        var request = URLRequest(url: account.serverURL)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("text/xml", forHTTPHeaderField: "Accept")
        request.httpBody = Data(envelope(body).utf8)

        // Chat sync runs every few seconds: keep it out of the connection log unless it fails.
        let quiet = operation.hasPrefix("Chat")
        if !quiet { log("→ \(operation)") }
        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: auth)
        } catch let error as URLError {
            log("✕ \(operation): \(error.localizedDescription) [\(error.code.rawValue)]")
            throw EWSError.from(error)
        } catch {
            let ns = error as NSError
            log("✕ \(operation): \(ns.domain) \(ns.code) \(ns.localizedDescription)")
            if ns.domain == NSPOSIXErrorDomain && ns.code == 1 { throw EWSError.networkBlocked }
            throw EWSError.serverUnreachable(ns.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw EWSError.badResponse }
        if !quiet || http.statusCode != 200 {
            log("← \(operation): HTTP \(http.statusCode), \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }

        switch http.statusCode {
        case 200, 500: break
        case 401:
            let offered = http.value(forHTTPHeaderField: "WWW-Authenticate") ?? "(none)"
            log("Server accepts login methods: \(offered.prefix(200))")
            let methods = offered.lowercased()
            if methods.contains("bearer") && !methods.contains("ntlm") && !methods.contains("negotiate") && !methods.contains("basic") {
                throw EWSError.needsModernAuth
            }
            throw EWSError.authenticationFailed
        case 403: throw EWSError.forbidden
        case 404: throw EWSError.endpointNotFound(account.serverURL)
        default: throw EWSError.http(http.statusCode)
        }

        guard let root = try? EWSNode.parse(data), root.first("Envelope") != nil else {
            throw http.statusCode == 500 ? EWSError.http(500) : EWSError.notExchange
        }
        if let fault = root.first("Fault") {
            let code = fault.first("ResponseCode")?.text ?? ""
            let text = fault.first("faultstring")?.text ?? fault.first("Message")?.text ?? "Unknown fault"
            log("✕ SOAP fault: \(code) \(text)")
            throw EWSError.soapFault(code.isEmpty ? text : "\(code): \(text)")
        }
        if let failed = root.all(where: { $0.attributes["ResponseClass"] == "Error" }).first {
            let code = failed.value("ResponseCode") ?? "Error"
            log("✕ \(operation): \(code)")
            throw EWSError.exchange(code: code, message: failed.value("MessageText") ?? "")
        }
        return root
    }

    private func envelope(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/" \
        xmlns:t="http://schemas.microsoft.com/exchange/services/2006/types" \
        xmlns:m="http://schemas.microsoft.com/exchange/services/2006/messages">
          <soap:Header><t:RequestServerVersion Version="\(serverVersion)"/></soap:Header>
          <soap:Body>
        \(body)
          </soap:Body>
        </soap:Envelope>
        """
    }

    // MARK: Parsing

    static func message(from node: EWSNode) -> MailMessage? {
        guard let idNode = node.child("ItemId"), let id = idNode.attributes["Id"] else { return nil }
        let dateString = node.value("DateTimeReceived") ?? node.value("DateTimeSent") ?? node.value("DateTimeCreated") ?? ""
        let bodyNode = node.child("Body")
        let isHTML = bodyNode?.attributes["BodyType"] == "HTML"
        let html = isHTML ? bodyNode?.text : nil
        let text = node.child("TextBody")?.text ?? (isHTML ? html?.htmlToPlainText : bodyNode?.text)
        let unique = node.child("UniqueBody")
        let uniqueIsHTML = unique?.attributes["BodyType"] == "HTML"
        return MailMessage(
            id: id,
            changeKey: idNode.attributes["ChangeKey"] ?? "",
            subject: node.value("Subject") ?? "",
            from: node.child("From")?.child("Mailbox").map(address(from:)),
            displayTo: node.value("DisplayTo") ?? "",
            to: recipients(node.child("ToRecipients")),
            cc: recipients(node.child("CcRecipients")),
            received: parseDate(dateString) ?? .distantPast,
            isRead: node.value("IsRead") != "false",
            hasAttachments: node.value("HasAttachments") == "true",
            importance: node.value("Importance") ?? "Normal",
            preview: node.value("Preview") ?? "",
            body: text,
            conversationId: node.child("ConversationId")?.attributes["Id"] ?? "",
            htmlBody: html,
            uniqueHTML: uniqueIsHTML ? unique?.text : nil,
            uniqueText: unique.map { uniqueIsHTML ? $0.text.htmlToPlainText : $0.text.cleanedMailText },
            attachments: (node.child("Attachments")?.children ?? []).compactMap(attachment(from:))
        )
    }

    private static func attachment(from node: EWSNode) -> MailAttachment? {
        guard node.name == "FileAttachment" || node.name == "ItemAttachment",
              let id = node.child("AttachmentId")?.attributes["Id"] else { return nil }
        let cid = node.value("ContentId")?.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        return MailAttachment(
            id: id,
            name: node.value("Name") ?? "Attachment",
            contentType: node.value("ContentType") ?? (node.name == "ItemAttachment" ? "message/rfc822" : "application/octet-stream"),
            size: Int(node.value("Size") ?? "") ?? 0,
            isInline: node.value("IsInline") == "true",
            contentId: (cid?.isEmpty ?? true) ? nil : cid,
            isItem: node.name == "ItemAttachment"
        )
    }

    private static func address(from mailbox: EWSNode) -> MailAddress {
        MailAddress(name: mailbox.value("Name") ?? "", email: mailbox.value("EmailAddress") ?? "")
    }

    private static func recipients(_ node: EWSNode?) -> [MailAddress] {
        node?.children.filter { $0.name == "Mailbox" }.map(address(from:)) ?? []
    }

    static func parseDate(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601))
            ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}
