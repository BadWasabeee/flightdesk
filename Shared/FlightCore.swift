// Shared between the FlightDesk app and its widget extension:
// data models, settings types, the live data service and lookup caching.

import Foundation
import CoreLocation
import AppIntents
import os
import CryptoKit

let fdLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "flightdesk", category: "data")

// MARK: - Shared app-group storage (app ⇄ widget)

enum Shared {
    /// Injected from the build settings (Config/Base.xcconfig → Info.plist "FDAppGroupID").
    static let groupID = Bundle.main.object(forInfoDictionaryKey: "FDAppGroupID") as? String ?? ""
    static let widgetKind = "FlightDeskWidget"
    #if os(iOS)
    /// The Lock Screen widget (nearest flight), iPhone only.
    static let accessoryWidgetKind = "FlightDeskNearest"
    /// Every widget kind the app reloads.
    static let widgetKinds = [widgetKind, accessoryWidgetKind]
    #else
    /// Every widget kind the app reloads.
    static let widgetKinds = [widgetKind]
    #endif
    static let defaults: UserDefaults = groupID.isEmpty ? .standard : (UserDefaults(suiteName: groupID) ?? .standard)

    static var location: (lat: Double, lon: Double, name: String)? {
        #if DEBUG
        // FLIGHTDESK_UI_LOCATION=lat,lon stands in for the saved location (debug builds; nothing is stored).
        if let raw = ProcessInfo.processInfo.environment["FLIGHTDESK_UI_LOCATION"] {
            let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2 { return (parts[0], parts[1], "Debug location") }
        }
        #endif
        guard let la = defaults.object(forKey: "lat") as? Double,
              let lo = defaults.object(forKey: "lon") as? Double else { return nil }
        return (la, lo, defaults.string(forKey: "placeName") ?? "")
    }

    static func setLocation(lat: Double, lon: Double, name: String) {
        defaults.set(lat, forKey: "lat")
        defaults.set(lon, forKey: "lon")
        defaults.set(name, forKey: "placeName")
    }

    /// True when the location follows the device ("Current Location"), false when it's pinned to a
    /// chosen place, nil if never decided (see `LocationMode.initial`). Widgets read it for their hint.
    static var followsDevice: Bool? {
        get { defaults.object(forKey: "location.followsDevice") as? Bool }
        set { defaults.set(newValue, forKey: "location.followsDevice") }
    }

    /// True inside the unit-test runner, which has no app group.
    static let isRunningTests = NSClassFromString("XCTestCase") != nil

    /// The app-group container shared with the widget. If it's unavailable (missing group ID or
    /// entitlement), a FlightDesk-only folder: `~/Library/Caches/<bundle id>/` — never the shared
    /// Caches root, where other apps' files live.
    static let containerURL: URL = {
        assert(!groupID.isEmpty || isRunningTests, "FDAppGroupID is missing from Info.plist; check APP_GROUP_ID in Config/Base.xcconfig")
        if !groupID.isEmpty, let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            return url
        }
        let base = isRunningTests ? FileManager.default.temporaryDirectory
            : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "flightdesk", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        fdLog.error("App group container unavailable; using \(url.path, privacy: .public)")
        return url
    }()
}

// MARK: - Settings types (also used as native widget configuration options)

enum LEDTheme: String, AppEnum, CaseIterable, Codable {
    case amber, green, red, blue, cyan, white
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "LED Color"
    static let caseDisplayRepresentations: [LEDTheme: DisplayRepresentation] = [
        .amber: "Amber", .green: "Green", .red: "Red", .blue: "Blue", .cyan: "Cyan", .white: "White",
    ]
}

enum UnitSystem: String, AppEnum, CaseIterable, Codable {
    case imperial, metric
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Units"
    static let caseDisplayRepresentations: [UnitSystem: DisplayRepresentation] = [
        .imperial: "Aviation (ft, kt, nm)", .metric: "Metric (m, km/h, km)",
    ]
}

enum SearchRadius: String, AppEnum, CaseIterable, Codable {
    case nm5 = "5", nm10 = "10", nm25 = "25", nm50 = "50", nm100 = "100"
    var nm: Int { Int(rawValue) ?? 25 }
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Radius"
    static let caseDisplayRepresentations: [SearchRadius: DisplayRepresentation] = [
        .nm5: "5 nm (9 km)", .nm10: "10 nm (19 km)", .nm25: "25 nm (46 km)",
        .nm50: "50 nm (93 km)", .nm100: "100 nm (185 km)",
    ]
}

enum BoardStyle: String, Codable, CaseIterable {
    /// Glowing dot-matrix flight board.
    case led
    /// Clean system look that follows Light and Dark Mode.
    case standard
    var title: String { self == .led ? "LED Board" : "Standard" }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BoardStyle(rawValue: raw) ?? (raw == "glass" ? .standard : .led)   // "glass" = 1.0 name
    }
}

extension KeyedDecodingContainer {
    /// Decodes a value if present and valid, otherwise returns `fallback` (keeps old saved settings loadable).
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

struct DisplayOptions: Codable, Equatable {
    var style: BoardStyle = .led
    var theme: LEDTheme = .amber
    var units: UnitSystem = .imperial
    var showCities = true
    var showList = true
    var glow = true
    var dotMatrix = true
    var showHeader = true
    var showLogos = true

    private var metric: Bool { units == .metric }
    var isStandard: Bool { style == .standard }
    /// LED board: compact "12,450FT". Standard: "12,450 ft".
    private func unit(_ value: String, _ led: String, _ standard: String) -> String {
        isStandard ? "\(value) \(standard)" : value + led
    }
    func altitude(_ ft: Int) -> String {
        metric ? unit(Int(Double(ft) * 0.3048).formatted(), "M", "m") : unit(ft.formatted(), "FT", "ft")
    }
    func speed(_ kt: Double) -> String { metric ? unit("\(Int(kt * 1.852))", "KMH", "km/h") : unit("\(Int(kt))", "KT", "kt") }
    /// One decimal under 10, whole grouped numbers above ("3.7 nm", "3,603 nm"; see `MeasureFormat.distance`).
    func distance(_ nm: Double) -> String { MeasureFormat.distance(nm, self) }
    func radius(_ nm: Int) -> String {
        metric ? unit("\(Int((Double(nm) * 1.852).rounded()))", "KM", "km") : unit("\(nm)", "NM", "nm")
    }

    /// The same options with the plain (non-LED) style, for text outside the board.
    var withStandardStyle: DisplayOptions { var d = self; d.style = .standard; return d }
}

extension DisplayOptions {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DisplayOptions()
        self.init(style: c.value(.style, d.style), theme: c.value(.theme, d.theme), units: c.value(.units, d.units),
                  showCities: c.value(.showCities, d.showCities), showList: c.value(.showList, d.showList),
                  glow: c.value(.glow, d.glow), dotMatrix: c.value(.dotMatrix, d.dotMatrix),
                  showHeader: c.value(.showHeader, d.showHeader), showLogos: c.value(.showLogos, d.showLogos))
    }
}

// MARK: - App settings (written by the app, read by the widget as its defaults)

struct AppSettings: Codable, Equatable {
    var display = DisplayOptions()
    var radius: SearchRadius = .nm25
    var includeGA = true
    /// Cycle the featured flight through the five nearest. Off by default: the panel and every
    /// widget feature the nearest flight, so they agree with each other.
    var rotate = false
    var showPanel = false
    var keepOnTop = false
    var widgetRefreshSeconds = 30

    init() {}

    /// `rotate` is stored under a new key: versions before 1.1 saved `"rotate": true` as the default
    /// for everyone, which would otherwise keep rotation on now that nearest-first is the default.
    private enum CodingKeys: String, CodingKey {
        case display, radius, includeGA, rotate = "rotateFeatured", showPanel, keepOnTop, widgetRefreshSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        display = c.value(.display, d.display)
        radius = c.value(.radius, d.radius)
        includeGA = c.value(.includeGA, d.includeGA)
        rotate = c.value(.rotate, d.rotate)
        showPanel = c.value(.showPanel, d.showPanel)
        keepOnTop = c.value(.keepOnTop, d.keepOnTop)
        widgetRefreshSeconds = c.value(.widgetRefreshSeconds, d.widgetRefreshSeconds)
    }

    static func load() -> AppSettings {
        guard let data = Shared.defaults.data(forKey: "settings.v2"), let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }
    func save() { Shared.defaults.set(try? JSONEncoder().encode(self), forKey: "settings.v2") }
}

// MARK: - Domain models

struct Airport: Codable, Equatable {
    var code: String
    var city: String
    var lat: Double
    var lon: Double
}

struct RouteInfo: Codable, Equatable {
    var airline: String?
    var flightNo: String?
    /// IATA airline designator (e.g. "DL"), used for the logo. Absent in older cache entries.
    var airlineCode: String? = nil
    var from: Airport
    var to: Airport

    /// `flightNo` when it's a well-formed IATA flight number ("UA2723", "B6488", "9E5012"):
    /// a two-character airline designator (not two digits), 1–4 digits and an optional suffix.
    var validFlightNo: String? { flightNo.flatMap(Self.validFlightNumber) }

