import XCTest

/// Diversion persistence and evidence, heading-aware arrival estimates, the position reference
/// airport and the shared formatters (QA pass 2: P0-1, P0-2, P1-10, P2-2, P2-15, P2-18).
final class DataTrustTests: XCTestCase {

    private func flight(callsign: String = "UAL1067", lat: Double, lon: Double, track: Double,
                        alt: Int, vr: Double, gs: Double = 180) -> Flight {
        let json = """
        {"hex":"a1b2c3","flight":"\(callsign)","t":"B39M","alt_baro":\(alt),"gs":\(gs),"track":\(track),
         "lat":\(lat),"lon":\(lon),"dst":10,"dir":90,"baro_rate":\(vr)}
        """
        return Flight(adsb: try! JSONDecoder().decode(ADSBAircraft.self, from: Data(json.utf8)))!
    }

    private func airport(_ code: String) -> Airport { AirportDB.airport(code: code)! }
    private var aus: Airport { airport("AUS") }
    private var ewr: Airport { airport("EWR") }
    private var ord: Airport { airport("ORD") }
    private var mdw: Airport { airport("MDW") }
    /// The schedule adsbdb stores for a multi-leg AUS→ORD→EWR number.
    private var ausEwr: RouteInfo { RouteInfo(airline: "United Airlines", flightNo: "UA1067", airlineCode: "UA", from: aus, to: ewr) }

    /// Sample `i` of an aircraft 4 nm SW of O'Hare, descending toward it.
    private func intoORD(_ i: Int, callsign: String = "UAL1067") -> Flight {
        flight(callsign: callsign, lat: 41.93 + Double(i) * 0.004, lon: -87.98 + Double(i) * 0.005, track: 49, alt: 3_000, vr: -800)
    }

    /// Resolves `samples` consecutive polls 10 s apart with a fresh tracker; returns each result.
    private func resolveSamples(_ count: Int, scheduled: RouteInfo, departedFrom: Airport?, hint: RouteInfo? = nil,
                                callsign: String = "UAL1067") -> [RouteResolution] {
        let tracker = SituationTracker()
        let t0 = Date()
        return (0..<count).map { i in
            RouteResolver.resolve(scheduled: scheduled, flight: intoORD(i, callsign: callsign), departedFrom: departedFrom,
                                  hint: hint, tracker: tracker, now: t0.addingTimeInterval(Double(i) * 10))
        }
    }

    // MARK: Persistence

    func testTrackerNeedsThreeDistinctConsecutiveSamples() {
        let t = SituationTracker()
        let t0 = Date()
        let p = { (i: Int) in GeoPoint(lat: 40 + Double(i) * 0.01, lon: -90) }
        XCTAssertFalse(t.observe(hex: "ABC", airport: "ORD", at: p(0), now: t0))
        XCTAssertFalse(t.observe(hex: "abc", airport: "ORD", at: p(0), now: t0.addingTimeInterval(10)), "same position isn't a new sample")
        XCTAssertFalse(t.observe(hex: "abc", airport: "ORD", at: p(1), now: t0.addingTimeInterval(12)))
        XCTAssertFalse(t.observe(hex: "abc", airport: "ORD", at: p(2), now: t0.addingTimeInterval(13)), "another surface, same poll")
        XCTAssertEqual(t.count(hex: "abc"), 2)
        XCTAssertTrue(t.observe(hex: "abc", airport: "ORD", at: p(2), now: t0.addingTimeInterval(22)))
        // A sample without the signal ends the streak; so does pointing at another airport.
        XCTAssertFalse(t.observe(hex: "abc", airport: nil, at: p(3), now: t0.addingTimeInterval(32)))
        XCTAssertEqual(t.count(hex: "abc"), 0)
        XCTAssertFalse(t.observe(hex: "abc", airport: "ORD", at: p(4), now: t0.addingTimeInterval(42)))
        XCTAssertFalse(t.observe(hex: "abc", airport: "MDW", at: p(5), now: t0.addingTimeInterval(52)))
        XCTAssertEqual(t.count(hex: "abc"), 1)
        // A long gap starts over.
        XCTAssertFalse(t.observe(hex: "abc", airport: "MDW", at: p(6), now: t0.addingTimeInterval(52 + 600)))
        XCTAssertEqual(t.count(hex: "abc"), 1)
    }

