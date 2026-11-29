import XCTest

/// What differs between the GitHub and App Store builds (feed order, logo sources), the adsb.lol
/// pacing that keeps a store user inside its daily allowance, and the neutral plane-alert-db
/// category names. The flavor is passed in, so both builds are tested from one test run.
final class AppStoreFlavorTests: XCTestCase {

    // MARK: Live feed order

    func testGitHubBuildKeepsAdsbFiFirst() {
        XCTAssertEqual(LiveFeed.order(flavor: .github, adsbFiOptIn: false), [.adsbFi, .adsbLol])
        XCTAssertEqual(LiveFeed.order(flavor: .github, adsbFiOptIn: true), [.adsbFi, .adsbLol], "no switch in the GitHub build")
        XCTAssertFalse(FeedSettings.offersAdsbFiToggle(flavor: .github))
    }

    func testAppStoreBuildUsesAdsbLolUnlessAdsbFiIsOptedIn() {
        XCTAssertEqual(LiveFeed.order(flavor: .appStore, adsbFiOptIn: false), [.adsbLol])
        XCTAssertEqual(LiveFeed.order(flavor: .appStore, adsbFiOptIn: true), [.adsbFi, .adsbLol])
        XCTAssertTrue(FeedSettings.offersAdsbFiToggle(flavor: .appStore))
    }

    func testTestsRunTheGitHubFlavor() {
        XCTAssertEqual(BuildFlavor.current, .github, "Debug builds (and so the tests) are the GitHub flavor")
    }

    private final class Requests: @unchecked Sendable { var urls: [URL] = [] }