    static func validFlightNumber(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.range(of: #"^(?:[A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])[0-9]{1,4}[A-Z]?$"#, options: .regularExpression) != nil else { return nil }
        return s
    }
}

struct AircraftInfo: Codable, Equatable {
    var model: String?
    var owner: String?
}

struct Flight: Identifiable, Equatable, Codable {
    let id: String          // ICAO 24-bit hex
    let callsign: String
    let reg: String
    let typeCode: String
    var altitude: Int       // feet
    let verticalRate: Double
    let speed: Double       // knots
    let track: Double?      // degrees true
    var lat: Double
    var lon: Double
    var distance: Double    // nm from you
    var bearing: Double     // degrees from you to the aircraft
    var route: RouteInfo?
    var aircraft: AircraftInfo?
    /// Transponder code, when the feed reports one (7500/7600/7700 are emergencies).
    var squawk: String? = nil
    /// A diversion or return worked out with the route (see `RouteResolver`); squawk emergencies
    /// come from `squawk` (see `situation`). Absent in entries written by older versions.
    var pathSituation: FlightSituation? = nil
    /// When the position was measured, in Unix seconds (the feeds' `now − seen_pos`, the server's
    /// `positionTime`). Absent in entries written by older versions and from sources without it.
    var positionTime: TimeInterval? = nil

    var airlineName: String { route?.airline ?? aircraft?.owner ?? "" }
    var airlineCode: String? { route?.airlineCode }

    /// How far along its route the aircraft is (0 = origin, 1 = destination, or the diversion
    /// airport), from its live position. Nil while returning to the origin.
    var progress: Double? {
        guard let r = route, let to = destination, to.code != r.from.code else { return nil }
        let flown = FlightService.gcDistance(r.from.lat, r.from.lon, lat, lon)
        let left = FlightService.gcDistance(lat, lon, to.lat, to.lon)
        guard flown + left > 1 else { return nil }
        return min(1, max(0, flown / (flown + left)))
    }
    /// The one identifier every list surface shows (panel, widgets, menu bar, list rows, map labels,
    /// detail header): the ATC callsign ("UAL2723"); for a bare numeric callsign ("3559") or none,
    /// the registration; then whatever callsign there is; then the hex address.
    var displayNumber: String {
        if Self.isIdentifyingCallsign(callsign) { return callsign }
        if let registration { return registration }
        return callsign.isEmpty ? id.uppercased() : callsign
    }
    /// The IATA flight number ("UA2723") as secondary text beside `displayNumber` where there's room
    /// (detail headers, the featured flight). Nil when unknown, malformed or the same as `displayNumber`.
    var secondaryNumber: String? {
        guard let n = route?.validFlightNo, n != displayNumber else { return nil }
        return n
    }
    /// The registration, never the hex address standing in for one. Nil when unknown.
    var registration: String? {
        let r = reg.trimmingCharacters(in: .whitespaces)
        guard !r.isEmpty, r.caseInsensitiveCompare(id) != .orderedSame,
              r.caseInsensitiveCompare(id.replacingOccurrences(of: "~", with: "")) != .orderedSame else { return nil }
        return r
    }
    /// A callsign that names the flight: has at least one letter (a bare "3559" is a squawk-like
    /// stand-in some transponders send, not an identity).
    static func isIdentifyingCallsign(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && t.contains(where: \.isLetter)
    }
    var looksLikeAirline: Bool {
        let c = Array(callsign)
        return c.count >= 4 && c[0...2].allSatisfy(\.isLetter) && c[3].isNumber
    }
    var climbSymbol: String { verticalRate > 300 ? "▲" : verticalRate < -300 ? "▼" : "" }
    var direction: String {
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return dirs[Int((bearing.truncatingRemainder(dividingBy: 360) + 382.5) / 45) % 8]
    }

    /// Climb and descent are only extrapolated this far: aircraft level off, and a straight-line
    /// climb soon overshoots.
    static let maxVerticalExtrapolation: TimeInterval = 45
    /// No projected altitude goes above this.
    static let maxProjectedAltitude = 45_000

    /// Dead-reckons the aircraft forward along its live track/speed/climb rate and
    /// recomputes distance and bearing from the observer. The climb rate is applied for at most
    /// `maxVerticalExtrapolation` seconds, and a projected altitude is rounded to 100 ft (the
    /// projection isn't more precise than that).
    func projected(by seconds: Double, observerLat: Double, observerLon: Double) -> Flight {
        guard seconds > 0, let track, speed > 30 else { return self }
        var f = self
        let d = speed * seconds / 3600 / 3440.065          // angular distance (radians)
        let φ1 = lat * .pi / 180, λ1 = lon * .pi / 180, θ = track * .pi / 180
        let φ2 = asin(sin(φ1) * cos(d) + cos(φ1) * sin(d) * cos(θ))
        let λ2 = λ1 + atan2(sin(θ) * sin(d) * cos(φ1), cos(d) - sin(φ1) * sin(φ2))
        f.lat = φ2 * 180 / .pi
        f.lon = λ2 * 180 / .pi
        let climb = verticalRate * min(seconds, Self.maxVerticalExtrapolation) / 60
        if abs(climb) >= 1 {
            let raw = min(Double(Self.maxProjectedAltitude), max(0, Double(altitude) + climb))
            f.altitude = Int((raw / 100).rounded()) * 100
        }
        f.distance = FlightService.gcDistance(observerLat, observerLon, f.lat, f.lon)
        f.bearing = FlightService.initialBearing(observerLat, observerLon, f.lat, f.lon)
        return f
    }

    /// When the position was measured, if the source said.
    var positionDate: Date? { positionTime.map(Date.init(timeIntervalSince1970:)) }

    /// How old the position is at `now`: from `positionTime`, else from `fallback` (when the list was
    /// fetched). Nil when neither is known.
    func positionAge(at now: Date = Date(), fallback: Date? = nil) -> TimeInterval? {
        (positionDate ?? fallback).map { max(0, now.timeIntervalSince($0)) }
    }

    /// The aircraft where dead reckoning puts it at `date`, projected from when its position was
    /// measured (`positionTime`, else `fallback`) and for at most `maxSeconds`.
    func projected(to date: Date, fallback: Date?, maxSeconds: TimeInterval = Flight.maxProjection,
                   observerLat: Double, observerLon: Double) -> Flight {
        guard let age = positionAge(at: date, fallback: fallback) else { return self }
        return projected(by: min(age, maxSeconds), observerLat: observerLat, observerLon: observerLon)
    }

    /// The longest a position is dead-reckoned before it's shown as stale instead (widgets, panel).
    static let maxProjection: TimeInterval = 90

    /// - Parameter now: the response's own time (Unix seconds), so the position time is
    ///   `now − seen_pos`. Without it the flight has no `positionTime`.
    init?(adsb a: ADSBAircraft, now: TimeInterval? = nil) {
        guard let lat = a.lat, let lon = a.lon, let dst = a.dst, case .feet(let alt)? = a.alt_baro else { return nil }
        id = a.hex
        callsign = (a.flight ?? "").trimmingCharacters(in: .whitespaces)
        // No registration in the feed: leave it empty rather than show the hex as one.
        reg = a.r?.trimmingCharacters(in: .whitespaces) ?? ""
        typeCode = a.t ?? ""
        altitude = alt
        verticalRate = a.baro_rate ?? a.geom_rate ?? 0
        speed = a.gs ?? 0
        track = a.track
        self.lat = lat
        self.lon = lon
        distance = dst
        bearing = a.dir ?? 0
        squawk = a.squawk
        if let now { positionTime = now - max(0, a.seen_pos ?? a.seen ?? 0) }
    }
}

/// Everything a panel or widget needs to draw one frame.
struct PanelModel: Equatable {
    /// The nearest flights shown (at most `FlightService.nearby`'s limit).
    var flights: [Flight] = []
    var featuredIndex = 0
    var status = ""
    var placeName = ""
    /// The place is pinned (chosen) rather than following the device: the header shows a pin, not an arrow.
    var placePinned = false
    var radiusNM = 25
    /// When the data was fetched from its source: a list served from the shared cache keeps the
    /// cache's time, so an old list never looks new.
    var updated: Date?
    /// Runway phases of low flights (`ApproachAnalyzer.listPhase`), by flight ID.
    var runwayPhases: [String: RunwayPhase] = [:]
    /// Every aircraft in range (after the GA filter), not just the `flights` shown. Nil: unknown,
    /// use `flights.count`.
    var total: Int? = nil
    /// Every public feed is rate limited until this time (see `FeedError.resting`).
    var restingUntil: Date? = nil
    /// The moment this model is drawn for: a widget timeline entry's date. Nil means now.
    var asOf: Date? = nil

    var featured: Flight? { flights.isEmpty ? nil : flights[min(featuredIndex, flights.count - 1)] }
    var others: [Flight] { flights.filter { $0.id != featured?.id } }

    /// Aircraft in range, for the header and footer ("111 in 100 nm").
    var count: Int { max(total ?? 0, flights.count) }

    /// After this long without new data the board is marked stale ("Updated 3 min ago").
    static let staleAfter: TimeInterval = Flight.maxProjection

    /// How old the data is at `now` (default: `asOf`, else the current time). Nil before any data.
    func dataAge(at now: Date? = nil) -> TimeInterval? {
        updated.map { max(0, (now ?? asOf ?? Date()).timeIntervalSince($0)) }
    }

    /// The data is older than `staleAfter`, or the feeds are resting and this is the last list.
    func isStale(at now: Date? = nil) -> Bool {
        guard !flights.isEmpty else { return false }
        if let r = restingUntil, r > (now ?? asOf ?? Date()) { return true }
        return (dataAge(at: now) ?? 0) > Self.staleAfter
    }