    func testDiversionOnlyShowsAndAlertsAfterItPersists() {
        // A Southwest flight (ORD isn't a Southwest base), departure confirmed by the recorded track.
        let wn = RouteInfo(airline: "Southwest Airlines", flightNo: "WN1067", airlineCode: "WN", from: aus, to: ewr)
        let results = resolveSamples(3, scheduled: wn, departedFrom: aus, callsign: "SWA1067")
        XCTAssertNil(results[0].situation, "one sample is never enough")
        XCTAssertNil(results[1].situation)
        XCTAssertEqual(results[2].situation, .diverting(to: ord, scheduled: ewr))
        XCTAssertTrue(results.allSatisfy { $0.route == wn }, "the route stays while the signal builds")

        var f = intoORD(2, callsign: "SWA1067")
        f.route = results[2].route
        f.pathSituation = results[2].situation
        let alerts = SpotterEngine.evaluate([f], settings: SpotterSettings(), db: nil, squawk: \.squawk)
        XCTAssertEqual(alerts.map(\.rule), [.diversion])
        XCTAssertEqual(alerts.first?.title(display: DisplayOptions()), "Diverting to Chicago (ORD) instead of Newark")

        // Before it persisted there was nothing to alert on.
        var early = intoORD(0, callsign: "SWA1067")
        early.route = results[0].route
        early.pathSituation = results[0].situation
        XCTAssertTrue(SpotterEngine.evaluate([early], settings: SpotterSettings(), db: nil, squawk: \.squawk).isEmpty)
    }

    // MARK: Evidence

    func testOperatorHubsTable() {
        XCTAssertTrue(OperatorHubs.isHub(ord, for: intoORD(0, callsign: "UAL1067")))
        XCTAssertTrue(OperatorHubs.isHub(ord, for: intoORD(0, callsign: "AAL220")))
        XCTAssertTrue(OperatorHubs.isHub(ord, for: intoORD(0, callsign: "SKW5501")), "regionals fly into their partners' hubs")
        XCTAssertFalse(OperatorHubs.isHub(ord, for: intoORD(0, callsign: "SWA1067")))
        XCTAssertTrue(OperatorHubs.isHub(mdw, for: intoORD(0, callsign: "SWA1067")))
        XCTAssertTrue(OperatorHubs.isHub(airport("LHR"), for: intoORD(0, callsign: "BAW97A")))
        // The brand it's sold under counts too (IATA designator from the schedule).
        var sold = intoORD(0, callsign: "XYZ123")
        sold.route = ausEwr
        XCTAssertTrue(OperatorHubs.isHub(ord, for: sold))
    }

    func testLandingAtTheOperatorsHubIsNeutralAndNeverAlerts() {
        // UA1067 AUS→EWR (adsbdb) landing at O'Hare, even with the departure confirmed by the track.
        let r = resolveSamples(3, scheduled: ausEwr, departedFrom: aus).last!
        XCTAssertEqual(r.situation, .landingElsewhere(at: ord, scheduled: ewr))
        XCTAssertEqual(r.situation?.title, "Landing at ORD (schedule said EWR)")
        XCTAssertEqual(r.situation?.severity, .info)
        XCTAssertNil(r.situation?.alertTitle)

        var f = intoORD(2)
        f.route = r.route
        f.pathSituation = r.situation
        XCTAssertEqual(f.destination?.code, "ORD", "the landing airport is still where it's going")
        XCTAssertTrue(SpotterEngine.evaluate([f], settings: SpotterSettings(), db: nil, squawk: \.squawk).isEmpty)
        XCTAssertEqual(MenuBarReadout.text(flights: [intoORD(2)], known: [f], display: DisplayOptions()), "UAL1067 · 10 nm",
                       "the menu bar only notes real situations")
    }

