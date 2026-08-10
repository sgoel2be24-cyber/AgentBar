import XCTest
@testable import AgentBar

/// The India Start plan is reported by Cursor as the internal membership
/// `express`. Before this mapping existed the plan fell through to the `Pro`
/// default, so an account on Start was shown someone else's plan and someone
/// else's limit.
final class CursorPlanMappingTests: XCTestCase {

    func testExpressMembershipMapsToStartPlan() {
        XCTAssertEqual(CursorPlan.fromMembershipType("express"), .start)
        XCTAssertEqual(CursorPlan.start.rawValue, "Start plan")
    }

    func testMembershipMatchingIsCaseAndWhitespaceInsensitive() {
        XCTAssertEqual(CursorPlan.fromMembershipType("  Express "), .start)
        XCTAssertEqual(CursorPlan.fromMembershipType("PRO"), .pro)
    }

    func testKnownMembershipsMapToTheirPlans() {
        XCTAssertEqual(CursorPlan.fromMembershipType("free"), .free)
        XCTAssertEqual(CursorPlan.fromMembershipType("pro"), .pro)
        XCTAssertEqual(CursorPlan.fromMembershipType("pro_plus"), .proPlus)
        XCTAssertEqual(CursorPlan.fromMembershipType("ultra"), .ultra)
        XCTAssertEqual(CursorPlan.fromMembershipType("team"), .teams)
        XCTAssertEqual(CursorPlan.fromMembershipType("enterprise"), .teams)
    }

    /// The important negative case: an unknown membership must not silently
    /// become Pro, which is exactly the bug the Start plan exposed.
    func testUnknownMembershipDoesNotFallBackToPro() {
        XCTAssertNil(CursorPlan.fromMembershipType("some_future_plan"))
        XCTAssertNil(CursorPlan.fromMembershipType(""))
        XCTAssertNil(CursorPlan.fromMembershipType(nil))
    }

    /// An unrecognised membership is still shown, verbatim, rather than being
    /// replaced by a plan the user may not hold.
    func testUnknownMembershipIsDisplayedVerbatim() {
        XCTAssertEqual(
            CursorQuotaMapper.planDisplayName(for: "some_future_plan"),
            "some_future_plan"
        )
        XCTAssertEqual(CursorQuotaMapper.planDisplayName(for: "express"), "Start plan")
        XCTAssertNil(CursorQuotaMapper.planDisplayName(for: nil))
    }

    /// The Start plan publishes no allowance AgentBar could defensibly
    /// hard-code, so its local fallback is zero — which renders as "no total"
    /// rather than as an invented denominator.
    func testStartPlanCarriesNoInventedLocalAllowance() {
        XCTAssertEqual(CursorPlan.start.monthlyRequestEstimate, 0)
        XCTAssertEqual(CursorPlan.custom.monthlyRequestEstimate, 0)
    }

    func testStartPlanIsSelectableInSettings() {
        XCTAssertTrue(CursorPlan.allCases.contains(.start))
    }
}