    /// "Updated 3 min ago", or "Feeds resting until 18:40" while every feed is rate limited; nil
    /// while the data is fresh.
    func staleNote(at now: Date? = nil) -> String? {
        guard isStale(at: now) else { return nil }
        let at = now ?? asOf ?? Date()
        if let r = restingUntil, r > at { return "Feeds resting until \(r.formatted(date: .omitted, time: .shortened))" }
        return Self.updatedAgo(dataAge(at: now) ?? 0)
    }

    /// "Updated 1 min ago", "Updated 25 min ago", "Updated 2 h ago".
    static func updatedAgo(_ age: TimeInterval) -> String {
        let minutes = max(1, Int(age / 60))
        return minutes < 120 ? "Updated \(minutes) min ago" : "Updated \(minutes / 60) h ago"
    }
}

// MARK: - API wire formats

enum Altitude: Decodable {
    case ground, feet(Int)
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Double.self) { self = .feet(Int(n)) } else { self = .ground }
    }
}

/// readsb-style response. adsb.lol names the list `ac`, adsb.fi names it `aircraft`.
struct ADSBResponse: Decodable {
    let ac: [ADSBAircraft]?
    /// The response time: Unix seconds (adsb.fi) or milliseconds (adsb.lol).
    let now: Double?
    private enum CodingKeys: String, CodingKey { case ac, aircraft, now }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ac = c.value(.ac, nil) ?? c.value(.aircraft, nil)
        now = c.value(.now, nil)
    }

    /// `now` in Unix seconds, or nil when absent or implausible (in the future of `received`).
    static func seconds(_ now: Double?, received: Date) -> TimeInterval? {
        guard let now, now.isFinite, now > 0 else { return nil }
        let s = now > 100_000_000_000 ? now / 1000 : now
        return s > received.timeIntervalSince1970 + 30 ? nil : s
    }

    /// The aircraft with positions, each with its position time (from `now`, else `received`).
    func flights(received: Date = Date()) -> [Flight] {
        let base = Self.seconds(now, received: received) ?? received.timeIntervalSince1970
        return (ac ?? []).compactMap { Flight(adsb: $0, now: base) }
    }
}
struct ADSBAircraft: Decodable {
    let hex: String
    let flight: String?
    let r: String?
    let t: String?
    let alt_baro: Altitude?
    let gs: Double?
    let track: Double?
    let lat: Double?
    let lon: Double?
    let dst: Double?
    let dir: Double?
    let baro_rate: Double?
    let geom_rate: Double?
    let squawk: String?
    /// Seconds since the position (`seen_pos`) or any message (`seen`) was received.
    var seen_pos: Double? = nil
    var seen: Double? = nil
}

private struct DBRouteResponse: Decodable { let response: Inner
    struct Inner: Decodable { let flightroute: Route }
    struct Route: Decodable {
        let callsign_iata: String?
        let airline: Airline?
        let origin: DBAirport
        let destination: DBAirport
    }
    struct Airline: Decodable { let name: String; let iata: String? }
}
private struct DBAirport: Decodable {
    let iata_code: String?; let icao_code: String; let municipality: String?
    let latitude: Double; let longitude: Double
    var airport: Airport { Airport(code: iata_code ?? icao_code, city: municipality ?? "", lat: latitude, lon: longitude) }
}
private struct DBAircraftResponse: Decodable { let response: Inner
    struct Inner: Decodable { let aircraft: Aircraft }
    struct Aircraft: Decodable { let type: String?; let manufacturer: String?; let registered_owner: String? }
}

// MARK: - Live data service

/// A nearby-aircraft list and what's needed to present it honestly.
struct NearbyResult: Equatable {
    /// The flights (for `nearbyResult`, the nearest `limit`, enriched).
    var flights: [Flight]
    /// Every aircraft in range after the GA filter, before the limit.
    var total: Int
    /// When the list was fetched from its source (a cached or fallback list keeps its own time).
    var time: Date
    /// Set when every public feed is rate limited and this is the last list seen (or nothing new).
    var restingUntil: Date? = nil
}

/// Why the public feeds gave no data.
enum FeedError: Error, Equatable, LocalizedError {
    /// Every public feed is rate limited (paused in `ApiBudget`) until this time; none was asked.
    case resting(until: Date)

    var restingUntil: Date? {
        if case .resting(let until) = self { return until }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .resting(let until): "Feeds resting until \(until.formatted(date: .omitted, time: .shortened))"
        }
    }

    /// The panel and widget status ("Title — Detail", see `PanelNotice`) for a failed fetch.
    static func status(for error: Error) -> String {
        if let until = (error as? FeedError)?.restingUntil {
            return "Feeds resting until \(until.formatted(date: .omitted, time: .shortened)) — The flight data services asked FlightDesk to slow down"
        }
        return "Can’t reach flight data — Retrying in a couple of minutes"
    }
}

enum FlightService {
    /// Every internet request (app and widget) goes through this session or one made by
    /// `Net.session`, so it carries the same User-Agent, timeouts and request accounting.
    static let session = Net.session()

    /// Live aircraft around a point (adsb.lol, real-time ADS-B/MLAT), enriched with aircraft model
    /// and a route checked against the live position, any cached recorded track and any stored
    /// route correction (see `verifiedRoute`), plus any diversion or return.
    static func nearby(lat: Double, lon: Double, radiusNM: Int, includeGA: Bool,
                       limit: Int = 12, enrich: Int = 10, use: FeedPacing.Use = .ambient) async throws -> [Flight] {
        try await nearbyResult(lat: lat, lon: lon, radiusNM: radiusNM, includeGA: includeGA,
                               limit: limit, enrich: enrich, use: use).flights
    }

    /// What `nearby` shows, plus how many aircraft are really in range, when the data is from and
    /// whether the feeds are resting (see `NearbyResult`).
    static func nearbyResult(lat: Double, lon: Double, radiusNM: Int, includeGA: Bool,
                             limit: Int = 12, enrich: Int = 10, use: FeedPacing.Use = .ambient) async throws -> NearbyResult {
        let all = try await allNearbyResult(lat: lat, lon: lon, radiusNM: radiusNM, use: use)
        let inRange = all.flights
            .filter { includeGA || $0.looksLikeAirline }
            .sorted { $0.distance < $1.distance }
        var list = Array(inRange.prefix(limit))

        await withTaskGroup(of: (Int, RouteResolution, AircraftInfo?).self) { group in
            for i in list.indices.prefix(enrich) {
                let f = list[i]
                group.addTask {
                    let scheduled = f.looksLikeAirline ? await LookupCache.shared.route(f.callsign) : nil
                    let aircraft = await LookupCache.shared.aircraft(f.id)
                    return (i, await verifiedRoute(scheduled, for: f), aircraft)
                }
            }
            for await (i, r, a) in group {
                list[i].route = r.route
                list[i].pathSituation = r.situation
                list[i].aircraft = a
            }
        }
        await LookupCache.shared.save()
        await AirlineLogos.prefetch(Set(list.compactMap(\.logoKey)))
        fdLog.info("Fetched \(list.count) of \(inRange.count) flights within \(radiusNM) nm")
        return NearbyResult(flights: list, total: inRange.count, time: all.time, restingUntil: all.restingUntil)
    }

    /// Every aircraft within the radius, nearest first (see `allNearbyResult`).
    static func allNearby(lat: Double, lon: Double, radiusNM: Int, use: FeedPacing.Use = .ambient) async throws -> [Flight] {
        try await allNearbyResult(lat: lat, lon: lon, radiusNM: radiusNM, use: use).flights
    }

    /// Every aircraft within the radius, nearest first: from the user's own receiver when enabled,
    /// otherwise (or as fallback) the user's FlightDesk server, then the internet feeds. Shared
    /// between the app and the widget for a few seconds so they don't download the same thing twice.
    /// When every source fails, the last list for the area (up to 10 minutes old) is returned with
    /// its real time, and `restingUntil` set if the feeds are rate limited.
    ///
    /// A list from a feed with a daily allowance (adsb.lol) is reused for longer, depending on `use`
    /// and how much of today's allowance is left (see `FeedPacing`).
    static func allNearbyResult(lat: Double, lon: Double, radiusNM: Int, use: FeedPacing.Use = .ambient) async throws -> NearbyResult {
        let receiver = ReceiverSettings.current
        // Privacy: only a coarse position (2 decimals ≈ 1 km) ever leaves the Mac; the receiver gets none.
        // The source mode is part of the key so a source switch takes effect at once and
        // "receiver only" never shows a list from the internet.
        let key = String(format: "%.2f,%.2f,%d", lat, lon, radiusNM) + receiver.cacheTag + FeedSettings.cacheTag
        if let cached = NearbyCache.read(key: key, maxAge: FeedPacing.ceiling),
           FeedPacing.isFresh(time: cached.time, source: cached.source, use: use, counts: ApiBudget.counts) {
            if let source = cached.source { await FeedHealth.shared.served(source, at: cached.time) }
            return NearbyResult(flights: cached.flights, total: cached.flights.count, time: cached.time)
        }
        let list: [Flight]
        let source: DataSource
        do {
            (list, source) = try await nearbyFromSources(lat: lat, lon: lon, radiusNM: radiusNM, receiver: receiver,
                                                         server: FlightDeskServer.shared, local: {
                try await ReceiverFeed.nearby(lat: lat, lon: lon, radiusNM: radiusNM, settings: receiver)
            }, feeds: {
                let (data, feed) = try await LiveFeed.fetchWithSource { $0.pointURL(lat: lat, lon: lon, radiusNM: radiusNM) }
                let flights = try JSONDecoder().decode(ADSBResponse.self, from: data).flights()
                    .sorted { $0.distance < $1.distance }
                return (flights, feed)
            })
        } catch {
            // Every source failed: keep showing recent data, with its real time, rather than an empty board.
            let resting = (error as? FeedError)?.restingUntil
            if let stale = NearbyCache.read(key: key, maxAge: NearbyCache.fallbackAge) {
                return NearbyResult(flights: stale.flights, total: stale.flights.count, time: stale.time, restingUntil: resting)
            }
            throw error
        }
        let now = Date()
        NearbyCache.write(list, key: key, source: source, now: now)
        return NearbyResult(flights: list, total: list.count, time: now)
    }

