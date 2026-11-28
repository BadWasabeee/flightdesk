import XCTest

/// "Current Location" vs pinned: the mode transitions, the movement threshold, throttling and map following.
final class LocationFollowTests: XCTestCase {
    private let denver = GeoPoint(lat: 39.7392, lon: -104.9903)
    private var following: LocationMode { LocationMode(followsDevice: true) }
    private var pinned: LocationMode { LocationMode(followsDevice: false) }

    /// `km` east of Denver (along the parallel).
    private func east(_ km: Double) -> GeoPoint {
        GeoPoint(lat: denver.lat, lon: denver.lon + km / (111.32 * cos(denver.lat * .pi / 180)))
    }

    private func decide(_ fix: GeoPoint, accuracy: Double = 65, age: TimeInterval = 1, current: GeoPoint?,
                        named: Bool = true, mode: LocationMode) -> LocationMove {
        LocationMove.decide(fix: fix, accuracy: accuracy, age: age, current: current, currentNamed: named, mode: mode)
    }

    // MARK: Initial mode

    func testFirstRunFollowsTheDevice() {
        for p in [LocationPermission.notDetermined, .granted, .denied] {
            XCTAssertTrue(LocationMode.initial(stored: nil, legacyFollows: nil, hasLocation: false, permission: p).followsDevice)
        }
    }

    func testStoredModeWins() {
        XCTAssertFalse(LocationMode.initial(stored: false, legacyFollows: true, hasLocation: true, permission: .granted).followsDevice)
        XCTAssertTrue(LocationMode.initial(stored: true, legacyFollows: false, hasLocation: true, permission: .denied).followsDevice)
        XCTAssertFalse(LocationMode.initial(stored: false, legacyFollows: nil, hasLocation: false, permission: .granted).followsDevice)
    }

    func testOlderInstallsKeepTheirChoice() {
        // iPhone: the old per-app flag.
        XCTAssertFalse(LocationMode.initial(stored: nil, legacyFollows: false, hasLocation: true, permission: .granted).followsDevice)
        XCTAssertTrue(LocationMode.initial(stored: nil, legacyFollows: true, hasLocation: true, permission: .granted).followsDevice)
        // Mac (no flag): follows only if it already could read the location.
        XCTAssertTrue(LocationMode.initial(stored: nil, legacyFollows: nil, hasLocation: true, permission: .granted).followsDevice)
        XCTAssertFalse(LocationMode.initial(stored: nil, legacyFollows: nil, hasLocation: true, permission: .notDetermined).followsDevice)
        XCTAssertFalse(LocationMode.initial(stored: nil, legacyFollows: nil, hasLocation: true, permission: .denied).followsDevice)
    }

    // MARK: Transitions

    func testManualPickPinsAndUseCurrentLocationFollows() {
        var m = following
        m.pin()
        XCTAssertFalse(m.followsDevice)
        XCTAssertFalse(m.awaitingRequestedFix)
        m.follow()
        XCTAssertTrue(m.followsDevice)
        XCTAssertTrue(m.awaitingRequestedFix)
        m.requestFinished()
        XCTAssertTrue(m.followsDevice)
        XCTAssertFalse(m.awaitingRequestedFix)
    }

    /// The invariant: the authorization callback on every launch never moves a pinned place.
    func testAuthorizationNeverMovesAPinnedPlace() {
        for p in [LocationPermission.notDetermined, .granted, .denied] {
            XCTAssertEqual(pinned.tracking(for: p), .off)
        }
        // Even a fix that slips through (an in-flight request) is ignored once pinned.
        var m = following
        m.follow()
        m.pin()
        XCTAssertEqual(decide(east(50), current: denver, mode: m), .ignore)
        XCTAssertEqual(decide(east(50), current: nil, mode: pinned), .ignore)
        XCTAssertEqual(decide(denver, current: denver, named: false, mode: pinned), .ignore)
    }

    func testFollowingTracksWithPermission() {
        XCTAssertEqual(following.tracking(for: .granted), .track)
        XCTAssertEqual(following.tracking(for: .notDetermined), .requestPermission)
        XCTAssertEqual(following.tracking(for: .denied), .denied)
    }

    // MARK: Movement threshold

