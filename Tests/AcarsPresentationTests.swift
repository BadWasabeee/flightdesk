import XCTest

/// How the ACARS card presents a flight's messages: noise and undecoded messages kept back as
/// raw, runs of the same kind collapsed, label descriptions, the airline position formats
/// (FST01, label 83 CSV), ADS-C times, and caching Airframes' "never heard of it" answers.
final class AcarsPresentationTests: XCTestCase {

    private func message(_ label: String?, _ text: String?, at iso: String = "2026-11-27T03:51:20.000Z", id: Int = 1) throws -> AcarsMessage {
        var json: [String: Any] = ["id": id, "timestamp": iso, "sourceType": "vdl"]
        json["label"] = label
        json["text"] = text
        let data = try JSONSerialization.data(withJSONObject: json)
        return AcarsMessage(try AirframesAPI.decoder().decode(AirframesAPI.Message.self, from: data), aircraftHex: "406b71")
    }

    private func value(_ m: AcarsMessage, _ name: String) -> String? { m.fields.first { $0.name == name }?.value }

    // MARK: Noise and raw

    func testLinkLabelsAreNoise() throws {
        for label in ["S1", "S2", "S3", "Q3", "51", "52", "HX", "QX", "_d", "Q0", "SQ", "SA", "5V"] {
            let m = try message(label, "0123ABCD 4567")
            XCTAssertTrue(m.isNoise, label)
            XCTAssertTrue(m.isRaw, label)
        }
        XCTAssertFalse(try message("H1", "RESREQ/AK,1158AF6").isNoise)
    }