    /// The order positions are asked for in: the user's receiver (`local`) as `ReceiverFeed.route`
    /// decides, then the FlightDesk server, then the public feeds. The server is skipped silently
    /// when it is off, backing off or fails.
    static func nearbyFromSources(lat: Double, lon: Double, radiusNM: Int, receiver: ReceiverSettings,
                                  server: FlightDeskServer,
                                  local: () async throws -> [Flight],
                                  feeds: () async throws -> ([Flight], LiveFeed)) async throws -> ([Flight], DataSource) {
        var source = DataSource.receiver
        let list = try await ReceiverFeed.route(receiver, local: local, internet: {
            if let flights = await server.nearby(lat: lat, lon: lon, radiusNM: radiusNM) {
                source = .server
                await FeedHealth.shared.served(.server)
                return flights
            }
            let (flights, feed) = try await feeds()
            source = .feed(feed)
            return flights
        }) ?? []
        return (list, source)
    }

    // MARK: Route plausibility — reject stale/reused-callsign routes using the live position.

    /// Altitude from which an aircraft counts as cruising for the tighter heading check.
    static let cruiseAltitudeFt = 25_000

    static func isPlausible(_ r: RouteInfo, for f: Flight) -> Bool {
        let total = gcDistance(r.from.lat, r.from.lon, r.to.lat, r.to.lon)
        let fromOrigin = gcDistance(r.from.lat, r.from.lon, f.lat, f.lon)
        let toDest = gcDistance(f.lat, f.lon, r.to.lat, r.to.lon)
        // Near either airport anything goes (departures/arrivals manoeuvre).
        if fromOrigin < 40 || toDest < 40 { return true }
        // Must be roughly between the two airports, close to the great-circle path.
        let detour = fromOrigin + toDest - total
        guard detour < max(80, total * 0.15) else { return false }
        // And heading toward the destination: closely in cruise far from both airports (an
        // airliner there flies almost straight at it), loosely otherwise (climb-out, vectors).
        if let track = f.track {
            let cruising = f.altitude >= cruiseAltitudeFt && fromOrigin > 150 && toDest > 150
            if angleBetween(track, initialBearing(f.lat, f.lon, r.to.lat, r.to.lon)) > (cruising ? 60 : 100) { return false }
        }
        return true
    }

