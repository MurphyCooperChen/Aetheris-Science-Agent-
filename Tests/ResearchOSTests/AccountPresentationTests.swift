import XCTest
@testable import ResearchOS

final class AccountPresentationTests: XCTestCase {
    func testLocalAccountNeverInventsProOrCredits() {
        let presentation = AccountPresentation.make(user: nil, localDisplayName: "本地研究者")
        XCTAssertEqual(presentation.mode, .local)
        XCTAssertEqual(presentation.plan, "本地模式 · 内测免费")
        XCTAssertFalse(presentation.showsCredits)
        XCTAssertNil(presentation.credits)
        XCTAssertFalse(presentation.canLogout)
        XCTAssertFalse(presentation.displayName.contains("Pro"))
    }

    func testCloudAccountUsesRealNameEmailAndCredits() throws {
        let user = CloudUser(id: "u1", email: "researcher@example.com", displayName: "研究者", credits: 42, createdAt: nil)
        let presentation = AccountPresentation.make(user: user)
        XCTAssertEqual(presentation.mode, .cloud)
        XCTAssertEqual(presentation.displayName, "研究者")
        XCTAssertEqual(presentation.detail, "researcher@example.com")
        XCTAssertEqual(presentation.credits, 42)
        XCTAssertTrue(presentation.showsCredits)
        XCTAssertTrue(presentation.canLogout)
        XCTAssertFalse(presentation.plan.contains("Pro"))
    }

    func testCloudAccountFallsBackToEmailAndHidesUnknownCredits() throws {
        let user = CloudUser(id: "u2", email: "cloud@example.com", displayName: "  ", credits: 0, createdAt: nil)
        let presentation = AccountPresentation.make(user: user, credits: nil, creditsKnown: false)
        XCTAssertEqual(presentation.displayName, "cloud@example.com")
        XCTAssertNil(presentation.credits)
        XCTAssertFalse(presentation.showsCredits)
        XCTAssertTrue(presentation.canLogout)
    }

    func testEmptyLocalNameUsesNeutralFallback() {
        let presentation = AccountPresentation.make(user: nil, localDisplayName: "  ")
        XCTAssertEqual(presentation.displayName, "本地研究者")
    }
}
