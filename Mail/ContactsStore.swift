import Foundation
import Observation
import CoreGraphics
import ImageIO
#if canImport(Contacts)
import Contacts
#endif

struct ContactSuggestion: Identifiable, Hashable {
    enum Source: String { case contacts = "Contacts", company = "Company", recent = "Recent" }
    var address: MailAddress
    var source: Source
    var id: String { address.email.lowercased() }
}

/// People + photos from three places:
/// 1. the device's Contacts (with their photos),
/// 2. the company directory in Exchange (with employee photos),
/// 3. people you've emailed recently.
@Observable @MainActor
final class ContactsStore {
    private(set) var photos: [String: CGImage] = [:]
    private(set) var deviceContacts: [MailAddress] = []
    private(set) var contactsAccess: Access = .unknown

    enum Access { case unknown, granted, denied, unavailable }

    @ObservationIgnored weak var mail: MailStore?
    @ObservationIgnored private var devicePhotoData: [String: Data] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var checked: Set<String> = []
    @ObservationIgnored private let cacheDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Avatars", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init(mail: MailStore) {
        self.mail = mail
    }

    // MARK: Device contacts

    /// iOS crashes if Contacts is requested without a usage description, so check first.
    private var canAskForContacts: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription") != nil
    }

    func loadDeviceContacts() async {
        #if canImport(Contacts)
        guard canAskForContacts else { contactsAccess = .unavailable; return }
        let store = CNContactStore()
        let granted = (try? await store.requestAccess(for: .contacts)) ?? false
        guard granted else { contactsAccess = .denied; return }
        contactsAccess = .granted

        let result = await Task.detached { () -> ([MailAddress], [String: Data]) in
            let keys: [CNKeyDescriptor] = [
                CNContactGivenNameKey as CNKeyDescriptor, CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor,
                CNContactThumbnailImageDataKey as CNKeyDescriptor,
            ]
            var people: [MailAddress] = []
            var thumbs: [String: Data] = [:]
            let request = CNContactFetchRequest(keysToFetch: keys)
            try? store.enumerateContacts(with: request) { contact, _ in
                let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let display = name.isEmpty ? contact.organizationName : name
                for email in contact.emailAddresses {
                    let address = String(email.value)
                    guard address.contains("@") else { continue }
                    people.append(MailAddress(name: display, email: address))
                    if let data = contact.thumbnailImageData { thumbs[address.lowercased()] = data }
                }
            }
            return (people, thumbs)
        }.value

        deviceContacts = result.0
        devicePhotoData = result.1
        // Show already-requested avatars with their contact photo.
        for email in Array(checked) where photos[email] == nil {
            if let data = devicePhotoData[email], let image = AttachmentBuilder.cgImage(data) { photos[email] = image }
        }
        #else
        contactsAccess = .unavailable
        #endif
    }

    // MARK: Photos

    func photo(for email: String?) -> CGImage? {
        guard let email else { return nil }
        return photos[email.lowercased()]
    }

    /// Device photo → disk cache → Exchange photo. Each person is asked about once (misses are remembered for a week).
    func loadPhoto(for email: String?) async {
        guard let key = email?.lowercased(), key.contains("@"), photos[key] == nil,
              !inFlight.contains(key), !checked.contains(key) else { return }
        checked.insert(key)

        if let data = devicePhotoData[key], let image = AttachmentBuilder.cgImage(data) {
            photos[key] = image
            return
        }
        let file = cacheDir.appendingPathComponent(Self.fileName(key))
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) {
            let data = (try? Data(contentsOf: file)) ?? Data()
            if !data.isEmpty, let image = AttachmentBuilder.cgImage(data) {
                photos[key] = image
                return
            }
            // Empty file = "no photo"; try again after a week.
            if let date = attrs[.modificationDate] as? Date, date > .now.addingTimeInterval(-7 * 86400) { return }
        }

        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let data = await mail?.exchangePhoto(key)
        try? (data ?? Data()).write(to: file, options: .atomic)
        if let data, let image = AttachmentBuilder.cgImage(data) {
            photos[key] = image
        }
    }

    // MARK: Company logos (DuckDuckGo icon service, cached on disk)

    private(set) var logos: [String: CGImage] = [:]
    @ObservationIgnored private var logoChecked = Set<String>()

    private static let personalDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com", "live.com",
        "msn.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com", "gmx.com", "gmx.de", "mail.ru", "bk.ru",
        "inbox.ru", "list.ru", "yandex.ru", "ya.ru", "yandex.com", "rambler.ru", "hey.com", "fastmail.com",
    ]

    /// "news@mail.amazon.co.uk" → "amazon.co.uk". nil for personal mail and your own company.
    func logoDomain(for email: String?) -> String? {
        guard let email = email?.lowercased(), let at = email.lastIndex(of: "@") else { return nil }
        let labels = email[email.index(after: at)...].split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return nil }
        let short = labels.count >= 3 && labels.last!.count == 2 && ["co", "com", "org", "net", "ac", "gov"].contains(labels[labels.count - 2])
        let domain = labels.suffix(short ? 3 : 2).joined(separator: ".")
        let mine = mail?.account?.email.lowercased().split(separator: "@").last.map(String.init)
        if Self.personalDomains.contains(domain) { return nil }
        if let mine, mine == domain || mine.hasSuffix("." + domain) { return nil }   // colleagues get their photos
        return domain
    }

    func logo(for email: String?) -> CGImage? {
        logoDomain(for: email).flatMap { logos[$0] }
    }

    func loadLogo(for email: String?) async {
        guard let domain = logoDomain(for: email), logos[domain] == nil, logoChecked.insert(domain).inserted else { return }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Logos")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(domain)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) {
            if let data = try? Data(contentsOf: file), !data.isEmpty, let image = Self.largestImage(data) {
                logos[domain] = image
                return
            }
            if let date = attrs[.modificationDate] as? Date, date > .now.addingTimeInterval(-14 * 86400) { return }
        }
        guard let url = URL(string: "https://icons.duckduckgo.com/ip3/\(domain).ico") else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("FocusMail/1.0", forHTTPHeaderField: "User-Agent")
        let response = try? await URLSession.shared.data(for: request)
        let ok = (response?.1 as? HTTPURLResponse)?.statusCode == 200
        let data = ok ? response?.0 : nil
        // No logo (404 = DuckDuckGo's placeholder) → remember that for 2 weeks.
        if let data, let image = Self.largestImage(data), image.width >= 16 {
            try? data.write(to: file, options: .atomic)
            logos[domain] = image
        } else if response != nil {
            try? Data().write(to: file, options: .atomic)
        }
    }

    /// .ico files hold several sizes: take the biggest.
    private static func largestImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return (0..<CGImageSourceGetCount(source))
            .compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
            .max { $0.width < $1.width }
    }

    private static func fileName(_ email: String) -> String {
        String(email.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" })
    }

    // MARK: Search

    /// Instant results from Contacts + recent people.
    func localMatches(_ query: String, excluding: Set<String> = []) -> [ContactSuggestion] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let recent = mail?.recentPeople ?? []
        func matches(_ a: MailAddress) -> Bool {
            guard !q.isEmpty else { return true }
            let name = a.name.lowercased()
            return a.email.lowercased().hasPrefix(q) || name.hasPrefix(q)
                || name.split(separator: " ").contains { $0.hasPrefix(q) }
        }
        var seen = excluding
        var result: [ContactSuggestion] = []
        // Recent first (most relevant), then device contacts.
        for a in recent where matches(a) && seen.insert(a.email.lowercased()).inserted {
            result.append(ContactSuggestion(address: a, source: .recent))
        }
        for a in deviceContacts where matches(a) && seen.insert(a.email.lowercased()).inserted {
            result.append(ContactSuggestion(address: a, source: .contacts))
        }
        return Array(result.prefix(q.isEmpty ? 8 : 12))
    }

    /// Company directory search (network).
    func directoryMatches(_ query: String, excluding: Set<String>) async -> [ContactSuggestion] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2, let mail else { return [] }
        return await mail.searchDirectory(q)
            .filter { !excluding.contains($0.email.lowercased()) }
            .prefix(10)
            .map { ContactSuggestion(address: $0, source: .company) }
    }
}
