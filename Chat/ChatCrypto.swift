import Foundation
import CryptoKit

/// End-to-end encryption for chats that travel as ordinary emails.
/// The mail server stores only ciphertext; it sees who, when and how big, never what.
enum ChatCrypto {
    /// Subject of every chat email.
    static let subject = "Encrypted Secure Chat"
    /// Current + older subjects (chats from earlier versions keep working).
    static let subjects = [subject, "🔒 Encrypted chat · ADHD Mail"]
    /// Text every chat body contains — the subject alone isn't proof (a normal email could use those words).
    static let bodyMarker = "BEGIN ADHDMAIL CHAT"
    private static let begin = "-----BEGIN ADHDMAIL CHAT-----"
    private static let end = "-----END ADHDMAIL CHAT-----"

    /// Exact chat subject (replies or other emails that merely mention the words don't count).
    static func isChatSubject(_ subject: String) -> Bool {
        subjects.contains(subject.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    struct Envelope: Codable, Equatable {
        enum Kind: String, Codable { case invite, accept, msg }
        var v = 1
        var t: Kind
        /// Unique per message (dedupes copies across folders/devices).
        var id: String
        var from: String
        /// Sender's public key.
        var pk: String
        /// Recipient's public key (lets any of the sender's devices decrypt their own copy).
        var rpk: String?
        /// Sealed `Payload` (ChaCha20-Poly1305, base64).
        var ct: String?
    }

    struct Payload: Codable {
        var text: String
        var files: [File] = []
        var sent: Date
        struct File: Codable {
            var name: String
            var type: String
            var data: Data
        }
    }

    enum CryptoError: LocalizedError {
        case badKey, cannotDecrypt
        var errorDescription: String? {
            switch self {
            case .badKey: L("This chat's encryption key is invalid.")
            case .cannotDecrypt: L("Couldn't decrypt this message.")
            }
        }
    }

    // MARK: Identity

    /// Your private key for this mailbox. Created once, synced via iCloud Keychain.
    static func identity(for account: String) throws -> Curve25519.KeyAgreement.PrivateKey {
        let name = "identity-" + account.lowercased()
        if let raw = Keychain.loadSynced(account: name), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        try Keychain.saveSynced(key.rawRepresentation, account: name)
        return key
    }

    static func publicString(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    // MARK: Encryption

    /// Same key on both sides: ECDH(mine, theirs) → HKDF bound to both addresses.
    static func sharedKey(mine: Curve25519.KeyAgreement.PrivateKey, theirs: String, emails: [String]) throws -> SymmetricKey {
        guard let data = Data(base64Encoded: theirs),
              let theirKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: data) else { throw CryptoError.badKey }
        let secret = try mine.sharedSecretFromKeyAgreement(with: theirKey)
        let info = emails.map { $0.lowercased() }.sorted().joined(separator: "|")
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("ADHDMail chat v1".utf8),
                                              sharedInfo: Data(info.utf8), outputByteCount: 32)
    }

    static func seal(_ payload: Payload, key: SymmetricKey) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try ChaChaPoly.seal(encoder.encode(payload), using: key).combined.base64EncodedString()
    }

    static func open(_ ciphertext: String, key: SymmetricKey) throws -> Payload {
        guard let data = Data(base64Encoded: ciphertext),
              let box = try? ChaChaPoly.SealedBox(combined: data),
              let plain = try? ChaChaPoly.open(box, using: key) else { throw CryptoError.cannotDecrypt }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Payload.self, from: plain)
    }

    // MARK: Email body

    static func body(_ envelope: Envelope, inviterName: String = "") -> String {
        let note: String
        switch envelope.t {
        case .invite:
            let who = inviterName.isEmpty ? envelope.from : inviterName
            note = """
                \(who) invited you to an encrypted chat in Focus Mail. Only the Focus Mail app can read it.
                \(who) приглашает вас в зашифрованный чат Focus Mail. Прочитать его можно только в приложении Focus Mail.
                """
        default:
            note = """
                Encrypted message. Open Focus Mail to read it.
                Зашифрованное сообщение. Откройте Focus Mail, чтобы прочитать его.
                """
        }
        let json = (try? JSONEncoder().encode(envelope)) ?? Data()
        let b64 = json.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        return "\(note)\n\n\(begin)\n\(b64)\n\(end)\n"
    }

    static func envelope(in body: String) -> Envelope? {
        guard let start = body.range(of: begin), let stop = body.range(of: end, range: start.upperBound..<body.endIndex) else { return nil }
        let b64 = body[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: String(b64)) else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: data)
    }

    // MARK: Verification

    private static let emojis = Array("🐶🐱🦊🐻🐼🐨🐯🦁🐮🐷🐸🐵🐔🐧🐦🦆🦉🐴🦄🐝🦋🐢🐙🐬🐳🦀🌵🌲🌻🍄🌈⭐️🔥🌊🍎🍋🍉🍇🍓🥑🌶🥐🍩🍪⚽️🏀🎸🎺🎲🚀✈️🚲⛵️🏠🔑💡📚✏️🎈🎁⏰🧲🧭🪁").map(String.init)

    /// Same 8 emojis on both phones = nobody swapped the keys in between.
    static func fingerprint(_ a: String, _ b: String) -> String {
        let digest = SHA256.hash(data: Data(([a, b].sorted().joined(separator: ":")).utf8))
        let bytes = Array(digest)
        var bits = 0, count = 0, out: [String] = []
        for byte in bytes where out.count < 8 {
            bits = (bits << 8) | Int(byte); count += 8
            while count >= 6 && out.count < 8 {
                count -= 6
                out.append(emojis[(bits >> count) & 63])
            }
        }
        return out.joined(separator: " ")
    }
}
