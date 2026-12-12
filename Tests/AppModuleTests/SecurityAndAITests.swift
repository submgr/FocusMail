import XCTest
import CryptoKit
@testable import AppModule

/// Security and AI transparency: encrypted chats, hidden AI control tags,
/// and the rule-based fallback that works without any AI.
@MainActor
final class SecurityAndAITests: XCTestCase {

    // MARK: End-to-end encrypted chat

    private let alice = Curve25519.KeyAgreement.PrivateKey()
    private let bob = Curve25519.KeyAgreement.PrivateKey()
    private let emails = ["alice@example.com", "bob@example.com"]

    func testBothSidesDeriveTheSameKeyAndCanRead() throws {
        let aliceKey = try ChatCrypto.sharedKey(mine: alice, theirs: ChatCrypto.publicString(bob), emails: emails)
        let bobKey = try ChatCrypto.sharedKey(mine: bob, theirs: ChatCrypto.publicString(alice), emails: emails.reversed())
        let sealed = try ChatCrypto.seal(.init(text: "Secret plan", sent: .now), key: aliceKey)
        XCTAssertFalse(sealed.contains("Secret"), "ciphertext doesn't leak the text")
        XCTAssertEqual(try ChatCrypto.open(sealed, key: bobKey).text, "Secret plan")
    }

    func testOutsiderCannotDecrypt() throws {
        let eve = Curve25519.KeyAgreement.PrivateKey()
        let key = try ChatCrypto.sharedKey(mine: alice, theirs: ChatCrypto.publicString(bob), emails: emails)
        let eveKey = try ChatCrypto.sharedKey(mine: eve, theirs: ChatCrypto.publicString(alice), emails: emails)
        let sealed = try ChatCrypto.seal(.init(text: "hi", sent: .now), key: key)
        XCTAssertThrowsError(try ChatCrypto.open(sealed, key: eveKey))
    }

    func testTamperedMessageIsRejected() throws {
        let key = try ChatCrypto.sharedKey(mine: alice, theirs: ChatCrypto.publicString(bob), emails: emails)
        var bytes = try XCTUnwrap(Data(base64Encoded: ChatCrypto.seal(.init(text: "pay 10", sent: .now), key: key)))
        bytes[bytes.count / 2] ^= 0xFF
        XCTAssertThrowsError(try ChatCrypto.open(bytes.base64EncodedString(), key: key))
    }

    func testBadPublicKeyIsRejected() {
        XCTAssertThrowsError(try ChatCrypto.sharedKey(mine: alice, theirs: "not-a-key", emails: emails))
    }

    func testEnvelopeSurvivesTheEmailBody() throws {
        let env = ChatCrypto.Envelope(t: .msg, id: "1", from: "alice@example.com", pk: "pk", rpk: "rpk", ct: "ct")
        XCTAssertEqual(ChatCrypto.envelope(in: ChatCrypto.body(env)), env)
        XCTAssertNil(ChatCrypto.envelope(in: "Just a normal email"))
    }

    func testOnlyExactChatSubjectCounts() {
        XCTAssertTrue(ChatCrypto.isChatSubject(" Encrypted Secure Chat "))
        XCTAssertFalse(ChatCrypto.isChatSubject("Re: Encrypted Secure Chat"))
    }

    func testSafetyEmojisMatchOnBothPhones() {
        let a = ChatCrypto.publicString(alice), b = ChatCrypto.publicString(bob)
        XCTAssertEqual(ChatCrypto.fingerprint(a, b), ChatCrypto.fingerprint(b, a))
        XCTAssertEqual(ChatCrypto.fingerprint(a, b).split(separator: " ").count, 8)
    }

    // MARK: AI output is shown without its control tags

    func testRememberAndEmailTagsAreHiddenFromUser() {
        let raw = "Done! <remember>Anna is my manager</remember>Here is the draft.<email>{\"to\":[]}</email>"
        XCTAssertEqual(ChatTags.visible(raw), "Done! Here is the draft.")
        XCTAssertEqual(ChatTags.facts(in: raw), ["Anna is my manager"])
        XCTAssertEqual(ChatTags.draftJSON(in: raw), "{\"to\":[]}")
    }

    func testHalfStreamedTagIsHidden() {
        XCTAssertEqual(ChatTags.visible("Sure, I'll note that <remem"), "Sure, I'll note that")
        XCTAssertEqual(ChatTags.visible("Hi <remember>still typing"), "Hi")
    }

    // MARK: Works without AI (placeholder rules)

    func testPlaceholderPriorityRules() {
        let ai = PlaceholderAssistant()
        XCTAssertEqual(ai.priority(of: Fixtures.mail("1", subject: "URGENT: server down")), .urgent)
        XCTAssertEqual(ai.priority(of: Fixtures.mail("2", subject: "Hi", importance: "High")), .urgent)
        XCTAssertEqual(ai.priority(of: Fixtures.mail("3", subject: "Sale", from: Fixtures.shop)), .later)
        XCTAssertEqual(ai.priority(of: Fixtures.mail("4", subject: "Lunch on Friday")), .normal)
    }

    // MARK: Email text cleanup (what the AI and previews see)

    func testHTMLToPlainTextDropsScriptsAndDecodesEntities() {
        let html = "<html><head><style>p{}</style></head><body><p>Hi&nbsp;Anna,</p><script>alert(1)</script>5 &lt; 6 &amp; it&#8217;s fine<br>Bye</body></html>"
        XCTAssertEqual(html.htmlToPlainText, "Hi Anna,\n5 < 6 & it\u{2019}s fine\nBye")
    }

    func testSnippetIsSingleLineAndShort() {
        XCTAssertEqual("one\n two   three".snippet(100), "one two three")
        XCTAssertEqual("abcdef".snippet(3), "abc…")
    }
}