    func testScheduleOnlyEvidenceForAPossibleStopIsNeutral() {
        // Southwest (not a hub), but no track and no ACARS: ORD could be the first leg of AUS→ORD→EWR.
        let wn = RouteInfo(airline: "Southwest Airlines", flightNo: "WN1067", airlineCode: "WN", from: aus, to: ewr)
        let r = resolveSamples(3, scheduled: wn, departedFrom: nil, callsign: "SWA1067").last!
        XCTAssertEqual(r.situation, .landingElsewhere(at: ord, scheduled: ewr))
        var f = intoORD(2, callsign: "SWA1067")
        f.route = r.route
        f.pathSituation = r.situation
        XCTAssertTrue(SpotterEngine.evaluate([f], settings: SpotterSettings(), db: nil, squawk: \.squawk).isEmpty)
    }

    func testIntermediateStopGeometry() {
        XCTAssertTrue(FlightSituation.couldBeIntermediateStop(ord, on: ausEwr))
        XCTAssertFalse(FlightSituation.couldBeIntermediateStop(airport("LAX"), on: ausEwr))
        XCTAssertFalse(FlightSituation.couldBeIntermediateStop(airport("BOS"), on: ausEwr), "beyond the destination")
    }

    func testAcarsDestinationOverridesTheSchedule() {
        // The aircraft reports AUS→ORD over ACARS: the schedule's EWR is the next leg, so no diversion.
        let reported = RouteInfo(from: aus, to: ord)
        let results = resolveSamples(3, scheduled: ausEwr, departedFrom: nil, hint: reported)
        let r = results.last!
        XCTAssertEqual(r.route?.to.code, "ORD")
        XCTAssertEqual(r.route?.flightNo, "UA1067", "keeps the airline and number")
        XCTAssertNil(r.situation)
        XCTAssertEqual(r.note, "Destination reported by the aircraft over ACARS (the schedule said EWR).")
    }

    func testAcarsConfirmingTheScheduleMakesAHubDiversionReal() {
        // The aircraft itself still says EWR while landing at O'Hare: a real diversion, even into a hub.
        let results = resolveSamples(3, scheduled: ausEwr, departedFrom: nil, hint: RouteInfo(from: aus, to: ewr))
        XCTAssertNil(results[1].situation)
        XCTAssertEqual(results[2].situation, .diverting(to: ord, scheduled: ewr))
    }

    func testOriginOnlyNoteDoesNotOverclaim() {
        // Departure confirmed, but the aircraft is nowhere near the scheduled path to Newark.
        let f = flight(lat: 33.0, lon: -112.0, track: 270, alt: 36_000, vr: 0, gs: 450)
        let r = RouteResolver.resolve(scheduled: ausEwr, flight: f, departedFrom: aus, tracker: nil)
        XCTAssertEqual(r.route, ausEwr)
        XCTAssertEqual(r.note, "Departure airport matches the recorded track; the destination is from the airline schedule and isn’t confirmed.")
    }

    // MARK: Arrival estimate

