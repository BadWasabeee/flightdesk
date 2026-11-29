// One route decision for every surface: the detail view, the main window, the panel, the menu bar,
// alerts and the widget all show the route this resolver picks. Pure logic plus a no-network
// wrapper that reads the shared lookup cache and any cached recorded track.

import Foundation

/// A verdict about a callsign's route, learned from a recorded track (detail view or the radar's
/// selected aircraft) and shared through the lookup cache so the list and widget agree with the
/// detail. It records where the flight really departed; a scheduled route from another origin is
/// then known to be stale.
struct RouteCorrection: Codable, Equatable {
    /// The aircraft (lowercase hex) the verdict is about; a callsign flown by another airframe is another flight.
    var hex: String
    /// Departure airport read from the recorded track.
    var origin: Airport
    /// When it was learned.
    var at: Date

    /// Longer than any flight, short enough not to carry over to the same callsign tomorrow.
    static let lifetime: TimeInterval = 12 * 3_600

    func applies(to hex: String, now: Date = Date()) -> Bool {
        self.hex == hex.lowercased() && now.timeIntervalSince(at) < Self.lifetime
    }
}

/// The route to show for a flight and how it was worked out.
struct RouteResolution: Equatable {
    var route: RouteInfo?
    /// Diversion or return, when the scheduled route still stands.
    var situation: FlightSituation?
    /// How the route was worked out, when it isn't simply the verified scheduled route.
    var note: String?
    /// The destination is a guess from the aircraft's descent.
    var destinationEstimated = false
}

enum RouteResolver {
    /// The departure airport and time of a recorded track that starts low (near the runway).
    static func departure(of track: FlightTrack) -> (airport: Airport, time: Date)? {
        guard let start = track.points.first, (track.startAltitudeFt ?? .infinity) < 3_000,
              let airport = AirportDB.nearest(to: start.point, within: 8) else { return nil }
        return (airport, start.time)
    }

    /// Picks the route to show: the scheduled route when it fits the live position and the known
    /// departure airport (keeping it during a diversion or return), else `hint` (a route the
    /// aircraft itself reported, e.g. over ACARS) when it fits them, else what the departure
    /// airport and the descent imply.
    ///
    /// When `hint` departs from the scheduled origin but names another destination, the
    /// aircraft's own report wins: the schedule is likely another leg of a multi-leg number.
    ///
    /// A diversion is only reported once its signal has held over `tracker.requiredSamples`
    /// consecutive samples of this aircraft, and is stated neutrally (`.landingElsewhere`) when
    /// the evidence is weak (see `FlightSituation.assess`). Pass `tracker: nil` to skip the
    /// persistence check (one-off checks and tests of the geometry alone).
    static func resolve(scheduled: RouteInfo?, flight f: Flight, departedFrom origin: Airport?,
                        hint: RouteInfo? = nil, tracker: SituationTracker? = .shared, now: Date = Date()) -> RouteResolution {
        var scheduled = scheduled
        var acarsNote: String?
        if let s = scheduled, let hint, let corrected = acarsCorrected(s, hint: hint, departedFrom: origin, flight: f) {
            scheduled = corrected
            acarsNote = "Destination reported by the aircraft over ACARS (the schedule said \(s.to.code))."
        }
        let evidence = FlightSituation.Evidence(departureConfirmed: origin != nil,
                                                acarsConfirmsDestination: hint != nil && hint?.to.code == scheduled?.to.code)
        var r = resolveScheduled(scheduled, flight: f, departedFrom: origin, evidence: evidence, tracker: tracker, now: now)
        if r.note == nil, r.route != nil { r.note = acarsNote }
        guard r.route == nil || r.destinationEstimated, let hint, hint.from.code != hint.to.code,
              origin == nil || origin?.code == hint.from.code, FlightService.isPlausible(hint, for: f) else { return r }
        return RouteResolution(route: hint, note: "Route reported by the aircraft over ACARS.")
    }

    /// `scheduled` with the destination the aircraft reported over ACARS, when the report agrees
    /// on the origin (and the recorded departure), disagrees on the destination, and fits the
    /// live position. Nil when there's nothing to correct.
    static func acarsCorrected(_ scheduled: RouteInfo, hint: RouteInfo, departedFrom origin: Airport?, flight f: Flight) -> RouteInfo? {
        guard hint.from.code == scheduled.from.code, hint.to.code != scheduled.to.code, hint.to.code != hint.from.code,
              origin == nil || origin?.code == hint.from.code else { return nil }
        var corrected = scheduled
        corrected.to = hint.to
        // Descending toward the reported destination counts even where the en-route geometry wouldn't.
        let landing = AirportDB.likelyDestination(for: f)?.code
        guard landing == hint.to.code || FlightService.isPlausible(corrected, for: f) else { return nil }
        return corrected
    }

