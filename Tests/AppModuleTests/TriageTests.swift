import XCTest
@testable import AppModule

/// Key rule of the app: every conversation lands in exactly one "duty" bucket on Home,
/// and newsletters are sorted away for free (no AI call).
/// These tests run with no Exchange server and no AI: the rule-based fallback is used.
@MainActor
final class TriageTests: XCTestCase {
    private var mail: MailStore!
    private var triage: TriageStore!

    override func setUp() async throws {
        mail = MailStore()
        triage = TriageStore(mail: mail)
        triage.reset()   // start from an empty saved state
    }

    override func tearDown() async throws {
        triage.reset()
        triage = nil
        mail = nil
    }

    private func duty(of conversation: String) -> Duty? {
        triage.items.first { $0.id == conversation }?.duty
    }

    // MARK: Free rules (no AI)

    func testNewsletterIsDecidedWithoutAI() {
        let m = Fixtures.mail("1", subject: "Weekly digest", from: Fixtures.shop)
        XCTAssertEqual(TriageStore.ruleDuty(m, isSent: false), .nothing)
    }

    func testRussianUnsubscribeWordIsDetected() {
        let m = Fixtures.mail("1", subject: "Новости недели", preview: "Чтобы отписаться, нажмите здесь")
        XCTAssertEqual(TriageStore.ruleDuty(m, isSent: false), .nothing)
    }

    func testNormalEmailIsLeftForAI() {
        let m = Fixtures.mail("1", subject: "Budget for Q1", preview: "Can you approve it by Friday?")
        XCTAssertNil(TriageStore.ruleDuty(m, isSent: false))
    }

    func testSentEmailIsNeverAutoSorted() {
        let m = Fixtures.sent("1", subject: "Re: newsletter idea")
        XCTAssertNil(TriageStore.ruleDuty(m, isSent: true))
    }

    // MARK: Dashboard buckets

    func testUnansweredQuestionNeedsDecision() {
        triage.replaceMail(inbox: [Fixtures.mail("q", subject: "Budget", preview: "Can you approve it?", conversation: "c1")], sent: [])
        XCTAssertEqual(duty(of: "c1"), .decision)
    }

    func testAnsweredQuestionIsResolved() {
        let question = Fixtures.mail("q", subject: "Budget", preview: "Can you approve it?", hoursAgo: 3, conversation: "c1")
        let reply = Fixtures.sent("r", subject: "Re: Budget", preview: "Approved.", hoursAgo: 1, conversation: "c1")
        triage.replaceMail(inbox: [question], sent: [reply])
        XCTAssertEqual(duty(of: "c1"), .resolved)
    }

    func testMyQuestionWithoutReplyIsWaiting() {
        let ask = Fixtures.sent("s", subject: "Report", preview: "Could you send me the report?", conversation: "c2")
        triage.replaceMail(inbox: [], sent: [ask])
        XCTAssertEqual(duty(of: "c2"), .waiting)
    }

    func testNewsletterGoesToHandledNotDashboard() {
        let news = Fixtures.mail("n", subject: "Weekly digest", from: Fixtures.shop, conversation: "c3")
        triage.replaceMail(inbox: [news], sent: [])
        XCTAssertNil(duty(of: "c3"))
        XCTAssertEqual(triage.handled.map(\.id), ["n"])
    }

    func testThreadIsOneItem() {
        let first = Fixtures.mail("a", subject: "Trip", preview: "Plans?", hoursAgo: 5, conversation: "trip")
        let second = Fixtures.mail("b", subject: "Re: Trip", preview: "Any news, please?", hoursAgo: 2, conversation: "trip")
        triage.replaceMail(inbox: [first, second], sent: [])
        XCTAssertEqual(triage.items.filter { $0.id == "trip" }.count, 1)
        XCTAssertEqual(triage.items.first { $0.id == "trip" }?.message.id, "b", "shows the newest email")
    }

    func testEmailsOlderThanTwoWeeksAreIgnored() {
        let old = Fixtures.mail("old", subject: "Old", preview: "Can you?", hoursAgo: 24 * 20, conversation: "old")
        triage.replaceMail(inbox: [old], sent: [])
        XCTAssertTrue(triage.items.isEmpty)
    }

    func testMarkDoneThenNewEmailReopens() throws {
        let q = Fixtures.mail("q", subject: "Budget", preview: "Can you approve it?", conversation: "c1")
        triage.replaceMail(inbox: [q], sent: [])
        let item = try XCTUnwrap(triage.items.first { $0.id == "c1" })

        triage.markDone(item)
        XCTAssertEqual(duty(of: "c1"), .resolved)

        // A newer email in the same conversation reopens it.
        let followUp = Fixtures.mail("q2", subject: "Re: Budget", preview: "Any update, please?", hoursAgo: -0.1, conversation: "c1")
        triage.replaceMail(inbox: [followUp, q], sent: [])
        XCTAssertEqual(duty(of: "c1"), .decision)
    }

    func testTodayListHasAtMostFiveActions() {
        let many = (1...9).map { Fixtures.mail("m\($0)", subject: "Q\($0)", preview: "Can you check?", hoursAgo: Double($0)) }
        triage.replaceMail(inbox: many, sent: [])
        XCTAssertEqual(triage.items(.decision).count, 9)
        XCTAssertEqual(triage.today.count, 5)
    }

    // MARK: Parsing the AI answer (the model can return messy text)

    func testParseAcceptsFencedJSONAndDeadline() throws {
        let answer = """
            Sure! Here you go:
            ```json
            {"items":[{"id":1,"duty":"decision","action":"Approve budget","summary":"Anna needs approval.","deadline":"2026-12-20"}]}
            ```
            """
        let parsed = TriageStore.parse(answer, count: 1)
        XCTAssertEqual(parsed.count, 1)
        let (index, result) = try XCTUnwrap(parsed.first)
        XCTAssertEqual(index, 0)
        XCTAssertEqual(result.duty, .decision)
        XCTAssertEqual(result.action, "Approve budget")
        let day = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: try XCTUnwrap(result.deadline))
        XCTAssertEqual([day.year, day.month, day.day], [2026, 12, 20])
    }

    func testParseDropsUnknownDutyAndOutOfRangeIDs() {
        let answer = ##"{"items":[{"id":1,"duty":"panic"},{"id":7,"duty":"later"},{"id":"#2","duty":"LATER"}]}"##
        let parsed = TriageStore.parse(answer, count: 2)
        XCTAssertEqual(parsed.map(\.0), [1])
        XCTAssertEqual(parsed.first?.1.duty, .later)
    }

    func testParseOfGarbageIsEmptyNotCrash() {
        XCTAssertTrue(TriageStore.parse("The server is busy", count: 3).isEmpty)
        XCTAssertTrue(TriageStore.parse("{not json}", count: 3).isEmpty)
    }
}
