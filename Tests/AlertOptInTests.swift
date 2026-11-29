import XCTest

/// Notification permission is never requested while flights are processed; only the opt-in
/// card's (or Settings') Turn On asks.
@MainActor
final class AlertOptInTests: XCTestCase {

    private final class FakeAuthorizer: NotificationAuthorizing {
        var permission: NotificationPermission
        var granted: NotificationPermission = .allowed
        private(set) var requests = 0
        private(set) var reads = 0

        init(_ permission: NotificationPermission) { self.permission = permission }

        func currentPermission() async -> NotificationPermission {
            reads += 1
            return permission
        }

        func requestPermission() async -> NotificationPermission {
            requests += 1
            permission = granted
            return permission
        }
    }

    func testProcessingNeverRequestsAuthorization() async {
        for permission in [NotificationPermission.notDetermined, .denied, .allowed] {
            let auth = FakeAuthorizer(permission)
            for _ in 0..<5 { _ = await AlertGate.admit(candidates: 3, authorizer: auth) }
            XCTAssertEqual(auth.requests, 0, "\(permission)")
            XCTAssertEqual(auth.reads, 5)
        }
    }

    func testDeliveryByPermission() async {
        let undecided = await AlertGate.admit(candidates: 1, authorizer: FakeAuthorizer(.notDetermined))
        XCTAssertEqual(undecided, .offerOptIn)
        let denied = await AlertGate.admit(candidates: 1, authorizer: FakeAuthorizer(.denied))
        XCTAssertEqual(denied, .drop)
        let allowed = await AlertGate.admit(candidates: 1, authorizer: FakeAuthorizer(.allowed))
        XCTAssertEqual(allowed, .post)
        let none = FakeAuthorizer(.notDetermined)
        let nothing = await AlertGate.admit(candidates: 0, authorizer: none)
        XCTAssertEqual(nothing, .drop)
        XCTAssertEqual(none.reads, 0, "no alerts, no permission check")
    }

    func testTurnOnAsksOnlyWhenUndecided() async {
        let undecided = FakeAuthorizer(.notDetermined)
        let result = await AlertGate.turnOn(authorizer: undecided)
        XCTAssertEqual(result, .allowed)
        XCTAssertEqual(undecided.requests, 1)
        await AlertGate.turnOn(authorizer: undecided)
        XCTAssertEqual(undecided.requests, 1, "decided now: no second prompt")

        let denied = FakeAuthorizer(.denied)
        await AlertGate.turnOn(authorizer: denied)
        XCTAssertEqual(denied.requests, 0, "a refusal is only changed in System Settings")
    }

    func testOfferShowsOnlyWhileUndecidedAndNotDismissed() {
        let offer = AlertOptInOffer(title: "Squawking 7700", subtitle: "UAL123")
        XCTAssertTrue(AlertGate.showsOffer(offer, permission: .notDetermined, dismissed: false))
        XCTAssertFalse(AlertGate.showsOffer(nil, permission: .notDetermined, dismissed: false))
        XCTAssertFalse(AlertGate.showsOffer(offer, permission: .notDetermined, dismissed: true))
        XCTAssertFalse(AlertGate.showsOffer(offer, permission: .allowed, dismissed: false))
        XCTAssertFalse(AlertGate.showsOffer(offer, permission: .denied, dismissed: false))
    }
}