    private static func resolveScheduled(_ scheduled: RouteInfo?, flight f: Flight, departedFrom origin: Airport?,
                                         evidence: FlightSituation.Evidence, tracker: SituationTracker?, now: Date) -> RouteResolution {
        if let r = scheduled, origin == nil || origin?.code == r.from.code {
            let raw = FlightSituation.path(for: f, route: r, departedFrom: origin)
            if let s = confirmed(raw, flight: f, route: r, evidence: evidence, tracker: tracker, now: now) {
                return RouteResolution(route: r, situation: s)
            }
            // An unconfirmed diversion signal keeps the route, as a confirmed one would.
            if raw != nil || FlightService.isPlausible(r, for: f) { return RouteResolution(route: r) }
            if origin != nil {
                return RouteResolution(route: r, note: "Departure airport matches the recorded track; the destination is from the airline schedule and isn’t confirmed.")
            }
            return RouteResolution()
        }
        tracker?.observe(hex: f.id, airport: nil, at: f.geoPoint, now: now)
        guard let origin else { return RouteResolution() }
        let lead = scheduled.map { "The scheduled route (\($0.from.code) → \($0.to.code)) doesn’t match the recorded track. " }
            ?? "No scheduled route. "
        if let dest = AirportDB.likelyDestination(for: f), dest.code != origin.code {
            return RouteResolution(route: RouteInfo(airline: scheduled?.airline, flightNo: scheduled?.flightNo,
                                                    airlineCode: scheduled?.airlineCode, from: origin, to: dest),
                                   note: lead + "Origin from the recorded track; destination estimated from the descent.",
                                   destinationEstimated: true)
        }
        return RouteResolution(note: lead + "Origin from the recorded track.")
    }

    /// `raw` once it may be shown: a diversion signal must persist across consecutive samples
    /// (`tracker`), then is stated as strongly as the evidence allows. Returns are kept as they
    /// are: they already need a recorded departure.
    private static func confirmed(_ raw: FlightSituation?, flight f: Flight, route r: RouteInfo,
                                  evidence: FlightSituation.Evidence, tracker: SituationTracker?, now: Date) -> FlightSituation? {
        let signal: String? = if case .diverting(let to, _)? = raw { to.code } else { nil }
        if let tracker {
            let persisted = tracker.observe(hex: f.id, airport: signal, at: f.geoPoint, now: now)
            if signal != nil, !persisted { return nil }
        }
        return FlightSituation.assess(raw, flight: f, route: r, evidence: evidence)
    }

    /// The correction to store after a recorded track showed the flight departed `origin`, or nil
    /// when the scheduled route already agrees.
    static func correction(departedFrom origin: Airport, scheduled: RouteInfo?, hex: String, now: Date = Date()) -> RouteCorrection? {
        guard scheduled?.from.code != origin.code else { return nil }
        return RouteCorrection(hex: hex.lowercased(), origin: origin, at: now)
    }
}

extension FlightService {
    /// The route to show for `f`: `scheduled` checked against the live position, the departure
    /// airport of any cached recorded track, and any stored route correction. Never fetches.
    static func verifiedRoute(_ scheduled: RouteInfo?, for f: Flight) async -> RouteResolution {
        let departed = await departure(for: f)
        return RouteResolver.resolve(scheduled: scheduled, flight: f, departedFrom: departed)
    }

    /// Where `f` departed, from a cached recorded track or else a stored route correction. Never fetches.
    static func departure(for f: Flight) async -> Airport? {
        if let track = TrackCache.track(hex: f.id, current: f.geoPoint), let d = RouteResolver.departure(of: track) {
            return d.airport
        }
        return await LookupCache.shared.correction(callsign: f.callsign, hex: f.id)?.origin
    }

    /// Stores what a freshly loaded recorded track says about `f`'s route, so every surface uses
    /// it. Returns true when this changed the stored verdict.
    @discardableResult
    static func learnRoute(from track: FlightTrack, for f: Flight, scheduled: RouteInfo?) async -> Bool {
        guard let origin = RouteResolver.departure(of: track)?.airport,
              let c = RouteResolver.correction(departedFrom: origin, scheduled: scheduled, hex: f.id) else { return false }
        let changed = await LookupCache.shared.record(correction: c, for: f.callsign)
        if changed {
            await LookupCache.shared.save()
            NotificationCenter.default.post(name: RouteCorrection.didChange, object: nil)
        }
        return changed
    }
}

extension RouteCorrection {
    /// Posted (in-process) after a new route correction is stored.
    static let didChange = Notification.Name("FlightDeskRouteCorrectionDidChange")
}
