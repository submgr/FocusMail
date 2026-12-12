import XCTest
@testable import AppModule

/// The error path of the main scenario: what the user typed on the login screen
/// is turned into a server address, or rejected with a clear message before any network call.
@MainActor
final class SignInAndServerTests: XCTestCase {

    func testBareHostBecomesEWSEndpoint() {
        XCTAssertEqual(ExchangeAccount.ewsURL(from: "mail.company.example")?.absoluteString,
                       "https://mail.company.example/EWS/Exchange.asmx")
    }

    func testFullURLKeepsItsPath() {
        XCTAssertEqual(ExchangeAccount.ewsURL(from: "  https://mail.company.example/custom/ews.asmx \n")?.absoluteString,
                       "https://mail.company.example/custom/ews.asmx")
    }

    func testEmptyOrBrokenAddressIsRejected() {
        XCTAssertNil(ExchangeAccount.ewsURL(from: ""))
        XCTAssertNil(ExchangeAccount.ewsURL(from: "   "))
        XCTAssertNil(ExchangeAccount.ewsURL(from: "https://"))
    }

    func testMicrosoft365IsDetected() throws {
        let cloud = ExchangeAccount(email: "a@example.com", username: "a", serverURL: try XCTUnwrap(URL(string: "https://outlook.office365.com/EWS/Exchange.asmx")))
        let onPrem = ExchangeAccount(email: "a@example.com", username: "a", serverURL: try XCTUnwrap(ExchangeAccount.ewsURL(from: "mail.company.example")))
        XCTAssertTrue(cloud.isExchangeOnline)
        XCTAssertFalse(onPrem.isExchangeOnline)
    }

    func testSignInWithBadAddressFailsWithReadableError() async {
        let store = MailStore()
        do {
            try await store.signIn(email: "me@example.com", username: "", server: "   ", password: "x")
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, EWSError.invalidServerAddress.errorDescription)
        }
        XCTAssertNotEqual(store.phase, .signedIn)
    }

    func testSignInToMicrosoft365IsRefusedBeforeSendingPassword() async {
        let store = MailStore()
        do {
            try await store.signIn(email: "me@example.com", username: "", server: "outlook.office365.com", password: "x")
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, EWSError.exchangeOnlineNeedsOAuth.errorDescription)
        }
        XCTAssertTrue(store.log.isEmpty, "no connection attempt was made")
    }

    func testAIServerURLDefaultsToHTTPS() {
        XCTAssertEqual(AIServerClient.normalizedURL("ai.example.com/PrivateServer/Chat.php")?.scheme, "https")
        XCTAssertNil(AIServerClient.normalizedURL(""))
    }

    // MARK: Signature (added to every sent email)

    func testSignatureIsAddedOnceAndCanBeTurnedOff() {
        let d = UserDefaults.standard
        let saved = (d.object(forKey: "mailSignature"), d.object(forKey: "mailSignatureOn"))
        defer {
            d.set(saved.0, forKey: "mailSignature")
            d.set(saved.1, forKey: "mailSignatureOn")
        }
        d.set("Best,\nTest User", forKey: "mailSignature")
        d.set(true, forKey: "mailSignatureOn")
        let once = MailStore.signed("Hello")
        XCTAssertEqual(once, "Hello\n\nBest,\nTest User")
        XCTAssertEqual(MailStore.signed(once), once, "not added twice")

        d.set(false, forKey: "mailSignatureOn")
        XCTAssertEqual(MailStore.signed("Hello"), "Hello")
    }
}