    func testUndecodedMessagesAreRaw() throws {
        // The rows from the QA screenshot (BA97A): none of these says anything readable.
        let h1 = try message("H1", "EB0032AA_ G-ZBJM EGLLKIAH157\n42368-0878282354 39999-586245018010/9W005006")
        XCTAssertTrue(h1.isRaw)
        XCTAssertFalse(h1.isNoise)
        XCTAssertEqual(h1.plainLabel, "Onboard system message")
        let cpdlc = try message("BA", "/USADCXA.AT1.G-ZBJM7A137D11001883")
        XCTAssertEqual(cpdlc.plainLabel, "CPDLC message (encoded)")
        XCTAssertTrue(cpdlc.isRaw)
        let cfb = try message("H1", "#CFB232A03  26Nov2026 20:37:05 CRUISE   0")
        XCTAssertTrue(cfb.isRaw)
        XCTAssertEqual(cfb.plainLabel, "Maintenance report")
        XCTAssertTrue(try message("MA", #"TJj>+--*5jk\m@=TADFGPq@-F<"B!Y6Qc,,9Bq5Kp"#).isRaw, "a MIAM fragment is only named")
    }

    func testDecodedAndFreeTextMessagesAreVisible() throws {
        XCTAssertFalse(try message("H1", "POSN42285W087484,BRTMN,035113,174,TAAYZ,035331,PETTY,M15,06645,130641CE").isRaw)
        XCTAssertFalse(try message("B9", "/KIAH.TI2/024KIAHA6588").isRaw)
        XCTAssertFalse(try message("QA", "KIAHKORD0334").isRaw, "OOOI reports always say something")
        XCTAssertFalse(try message("10", "FTX01.IAHKOBA\nNO PROBS\nC U SOON").isRaw, "a crew note is readable as sent")
        XCTAssertFalse(try message("HX", "/ATSF9XA.TI2/KLAX ARR ATIS M\n0353Z LAX ATIS INFO M 0353Z. 00000KT 10SM").isNoise,
                       "a noise label that decoded is kept")
    }

    func testFreeTextHeuristic() {
        XCTAssertTrue(AcarsDecoder.isFreeText("PLS CALL DISPATCH ON ARRIVAL THANKS"))
        XCTAssertFalse(AcarsDecoder.isFreeText("221C02  26Nov2026 22:54:35 CRUISE   0"))
        XCTAssertFalse(AcarsDecoder.isFreeText("EGLL,KIAH,272356, 42.22,-87.95,40000,257,-145.9, 14000"))
        XCTAssertFalse(AcarsDecoder.isFreeText("OS KSMF/CHO0424"))
    }

    // MARK: Grouping

    private func flight(_ messages: [(label: String?, text: String?, iso: String)]) throws -> AcarsFlight {
        let list = messages.enumerated().map { i, m -> [String: Any] in
            var json: [String: Any] = ["id": 100 + i, "timestamp": m.iso, "sourceType": "vdl"]
            json["label"] = m.label
            json["text"] = m.text
            return json
        }
        let data = try JSONSerialization.data(withJSONObject: ["id": 1, "messages": list])
        let f = try XCTUnwrap(AirframesAPI.decode(AirframesAPI.Flight.self, from: data))
        return AcarsFlight(f, aircraftHex: "406b71")
    }

    func testCollapsesRunsAndSplitsRaw() throws {
        let f = try flight([
            ("B9", "/KIAH.TI2/024KIAHA6588", "2026-11-27T04:05:00.000Z"),
            ("B9", "/KIAH.TI2/024KIAHA6588", "2026-11-27T04:00:00.000Z"),
            ("H1", "POSN42300W087500,BRTMN,035300,174,TAAYZ,035531,PETTY,M15,06645,1306", "2026-11-27T03:53:10.000Z"),
            ("H1", "POSN42285W087484,BRTMN,035113,174,TAAYZ,035331,PETTY,M15,06645,130641CE", "2026-11-27T03:51:20.000Z"),
            ("BA", "/USADCXA.AT1.G-ZBJM7A137D11001883", "2026-11-27T03:48:00.000Z"),
            ("BA", "/USADCXA.AT1.G-ZBJM79917AAA008166", "2026-11-27T03:45:00.000Z"),
            ("BA", "/USADCXA.AT1.G-ZBJM6612345678ABCD", "2026-11-27T03:42:00.000Z"),
            ("_d", nil, "2026-11-27T03:40:00.000Z"),
        ])
        let p = f.presentation
        XCTAssertEqual(p.visible.map(\.title), ["ATIS request", "Position report", "Position report"],
                       "identical requests collapse; reports with different positions don't")
        XCTAssertEqual(p.visible.map(\.count), [2, 1, 1])
        XCTAssertEqual(p.visibleCount, 4)
        XCTAssertEqual(p.raw.map(\.title), ["CPDLC message (encoded)", "Keep-alive"])
        XCTAssertEqual(p.raw.map(\.count), [3, 1])
        XCTAssertEqual(p.rawCount, 4)
        XCTAssertEqual(p.raw[0].latest.time, f.messages.first { $0.label == "BA" }?.time, "a group shows its newest message")
        XCTAssertEqual(p.visible[0].id, p.visible[0].messages[0].id)
    }

    func testOnlyNeighbouringMessagesCollapse() throws {
        let a = try message("BA", "/USADCXA.AT1.G-ZBJM7A137D11001883", id: 1)
        let b = try message("16", "machine text 0001", id: 2)
        let c = try message("BA", "/USADCXA.AT1.G-ZBJM79917AAA008166", id: 3)
        XCTAssertEqual(AcarsPresentation.grouped([a, b, c], sameContent: false).map(\.count), [1, 1, 1])
        XCTAssertEqual(AcarsPresentation.grouped([a, c, b], sameContent: false).map(\.count), [2, 1])
    }

    // MARK: Labels

    func testLabelDescriptions() {
        XCTAssertEqual(AcarsDecoder.plainLabel("H1", text: "#CFB232A03  26Nov2026 20:37:05 CRUISE   0"), "Maintenance report")
        XCTAssertEqual(AcarsDecoder.plainLabel("H1", text: "- #DFB/A350 report"), "Aircraft condition report")
        XCTAssertEqual(AcarsDecoder.plainLabel("H1", text: "#M2BREQPWI/WQ390:ABC"), "Wind data request")
        XCTAssertEqual(AcarsDecoder.plainLabel("H1", text: "FTX01 HELLO THERE"), "Free text")
        XCTAssertEqual(AcarsDecoder.plainLabel("H1", text: "221C02  26Nov2026 22:54:35 CRUISE   0"), "Onboard system message")
        XCTAssertEqual(AcarsDecoder.plainLabel("24", text: ""), "Weather request")
        XCTAssertEqual(AcarsDecoder.plainLabel("15", text: ""), "Position report")
        XCTAssertEqual(AcarsDecoder.plainLabel("83", text: ""), "Position report")
        XCTAssertEqual(AcarsDecoder.plainLabel("S2", text: ""), "Link performance report")
        XCTAssertEqual(AcarsDecoder.plainLabel("ZZ", text: ""), "Airline message")
        XCTAssertEqual(AcarsDecoder.h1System("- #CFB123"), "CF")
        XCTAssertNil(AcarsDecoder.h1System("POSN42285W087484"))
        for label in AcarsDecoder.noiseLabels {
            XCTAssertNotNil(AcarsDecoder.labelDescriptions[label], "noise label \(label) has a description")
        }
    }

    // MARK: Airline position formats

    func testFSTPosition() throws {
        let m = try message("15", "FST01EGLLKIAHN428735W0873350400 144 434M 59C 17250221215468136650022032350")
        XCTAssertEqual(m.plainLabel, "Position report")
        XCTAssertTrue(try XCTUnwrap(value(m, "Position")).hasPrefix("42.873° N, 87.335° W"))
        XCTAssertEqual(value(m, "Altitude"), "FL400")
        XCTAssertEqual(value(m, "Route"), "EGLL → KIAH")
        XCTAssertEqual(m.position?.lat ?? 0, 42.8735, accuracy: 1e-9)
        XCTAssertFalse(m.isRaw)
        // Airframes' acars-decoder test sample.
        let sample = try message("15", "FST01EGKKKMCON373488W0756927380 156 495 M53C 4427422721045313002518521710")
        XCTAssertTrue(try XCTUnwrap(value(sample, "Position")).hasPrefix("37.349° N, 75.693° W"))
        XCTAssertEqual(value(sample, "Altitude"), "FL380")
        // Not the format: left raw.
        XCTAssertTrue(try message("15", "FST01EGLLKIAHX428735W0873350400").isRaw)
    }

    func testLabel83CSVPosition() throws {
        let m = try message("83", "EGLL,KIAH,272356, 42.22,-87.95,40000,257,-145.9, 14000")
        XCTAssertEqual(m.plainLabel, "Position report")
        XCTAssertTrue(try XCTUnwrap(value(m, "Position")).hasPrefix("42.220° N, 87.950° W"))
        XCTAssertEqual(value(m, "Reported"), "23:56Z")
        XCTAssertEqual(value(m, "Altitude"), "\(40_000.formatted()) ft")
        XCTAssertEqual(value(m, "Ground speed"), "257 kt")
        XCTAssertEqual(value(m, "Heading"), "214°")
        XCTAssertEqual(value(m, "Route"), "EGLL → KIAH")
        XCTAssertFalse(m.isRaw)
        let sample = try message("83", "KLAX,KEWR,220103, 40.53,- 74.47, 3836,212, 140.0, 19700")
        XCTAssertTrue(try XCTUnwrap(value(sample, "Position")).hasPrefix("40.530° N, 74.470° W"))
        XCTAssertEqual(value(sample, "Heading"), "140°")
        XCTAssertTrue(try message("83", "V09CA033/ETA-30/0550/").isRaw, "other label 83 formats aren't guessed at")
    }

    // MARK: ADS-C time

    func testADSCTimeIsUTCClockTime() throws {
        let sent = try Date("2026-11-27T17:47:20.000Z", strategy: .iso8601)
        XCTAssertEqual(AcarsContentDecoder.utcSeconds(ADSC.time(secondsPastHour: 47 * 60 + 13.4, near: sent)), "17:47:13Z")
        // Measured just before the hour, heard just after.
        let after = try Date("2026-11-27T18:00:05.000Z", strategy: .iso8601)
        XCTAssertEqual(AcarsContentDecoder.utcSeconds(ADSC.time(secondsPastHour: 59 * 60 + 50, near: after)), "17:59:50Z")
    }

    // MARK: Airframes 404

    func testAirframes404IsCachedAsUnknownAircraft() async throws {
        try XCTSkipUnless(ApiBudget.isAvailable(.airframes), "Airframes is paused in this environment")
        StubAirframes.reset()
        StubAirframes.status = 404
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAirframes.self]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = AcarsService(directory: dir, session: URLSession(configuration: config))
        let now = Date()

        let first = try await service.airframeID(hex: "406b71", now: now)
        XCTAssertNil(first, "404 means Airframes has never heard the aircraft, not an error")
        XCTAssertEqual(StubAirframes.count, 2, "both address spellings are tried once")

        _ = try await service.airframeID(hex: "406b71", now: now.addingTimeInterval(120))
        XCTAssertEqual(StubAirframes.count, 2, "the next poll uses the cached answer")

        let other = AcarsService(directory: dir, session: URLSession(configuration: config))
        _ = try await other.airframeID(hex: "406b71", now: now.addingTimeInterval(600))
        XCTAssertEqual(StubAirframes.count, 2, "cached on disk for the widget and later launches")

        _ = try await service.airframeID(hex: "406b71", now: now.addingTimeInterval(AcarsService.missLifetime + 60))
        XCTAssertEqual(StubAirframes.count, 4, "asked again once the cached answer expires")
    }

    func testOtherHTTPErrorsAreNotCached() async throws {
        try XCTSkipUnless(ApiBudget.isAvailable(.airframes), "Airframes is paused in this environment")
        StubAirframes.reset()
        StubAirframes.status = 503
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAirframes.self]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = AcarsService(directory: dir, session: URLSession(configuration: config))
        do {
            _ = try await service.airframeID(hex: "406b71", now: Date())
            XCTFail("a server error is a failure")
        } catch AcarsError.http(503) {}
        _ = try? await service.airframeID(hex: "406b71", now: Date())
        XCTAssertEqual(StubAirframes.count, 2, "not cached: the next poll asks again")
    }
}

/// Answers every request with `status` and an empty JSON body, counting requests.
final class StubAirframes: URLProtocol {
    private static let lock = NSLock()
    private static var _count = 0
    private static var _status = 404

    static var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    static var status: Int {
        get { lock.lock(); defer { lock.unlock() }; return _status }
        set { lock.lock(); _status = newValue; lock.unlock() }
    }
    static func reset() { lock.lock(); _count = 0; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self._count += 1
        let status = Self._status
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"error":"not found"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