    private func ok(_ url: URL) -> (Data, URLResponse) {
        (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func testStoreOrderNeverAsksAdsbFi() async throws {
        let log = Requests()
        let (_, feed) = try await LiveFeed.fetchWithSource({ $0.pointURL(lat: 41.9, lon: -87.9, radiusNM: 25) },
                                                          feeds: LiveFeed.order(flavor: .appStore, adsbFiOptIn: false),
                                                          health: FeedHealth(), pausedUntil: { _ in nil }, pause: { _, _ in },
                                                          load: { url in log.urls.append(url); return self.ok(url) })
        XCTAssertEqual(feed, .adsbLol)
        XCTAssertEqual(log.urls.map(\.host), ["api.adsb.lol"])
    }

    func testStoreOrderRestsInsteadOfFallingBackToAdsbFi() async {
        let log = Requests()
        let until = Date() + 900
        do {
            _ = try await LiveFeed.fetchWithSource({ $0.pointURL(lat: 41.9, lon: -87.9, radiusNM: 25) },
                                                   feeds: [.adsbLol], health: FeedHealth(),
                                                   pausedUntil: { $0 == .adsbLol ? until : nil }, pause: { _, _ in },
                                                   load: { url in log.urls.append(url); return self.ok(url) })
            XCTFail("expected resting")
        } catch {
            XCTAssertEqual(error as? FeedError, .resting(until: until))
        }
        XCTAssertTrue(log.urls.isEmpty, "adsb.fi isn't used without the user's opt-in, even when adsb.lol rests")
    }

    func testOptedInStoreOrderPrefersAdsbFi() async throws {
        let log = Requests()
        let (_, feed) = try await LiveFeed.fetchWithSource({ $0.pointURL(lat: 41.9, lon: -87.9, radiusNM: 25) },
                                                          feeds: LiveFeed.order(flavor: .appStore, adsbFiOptIn: true),
                                                          health: FeedHealth(), pausedUntil: { _ in nil }, pause: { _, _ in },
                                                          load: { url in log.urls.append(url); return self.ok(url) })
        XCTAssertEqual(feed, .adsbFi)
        XCTAssertEqual(log.urls.map(\.host), ["opendata.adsb.fi"])
    }

    func testFeedHealthOrdersOnlyTheGivenFeeds() async {
        let health = FeedHealth()
        let order = await health.order([.adsbLol])
        XCTAssertEqual(order, [.adsbLol])
        await health.failed(.adsbFi, for: 60)
        let github = await health.order([.adsbFi, .adsbLol])
        XCTAssertEqual(github, [.adsbLol, .adsbFi], "a failed feed is tried last")
    }

    func testLeadingFeedSkipsRestingFeeds() {
        XCTAssertEqual(LiveFeed.leading(feeds: [.adsbFi, .adsbLol], pausedUntil: { _ in nil }), .adsbFi)
        XCTAssertEqual(LiveFeed.leading(feeds: [.adsbFi, .adsbLol], pausedUntil: { $0 == .adsbFi ? Date() + 60 : nil }), .adsbLol)
        XCTAssertNil(LiveFeed.leading(feeds: [.adsbLol], pausedUntil: { _ in Date() + 60 }))
    }

    func testCadenceRestsWhenEveryEnabledFeedIsPaused() {
        // The store build without adsb.fi: adsb.lol alone being paused means every feed is.
        XCTAssertEqual(RefreshCadence.interval(source: .feed(.adsbLol), counts: [:], paused: [.adsbLol], feeds: [.adsbLol]),
                       RefreshCadence.resting)
        XCTAssertEqual(RefreshCadence.interval(source: nil, counts: [:], paused: [.adsbLol], feeds: [.adsbFi, .adsbLol]),
                       RefreshCadence.live, "adsb.fi still answers in the GitHub build")
    }

    // MARK: Logo sources

    private let united = AirlineLogos.Key(icao: "UAL", iata: "UA")!

    func testGitHubBuildUsesEveryLogoSource() {
        let sources = AirlineLogos.sources(for: united, slug: "united-airlines", flavor: .github, rasterizesSVG: true)
        let hosts = Set(sources.flatMap(\.urls).compactMap(\.host))
        XCTAssertTrue(sources.first?.isSVG == true, "Soaring Symbols first")
        XCTAssertTrue(hosts.contains("images.kiwi.com"))
        XCTAssertTrue(sources.flatMap(\.urls).contains { $0.path.contains("Jxck-S/airline-logos") })
        XCTAssertTrue(sources.flatMap(\.urls).contains { $0.path.contains("sexym0nk3y/airline-logos") })
    }

    func testAppStoreBuildUsesOnlySoaringSymbols() {
        let sources = AirlineLogos.sources(for: united, slug: "united-airlines", flavor: .appStore, rasterizesSVG: true)
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources.first?.isSVG, true)
        XCTAssertEqual(sources.first?.urls.map(\.absoluteString),
                       ["\(SoaringSymbols.base)/dist/airlines/united-airlines/icon.svg"])
    }

    func testAppStoreBuildFallsBackToTheTileWithoutSoaringSymbols() {
        XCTAssertTrue(AirlineLogos.sources(for: united, slug: nil, flavor: .appStore, rasterizesSVG: true).isEmpty,
                      "an airline Soaring Symbols doesn't have gets the airline-code tile")
        XCTAssertTrue(AirlineLogos.sources(for: united, slug: "united-airlines", flavor: .appStore, rasterizesSVG: false).isEmpty,
                      "no SVG rasterizer (iPhone): tile only")
        XCTAssertFalse(AirlineLogos.sources(for: united, slug: nil, flavor: .github, rasterizesSVG: false).isEmpty)
    }

    // MARK: adsb.lol pacing

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: hour, minute: minute))!
    }

    func testUnlimitedSourcesKeepTheLiveAge() {
        for source: DataSource? in [nil, .receiver, .server, .feed(.adsbFi)] {
            XCTAssertEqual(FeedPacing.minimumAge(for: source, use: .ambient, counts: [:], now: at(8), calendar: calendar),
                           FeedPacing.liveAge)
        }
    }

    func testAdsbLolIsSpreadOverTheRestOfTheDay() {
        // 08:00 with nothing used: 440 usable requests, less the margin, over 16 hours ≈ one every 144 s.
        let ambient = FeedPacing.minimumAge(for: .feed(.adsbLol), use: .ambient, counts: [:], now: at(8), calendar: calendar)
        XCTAssertEqual(ambient, 16 * 3600 / Double(440 - FeedPacing.margin), accuracy: 1)
        let interactive = FeedPacing.minimumAge(for: .feed(.adsbLol), use: .interactive, counts: [:], now: at(8), calendar: calendar)
        XCTAssertEqual(interactive, max(FeedPacing.interactiveFloor, ambient / FeedPacing.interactiveBurst), accuracy: 1)
        // Late with plenty left: the floors apply.
        XCTAssertEqual(FeedPacing.minimumAge(for: .feed(.adsbLol), use: .ambient, counts: [:], now: at(23), calendar: calendar),
                       FeedPacing.ambientFloor)
        XCTAssertEqual(FeedPacing.minimumAge(for: .feed(.adsbLol), use: .interactive, counts: [:], now: at(23), calendar: calendar),
                       FeedPacing.interactiveFloor)
    }

    func testLowAllowanceStopsInteractiveBursts() {
        let counts: [ApiService: Int] = [.adsbLol: 500 - ApiService.adsbLol.reserve - 90]   // 90 left
        let ambient = FeedPacing.minimumAge(for: .feed(.adsbLol), use: .ambient, counts: counts, now: at(20), calendar: calendar)
        XCTAssertEqual(FeedPacing.minimumAge(for: .feed(.adsbLol), use: .interactive, counts: counts, now: at(20), calendar: calendar),
                       ambient)
        XCTAssertEqual(ambient, 4 * 3600 / Double(90 - FeedPacing.margin), accuracy: 1)
        let spent: [ApiService: Int] = [.adsbLol: 500]
        XCTAssertEqual(FeedPacing.minimumAge(for: .feed(.adsbLol), use: .ambient, counts: spent, now: at(9), calendar: calendar),
                       FeedPacing.ceiling)
    }

    func testCachedListFreshness() {
        let now = at(8)
        XCTAssertTrue(FeedPacing.isFresh(time: now - 10, source: .feed(.adsbFi), use: .ambient, counts: [:], now: now))
        XCTAssertFalse(FeedPacing.isFresh(time: now - 25, source: .feed(.adsbFi), use: .ambient, counts: [:], now: now))
        XCTAssertFalse(FeedPacing.isFresh(time: now - 25, source: nil, use: .ambient, counts: [:], now: now))
        XCTAssertTrue(FeedPacing.isFresh(time: now - 25, source: .feed(.adsbLol), use: .interactive, counts: [:], now: now))
        XCTAssertFalse(FeedPacing.isFresh(time: now - 700, source: .feed(.adsbLol), use: .ambient, counts: [:], now: now))
    }

    /// A store user with the default feed only: an always-visible desktop panel and widget from
    /// 07:00 to midnight, the main window open for an hour in the morning and an hour in the
    /// evening, and a few iPhone checks. Every surface shares one cached list per area, so the
    /// requests are the cache misses.
    func testTypicalStoreDayStaysWellInsideTheAllowance() {
        let usable = 500 - ApiService.adsbLol.reserve
        var counts: [ApiService: Int] = [:]
        var lastFetch = Date.distantPast
        var t = at(7)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: at(7)))!
        func interactive(_ d: Date) -> Bool {
            let h = calendar.component(.hour, from: d), m = calendar.component(.minute, from: d)
            return h == 8 || h == 20 || (m < 5 && [12, 15, 18].contains(h))
        }
        while t < end {
            let use: FeedPacing.Use = interactive(t) ? .interactive : .ambient
            if !FeedPacing.isFresh(time: lastFetch, source: .feed(.adsbLol), use: use, counts: counts, now: t),
               ApiBudget.allowanceUsedUntil(.adsbLol, counts: counts, now: t, calendar: calendar) == nil {
                counts[.adsbLol, default: 0] += 1
                lastFetch = t
            }
            t += 10   // the fastest poll anywhere (panel 15 s, radar 12 s, detail 8 s → paced)
        }
        let used = counts[.adsbLol] ?? 0
        XCTAssertLessThan(used, usable - 20, "FlightDesk's own stop is never reached, let alone adsb.lol's limit")
        XCTAssertGreaterThan(used, 250, "but the allowance is put to use")
    }

    func testOwnCountPausesAdsbLolUntilTomorrow() {
        let now = at(15)
        XCTAssertNil(ApiBudget.allowanceUsedUntil(.adsbLol, counts: [.adsbLol: 439], now: now, calendar: calendar))
        XCTAssertEqual(ApiBudget.allowanceUsedUntil(.adsbLol, counts: [.adsbLol: 440], now: now, calendar: calendar),
                       calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
        XCTAssertNil(ApiBudget.allowanceUsedUntil(.adsbFi, counts: [.adsbFi: 10_000], now: now, calendar: calendar))
    }

    func testDetailPollsArePacedOnlyForRationedFeeds() {
        XCTAssertEqual(FlightDetailService.pollInterval(receiver: ReceiverSettings(), lead: .adsbFi, counts: [:]),
                       FlightDetailService.livePollInterval)
        XCTAssertGreaterThanOrEqual(FlightDetailService.pollInterval(receiver: ReceiverSettings(), lead: .adsbLol, counts: [:]),
                                    FeedPacing.interactiveFloor)
        XCTAssertEqual(FlightDetailService.pollInterval(receiver: ReceiverSettings(enabled: true, url: "http://pi.local"),
                                                        lead: .adsbLol, counts: [:]),
                       FlightDetailService.livePollInterval, "the receiver answers first")
    }

    // MARK: plane-alert-db category names

    /// Every category in the list as of November 2026.
    static let listCategories = [
        "USAF", "Other Air Forces", "Toy Soldiers", "Police Forces", "Flying Doctors", "Oxcart", "Distinctive",
        "United States Navy", "Historic", "As Seen on TV", "Coastguard", "GAF", "Jump Johnny Jump", "Aerial Firefighter",
        "Hired Gun", "Papers Please", "Dictator Alert", "Governments", "United States Marine Corps", "Gunship", "Joe Cool",
        "UAV", "RAF", "Ptolemy would be proud", "Dogs with Jobs", "Other Navies", "Climate Crisis", "Special Forces",
        "Zoomies", "You came here in that thing?", "Big Hello", "Vanity Plate", "Army Air Corps", "Royal Navy Fleet Air Arm",
        "Aerobatic Teams", "Da Comrade", "Don't you know who I am?", "Perfectly Serviceable Aircraft", "Watch Me Fly",
        "Bizjets", "Ukraine", "Oligarch", "Quango", "Jesus he Knows me", "UK National Police Air Service", "Football",
        "Nuclear", "CAP", "Head of State", "PIA", "Gas Bags", "Royal Aircraft", "Radiohead", "Fire Fighting",
    ]

    func testEveryListCategoryHasANeutralName() {
        for raw in Self.listCategories {
            XCTAssertNotNil(PlaneAlertCategory.displayName(raw), raw)
        }
        XCTAssertEqual(PlaneAlertCategory.displayName("Toy Soldiers"), "Army Aviation")
        XCTAssertEqual(PlaneAlertCategory.displayName("Dictator Alert"), "Government")
        XCTAssertEqual(PlaneAlertCategory.displayName("Police Forces"), "Police")
        XCTAssertEqual(PlaneAlertCategory.displayName("Historic"), "Historic")
        XCTAssertEqual(PlaneAlertCategory.displayName("  don’t you know who i am? "), "Notable Owners", "case, spaces and curly quotes")
    }

    func testNoJokeNameIsEverShown() {
        let jokes = ["Toy Soldiers", "Marching Powder", "Dictator", "Oxcart", "Papers Please", "Climate Crisis", "Zoomies",
                     "Joe Cool", "Hired Gun", "Ptolemy", "Dogs with Jobs", "Jesus", "Da Comrade", "Gas Bags", "Oligarch",
                     "Big Hello", "Radiohead", "Quango", "Johnny"]
        let shown = Set(PlaneAlertCategory.displayNames.values)
        for name in shown {
            XCTAssertFalse(jokes.contains { name.localizedCaseInsensitiveContains($0) }, name)
        }
    }

    func testUnknownCategoriesShowTheirGroup() {
        XCTAssertEqual(PlaneAlertCategory.label(category: "Some New Joke", group: "Mil"), "Military")
        XCTAssertEqual(PlaneAlertCategory.label(category: "Some New Joke", group: "Gov"), "Government")
        XCTAssertEqual(PlaneAlertCategory.label(category: "Some New Joke", group: ""), "Interesting aircraft")
        XCTAssertEqual(PlaneAlertCategory.label(category: "Toy Soldiers", group: "Mil"), "Army Aviation")
        XCTAssertNil(PlaneAlertCategory.displayName(""))
    }

    func testLogbookSummaryDoesNotRepeatItself() {
        XCTAssertEqual(PlaneAlertCategory.summary(category: "Police Forces", group: "Pol"), "Police")
        XCTAssertEqual(PlaneAlertCategory.summary(category: "Toy Soldiers", group: "Mil"), "Military · Army Aviation")
        XCTAssertEqual(PlaneAlertCategory.summary(category: "Some New Joke", group: "Gov"), "Government")
        XCTAssertEqual(PlaneAlertCategory.summary(category: "", group: ""), "")
    }

    func testSettingsListMergesCategoriesUnderNeutralNames() {
        let groups = PlaneAlertDB.displayGroups([(name: "Dictator Alert", count: 300), (name: "Governments", count: 270),
                                                 (name: "Some New Joke", count: 900), (name: "Historic", count: 500)])
        XCTAssertEqual(groups.map(\.name), ["Government", "Historic", "Other"], "most common first, Other last")
        XCTAssertEqual(groups[0].count, 570)
        XCTAssertEqual(groups[0].raw, ["Dictator Alert", "Governments"])
        XCTAssertEqual(groups[2].raw, ["Some New Joke"])
    }

    func testAlertLabelUsesTheNeutralName() {
        let csv = """
        $ICAO,$Registration,$Operator,$Type,$ICAO Type,#CMPG,$Tag 1,$#Tag 2,$#Tag 3,Category,$#Link
        ae1234,07-7183,United States Army,Beech C-12U Huron,C12,Mil,Light Transport,Marching Powder,,Toy Soldiers,
        """
        let db = try! XCTUnwrap(PlaneAlertDB(csv: Data(csv.utf8)))
        XCTAssertEqual(db["ae1234"]?.displayCategory, "Army Aviation")
        XCTAssertEqual(db.displayCategories.map(\.name), ["Army Aviation"])
    }
}