    /// The smaller angle between two directions in degrees (0…180).
    static func angleBetween(_ a: Double, _ b: Double) -> Double {
        abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    private static func rad(_ d: Double) -> Double { d * .pi / 180 }

    /// Great-circle distance in nautical miles.
    static func gcDistance(_ la1: Double, _ lo1: Double, _ la2: Double, _ lo2: Double) -> Double {
        let a = sin(rad(la2 - la1) / 2) * sin(rad(la2 - la1) / 2)
            + cos(rad(la1)) * cos(rad(la2)) * sin(rad(lo2 - lo1) / 2) * sin(rad(lo2 - lo1) / 2)
        return 2 * 3440.065 * atan2(sqrt(a), sqrt(1 - a))
    }

    static func initialBearing(_ la1: Double, _ lo1: Double, _ la2: Double, _ lo2: Double) -> Double {
        let y = sin(rad(lo2 - lo1)) * cos(rad(la2))
        let x = cos(rad(la1)) * sin(rad(la2)) - sin(rad(la1)) * cos(rad(la2)) * cos(rad(lo2 - lo1))
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    // MARK: Lookups (adsbdb). Second value = definitive answer (safe to cache).

    /// An adsbdb answer from the FlightDesk server (which proxies adsbdb with the same body and
    /// status) when it's in use, else from adsbdb directly.
    private static func adsbdb(server path: [String], direct url: URL) async -> (Data, Int)? {
        if let r = await FlightDeskServer.shared.get(path) { return (r.data, r.status) }
        // adsbdb answered 429 recently (here or in the other process): don't ask it again yet.
        guard ApiBudget.isAvailable(.adsbdb) else { return nil }
        guard let (data, resp) = try? await session.boundedData(from: url) else { return nil }
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func fetchRoute(_ callsign: String) async -> (RouteInfo?, Bool) {
        guard let cs = AircraftID.callsign(callsign),
              let url = RemoteURL.make("https://api.adsbdb.com/v0/callsign", [cs]) else { return (nil, true) }
        guard let (data, code) = await adsbdb(server: ["v1", "route", cs], direct: url) else { return (nil, false) }
        guard let r = try? JSONDecoder().decode(DBRouteResponse.self, from: data).response.flightroute else {
            return (nil, code == 200 || code == 404)
        }
        return (RouteInfo(airline: r.airline?.name, flightNo: r.callsign_iata, airlineCode: r.airline?.iata,
                          from: r.origin.airport, to: r.destination.airport), true)
    }

    static func fetchAircraft(_ hex: String) async -> (AircraftInfo?, Bool) {
        // Non-ICAO ("~…") addresses don't identify an airframe.
        guard let id = AircraftID.hex(hex, allowNonICAO: false),
              let url = RemoteURL.make("https://api.adsbdb.com/v0/aircraft", [id]) else { return (nil, true) }
        guard let (data, code) = await adsbdb(server: ["v1", "aircraft", id], direct: url) else { return (nil, false) }
        guard let a = try? JSONDecoder().decode(DBAircraftResponse.self, from: data).response.aircraft else {
            return (nil, code == 200 || code == 404)
        }
        let model = [a.manufacturer, a.type].compactMap { $0 }.joined(separator: " ")
        return (AircraftInfo(model: model.isEmpty ? nil : model, owner: a.registered_owner), true)
    }

    // MARK: Geocoding

    /// Resolves "City", "Airport name" or "lat, lon" to coordinates. Results are cached.
    static func resolve(_ text: String) async -> (lat: Double, lon: Double, name: String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let key = t.lowercased()
        if let c = GeocodeCache.lookup(key) { return (c.lat, c.lon, c.name) }
        var result: (lat: Double, lon: Double, name: String)?
        let parts = t.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 2, let la = parts[0], let lo = parts[1], abs(la) <= 90, abs(lo) <= 180 {
            result = (la, lo, await placeName(lat: la, lon: lo))
        } else if let m = try? await CLGeocoder().geocodeAddressString(t).first, let loc = m.location {
            result = (loc.coordinate.latitude, loc.coordinate.longitude, m.locality ?? m.name ?? t)
        }
        if let r = result { GeocodeCache.store(key, GeocodeCache.Entry(lat: r.lat, lon: r.lon, name: r.name, at: Date())) }
        return result
    }

    static func placeName(lat: Double, lon: Double) async -> String {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon))
        return marks?.first?.locality ?? String(format: "%.2f, %.2f", lat, lon)
    }
}

// MARK: - Persistent lookup cache (shared file in the app-group container)

actor LookupCache {
    static let shared = LookupCache()

    /// A route lookup: the route (nil = none) and whether the answer is definitive (safe to cache).
    typealias RouteFetch = @Sendable (String) async -> (RouteInfo?, Bool)
    typealias AircraftFetch = @Sendable (String) async -> (AircraftInfo?, Bool)

    struct Entry<T: Codable>: Codable { var value: T?; var at: Date }
    struct Store: Codable {
        var routes: [String: Entry<RouteInfo>] = [:]
        var aircraft: [String: Entry<AircraftInfo>] = [:]
        /// Route verdicts from recorded tracks, by callsign.
        var corrections: [String: RouteCorrection] = [:]
    }

    private var store: Store?
    /// Modification date of the file when last read, so the other process's writes are picked up.
    private var loadedStamp: Date?
    private var dirty = false
    private let url: URL
    private let fetchRoute: RouteFetch
    private let fetchAircraft: AircraftFetch
    private let now: @Sendable () -> Date

    /// Lookups in flight, by "r:<callsign>" / "a:<hex>": a second request for the same key joins
    /// the first instead of asking adsbdb again (the panel, radar and pump often overlap).
    private var routeTasks: [String: Task<RouteInfo?, Never>] = [:]
    private var aircraftTasks: [String: Task<AircraftInfo?, Never>] = [:]
    /// Back-off after answers that weren't definitive (adsbdb down, timing out, 5xx or 429):
    /// no lookups until `backoffUntil`, doubling from `baseBackoff` up to `maxBackoff`.
    private var failures = 0
    private(set) var backoffUntil: Date?
    static let baseBackoff: TimeInterval = 30
    static let maxBackoff: TimeInterval = 1_800
    /// Lookups that actually reached the fetcher (tests).
    private(set) var fetchCount = 0

    init(url: URL = Shared.containerURL.appendingPathComponent("lookup-cache-v2.json"),
         fetchRoute: @escaping RouteFetch = { await FlightService.fetchRoute($0) },
         fetchAircraft: @escaping AircraftFetch = { await FlightService.fetchAircraft($0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        self.fetchRoute = fetchRoute
        self.fetchAircraft = fetchAircraft
        self.now = now
    }

    private var isBackingOff: Bool { backoffUntil.map { now() < $0 } ?? false }

    private func noteAnswer(definitive: Bool) {
        if definitive {
            failures = 0
            backoffUntil = nil
        } else {
            failures += 1
            let wait = min(Self.maxBackoff, Self.baseBackoff * pow(2, Double(min(failures - 1, 10))))
            backoffUntil = now().addingTimeInterval(wait)
            fdLog.info("adsbdb lookups paused for \(Int(wait)) s")
        }
    }

    private var fileStamp: Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Reads the file on first use, and again (merged with unsaved entries) whenever the other
    /// process has written it since, so a correction made in the app reaches a running widget.
    private func load() {
        let stamp = fileStamp
        guard store == nil || stamp != loadedStamp else { return }
        let disk = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
        store = store.map { Self.merge($0, disk) } ?? disk
        loadedStamp = stamp
    }

    func route(_ callsign: String) async -> RouteInfo? {
        guard let callsign = AircraftID.callsign(callsign) else { return nil }
        load()
        if let e = store?.routes[callsign], now().timeIntervalSince(e.at) < 6 * 3600 { return e.value }
        if let running = routeTasks[callsign] { return await running.value }
        guard !isBackingOff else { return nil }
        let fetch = fetchRoute
        fetchCount += 1
        let task = Task { () -> (RouteInfo?, Bool) in await fetch(callsign) }
        let joined = Task { await task.value.0 }
        routeTasks[callsign] = joined
        let (v, definitive) = await task.value
        routeTasks[callsign] = nil
        noteAnswer(definitive: definitive)
        if definitive { record(route: v, for: callsign, at: now()) }
        return v
    }

    /// The cached route for this callsign, if one is cached and current. Never fetches.
    func cachedRoute(_ callsign: String) -> RouteInfo? {
        guard let callsign = AircraftID.callsign(callsign) else { return nil }
        load()
        guard let e = store?.routes[callsign], Date().timeIntervalSince(e.at) < 6 * 3600 else { return nil }
        return e.value
    }

    /// Stores a route answer (nil = "no route") to be written on the next `save()`.
    func record(route: RouteInfo?, for callsign: String, at date: Date = Date()) {
        load()
        store?.routes[callsign] = Entry(value: route, at: date)
        dirty = true
    }

    /// The stored route correction for this callsign, if it's about this aircraft and still current.
    func correction(callsign: String, hex: String, now: Date = Date()) -> RouteCorrection? {
        guard let callsign = AircraftID.callsign(callsign) else { return nil }
        load()
        return store?.corrections[callsign].flatMap { $0.applies(to: hex, now: now) ? $0 : nil }
    }

    /// Stores a route correction to be written on the next `save()`. Returns false when the same
    /// verdict was already stored.
    @discardableResult
    func record(correction: RouteCorrection, for callsign: String) -> Bool {
        guard let callsign = AircraftID.callsign(callsign) else { return false }
        load()
        if let old = store?.corrections[callsign], old.applies(to: correction.hex, now: correction.at),
           old.origin.code == correction.origin.code { return false }
        store?.corrections[callsign] = correction
        dirty = true
        return true
    }

    func aircraft(_ hex: String) async -> AircraftInfo? {
        guard let hex = AircraftID.hex(hex, allowNonICAO: false) else { return nil }
        load()
        if let e = store?.aircraft[hex], now().timeIntervalSince(e.at) < 30 * 86400 { return e.value }
        if let running = aircraftTasks[hex] { return await running.value }
        guard !isBackingOff else { return nil }
        let fetch = fetchAircraft
        fetchCount += 1
        let task = Task { () -> (AircraftInfo?, Bool) in await fetch(hex) }
        let joined = Task { await task.value.0 }
        aircraftTasks[hex] = joined
        let (v, definitive) = await task.value
        aircraftTasks[hex] = nil
        noteAnswer(definitive: definitive)
        if definitive { store?.aircraft[hex] = Entry(value: v, at: now()); dirty = true }
        return v
    }

    /// Writes new lookups, merged with whatever the other process (app or widget) saved meanwhile,
    /// so neither overwrites the other's entries.
    func save() {
        guard dirty, let mine = store else { return }
        var merged = mine
        SharedFile.update(url) { data in
            let disk = data.flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
            merged = Self.pruned(Self.merge(mine, disk))
            return try? JSONEncoder().encode(merged)
        }
        store = merged
        loadedStamp = fileStamp
        dirty = false
    }

    /// Union of two stores; where both have a key, the newer entry wins.
    static func merge(_ a: Store, _ b: Store) -> Store {
        func newer<T>(_ x: Entry<T>, _ y: Entry<T>) -> Entry<T> { x.at >= y.at ? x : y }
        return Store(routes: a.routes.merging(b.routes, uniquingKeysWith: newer),
                     aircraft: a.aircraft.merging(b.aircraft, uniquingKeysWith: newer),
                     corrections: a.corrections.merging(b.corrections) { x, y in x.at >= y.at ? x : y })
    }

    /// Keeps the most recent entries once a table grows past its limit, and drops expired corrections.
    static func pruned(_ s: Store, now: Date = Date()) -> Store {
        func newest<T>(_ d: [String: Entry<T>], over limit: Int, keep: Int) -> [String: Entry<T>] {
            guard d.count > limit else { return d }
            return Dictionary(uniqueKeysWithValues: d.sorted { $0.value.at > $1.value.at }.prefix(keep).map { ($0.key, $0.value) })
        }
        return Store(routes: newest(s.routes, over: 1500, keep: 1000),
                     aircraft: newest(s.aircraft, over: 3000, keep: 2000),
                     corrections: s.corrections.filter { now.timeIntervalSince($0.value.at) < RouteCorrection.lifetime })
    }
}

extension LookupCache.Store {
    /// Missing tables (files written by older versions) decode as empty, keeping the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(routes: c.value(.routes, [:]), aircraft: c.value(.aircraft, [:]), corrections: c.value(.corrections, [:]))
    }
}

// MARK: - Geocoding cache

/// Place searches resolved to coordinates (app and widget "Location" option), most recent ~200 kept.
enum GeocodeCache {
    struct Entry: Codable, Equatable { var lat: Double; var lon: Double; var name: String; var at: Date }

    static let key = "geocode.v1"
    static let maxEntries = 200

    static func lookup(_ query: String, defaults: UserDefaults = Shared.defaults) -> Entry? {
        migrateLegacyKeys(defaults)
        return load(defaults)[query]
    }

    static func store(_ query: String, _ entry: Entry, defaults: UserDefaults = Shared.defaults) {
        var all = load(defaults)
        all[query] = entry
        if all.count > maxEntries {
            all = Dictionary(uniqueKeysWithValues: all.sorted { $0.value.at > $1.value.at }.prefix(maxEntries).map { ($0.key, $0.value) })
        }
        defaults.set(try? JSONEncoder().encode(all), forKey: key)
    }

    private static func load(_ defaults: UserDefaults) -> [String: Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// Earlier versions stored each search under its own unbounded "geo:<text>" key.
    private static func migrateLegacyKeys(_ defaults: UserDefaults) {
        guard !defaults.bool(forKey: "geocode.migrated") else { return }
        for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("geo:") { defaults.removeObject(forKey: k) }
        defaults.set(true, forKey: "geocode.migrated")
    }
}

// MARK: - Sample data (widget gallery previews, settings preview)

extension PanelModel {
    static let sample: PanelModel = {
        func f(_ id: String, _ cs: String, _ t: String, _ alt: Int, _ vr: Double, _ gs: Double, _ d: Double, _ b: Double,
               _ route: RouteInfo?, _ model: String?) -> Flight {
            let json = """
            {"hex":"\(id)","flight":"\(cs)","r":"N\(id)","t":"\(t)","alt_baro":\(alt),"gs":\(gs),"lat":39.7,"lon":-104.9,"dst":\(d),"dir":\(b),"baro_rate":\(vr)}
            """
            var fl = Flight(adsb: try! JSONDecoder().decode(ADSBAircraft.self, from: Data(json.utf8)))!
            fl.route = route
            fl.aircraft = AircraftInfo(model: model, owner: route?.airline)
            return fl
        }
        let sea = Airport(code: "SEA", city: "Seattle", lat: 47.4, lon: -122.3)
        let jfk = Airport(code: "JFK", city: "New York", lat: 40.6, lon: -73.8)
        let ord = Airport(code: "ORD", city: "Chicago", lat: 41.9, lon: -87.9)
        let lhr = Airport(code: "LHR", city: "London", lat: 51.5, lon: -0.46)
        let den = Airport(code: "DEN", city: "Denver", lat: 39.8, lon: -104.7)
        let bos = Airport(code: "BOS", city: "Boston", lat: 42.4, lon: -71.0)
        return PanelModel(flights: [
            f("a1b2c3", "DAL1342", "A321", 12_450, 1800, 312, 4.2, 95,
              RouteInfo(airline: "Delta Air Lines", flightNo: "DL1342", airlineCode: "DL", from: sea, to: jfk), "Airbus A321-211"),
            f("a2b3c4", "UAL960", "B789", 36_000, 0, 488, 11.8, 40,
              RouteInfo(airline: "United Airlines", flightNo: "UA960", airlineCode: "UA", from: ord, to: lhr), "Boeing 787 9"),
            f("a3b4c5", "SWA2210", "B38M", 7_200, -1400, 260, 14.5, 160,
              RouteInfo(airline: "Southwest Airlines", flightNo: "WN2210", airlineCode: "WN", from: den, to: ord), "Boeing 737 MAX 8"),
            f("a4b5c6", "JBU488", "A220", 24_100, 900, 401, 19.3, 300,
              RouteInfo(airline: "JetBlue", flightNo: "B6488", airlineCode: "B6", from: bos, to: den), "Airbus A220-300"),
            f("a5b6c7", "N172SP", "C172", 3_500, 0, 105, 21.0, 220, nil, "Cessna 172S"),
        ], placeName: "Denver", radiusNM: 25, updated: Date())
    }()
}


// MARK: - Airline logos

// AppKit/ImageIO are only needed here: SVG logos are rasterized to PNG once (macOS only; iOS has no
// public SVG decoder, so it uses the PNG sources), and every logo is checked for a transparent
// background before it is cached.
#if os(macOS)
import AppKit
#endif
import ImageIO

extension Flight {
    /// ICAO airline designator from an airline-style callsign ("SWA2210" → "SWA"). Known even
    /// when no route has been verified.
    var airlineICAO: String? { looksLikeAirline ? String(callsign.prefix(3)).uppercased() : nil }
    /// Which airline logo to show for this flight.
    var logoKey: AirlineLogos.Key? { AirlineLogos.Key(icao: airlineICAO, iata: airlineCode) }
}

/// Transparent-background airline logos, downloaded once into the shared container so the widget
/// can draw them synchronously. Only airline codes are ever sent, never a location.
///
/// Sources, tried in order until one has a usable logo (see `sources(for:slug:flavor:rasterizesSVG:)`):
/// 1. Soaring Symbols (curated SVG icons, by ICAO or IATA via its MIT-licensed catalog), via jsDelivr.
/// 2. Jxck-S/airline-logos on GitHub (transparent PNG logos by ICAO, two sets), via jsDelivr
///    with raw.githubusercontent.com as a fallback. GitHub build only.
/// 3. sexym0nk3y/airline-logos on GitHub (PNG logos by ICAO), same hosts. GitHub build only.
/// 4. Kiwi.com's public logo CDN (by IATA). GitHub build only.
/// The App Store build uses only the openly licensed Soaring Symbols icons; airlines without one
/// get the airline-code tile. Everything except the curated icons must pass `isUsable` (a
/// transparent background), so square tiles, placeholders and blank images are skipped.
enum AirlineLogos {
    /// An airline to look up: its ICAO designator (preferred) and/or IATA code.
    struct Key: Hashable, Sendable {
        let icao: String?
        let iata: String?

        init?(icao: String?, iata: String?) {
            let icao = icao?.uppercased(), iata = iata?.uppercased()
            self.icao = icao.flatMap { $0.count == 3 && $0.allSatisfy(\.isLetter) && $0.allSatisfy(\.isASCII) ? $0 : nil }
            self.iata = iata.flatMap { $0.count == 2 && $0.allSatisfy { ($0.isLetter || $0.isNumber) && $0.isASCII } ? $0 : nil }
            if self.icao == nil && self.iata == nil { return nil }
        }

        /// The cache file name (and the `code` passed to `AirlineLogo`).
        var id: String { icao ?? iata ?? "" }
    }

    private static var dir: URL { Shared.containerURL.appendingPathComponent("logos-v2", isDirectory: true) }
    private static var legacyDir: URL { Shared.containerURL.appendingPathComponent("logos", isDirectory: true) }
    private static let maxAge: TimeInterval = 30 * 86_400
    private static let missAge: TimeInterval = 7 * 86_400
    /// Longest side of a cached logo, in pixels.
    private static let side = 128

    /// Images the sources serve for airlines they don't really have (SHA-256 of the file).
    private static let placeholders: Set<String> = [
        "53545c0ed6a76040fb5afe0af343ff29feb7545fceae2caaa0680c711c95657b",   // Kiwi: grey plane
        "1fe23e6d0b1ae8e9a8b8102f7dde086e9e3dd4de6a82f5ee73fa4616fd820855",   // Kiwi: "K" badge
        "10cb7d062c8cb9098ebaa9e17e6ce29d9d6faad9f49597ee49293bc78f66556f",   // Jxck-S: blue/green square
        "c893c140ac2e42bfea1f787471fc6a8e708d32afbcb60d581b9ccad54270e17f",   // Jxck-S: plain black disc
    ]

    private static func valid(_ id: String) -> Bool {
        (2...3).contains(id.count) && id.allSatisfy { ($0.isLetter || $0.isNumber) && $0.isASCII }
    }

    /// Where an airline's logo (by `Key.id`) is cached, whether or not it has been downloaded.
    static func path(for code: String?) -> URL? {
        guard let code = code?.uppercased(), valid(code) else { return nil }
        return dir.appendingPathComponent("\(code).png")
    }

    /// Local file for an airline's logo (by `Key.id`), if one has been downloaded.
    static func file(for code: String?) -> URL? {
        guard let u = path(for: code) else { return nil }
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    static func prefetch(_ keys: Set<Key>) async {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Drop the old solid-background logos — only inside our own app-group container, never a shared Caches folder.
        if !Shared.groupID.isEmpty, fm.fileExists(atPath: legacyDir.path) { try? fm.removeItem(at: legacyDir) }
        // One request per airline even if it's passed under several keys (e.g. with and without IATA).
        var byID: [String: Key] = [:]
        for k in keys where byID[k.id]?.iata == nil { byID[k.id] = k }
        await withTaskGroup(of: Void.self) { g in
            for key in byID.values { g.addTask { await fetch(key) } }
        }
    }

    private static func age(_ u: URL) -> TimeInterval? {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { -$0.timeIntervalSinceNow }
    }

    // MARK: Sources

    struct Candidate: Equatable {
        /// Mirrors of the same file, tried in order while they fail (not on 404).
        var urls: [URL]
        /// Curated SVG: rasterized, and trusted without the transparency check.
        var isSVG = false
    }

    /// GitHub logo repositories, pinned to a reviewed commit so the files can't change underneath us.
    /// Update by checking the repo and replacing the SHA (`git ls-remote https://github.com/<repo> HEAD`).
    static let pinnedRepos = [
        "Jxck-S/airline-logos": "e0b218991caef4832e0db911136173e8eead942a",
        "sexym0nk3y/airline-logos": "20b37a3d9833cb8521a9f4ab236ae28d6fe3573d",
    ]

    /// A file in a pinned GitHub repo, from jsDelivr with raw.githubusercontent.com as a fallback.
    private static func github(_ repo: String, _ folder: String, _ file: String) -> Candidate {
        guard let sha = pinnedRepos[repo] else { return Candidate(urls: []) }
        return Candidate(urls: [RemoteURL.make("https://cdn.jsdelivr.net/gh/\(repo)@\(sha)/\(folder)", [file]),
                                RemoteURL.make("https://raw.githubusercontent.com/\(repo)/\(sha)/\(folder)", [file])].compactMap { $0 })
    }

    private static func candidates(for key: Key) async -> [Candidate] {
        let slug = rasterizesSVG ? await SoaringSymbols.shared.slug(icao: key.icao, iata: key.iata) : nil
        return sources(for: key, slug: slug)
    }

    /// Where to look for an airline's logo, in order. `slug` is the airline's Soaring Symbols
    /// catalog entry, if it has one. The App Store build stops after Soaring Symbols.
    static func sources(for key: Key, slug: String?, flavor: BuildFlavor = .current,
                        rasterizesSVG: Bool = rasterizesSVG) -> [Candidate] {
        var list: [Candidate] = []
        if rasterizesSVG, let slug, let u = RemoteURL.make("\(SoaringSymbols.base)/dist/airlines", [slug, "icon.svg"]) {
            list.append(Candidate(urls: [u], isSVG: true))
        }
        guard flavor == .github else { return list }
        if let icao = key.icao {
            list.append(github("Jxck-S/airline-logos", "flightaware_logos", "\(icao).png"))
            list.append(github("Jxck-S/airline-logos", "radarbox_logos", "\(icao).png"))
            list.append(github("sexym0nk3y/airline-logos", "logos", "\(icao).png"))
        }
        if let iata = key.iata, let u = RemoteURL.make("https://images.kiwi.com/airlines/128x128", ["\(iata).png"]) {
            list.append(Candidate(urls: [u]))
        }
        return list
    }

    private enum Download { case data(Data), notFound, failed }

    private static func download(_ urls: [URL]) async -> Download {
        for url in urls {
            let data: Data, resp: URLResponse
            do {
                (data, resp) = try await FlightService.session.boundedData(from: url, limit: ResponseLimit.logo)
            } catch URLError.dataLengthExceedsMaximum {
                return .notFound            // an oversized file is never usable as a logo
            } catch {
                continue
            }
            guard let code = (resp as? HTTPURLResponse)?.statusCode else { continue }
            if code == 200 { return .data(data) }
            if code == 404 { return .notFound }
        }
        return .failed
    }

    private static func fetch(_ key: Key) async {
        let id = key.id
        guard valid(id) else { return }
        let png = dir.appendingPathComponent("\(id).png"), miss = dir.appendingPathComponent("\(id).none")
        if let a = age(png), a < maxAge { return }
        if let a = age(miss), a < missAge { return }
        // Only record a miss when every source answered; a network failure shouldn't hide logos for a week.
        var definitive = true
        for c in await candidates(for: key) {
            switch await download(c.urls) {
            case .data(let data):
                let out = c.isSVG ? rasterizedSVG(data) : (isUsable(data) ? trimmedPNG(data) : nil)
                if let out {
                    try? out.write(to: png, options: .atomic)
                    try? FileManager.default.removeItem(at: miss)
                    return
                }
            case .notFound: continue
            case .failed: definitive = false
            }
        }
        // An expired logo stays in place (still shown) if no source has a newer one.
        if definitive { try? Data().write(to: miss) }
    }

    // MARK: Image checks

    /// Whether downloaded PNG data is a real logo on a transparent background: not a known
    /// placeholder, transparent around the edges and corners, not blank, and not all white.
    /// Files over 1 MB or 1024 px a side are rejected before decoding (see `ImageGuard`).
    static func isUsable(_ data: Data) -> Bool {
        guard data.count >= 200, data.starts(with: [0x89, 0x50, 0x4E, 0x47]),
              !placeholders.contains(SHA256.hash(data: data).hex),
              let img = ImageGuard.thumbnail(data, ImageGuard.logo, maxPixel: side) else { return false }
        switch img.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let n = 64
        guard let px = rgba(img, width: n, height: n) else { return false }
        func alpha(_ x: Int, _ y: Int) -> UInt8 { px[(y * n + x) * 4 + 3] }
        // Corners (inset 2 px, past any anti-aliased border) must be see-through.
        guard [alpha(2, 2), alpha(n - 3, 2), alpha(2, n - 3), alpha(n - 3, n - 3)].allSatisfy({ $0 < 16 }) else { return false }
        var clear = 0, solid = 0, white = 0
        for i in 0..<(n * n) {
            let a = px[i * 4 + 3]
            if a < 16 { clear += 1 }
            if a > 128 {
                solid += 1
                // Premultiplied: near-white when every channel is close to alpha.
                if (0..<3).allSatisfy({ Int(px[i * 4 + $0]) * 10 >= Int(a) * 9 }) { white += 1 }
            }
        }
        let total = Double(n * n)
        return Double(clear) / total >= 0.15            // a background tile, not a logo
            && Double(solid) / total >= 0.03            // blank
            && Double(white) < Double(solid) * 0.9      // invisible on light backgrounds
    }

    /// An SVG rendered to PNG (longest side `side` px), so the widget only ever reads PNGs.
    /// Only plain SVG documents under 1 MB are accepted, so a raster image (or an entity bomb)
    /// served from an SVG URL never reaches the decoder.
    #if os(macOS)
    /// Whether this platform can turn the curated SVG icons into PNGs.
    static let rasterizesSVG = true

    static func rasterizedSVG(_ data: Data) -> Data? {
        guard ImageGuard.isPlainSVG(data), let img = NSImage(data: data),
              img.size.width > 0, img.size.height > 0 else { return nil }
        let k = CGFloat(side) / max(img.size.width, img.size.height)
        let w = max(1, Int((img.size.width * k).rounded())), h = max(1, Int((img.size.height * k).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage().flatMap(trimmed).flatMap(pngData)
    }
    #else
    /// iOS has no public SVG decoder, so the curated SVG icons are skipped (the PNG sources remain).
    static let rasterizesSVG = false

    static func rasterizedSVG(_ data: Data) -> Data? { nil }
    #endif

    /// PNG data downscaled to at most `side` px and with transparent margins cropped, so logos from
    /// different sources fill the same space.
    private static func trimmedPNG(_ data: Data) -> Data? {
        ImageGuard.thumbnail(data, ImageGuard.logo, maxPixel: side).flatMap(trimmed).flatMap(pngData)
    }

    private static func trimmed(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard let px = rgba(img, width: w, height: h) else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where px[(y * w + x) * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        // Rows in `px` run top-down, matching CGImage cropping coordinates.
        let pad = 1
        let r = CGRect(x: max(0, minX - pad), y: max(0, minY - pad),
                       width: min(w, maxX + pad + 1) - max(0, minX - pad),
                       height: min(h, maxY + pad + 1) - max(0, minY - pad))
        return img.cropping(to: r)
    }

    /// Premultiplied RGBA pixels, top row first.
    private static func rgba(_ img: CGImage, width: Int, height: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? px : nil
    }

    private static func pngData(_ img: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

/// The Soaring Symbols catalog (MIT-licensed data), reduced to code → slug and cached for a week.
actor SoaringSymbols {
    static let shared = SoaringSymbols()
    /// Pinned to an exact release so icons and the catalog only change when this line does.
    static let base = "https://cdn.jsdelivr.net/npm/soaring-symbols@0.6.1"
    private var loading: Task<[String: String], Never>?

    static let version = base.components(separatedBy: "@").last ?? ""
    /// Per-version, so a new pin doesn't reuse slugs from another release's catalog.
    private var file: URL { Shared.containerURL.appendingPathComponent("logos-v2/soaring-symbols-\(Self.version).json") }

    func slug(icao: String?, iata: String?) async -> String? {
        if loading == nil { loading = Task { await Self.load(from: file) } }
        guard let map = await loading?.value else { return nil }
        return icao.flatMap { map["ICAO:\($0)"] } ?? iata.flatMap { map["IATA:\($0)"] }
    }

    private static func load(from file: URL) async -> [String: String] {
        let cached = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { -$0.timeIntervalSinceNow } ?? .infinity
        if let cached, age < 7 * 86_400 { return cached }
        guard let url = RemoteURL.make("\(base)/dist/airlines.json"),
              let (data, resp) = try? await FlightService.session.boundedData(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return cached ?? [:] }
        let map = parse(data)
        if map.isEmpty { return cached ?? [:] }
        if let out = try? JSONEncoder().encode(map) { try? out.write(to: file, options: .atomic) }
        return map
    }

    /// Codes of active airlines that have a colour icon. A shared IATA code (a controlled duplicate)
    /// goes to the airline that holds it outright.
    static func parse(_ data: Data) -> [String: String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        let airlines = (obj as? [[String: Any]]) ?? ((obj as? [String: Any])?["airlines"] as? [[String: Any]]) ?? []
        var map: [String: String] = [:]
        for a in airlines {
            guard let slug = a["slug"] as? String, !slug.isEmpty,
                  slug.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
                  a["defunct"] as? Bool != true,
                  let icon = (a["assets"] as? [String: Any])?["icon"] as? [String: Any],
                  icon["color"] as? Bool == true else { continue }
            if let icao = (a["icao"] as? String)?.uppercased(), map["ICAO:\(icao)"] == nil { map["ICAO:\(icao)"] = slug }
            if let iata = (a["iata"] as? String)?.uppercased(), a["iata_duplicate"] as? Bool != true,
               map["IATA:\(iata)"] == nil { map["IATA:\(iata)"] = slug }
        }
        return map
    }
}

private extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

// MARK: - Deep links (widget → app)

/// flightdesk://flight/<icao-hex> opens the flight detail window in the app.
enum FlightLink {
    static let scheme = "flightdesk"

    /// The deep link for an aircraft, or nil when `hex` isn't a valid address (ids come from the feeds).
    static func url(for hex: String) -> URL? {
        guard let id = AircraftID.hex(hex) else { return nil }
        return URL(string: "\(scheme)://flight/\(id)")
    }

    /// The aircraft hex from a FlightDesk deep link, or nil for anything else.
    static func hex(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == "flight", url.pathComponents.count == 2 else { return nil }
        return AircraftID.hex(url.lastPathComponent)
    }
}

// MARK: - Live ADS-B feeds

/// Where a list of aircraft came from.
enum DataSource: Hashable, Codable, Sendable {
    /// The user's own ADS-B receiver (see `ReceiverFeed`).
    case receiver
    /// The user's own FlightDesk server (see `FlightDeskServer`).
    case server
    case feed(LiveFeed)

    var title: String {
        switch self {
        case .receiver: "Your receiver"
        case .server: "Your FlightDesk server"
        case .feed(let f): f.title
        }
    }
}

/// The source that served the most recent data, and when.
struct ServedSource: Equatable, Sendable {
    var source: DataSource
    var time: Date
}

/// Community ADS-B aggregators with the same readsb JSON format. Requests go to the first healthy
/// feed and fall back to the next, so a rate limit or outage on one doesn't blank the widget.
/// Which feeds are used, and in what order, depends on the build (see `order(flavor:adsbFiOptIn:)`).
enum LiveFeed: String, CaseIterable, Codable, Sendable {
    /// adsb.fi open data: about one request per second, no daily cap; personal, non-commercial use.
    case adsbFi
    /// adsb.lol (ODbL open data): 500 requests per day per address.
    case adsbLol

    /// The public feeds to use, in order, after the user's own receiver and FlightDesk server.
    /// - GitHub build: adsb.fi (no daily cap), then adsb.lol.
    /// - App Store build: adsb.lol only, unless the user opted in to adsb.fi in Settings › Sources;
    ///   then adsb.fi first (no daily cap, so adsb.lol's allowance is kept as the fallback).
    static func order(flavor: BuildFlavor, adsbFiOptIn: Bool) -> [LiveFeed] {
        switch flavor {
        case .github: [.adsbFi, .adsbLol]
        case .appStore: adsbFiOptIn ? [.adsbFi, .adsbLol] : [.adsbLol]
        }
    }

    /// The feeds this build uses with the user's current settings.
    static var enabled: [LiveFeed] { order(flavor: .current, adsbFiOptIn: FeedSettings.adsbFiOptIn) }

    /// The first enabled feed that isn't resting (rate limited or at its daily reserve), if any.
    static func leading(feeds: [LiveFeed] = enabled,
                        pausedUntil: (ApiService) -> Date? = { ApiBudget.pausedUntil($0) }) -> LiveFeed? {
        feeds.first { pausedUntil($0.service) == nil }
    }

    var title: String {
        switch self {
        case .adsbFi: "adsb.fi"
        case .adsbLol: "adsb.lol"
        }
    }

    /// The point query, with the position rounded to 2 decimals (about 1 km). Nil for an invalid position.
    func pointURL(lat: Double, lon: Double, radiusNM: Int) -> URL? {
        guard lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180, (1...250).contains(radiusNM) else { return nil }
        let la = String(format: "%.2f", lat), lo = String(format: "%.2f", lon), r = String(radiusNM)
        switch self {
        case .adsbFi: return RemoteURL.make("https://opendata.adsb.fi/api/v2", ["lat", la, "lon", lo, "dist", r])
        case .adsbLol: return RemoteURL.make("https://api.adsb.lol/v2/point", [la, lo, r])
        }
    }

    func hexURL(_ hex: String) -> URL? {
        guard let id = AircraftID.hex(hex) else { return nil }
        switch self {
        case .adsbFi: return RemoteURL.make("https://opendata.adsb.fi/api/v2/hex", [id])
        case .adsbLol: return RemoteURL.make("https://api.adsb.lol/v2/hex", [id])
        }
    }

    /// The rate-limit bucket this feed's requests count against.
    var service: ApiService { self == .adsbFi ? .adsbFi : .adsbLol }

    /// Fetches from the first feed that answers 200, skipping feeds that recently failed.
    static func fetch(_ url: (LiveFeed) -> URL?) async throws -> Data {
        try await fetchWithSource(url).data
    }

    /// Like `fetch`, also returning the feed that answered.
    ///
    /// Feeds paused in `ApiBudget` (rate limited, or at their daily reserve; shared with the other
    /// process) are never asked. When every feed is paused this throws `FeedError.resting` without
    /// a request. A 429 pauses that feed in `ApiBudget` at once, so the widget respects it too.
    static func fetchWithSource(_ url: (LiveFeed) -> URL?,
                                feeds: [LiveFeed] = enabled,
                                health: FeedHealth = .shared,
                                pausedUntil: (ApiService) -> Date? = { ApiBudget.pausedUntil($0) },
                                pause: (ApiService, TimeInterval) -> Void = { ApiBudget.pause($0, for: $1) },
                                load: (URL) async throws -> (Data, URLResponse) = { try await FlightService.session.boundedData(from: $0) })
        async throws -> (data: Data, feed: LiveFeed) {
        var lastError: Error = URLError(.cannotFindHost)
        let order = await health.order(feeds)
        let usable = order.filter { pausedUntil($0.service) == nil }
        if usable.isEmpty, let until = order.compactMap({ pausedUntil($0.service) }).min() {
            throw FeedError.resting(until: until)
        }
        for feed in usable {
            guard let u = url(feed) else { continue }
            do {
                let (data, resp) = try await load(u)
                let http = resp as? HTTPURLResponse
                let code = http?.statusCode ?? 0
                if code == 200 {
                    await health.succeeded(feed)
                    await health.served(.feed(feed))
                    return (data, feed)
                }
                if code == 429 {
                    // Rate limited: pause it for every process, for as long as it asks (default 30 min).
                    let wait = ApiBudget.pauseInterval(service: feed.service, status: code, headers: http?.allHeaderFields ?? [:]) ?? 1_800
                    pause(feed.service, wait)
                }
                await health.failed(feed, for: 120)
                lastError = URLError(.badServerResponse)
                fdLog.info("\(feed.rawValue, privacy: .public) answered \(code); trying the next feed")
            } catch {
                await health.failed(feed, for: 120)
                lastError = error
            }
        }
        // Every feed asked was rate limited just now.
        if let until = order.compactMap({ pausedUntil($0.service) }).min(), order.allSatisfy({ pausedUntil($0.service) != nil }) {
            throw FeedError.resting(until: until)
        }
        throw lastError
    }
}

/// Remembers (per process) which feeds failed recently so requests go straight to a working one,
/// and which source served the latest data.
actor FeedHealth {
    static let shared = FeedHealth()
    private var benchedUntil: [LiveFeed: Date] = [:]
    private var receiverBenchedUntil = Date.distantPast
    private(set) var lastServed: ServedSource?

    /// `feeds` (the build's enabled feeds, in preference order) with recently failed ones last.
    func order(_ feeds: [LiveFeed] = LiveFeed.enabled) -> [LiveFeed] {
        let now = Date()
        let healthy = feeds.filter { (benchedUntil[$0] ?? .distantPast) <= now }
        let benched = feeds.filter { !healthy.contains($0) }
        return healthy + benched   // still try benched feeds last rather than give up
    }
    func failed(_ feed: LiveFeed, for seconds: TimeInterval) { benchedUntil[feed] = Date().addingTimeInterval(seconds) }
    func succeeded(_ feed: LiveFeed) { benchedUntil[feed] = nil }

    func receiverIsHealthy() -> Bool { receiverBenchedUntil <= Date() }
    func receiverFailed(for seconds: TimeInterval) { receiverBenchedUntil = Date().addingTimeInterval(seconds) }
    func receiverSucceeded() { receiverBenchedUntil = .distantPast }

    func served(_ source: DataSource, at time: Date = Date()) {
        if let last = lastServed, last.time > time { return }
        lastServed = ServedSource(source: source, time: time)
    }
}

/// Recent nearby-aircraft lists in the shared container (one per area: position, radius and
/// source mode), so the app and widget reuse each other's downloads.
enum NearbyCache {
    struct Entry: Codable {
        var key: String
        var time: Date
        var flights: [Flight]
        /// Absent in entries written by older versions.
        var source: DataSource?
    }
    /// Areas kept (the app's own plus widgets with their own location or radius).
    static let maxEntries = 6
    /// The oldest list shown when every source fails (marked stale).
    static let fallbackAge: TimeInterval = 600
    static var defaultURL: URL { Shared.containerURL.appendingPathComponent("nearby-cache-v2.json") }

    /// The last decoded file, reused while its modification date and size are unchanged, so the
    /// many reads per refresh don't decode the whole file each time.
    private struct Memo {
        var url: URL
        var stamp: Date
        var size: Int
        var entries: [Entry]
    }
    private static var memo: Memo?
    private static let lock = NSLock()
    /// Times the file was decoded (tests).
    private(set) static var decodeCount = 0

    private static func stamp(of url: URL) -> (Date, Int)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = a[.modificationDate] as? Date else { return nil }
        return (date, (a[.size] as? NSNumber)?.intValue ?? 0)
    }

    static func entries(at url: URL) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        guard let (date, size) = stamp(of: url) else { memo = nil; return [] }
        if let m = memo, m.url == url, m.stamp == date, m.size == size { return m.entries }
        decodeCount += 1
        let list = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        memo = Memo(url: url, stamp: date, size: size, entries: list)
        return list
    }

    /// The most recent entry whatever its key (any position or radius), if it's recent enough.
    static func latest(maxAge: TimeInterval, at url: URL = defaultURL, now: Date = Date()) -> Entry? {
        entries(at: url).filter { now.timeIntervalSince($0.time) < maxAge }.max { $0.time < $1.time }
    }

    /// The entry for `key`, if it's recent enough.
    static func read(key: String, maxAge: TimeInterval, at url: URL = defaultURL, now: Date = Date()) -> Entry? {
        entries(at: url).first { $0.key == key && now.timeIntervalSince($0.time) < maxAge }
    }

    /// Stores `flights` for `key`, keeping other areas' entries (merged under a file coordinator
    /// so the app and widget don't drop each other's writes).
    static func write(_ flights: [Flight], key: String, source: DataSource? = nil, at url: URL = defaultURL, now: Date = Date()) {
        let entry = Entry(key: key, time: now, flights: flights, source: source)
        SharedFile.update(url) { data in
            var list = data.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
            list.removeAll { $0.key == key || now.timeIntervalSince($0.time) > 3_600 }
            list.append(entry)
            list = Array(list.sorted { $0.time > $1.time }.prefix(maxEntries))
            return try? JSONEncoder().encode(list)
        }
        // The next read decodes the file once more (the other process may have written since).
        lock.lock(); defer { lock.unlock() }
        if memo?.url == url { memo = nil }
    }
}
