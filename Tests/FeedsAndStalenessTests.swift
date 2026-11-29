import XCTest

/// Rate-limited feeds, position times and staleness, the widget's dead-reckoning cap, the true
/// aircraft count, flight identifiers, friendly model names, adsbdb back-off and the cache memo.
final class FeedsAndStalenessTests: XCTestCase {

    private func flight(_ hex: String = "abc123", callsign: String = "UAL2723", reg: String? = "N37522", type: String = "B738",
                        alt: Int = 10_000, vr: Double = 0, gs: Double = 300, track: Double? = 0, dist: Double = 5,
                        lat: Double = 40, lon: Double = -88, seenPos: Double? = nil, now: TimeInterval? = nil) -> Flight {
        var fields = [#""hex":"\#(hex)""#, #""flight":"\#(callsign)""#, #""t":"\#(type)""#, #""alt_baro":\#(alt)"#,
                      #""gs":\#(gs)"#, #""lat":\#(lat)"#, #""lon":\#(lon)"#, #""dst":\#(dist)"#, #""dir":0"#, #""baro_rate":\#(vr)"#]
        if let reg { fields.append(#""r":"\#(reg)""#) }
        if let track { fields.append(#""track":\#(track)"#) }
        if let seenPos { fields.append(#""seen_pos":\#(seenPos)"#) }
        let a = try! JSONDecoder().decode(ADSBAircraft.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
        return Flight(adsb: a, now: now)!
    }

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("fd-\(name)-\(UUID().uuidString).json")
    }

    // MARK: P0-3 resting feeds

    /// Records which URLs were requested.
    private final class Requests: @unchecked Sendable {
        var urls: [URL] = []
        var paused: [(ApiService, TimeInterval)] = []
    }

    private func response(_ url: URL, _ code: Int, headers: [String: String] = [:]) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
    }

    func testPausedFeedIsNeverRequested() async throws {
        let log = Requests()
        let (_, feed) = try await LiveFeed.fetchWithSource({ $0.pointURL(lat: 41.9, lon: -87.9, radiusNM: 25) },
                                                          health: FeedHealth(),
                                                          pausedUntil: { $0 == .adsbFi ? Date() + 600 : nil },
                                                          pause: { log.paused.append(($0, $1)) },
                                                          load: { url in log.urls.append(url); return (Data("{}".utf8), self.response(url, 200)) })
        XCTAssertEqual(feed, .adsbLol)
        XCTAssertEqual(log.urls.count, 1)
        XCTAssertEqual(log.urls.first?.host, "api.adsb.lol", "adsb.fi is resting, so it isn't asked at all")
    }

    func testEveryFeedRestingThrowsWithoutARequest() async {
        let log = Requests()
        let soon = Date() + 300, later = Date() + 900
        do {
            _ = try await LiveFeed.fetchWithSource({ $0.pointURL(lat: 41.9, lon: -87.9, radiusNM: 25) },
                                                   health: FeedHealth(),
                                                   pausedUntil: { $0 == .adsbFi ? later : soon },
                                                   pause: { _, _ in },
                                                   load: { url in log.urls.append(url); return (Data(), self.response(url, 200)) })
            XCTFail("expected resting")
        } catch {
            XCTAssertEqual(error as? FeedError, .resting(until: soon), "resting until the first feed is back")
        }
        XCTAssertTrue(log.urls.isEmpty)
    }

    func testRateLimitPausesTheFeedForEveryProcess() async throws {
        let log = Requests()
        let (_, feed) = try await LiveFeed.fetchWithSource({ $0.pointURL(lat: 41.9, lon: -87.9, radiusNM: 25) },
                                                          health: FeedHealth(),
                                                          pausedUntil: { _ in nil },
                                                          pause: { log.paused.append(($0, $1)) },
                                                          load: { url in
            log.urls.append(url)
            return url.host == "opendata.adsb.fi" ? (Data(), self.response(url, 429, headers: ["Retry-After": "120"]))
                                                  : (Data("{}".utf8), self.response(url, 200))
        })
        XCTAssertEqual(feed, .adsbLol)
        XCTAssertEqual(log.paused.first?.0, .adsbFi)
        XCTAssertEqual(log.paused.first?.1, 120, "the feed's Retry-After is respected")
    }

    func testRestingStatusText() {
        let until = Date() + 600
        let status = FeedError.status(for: FeedError.resting(until: until))
        XCTAssertTrue(status.hasPrefix("Feeds resting until \(until.formatted(date: .omitted, time: .shortened))"))
        XCTAssertEqual(PanelNotice(status: status).symbol, "hourglass")
    }

    // MARK: P0-4 position time and staleness

    func testDecodesPositionTimeFromFeeds() throws {
        // adsb.lol: `now` in milliseconds.
        let lol = #"{"now":1795790162000,"ac":[{"hex":"a1b2c3","alt_baro":5000,"lat":41,"lon":-88,"dst":3,"seen_pos":2.5}]}"#
        let received = Date(timeIntervalSince1970: 1_795_790_163)
        let f1 = try XCTUnwrap(JSONDecoder().decode(ADSBResponse.self, from: Data(lol.utf8)).flights(received: received).first)
        XCTAssertEqual(try XCTUnwrap(f1.positionTime), 1_795_790_159.5, accuracy: 0.01)
        // adsb.fi: seconds.
        let fi = #"{"now":1795790162.0,"aircraft":[{"hex":"a1b2c3","alt_baro":5000,"lat":41,"lon":-88,"dst":3,"seen_pos":10}]}"#
        let f2 = try XCTUnwrap(JSONDecoder().decode(ADSBResponse.self, from: Data(fi.utf8)).flights(received: received).first)
        XCTAssertEqual(try XCTUnwrap(f2.positionTime), 1_795_790_152, accuracy: 0.01)
        // No `now`: the time it was received.
        let bare = #"{"ac":[{"hex":"a1b2c3","alt_baro":5000,"lat":41,"lon":-88,"dst":3}]}"#
        let f3 = try XCTUnwrap(JSONDecoder().decode(ADSBResponse.self, from: Data(bare.utf8)).flights(received: received).first)
        XCTAssertEqual(f3.positionTime, received.timeIntervalSince1970)
    }

    func testServerPositionTimeIsKept() throws {
        let json = #"""
        {"source":"poller","flights":[{"id":"a1b2c3","callsign":"DAL1","reg":"N1","typeCode":"A321","altitude":9000,
          "verticalRate":0,"speed":300,"track":90,"lat":41,"lon":-88,"distance":4,"bearing":10,"positionTime":1800000000.5}]}
        """#
        let f = try XCTUnwrap(JSONDecoder().decode(ServerNearbyResponse.self, from: Data(json.utf8)).flights.first)
        XCTAssertEqual(f.positionTime, 1_800_000_000.5)
        XCTAssertEqual(f.positionDate, Date(timeIntervalSince1970: 1_800_000_000.5))
    }

    func testCachedFlightsWithoutPositionTimeStillDecode() throws {
        var f = flight()
        let old = try JSONEncoder().encode(f)
        XCTAssertNil(try JSONDecoder().decode(Flight.self, from: old).positionTime, "entries from older versions")
        f.positionTime = 1_800_000_000
        let new = try JSONDecoder().decode(Flight.self, from: JSONEncoder().encode(f))
        XCTAssertEqual(new.positionTime, 1_800_000_000)
    }

    func testPanelStaleness() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var m = PanelModel(flights: [flight()], radiusNM: 25, updated: t0)
        XCTAssertEqual(m.dataAge(at: t0 + 30), 30)
        XCTAssertFalse(m.isStale(at: t0 + 30))
        XCTAssertNil(m.staleNote(at: t0 + 30))
        XCTAssertTrue(m.isStale(at: t0 + 200))
        XCTAssertEqual(m.staleNote(at: t0 + 200), "Updated 3 min ago")
        m.asOf = t0 + 600
        XCTAssertEqual(m.staleNote(), "Updated 10 min ago", "a widget frame uses its own date")
        m.asOf = nil
        m.restingUntil = t0 + 900
        XCTAssertTrue(m.isStale(at: t0 + 10), "the last list while the feeds rest is marked")
        XCTAssertEqual(m.staleNote(at: t0 + 10), "Feeds resting until \((t0 + 900).formatted(date: .omitted, time: .shortened))")
        XCTAssertFalse(PanelModel(radiusNM: 25, updated: t0).isStale(at: t0 + 999), "nothing shown, nothing stale")
    }

    func testFallbackKeepsItsRealTimestamp() {
        let url = tempURL("fallback")
        defer { try? FileManager.default.removeItem(at: url) }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        NearbyCache.write([flight()], key: "K", at: url, now: t0)
        let stale = NearbyCache.read(key: "K", maxAge: NearbyCache.fallbackAge, at: url, now: t0 + 400)
        XCTAssertEqual(stale?.time, t0)
    }

    // MARK: P0-5 dead-reckoning cap

    func testProjectionIsCappedAndStartsFromThePositionTime() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let f = flight(gs: 360, track: 0, seenPos: 30, now: t0.timeIntervalSince1970)
        // Measured 30 s before t0: at t0 it's already 30 s along.
        XCTAssertEqual(f.projected(to: t0, fallback: nil, observerLat: 40, observerLon: -88),
                       f.projected(by: 30, observerLat: 40, observerLon: -88))
        // Never more than the cap, however long the timeline runs.
        XCTAssertEqual(f.projected(to: t0 + 600, fallback: nil, observerLat: 40, observerLon: -88),
                       f.projected(by: Flight.maxProjection, observerLat: 40, observerLon: -88))
    }

    func testProjectedAltitudeIsRoundedAndClimbLimited() {
        let f = flight(alt: 4_281, vr: 1_234)
        let p = f.projected(by: 90, observerLat: 40, observerLon: -88)
        XCTAssertEqual(p.altitude % 100, 0)
        XCTAssertEqual(p.altitude, 5_200, "4,281 + 1,234 × 45/60 ≈ 5,206 → 5,200")
        XCTAssertEqual(flight(alt: 44_800, vr: 3_000).projected(by: 60, observerLat: 40, observerLon: -88).altitude,
                       Flight.maxProjectedAltitude)
        XCTAssertEqual(flight(alt: 4_281, vr: 0).projected(by: 60, observerLat: 40, observerLon: -88).altitude, 4_281,
                       "level flight keeps its reported altitude")
    }

    func testWidgetFramesDropLandedAndDepartedAircraftAndDimAfterTheCap() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let now = t0.timeIntervalSince1970
        let cruising = flight("aaaaaa", alt: 30_000, gs: 450, track: 90, dist: 4, lat: 40, lon: -88.05, now: now)
        let landing = flight("bbbbbb", alt: 300, vr: -900, gs: 140, track: 0, dist: 2, lat: 40.02, lon: -88, now: now)
        let leaving = flight("cccccc", alt: 20_000, gs: 500, track: 0, dist: 24.5, lat: 40.40, lon: -88, now: now)
        var model = PanelModel(flights: [landing, cruising, leaving], radiusNM: 25, updated: t0)
        model.total = 40

        let start = BoardTimeline.frame(model, at: t0, observerLat: 40, observerLon: -88)
        XCTAssertEqual(start.flights.map(\.id), ["bbbbbb", "aaaaaa", "cccccc"])
        XCTAssertFalse(start.isStale())

        let later = BoardTimeline.frame(model, at: t0 + 60, observerLat: 40, observerLon: -88)
        XCTAssertEqual(later.flights.map(\.id), ["aaaaaa"], "landed (0 ft) and out of range dropped")
        XCTAssertEqual(later.total, 38)
        XCTAssertEqual(later.featured?.id, "aaaaaa", "nearest featured")

        let stale = BoardTimeline.frame(model, at: t0 + 300, observerLat: 40, observerLon: -88)
        XCTAssertTrue(stale.isStale())
        XCTAssertEqual(stale.staleNote(), "Updated 5 min ago")
        let atCap = BoardTimeline.frame(model, at: t0 + Flight.maxProjection, observerLat: 40, observerLon: -88)
        XCTAssertEqual(stale.flights.first?.lon, atCap.flights.first?.lon, "positions stop at the cap")
    }

    func testFrameDates() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = BoardTimeline.frameDates(now: t0, dataTime: t0)
        XCTAssertEqual(dates.first, t0)
        XCTAssertEqual(dates.filter { $0 <= t0 + Flight.maxProjection }.count, 7, "every 15 s up to the cap")
        XCTAssertTrue(dates.contains(t0 + Flight.maxProjection + 1), "a dimmed frame just past the cap")
        XCTAssertTrue(dates.contains(t0 + 120) && dates.contains(t0 + 900))
        XCTAssertEqual(dates, dates.sorted())
        // Data that's already old: no moving frames.
        let old = BoardTimeline.frameDates(now: t0, dataTime: t0 - 300)
        XCTAssertEqual(old.first, t0)
        XCTAssertEqual(old.dropFirst().first, t0 + 60, "next minute of age (6 min)")
        XCTAssertEqual(BoardTimeline.reloadDate(now: t0, dataTime: t0), t0 + Flight.maxProjection)
    }

    // MARK: P0-6 total count

    func testCountIsEveryAircraftInRange() {
        var m = PanelModel(flights: (0..<12).map { flight(String(format: "a%05x", $0)) }, radiusNM: 100)
        XCTAssertEqual(m.count, 12, "no total known: what's listed")
        m.total = 111
        XCTAssertEqual(m.count, 111)
    }

    // MARK: P1-4 identifiers, P2-4 registration

    func testCallsignIsThePrimaryIdentifier() {
        var f = flight(callsign: "UAL2723")
        f.route = RouteInfo(airline: "United Airlines", flightNo: "UA2723", airlineCode: "UA",
                            from: Airport(code: "ORD", city: "", lat: 0, lon: 0), to: Airport(code: "DEN", city: "", lat: 0, lon: 0))
        XCTAssertEqual(f.displayNumber, "UAL2723")
        XCTAssertEqual(f.secondaryNumber, "UA2723")
        f.route?.flightNo = "UA 27/23"
        XCTAssertNil(f.secondaryNumber, "a malformed flight number isn't shown")
    }

    func testBareNumericCallsignFallsBackToRegistration() {
        XCTAssertEqual(flight(callsign: "3559", reg: "N3559A").displayNumber, "N3559A")
        XCTAssertEqual(flight(callsign: "3559", reg: nil).displayNumber, "3559")
        XCTAssertEqual(flight(callsign: "", reg: nil).displayNumber, "ABC123", "the hex as a last resort")
        XCTAssertEqual(flight(callsign: "N772XY", reg: "N772XY").displayNumber, "N772XY")
    }

    func testFlightNumberValidation() {
        for ok in ["UA2723", "B6488", "F91311", "9E5012", "AA1", "BA97A"] { XCTAssertEqual(RouteInfo.validFlightNumber(ok), ok) }
        for bad in ["", "12345", "UAL2723", "UA", "UA12345", "U-123", "UA 12"] { XCTAssertNil(RouteInfo.validFlightNumber(bad), bad) }
    }

    func testHexIsNeverARegistration() {
        let noReg = flight(reg: nil)
        XCTAssertEqual(noReg.reg, "")
        XCTAssertNil(noReg.registration)
        XCTAssertNil(flight(reg: "ABC123").registration, "a feed echoing the hex")
        XCTAssertEqual(flight(reg: "N37522").registration, "N37522")
    }

    // MARK: P1-5 friendly model names

    func testFriendlyModelNames() {
        XCTAssertEqual(AircraftNames.friendly("A21N"), "Airbus A321neo")
        XCTAssertEqual(AircraftNames.friendly("B748"), "Boeing 747-8")
        XCTAssertEqual(AircraftNames.friendly("b38m"), "Boeing 737 MAX 8")
        XCTAssertNil(AircraftNames.friendly("ZZZZ"))

        var f = flight(type: "A21N")
        f.aircraft = AircraftInfo(model: "Airbus A321 231SL", owner: nil)
        XCTAssertEqual(f.modelName, "Airbus A321neo")
        XCTAssertEqual(f.modelVariant, "Airbus A321 231SL", "the exact variant stays available")

        var unknown = flight(type: "ZZZZ")
        XCTAssertEqual(unknown.modelName, "ZZZZ")
        unknown.aircraft = AircraftInfo(model: "Homebuilt Special", owner: nil)
        XCTAssertEqual(unknown.modelName, "Homebuilt Special")
        XCTAssertNil(unknown.modelVariant)
    }

    func testRouteColumnFallsBackToOperatorOrType() {
        var f = flight(callsign: "SWA2210", type: "B38M")
        XCTAssertEqual(BoardFormat.routeColumn(f), "SWA", "airline code before any lookup")
        f.aircraft = AircraftInfo(model: nil, owner: "Southwest Airlines")
        XCTAssertEqual(BoardFormat.routeColumn(f), "Southwest")
        XCTAssertEqual(BoardFormat.routeColumn(flight(callsign: "N172SP", type: "C172")), "GA", "not the type twice")
        f.aircraft = AircraftInfo(model: nil, owner: "Air Canada")
        XCTAssertEqual(BoardFormat.routeColumn(f), "Air Canada")
    }

    // MARK: P2-10 featured flight

    func testRotationIsOffByDefaultAndOldSettingIgnored() throws {
        XCTAssertFalse(AppSettings().rotate)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"rotate":true}"#.utf8))
        XCTAssertFalse(old.rotate, "the old always-saved default doesn't keep rotation on")
        var on = AppSettings()
        on.rotate = true
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(on)).rotate)
    }

    // MARK: P1-14 adsbdb coalescing and back-off

    private actor Counter {
        var n = 0
        func bump() { n += 1 }
    }

    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    func testConcurrentLookupsForOneCallsignShareOneRequest() async {
        let calls = Counter()
        let url = tempURL("lookup")
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = LookupCache(url: url, fetchRoute: { _ in
            await calls.bump()
            try? await Task.sleep(nanoseconds: 100_000_000)
            return (nil, true)
        })
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<6 { g.addTask { _ = await cache.route("DAL1342") } }
        }
        let n = await calls.n
        XCTAssertEqual(n, 1)
        _ = await cache.route("DAL1342")
        let after = await calls.n
        XCTAssertEqual(after, 1, "a definitive answer is cached")
    }

    func testFailedLookupsBackOff() async {
        let calls = Counter()
        let clock = Clock()
        let url = tempURL("backoff")
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = LookupCache(url: url, fetchRoute: { _ in await calls.bump(); return (nil, false) },
                                fetchAircraft: { _ in await calls.bump(); return (nil, false) },
                                now: { clock.now })
        _ = await cache.route("DAL1")
        _ = await cache.route("DAL2")
        _ = await cache.aircraft("a1b2c3")
        var n = await calls.n
        XCTAssertEqual(n, 1, "after a failure, nothing is asked during the back-off")
        clock.now += LookupCache.baseBackoff + 1
        _ = await cache.route("DAL2")
        n = await calls.n
        XCTAssertEqual(n, 2)
        // The second failure doubles the wait.
        clock.now += LookupCache.baseBackoff + 1
        _ = await cache.route("DAL3")
        n = await calls.n
        XCTAssertEqual(n, 2)
        clock.now += LookupCache.baseBackoff
        _ = await cache.route("DAL3")
        n = await calls.n
        XCTAssertEqual(n, 3)
    }

    // MARK: P2-20 NearbyCache memo

    func testNearbyCacheDecodesOnlyWhenTheFileChanges() {
        let url = tempURL("memo")
        defer { try? FileManager.default.removeItem(at: url) }
        let t0 = Date()
        NearbyCache.write([flight()], key: "A", at: url, now: t0)
        let before = NearbyCache.decodeCount
        for _ in 0..<5 { XCTAssertNotNil(NearbyCache.read(key: "A", maxAge: 20, at: url, now: t0 + 1)) }
        XCTAssertEqual(NearbyCache.decodeCount - before, 1, "decoded once, then served from memory")
        NearbyCache.write([flight(), flight("def456")], key: "B", at: url, now: t0 + 2)
        XCTAssertEqual(NearbyCache.read(key: "B", maxAge: 20, at: url, now: t0 + 3)?.flights.count, 2, "a write is seen")
        XCTAssertEqual(NearbyCache.decodeCount - before, 2)
    }
}