    func testSmallMovesAreIgnored() {
        XCTAssertEqual(decide(east(0.3), current: denver, mode: following), .ignore)
        XCTAssertEqual(decide(east(0.95), current: denver, mode: following), .ignore)
        XCTAssertEqual(decide(east(1.2), current: denver, mode: following), .move)
        XCTAssertEqual(decide(east(1500), current: denver, mode: following), .move)
    }

    func testMovesWithinTheFixUncertaintyAreIgnored() {
        XCTAssertEqual(decide(east(2), accuracy: 3_000, current: denver, mode: following), .ignore)
        XCTAssertEqual(decide(east(4), accuracy: 3_000, current: denver, mode: following), .move)
    }

    func testBadOrStaleFixesAreIgnoredOnceThereIsAPlace() {
        XCTAssertEqual(decide(east(20), accuracy: -1, current: denver, mode: following), .ignore)
        XCTAssertEqual(decide(east(20), accuracy: 8_000, current: denver, mode: following), .ignore)
        XCTAssertEqual(decide(east(20), age: 600, current: denver, mode: following), .ignore)
        // With no place yet, a rough or old fix beats nothing (an invalid one doesn't).
        XCTAssertEqual(decide(east(20), accuracy: 8_000, age: 600, current: nil, mode: following), .move)
        XCTAssertEqual(decide(east(20), accuracy: -1, current: nil, mode: following), .ignore)
    }

    func testRequestedFixAppliesHoweverSmall() {
        var m = following
        m.follow()
        XCTAssertEqual(decide(east(0.1), current: denver, mode: m), .move)
        XCTAssertEqual(decide(east(0.1), age: 600, current: denver, mode: m), .move)
    }

    func testUnnamedPlaceIsRenamedNotMoved() {
        XCTAssertEqual(decide(east(0.2), current: denver, named: false, mode: following), .rename)
        XCTAssertEqual(decide(east(5), current: denver, named: false, mode: following), .move)
        XCTAssertTrue(LocationMove.isNamed("Denver"))
        XCTAssertFalse(LocationMove.isNamed("39.74, -104.99"))
    }

    // MARK: Throttling

    func testGeocodingAtMostOncePerMinute() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var gate = RateGate.geocoding()
        XCTAssertTrue(gate.isOpen(now: t0))
        gate.record(t0)
        XCTAssertFalse(gate.isOpen(now: t0 + 10))
        XCTAssertEqual(gate.delay(now: t0 + 10), 50, accuracy: 0.001)
        XCTAssertFalse(gate.isOpen(now: t0 + 59.9))
        XCTAssertTrue(gate.isOpen(now: t0 + 60))
        XCTAssertEqual(gate.delay(now: t0 + 600), 0)
    }

    func testWidgetLocationReloadsAtMostEveryFifteenMinutes() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var gate = RateGate.widgetReloads()
        gate.record(t0)
        XCTAssertEqual(gate.delay(now: t0 + 60), 840, accuracy: 0.001)
        XCTAssertTrue(gate.isOpen(now: t0 + 900))
    }

    // MARK: Map following

    func testMapPansWithTheUserKeepingZoom() {
        let new = east(3)
        let c = MapFollow.center(current: denver, latitudeDelta: 1, longitudeDelta: 1.3, old: denver, new: new)
        XCTAssertEqual(c?.lat ?? 0, new.lat, accuracy: 1e-9)
        XCTAssertEqual(c?.lon ?? 0, new.lon, accuracy: 1e-9)
        // A framing offset (the iPhone's sheet) is kept.
        let offset = GeoPoint(lat: denver.lat - 0.2, lon: denver.lon)
        let d = MapFollow.center(current: offset, latitudeDelta: 1, longitudeDelta: 1.3, old: denver, new: new)
        XCTAssertEqual(d?.lat ?? 0, new.lat - 0.2, accuracy: 1e-9)
    }

    func testMapStaysPutWhenTheUserPannedAway() {
        let elsewhere = GeoPoint(lat: denver.lat + 0.6, lon: denver.lon)
        XCTAssertNil(MapFollow.center(current: elsewhere, latitudeDelta: 1, longitudeDelta: 1.3, old: denver, new: east(3)))
        let sideways = GeoPoint(lat: denver.lat, lon: denver.lon - 0.5)
        XCTAssertNil(MapFollow.center(current: sideways, latitudeDelta: 1, longitudeDelta: 1.3, old: denver, new: east(3)))
    }
}
