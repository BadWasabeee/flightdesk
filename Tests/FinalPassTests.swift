import XCTest

/// The final integration pass: list order holding, the not-tracked decision, weather order,
/// centring zoom, logbook "Rarest" gating and row text.
final class FinalPassTests: XCTestCase {
    private func flight(_ hex: String, callsign: String = "UAL1", reg: String = "N1", type: String = "B738",
                        dst: Double = 10) -> Flight {
        let json = """
        {"hex":"\(hex)","flight":"\(callsign)","r":"\(reg)","t":"\(type)","alt_baro":10000,"gs":450,
         "track":90,"lat":36.0,"lon":-88.2,"dst":\(dst),"dir":90}
        """
        return Flight(adsb: try! JSONDecoder().decode(ADSBAircraft.self, from: Data(json.utf8)))!
    }

    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let aus = Airport(code: "AUS", city: "Austin", lat: 30.19, lon: -97.67)
    private let ewr = Airport(code: "EWR", city: "Newark", lat: 40.69, lon: -74.17)
    private let ord = Airport(code: "ORD", city: "Chicago", lat: 41.98, lon: -87.9)

    // MARK: List order

    func testListOrderAppliesOnlyWhenUpdated() {
        var order = ListOrder()
        order.update(["a", "b", "c"])
        // A tick that re-sorted by distance would put c first; the order stays until the next update.
        let ticked = [flight("c", dst: 1), flight("a", dst: 2), flight("b", dst: 3)]
        XCTAssertEqual(order.apply(ticked).map(\.id), ["a", "b", "c"])
        order.update(["c", "a", "b"])
        XCTAssertEqual(order.apply(ticked).map(\.id), ["c", "a", "b"])
    }

    func testListOrderHeldWhileHoveringThenApplied() {
        var order = ListOrder()
        order.update(["a", "b"])
        order.setHeld(true)
        order.update(["b", "a"])
        XCTAssertEqual(order.ids, ["a", "b"], "held: the new order waits")
        XCTAssertEqual(order.pending, ["b", "a"])
        order.setHeld(false)
        XCTAssertEqual(order.ids, ["b", "a"], "released: the newest order applies")
        XCTAssertNil(order.pending)
    }

    func testForcedUpdateBeatsHold() {
        var order = ListOrder()
        order.update(["a", "b"])
        order.setHeld(true)
        order.update(["b", "a"], force: true)   // the user picked another sort
        XCTAssertEqual(order.ids, ["b", "a"])
    }

    func testListOrderNewFlightsFollowAndGoneOnesDrop() {
        var order = ListOrder()
        order.update(["a", "b", "c"])
        let now = [flight("d"), flight("c"), flight("a")]
        XCTAssertEqual(order.apply(now).map(\.id), ["a", "c", "d"])
        XCTAssertEqual(ListOrder().apply(now).map(\.id), ["d", "c", "a"], "no order yet: as given")
    }

    // MARK: Not tracked

    func testLoadStateGivesUpAfterANilReport() {
        XCTAssertEqual(DetailFormat.loadState(hasFlight: false, missedPolls: 0, failedPolls: 0), .loading)
        XCTAssertEqual(DetailFormat.loadState(hasFlight: false, missedPolls: 1, failedPolls: 0), .notTracked)
        XCTAssertEqual(DetailFormat.loadState(hasFlight: false, missedPolls: 0, failedPolls: 2), .loading)
        XCTAssertEqual(DetailFormat.loadState(hasFlight: false, missedPolls: 0,
                                              failedPolls: DetailFormat.failuresBeforeGivingUp), .notTracked)
        // A known flight is shown (as its last known state) even when later polls miss it.
        XCTAssertEqual(DetailFormat.loadState(hasFlight: true, missedPolls: 5, failedPolls: 5), .shown)
    }

    func testLastSeenSummaryFromLogbook() {
        var log = SpottingLog()
        log.record([flight("abc123", callsign: "UAL2723", reg: "N37502", dst: 4.24)], at: t0 - 3 * 3_600)
        let text = DetailFormat.lastSeenSummary(log["abc123"], units: .imperial, now: t0, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(text, "Last seen 3 h 0 m ago as UAL2723 · N37502 · B738 · closest 4.2 nm")
        XCTAssertNil(DetailFormat.lastSeenSummary(nil, units: .imperial, now: t0))
    }

    // MARK: Weather order and centring

    func testWeatherOrderSwapsPastHalfway() {
        XCTAssertEqual(DetailFormat.weatherOrder(progress: nil), [.departure, .arrival])
        XCTAssertEqual(DetailFormat.weatherOrder(progress: 0.3), [.departure, .arrival])
        XCTAssertEqual(DetailFormat.weatherOrder(progress: 0.5), [.departure, .arrival])
        XCTAssertEqual(DetailFormat.weatherOrder(progress: 0.51), [.arrival, .departure])
        XCTAssertEqual(DetailFormat.weatherOrder(progress: 1), [.arrival, .departure])
    }

    func testCentreOnAircraftNeverZoomsOut() {
        XCTAssertEqual(DetailFormat.centreSpan(current: nil), 1.0)
        XCTAssertEqual(DetailFormat.centreSpan(current: 4.0), 1.0, "wider than the default: zoom in to it")
        XCTAssertEqual(DetailFormat.centreSpan(current: 0.2), 0.2, "already closer: keep the zoom")
    }

    // MARK: Logbook

    func testRarestHiddenUntilTheLogMeansSomething() {
        XCTAssertFalse(LogStats.showsRarest(aircraft: 50, history: 3_600))
        XCTAssertTrue(LogStats.showsRarest(aircraft: 201, history: 3_600))
        XCTAssertTrue(LogStats.showsRarest(aircraft: 10, history: 3 * 86_400))

        var log = SpottingLog()
        log.record([flight("a00001", type: "B738"), flight("a00002", type: "A388")], at: t0 - 3_600)
        XCTAssertEqual(log.stats(now: t0).rarestTypes, [], "day one: everything is 'seen once'")
        log.record([flight("a00003", type: "B738")], at: t0 - 4 * 86_400)
        XCTAssertEqual(log.stats(now: t0).rarestTypes, ["A388"])
    }

    func testLogbookRowSecondLineIsNeverBlank() {
        var log = SpottingLog()
        log.record([flight("a00001", callsign: "N123AB", reg: "N123AB", type: "")], at: t0)
        log.record([flight("a00002", callsign: "", reg: "", type: "")], at: t0)
        log.record([flight("a00003", callsign: "UAL1", reg: "N1", type: "B738")], at: t0)
        XCTAssertEqual(log["a00001"]?.secondLine, "Type unknown", "the callsign is already the title")
        XCTAssertEqual(log["a00002"]?.secondLine, "Type unknown")
        XCTAssertTrue(log["a00003"]?.secondLine.hasPrefix("B738") == true)
    }

    // MARK: Row text

    func testDivertingRouteKeepsTheScheduledDestination() {
        var f = flight("abc123")
        f.route = RouteInfo(airline: "United", flightNo: "UA312", from: aus, to: ewr)
        XCTAssertEqual(FlightRowText.routeParts(f), .init(from: "AUS", replaced: nil, to: "EWR"))
        f.pathSituation = .diverting(to: ord, scheduled: ewr)
        XCTAssertEqual(FlightRowText.routeParts(f), .init(from: "AUS", replaced: "EWR", to: "ORD"))
        f.route = nil
        XCTAssertNil(FlightRowText.routeParts(f))
    }
}