    func testArrivalHeadingAwayIsSequencing() {
        // UA2788 in i03: 11 nm from ORD, track 091° (ORD is to the west), low: no "in 2 m".
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 11, speedKT: 250, altitudeFt: 5_000, verticalRate: -500, onGround: false,
                                                 track: 91, bearingToDestination: 290), .sequencing)
        // Far out but flying away from the destination.
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 200, speedKT: 450, altitudeFt: 35_000, verticalRate: 0, onGround: false,
                                                 track: 180, bearingToDestination: 90), .sequencing)
        // The distance growing across the trail says the same.
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 200, speedKT: 450, altitudeFt: 35_000, verticalRate: 0, onGround: false,
                                                 track: 90, bearingToDestination: 90, distanceGrowing: true), .sequencing)
        let now = Date()
        let dest = GeoPoint(lat: 40, lon: -90)
        let trail = [TimedPoint(point: GeoPoint(lat: 40, lon: -90.5), time: now.addingTimeInterval(-60))]
        XCTAssertTrue(DetailFormat.isDistanceGrowing(trail: trail, current: GeoPoint(lat: 40, lon: -90.7), to: dest, now: now))
        XCTAssertFalse(DetailFormat.isDistanceGrowing(trail: trail, current: GeoPoint(lat: 40, lon: -90.3), to: dest, now: now))
    }

    func testArrivalInTheTerminalAreaIsSequencingAndEnRouteHasAnAllowance() {
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 30, speedKT: 250, altitudeFt: 9_000, verticalRate: -1_000, onGround: false,
                                                 track: 270, bearingToDestination: 270), .sequencing)
        // 30 nm out but still at FL240: an estimate, with the terminal-area allowance.
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 30, speedKT: 450, altitudeFt: 24_000, verticalRate: -2_000, onGround: false,
                                                 track: 270, bearingToDestination: 280),
                       .estimate(240 + DetailFormat.terminalAllowance))
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 450, speedKT: 450, altitudeFt: 36_000, verticalRate: 0, onGround: false,
                                                 track: 100, bearingToDestination: 90),
                       .estimate(3_600 + DetailFormat.terminalAllowance))
    }

    func testPreciseTimeOnlyOnAConfirmedFinal() throws {
        XCTAssertEqual(DetailFormat.arrivalState(remainingNM: 8, speedKT: 150, altitudeFt: 2_500, verticalRate: -700, onGround: false,
                                                 track: 280, bearingToDestination: 280, finalApproachETA: 190), .final(190))
        // From a runway phase: on final for the destination.
        let f = flight(lat: 41.98, lon: -87.75, track: 270, alt: 2_400, vr: -700, gs: 150)
        let fa = FinalApproach(airport: ord, runway: "27C", distanceNM: 7, crossTrackNM: 0, glidepathDeviationFt: 0, glidepath: .onPath, eta: 170)
        XCTAssertEqual(DetailFormat.arrivalState(for: f, destination: ord, remainingNM: 7, onGround: false, runwayPhase: .finalApproach(fa)),
                       .final(170))
        // A final for another airport isn't the arrival.
        XCTAssertNotEqual(DetailFormat.arrivalState(for: f, destination: mdw, remainingNM: 7, onGround: false, runwayPhase: .finalApproach(fa)),
                          .final(170))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let us = Locale(identifier: "en_US"), utc = TimeZone(identifier: "UTC")!
        let final = DetailFormat.timing(.final(180), now: now, locale: us, timeZone: utc)
        XCTAssertEqual(final.detail, "in 3 m · on final")
        XCTAssertTrue(final.time.hasPrefix("≈ "))
        XCTAssertEqual(DetailFormat.timing(.sequencing, now: now),
                       DetailFormat.ArrivalTiming(label: "Arrival", time: "Arriving", detail: "Being sequenced for the approach"))
        XCTAssertEqual(DetailFormat.timing(.estimate(3_000), now: now, locale: us, timeZone: utc).label, "Arrival (est.)")
        XCTAssertEqual(DetailFormat.timing(.estimate(3_000), now: now, locale: us, timeZone: utc).detail, "in about 50 m")
    }

    // MARK: Position reference

    func testLowArrivalIsDescribedFromItsDestination() {
        // i03: 6.5 nm NNE of Midway at 4,000 ft, arriving at O'Hare.
        var f = flight(lat: 41.886, lon: -87.697, track: 300, alt: 4_000, vr: -700)
        f.route = RouteInfo(from: aus, to: ord)
        XCTAssertEqual(PositionDescriber.referenceAirport(for: f, nearest: mdw, destination: ord)?.code, "ORD")
        let d = PositionDescriber.describe(f, phase: nil, options: DisplayOptions())
        XCTAssertTrue(d.location?.hasSuffix(" of ORD") == true, d.location ?? "nil")
        // High overhead, or on the ground, the nearest airport is the clearer reference.
        let high = flight(lat: 41.886, lon: -87.697, track: 300, alt: 24_000, vr: -700)
        XCTAssertEqual(PositionDescriber.referenceAirport(for: high, nearest: mdw, destination: ord)?.code, "MDW")
        XCTAssertEqual(PositionDescriber.referenceAirport(for: f, nearest: mdw, destination: ord, onGround: true)?.code, "MDW")
        // Right over another airport, or far from the destination, too.
        let overMidway = flight(lat: mdw.lat + 0.01, lon: mdw.lon, track: 300, alt: 3_000, vr: -700)
        XCTAssertEqual(PositionDescriber.referenceAirport(for: overMidway, nearest: mdw, destination: ord)?.code, "MDW")
        XCTAssertEqual(PositionDescriber.referenceAirport(for: f, nearest: mdw, destination: ewr)?.code, "MDW")
        XCTAssertEqual(PositionDescriber.referenceAirport(for: f, nearest: nil, destination: nil)?.code, nil)
    }

    // MARK: Formatters

    func testVerticalSpeedFormatter() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(MeasureFormat.verticalSpeed(300, units: .imperial, locale: us), "Level", "same dead band as ClimbState")
        XCTAssertEqual(MeasureFormat.verticalSpeed(-300, units: .imperial, locale: us), "Level")
        XCTAssertEqual(MeasureFormat.verticalSpeed(301, units: .imperial, locale: us), "+300 fpm")
        XCTAssertEqual(MeasureFormat.verticalSpeed(1_849, units: .imperial, locale: us), "+1,800 fpm")
        XCTAssertEqual(MeasureFormat.verticalSpeed(-1_850, units: .imperial, locale: us), "\u{2212}1,900 fpm")
        XCTAssertFalse(MeasureFormat.verticalSpeed(-1_000, units: .imperial, locale: us).contains("-"), "never a hyphen-minus")
        XCTAssertEqual(MeasureFormat.verticalSpeed(-1_000, units: .metric, locale: us), "\u{2212}5.1 m/s")
        XCTAssertEqual(MeasureFormat.verticalSpeed(1_840, units: .imperial, led: true, locale: us), "+1,800FPM")
        XCTAssertEqual(MeasureFormat.verticalSpeed(0, units: .imperial, led: true, locale: us), "LEVEL")
        // Every surface's wrapper agrees.
        var standard = DisplayOptions()
        standard.style = .standard
        for v in [-2_345.0, -301, 0, 650, 4_100] {
            let s = MeasureFormat.verticalSpeed(v, units: .imperial)
            XCTAssertEqual(DetailFormat.verticalRate(v, units: .imperial), s)
            XCTAssertEqual(FlightRowText.verticalSpeed(v, units: .imperial), s)
            XCTAssertEqual(BoardFormat.verticalSpeed(v, standard), s)
            XCTAssertEqual(ClimbState(verticalRate: v) == .level, s == "Level")
        }
    }

    func testDistanceFormatter() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(MeasureFormat.distance(9.94, units: .imperial, locale: us), "9.9 nm")
        XCTAssertEqual(MeasureFormat.distance(9.96, units: .imperial, locale: us), "10 nm")
        XCTAssertEqual(MeasureFormat.distance(3_603.2, units: .imperial, locale: us), "3,603 nm")
        XCTAssertEqual(MeasureFormat.distance(-2, units: .imperial, locale: us), "0.0 nm")
        XCTAssertEqual(MeasureFormat.distance(100, units: .metric, locale: us), "185 km")
        XCTAssertEqual(MeasureFormat.distance(4.24, units: .imperial, led: true, locale: us), "4.2NM")
        var standard = DisplayOptions()
        standard.style = .standard
        for nm in [0.4, 6.3, 42.25, 1_104.4] {
            XCTAssertEqual(DetailFormat.distance(nm, units: .imperial), MeasureFormat.distance(nm, units: .imperial))
            XCTAssertEqual(BoardFormat.longDistance(nm, standard), MeasureFormat.distance(nm, units: .imperial))
        }
    }
}
