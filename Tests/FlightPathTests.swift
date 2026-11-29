import XCTest

/// The flight path drawn on the maps: merging, outlier removal, smoothing, ending at the live
/// position, the antimeridian, vertex caps, altitude runs and the route ahead (Shared/FlightPath.swift).
final class FlightPathTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let ord = Airport(code: "ORD", city: "Chicago", lat: 41.98, lon: -87.90)
    private let lhr = Airport(code: "LHR", city: "London", lat: 51.47, lon: -0.46)

    private func distance(_ a: GeoPoint, _ b: GeoPoint) -> Double { FlightService.gcDistance(a.lat, a.lon, b.lat, b.lon) }

    private func p(_ lat: Double, _ lon: Double, _ seconds: Double, alt: Double? = 30_000) -> TimedPoint {
        TimedPoint(point: GeoPoint(lat: lat, lon: lon), time: t0.addingTimeInterval(seconds), altitudeFt: alt)
    }

    /// A straight eastbound track at 480 kt (8 nm a minute along the equator-ish latitude 40°N), one report a minute.
    private func cruise(_ count: Int, startLon: Double = -100, lat: Double = 40, alt: Double = 36_000) -> [TimedPoint] {
        let step = 8.0 / (60 * cos(lat * .pi / 180))
        return (0..<count).map { p(lat, startLon + Double($0) * step, Double($0) * 60, alt: alt) }
    }

    private func hasRepeats(_ line: [GeoPoint]) -> Bool {
        zip(line, line.dropFirst()).contains { distance($0, $1) < 0.01 }
    }

    private func flight(lat: Double, lon: Double, track: Double = 90, alt: Int = 36_000, route: RouteInfo? = nil) -> Flight {
        let json = """
        {"hex":"abc123","flight":"BAW97A","t":"B788","alt_baro":\(alt),"gs":460,"track":\(track),
         "lat":\(lat),"lon":\(lon),"dst":10,"dir":90,"baro_rate":0}
        """
        var f = Flight(adsb: try! JSONDecoder().decode(ADSBAircraft.self, from: Data(json.utf8)))!
        f.route = route
        return f
    }

    // MARK: Merging

    func testMergeOrdersByTimeAndTakesLivePositionsAfterTheHistory() {
        let history = [p(40, -100, 0), p(40, -99.9, 60), p(40, -99.8, 120)]
        // The live trail overlaps the history (dropped) and then continues; the snapshot placeholder is ignored.
        let live = [TimedPoint(point: GeoPoint(lat: 40, lon: -99.85), time: .distantPast),
                    p(40, -99.81, 90), p(40, -99.6, 240), p(40, -99.7, 180)]
        let merged = FlightPath.merged(history: history, live: live)
        XCTAssertEqual(merged.map(\.point.lon), [-100, -99.9, -99.8, -99.7, -99.6])
        XCTAssertEqual(merged.map(\.time), merged.map(\.time).sorted())
    }

    func testMergeDropsDuplicateReportsAndKeepsTheKnownAltitude() {
        let history = [p(40, -100, 0, alt: nil), p(40, -100, 0.5, alt: 1_000), p(40, -100.000_01, 30, alt: 2_000), p(40, -99.9, 60)]
        let merged = FlightPath.merged(history: history, live: [])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].altitudeFt, 1_000)
        XCTAssertFalse(hasRepeats(merged.map(\.point)))
    }

    // MARK: Outliers

    func testOutlierSpikeIsDropped() {
        var track = cruise(10)
        track[5].point.lat += 3   // 180 nm off in a minute
        let clean = FlightPath.removingOutliers(track)
        XCTAssertEqual(clean.count, 9)
        XCTAssertFalse(clean.contains { $0.point.lat > 41 })
    }

    func testBadFirstReportDoesNotSwallowTheTrack() {
        var track = cruise(10)
        track[0].point = GeoPoint(lat: 0, lon: 0)
        let clean = FlightPath.removingOutliers(track)
        XCTAssertEqual(clean.count, 9)
        XCTAssertEqual(clean.first?.point, track[1].point)
    }

    func testLongCoverageGapAtCruiseSpeedIsKept() {
        // An oceanic gap: 400 nm in an hour is 400 kt, which is fine.
        let a = p(50, -30, 0), b = TimedPoint(point: RouteGeometry.destination(from: a.point, bearing: 270, distanceNM: 400),
                                              time: t0.addingTimeInterval(3_600), altitudeFt: 38_000)
        XCTAssertEqual(FlightPath.removingOutliers([a, b]).count, 2)
    }

    // MARK: Smoothing and simplification

    func testSmoothingKeepsBothEndsAndStaysCloseToTheReports() {
        // A zig-zag of 1 nm legs (jittery turn data).
        let track = (0..<20).map { i in p(40 + (i % 2 == 0 ? 0 : 1.0 / 120), -100 + Double(i) / 60, Double(i) * 8) }
        let smooth = FlightPath.smoothed(track)
        XCTAssertEqual(smooth.first?.point, track.first?.point)
        XCTAssertEqual(smooth.last?.point, track.last?.point)
        XCTAssertGreaterThan(smooth.count, track.count)
        // Every smoothed point lies within a fraction of a nautical mile of the reported line.
        for s in smooth {
            let nearest = RouteGeometry.nearestSegment(track.map(\.point), to: s.point)!
            XCTAssertLessThan(nearest.distance, 0.3)
        }
    }

    func testSmoothingLeavesLongLegsAlone() {
        let track = [p(40, -100, 0), p(41, -99, 600), p(40, -98, 1_200)]   // 60-nm legs
        XCTAssertEqual(FlightPath.smoothed(track), track)
    }

    func testSimplifyDropsCollinearPointsAndKeepsEnds() {
        let track = cruise(200)
        let simple = FlightPath.simplified(track)
        XCTAssertLessThan(simple.count, 10)
        XCTAssertEqual(simple.first, track.first)
        XCTAssertEqual(simple.last, track.last)
    }

    // MARK: Ending at the aircraft

    func testLineEndsExactlyAtTheLivePosition() throws {
        let track = cruise(30)
        let live = TimedPoint(point: GeoPoint(lat: 40.01, lon: track.last!.point.lon + 0.05), time: t0.addingTimeInterval(30 * 60),
                              altitudeFt: 36_000)
        let overlay = FlightPathOverlay.make(track: FlightPath.bestTrack(history: track, live: []), live: live, origin: nil, ahead: [])
        XCTAssertEqual(try XCTUnwrap(overlay.flown.last?.points.last), live.point)
        XCTAssertEqual(try XCTUnwrap(overlay.flown.last?.runs.last?.points.last), live.point)
    }

    func testReportsNewerThanTheMarkerAreDropped() {
        let track = cruise(10)
        let live = TimedPoint(point: track[6].point, time: track[6].time, altitudeFt: 36_000)
        let ended = FlightPath.ending(track, at: live)
        XCTAssertEqual(ended.last?.point, live.point)
        XCTAssertEqual(ended.count, 7)
    }

    func testStubAheadOfADeadReckonedMarkerIsTrimmed() {
        // The marker is drawn a little behind the newest report (dead-reckoned from an older fetch).
        let track = cruise(10)
        let marker = TimedPoint(point: GeoPoint(lat: 40, lon: track[9].point.lon - 0.02), time: t0.addingTimeInterval(10_000), altitudeFt: nil)
        let ended = FlightPath.ending(track, at: marker, heading: 90)
        XCTAssertEqual(ended.last?.point, marker.point)
        XCTAssertTrue(ended.dropLast().allSatisfy { $0.point.lon < marker.point.lon })
        XCTAssertEqual(ended.last?.altitudeFt, 36_000, "the marker inherits the last known altitude")
    }

    func testLongGapToTheMarkerFollowsTheGreatCircle() {
        let track = [p(51.47, -0.46, 0), p(55, -20, 3_600)]
        let live = TimedPoint(point: GeoPoint(lat: 55, lon: -50), time: t0.addingTimeInterval(4 * 3_600), altitudeFt: 38_000)
        let ended = FlightPath.ending(track, at: live)
        XCTAssertEqual(ended.last?.point, live.point)
        XCTAssertTrue(zip(ended.dropFirst(), ended.dropFirst(2)).allSatisfy { distance($0.point, $1.point) <= FlightPath.maxStraightNM + 0.5 })
        // Great circle, not a rhumb line: it bulges north of 55°N between the two points.
        XCTAssertGreaterThan(ended.map(\.point.lat).max()!, 55.5)
    }

    // MARK: Origin link and route ahead

    func testLeadFromOriginWhenTheTrackStartsFarAway() throws {
        let track = cruise(10, startLon: -60, lat: 50)
        let overlay = FlightPathOverlay.make(track: track, live: nil, origin: lhr.geoPoint, ahead: [])
        let lead = try XCTUnwrap(overlay.lead.first)
        XCTAssertEqual(distance(try XCTUnwrap(lead.first), lhr.geoPoint), 0, accuracy: 0.01)
        XCTAssertEqual(distance(try XCTUnwrap(lead.last), track[0].point), 0, accuracy: 0.01)
    }

    func testNoLeadWhenTheTrackStartsAtTheOrigin() {
        let track = [p(ord.lat, ord.lon, 0, alt: 0)] + cruise(10, startLon: -87.8, lat: 42)
        let overlay = FlightPathOverlay.make(track: track, live: nil, origin: ord.geoPoint, ahead: [])
        XCTAssertTrue(overlay.lead.isEmpty)
    }

    func testBeforeTakeoffOnlyTheLeadAndRouteAhead() throws {
        // No track yet: the origin is linked to the aircraft, and the route continues from it.
        let live = TimedPoint(point: GeoPoint(lat: 45, lon: -80), time: t0, altitudeFt: 35_000)
        let ahead = FlightPath.greatCircle(from: live.point, to: lhr.geoPoint)
        let overlay = FlightPathOverlay.make(track: [], live: live, origin: ord.geoPoint, ahead: ahead)
        XCTAssertTrue(overlay.flown.isEmpty)
        XCTAssertEqual(try XCTUnwrap(overlay.lead.first?.last), live.point)
        XCTAssertEqual(try XCTUnwrap(overlay.ahead.first?.first), live.point)
    }

    func testRouteAheadIsAGreatCircleFromTheAircraft() throws {
        let f = flight(lat: 50, lon: -40, route: RouteInfo(airline: nil, flightNo: nil, from: ord, to: lhr))
        let ahead = FlightPath.ahead(from: f.geoPoint, flight: f, plan: nil)
        XCTAssertEqual(ahead.first, f.geoPoint)
        XCTAssertEqual(distance(try XCTUnwrap(ahead.last), lhr.geoPoint), 0, accuracy: 0.01)
        XCTAssertFalse(hasRepeats(ahead))
        XCTAssertTrue(zip(ahead, ahead.dropFirst()).allSatisfy { distance($0, $1) <= FlightPath.maxStraightNM + 0.5 })
    }

    func testRouteAheadFollowsAcarsFixesAsOneLine() throws {
        let f = flight(lat: 50, lon: -40, route: RouteInfo(airline: nil, flightNo: nil, from: ord, to: lhr))
        let fix = RouteWaypoint(name: "MALOT", point: GeoPoint(lat: 53, lon: -15), isCoordinate: false)
        let plan = AcarsRoutePlan(path: [], remaining: [f.geoPoint, fix.point!, lhr.geoPoint], ahead: [fix], remainingNM: 0)
        let ahead = FlightPath.ahead(from: f.geoPoint, flight: f, plan: plan)
        XCTAssertEqual(ahead.first, f.geoPoint)
        XCTAssertTrue(ahead.contains { distance($0, fix.point!) < 0.01 })
        XCTAssertEqual(distance(try XCTUnwrap(ahead.last), lhr.geoPoint), 0, accuracy: 0.01)
        XCTAssertFalse(hasRepeats(ahead))
    }

    func testAcarsFixesAreIgnoredInTheTerminalAreaAndWhenBehind() {
        let fixBeyond = RouteWaypoint(name: "DPA", point: GeoPoint(lat: 41.89, lon: -88.25), isCoordinate: false)
        let plan = AcarsRoutePlan(path: [], remaining: [], ahead: [fixBeyond], remainingNM: 0)
        // On final, 10 nm east of ORD: go direct.
        XCTAssertTrue(FlightPath.aheadFixes(from: GeoPoint(lat: 41.97, lon: -87.67), plan: plan, destination: ord.geoPoint).isEmpty)
        // 120 nm out, a fix farther from ORD than the aircraft would mean flying away again.
        let behind = RouteWaypoint(name: "SNTOE", point: GeoPoint(lat: 41.5, lon: -84.5), isCoordinate: false)
        let ahead = RouteWaypoint(name: "WYNDE", point: GeoPoint(lat: 41.9, lon: -86.5), isCoordinate: false)
        let plan2 = AcarsRoutePlan(path: [], remaining: [], ahead: [behind, ahead], remainingNM: 0)
        let kept = FlightPath.aheadFixes(from: GeoPoint(lat: 41.8, lon: -85.2), plan: plan2, destination: ord.geoPoint)
        XCTAssertEqual(kept.map(\.name), ["WYNDE"])
    }

    func testDiversionIgnoresTheAcarsRoute() throws {
        let mke = Airport(code: "MKE", city: "Milwaukee", lat: 42.95, lon: -87.90)
        var f = flight(lat: 42, lon: -86, route: RouteInfo(airline: nil, flightNo: nil, from: lhr, to: ord))
        f.pathSituation = .diverting(to: mke, scheduled: ord)
        let fix = RouteWaypoint(name: "X", point: GeoPoint(lat: 41.5, lon: -87), isCoordinate: false)
        let plan = AcarsRoutePlan(path: [], remaining: [], ahead: [fix], remainingNM: 0)
        let ahead = FlightPath.ahead(from: f.geoPoint, flight: f, plan: plan)
        XCTAssertEqual(distance(try XCTUnwrap(ahead.last), mke.geoPoint), 0, accuracy: 0.01)
        XCTAssertFalse(ahead.contains { distance($0, fix.point!) < 1 })
    }

    // MARK: Antimeridian

    func testFlownTrackSplitsAtTheAntimeridianWithAltitudes() throws {
        let track = [p(50, 178, 0, alt: 34_000), p(50, 179.5, 60, alt: 35_000), p(50, -179.5, 120, alt: 36_000), p(50, -178, 180, alt: 37_000)]
        let overlay = FlightPathOverlay.make(track: track, live: nil, origin: nil, ahead: [])
        XCTAssertEqual(overlay.flown.count, 2)
        XCTAssertEqual(try XCTUnwrap(overlay.flown[0].points.last?.lon), 180)
        XCTAssertEqual(try XCTUnwrap(overlay.flown[1].points.first?.lon), -180)
        XCTAssertTrue(overlay.flown.allSatisfy { line in zip(line.points, line.points.dropFirst()).allSatisfy { abs($0.lon - $1.lon) < 180 } })
        let pieces = FlightPathOverlay.splitAtAntimeridian(track)
        XCTAssertEqual(try XCTUnwrap(pieces[0].last?.altitudeFt), 35_500, accuracy: 1)
    }

    func testBestTrackAcrossTheAntimeridianStaysContinuous() {
        // Smoothing and simplification work on unwrapped longitudes, so nothing jumps across the map.
        let step = 8.0 / (60 * cos(50 * .pi / 180))
        let track = (0..<60).map { p(50, PathWrap.wrap(175 + Double($0) * step), Double($0) * 60) }
        let best = FlightPath.bestTrack(history: track, live: [])
        XCTAssertTrue(best.allSatisfy { (-180...180).contains($0.point.lon) })
        let overlay = FlightPathOverlay.make(track: best, live: nil, origin: nil, ahead: [])
        XCTAssertEqual(overlay.flown.count, 2)
        for line in overlay.flown { XCTAssertFalse(hasRepeats(line.points)) }
    }

    func testRouteAheadAcrossThePacificIsSplit() {
        let nrt = GeoPoint(lat: 35.76, lon: 140.39), sfo = GeoPoint(lat: 37.62, lon: -122.38)
        let overlay = FlightPathOverlay.make(track: [], live: nil, origin: nil, ahead: FlightPath.greatCircle(from: nrt, to: sfo))
        XCTAssertEqual(overlay.ahead.count, 2)
    }

    // MARK: Vertex caps

    func testVertexCaps() {
        // 12 hours of 5-second reports with a gentle weave, far more than the map should draw.
        let n = 12 * 720
        let track = (0..<n).map { i in
            p(40 + 0.02 * sin(Double(i) / 30), -120 + Double(i) * 0.004, Double(i) * 5, alt: Double(i % 400) * 100)
        }
        let best = FlightPath.bestTrack(history: track, live: [])
        XCTAssertLessThanOrEqual(best.count, FlightPath.trackVertexCap)
        XCTAssertEqual(best.first?.point, track.first?.point)
        XCTAssertEqual(best.last?.point, track.last?.point)
        let overlay = FlightPathOverlay.make(track: best, live: nil, origin: nil, ahead: [])
        XCTAssertLessThanOrEqual(overlay.flown.flatMap(\.runs).count, FlightPathOverlay.runCap)
        XCTAssertLessThanOrEqual(FlightPath.greatCircle(from: GeoPoint(lat: 0, lon: 0), to: GeoPoint(lat: 0, lon: 179)).count,
                                 FlightPath.routeVertexCap)
        XCTAssertEqual(FlightPath.capped(Array(0..<10_000), max: 100).count, 100)
        XCTAssertEqual(FlightPath.capped(Array(0..<10_000), max: 100).last, 9_999)
    }

    // MARK: Altitude colouring

    func testRunsJoinWithoutGapsAndFollowTheClimb() throws {
        let climb = (0..<40).map { i in p(42 + Double(i) * 0.05, -88, Double(i) * 30, alt: Double(i) * 1_000) }
        let runs = FlightPathOverlay.runs(for: climb)
        XCTAssertGreaterThan(runs.count, 10)
        for (a, b) in zip(runs, runs.dropFirst()) { XCTAssertEqual(a.points.last, b.points.first) }
        XCTAssertEqual(runs.first?.points.first, climb.first?.point)
        XCTAssertEqual(runs.last?.points.last, climb.last?.point)
        XCTAssertLessThan(try XCTUnwrap(runs.first?.altitudeFt), try XCTUnwrap(runs.last?.altitudeFt))
    }

    func testCruiseJitterAcrossABandEdgeStaysOneRun() {
        let cruise = (0..<50).map { i in p(40, -100 + Double(i) * 0.1, Double(i) * 60, alt: i % 2 == 0 ? 35_475 : 35_525) }
        XCTAssertEqual(FlightPathOverlay.runs(for: cruise).count, 1)
    }

    func testMissingAltitudesAreFilled() {
        let pts = [p(40, -100, 0, alt: nil), p(40, -99, 60, alt: 10_000), p(40, -98, 120, alt: nil), p(40, -97, 180, alt: 20_000),
                   TimedPoint(point: GeoPoint(lat: 40, lon: -96), time: t0.addingTimeInterval(240), altitudeFt: nil, onGround: true)]
        let filled = FlightPathOverlay.filledAltitudes(pts, fallback: nil)
        XCTAssertEqual(filled.map(\.altitudeFt), [10_000, 10_000, 15_000, 20_000, 0])
        XCTAssertEqual(FlightPathOverlay.filledAltitudes([p(40, -100, 0, alt: nil)], fallback: 5_000).first?.altitudeFt, 5_000)
    }

    func testAltitudeRampEnds() {
        XCTAssertEqual(AltitudeRamp.color(feet: -500), AltitudeRamp.stops.first?.rgb)
        XCTAssertEqual(AltitudeRamp.color(feet: 60_000), AltitudeRamp.stops.last?.rgb)
        XCTAssertEqual(AltitudeRamp.color(feet: .nan), AltitudeRamp.stops.first?.rgb)
        XCTAssertNotEqual(AltitudeRamp.color(feet: 5_000), AltitudeRamp.color(feet: 35_000))
    }

    // MARK: Map rules

    func testNoRepeatedVerticesAnywhere() {
        let track = cruise(30) + cruise(5).map { var q = $0; q.time += 30 * 60; q.point = cruise(30).last!.point; return q }
        let live = TimedPoint(point: track.last!.point, time: t0.addingTimeInterval(3_600), altitudeFt: 36_000)
        let overlay = FlightPathOverlay.make(track: FlightPath.bestTrack(history: track, live: []), live: live,
                                             origin: ord.geoPoint, ahead: FlightPath.greatCircle(from: live.point, to: lhr.geoPoint))
        let lines = overlay.flown.map(\.points) + overlay.flown.flatMap(\.runs).map(\.points) + overlay.lead + overlay.ahead
        XCTAssertFalse(lines.isEmpty)
        for line in lines {
            XCTAssertGreaterThan(line.count, 1)
            XCTAssertFalse(hasRepeats(line))
        }
    }
}

/// Longitude wrapping for building test tracks.
private enum PathWrap {
    static func wrap(_ lon: Double) -> Double { FlightPath.wrap(lon) }
}
