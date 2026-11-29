// Spaces requests to a public feed with a daily allowance (adsb.lol: about 500 a day per address)
// so a whole day of use fits inside it, whichever surfaces are open. Pure Foundation so it can be
// unit tested.
//
// Every nearby list is cached in the shared container together with the source that served it
// (`NearbyCache`). A list from an unlimited source (the user's receiver or FlightDesk server, or
// adsb.fi) is reused for `liveAge`, as before. A list from a rationed feed is reused for
// `minimumAge`, so the panel, main window, widgets, Siri and spotter alerts together make at most
// one request per area per interval:
//
// - ambient use (desktop panel, menu bar, widgets, background alerts) spreads what's left of
//   today's allowance evenly over what's left of the day, so an always-on Mac never runs dry;
// - interactive use (the main window, the iPhone radar, a flight's detail, Siri) may go about
//   four times faster than that while plenty is left, since people look for minutes, not hours.
//
// FlightDesk also stops using the feed by itself once its own count reaches the allowance minus
// the reserve (`ApiBudget`), even if the service never sends rate-limit headers.

import Foundation

enum FeedPacing {
    enum Use: Sendable {
        /// Someone is looking at a list or a flight right now.
        case interactive
        /// Always-on surfaces: the desktop panel, menu bar, widgets and background alerts.
        case ambient
    }

    /// How long a list from an unlimited source is reused before it's fetched again.
    static let liveAge: TimeInterval = 20
    /// The fastest a rationed feed is asked while someone is looking.
    static let interactiveFloor: TimeInterval = 30
    /// The fastest a rationed feed is asked for always-on surfaces (the board's dead-reckoning span).
    static let ambientFloor: TimeInterval = 90
    /// The longest a list is reused: past this the feeds are asked again (or the board says the
    /// feed is resting). Matches `NearbyCache.fallbackAge`.
    static let ceiling: TimeInterval = 600
    /// How much faster than the even pace interactive use may go.
    static let interactiveBurst: Double = 4
    /// Requests the even pace leaves out, so a day with long interactive sessions still ends
    /// before FlightDesk's own stop (the allowance minus `ApiService.reserve`).
    static let margin = 40

    /// How long a nearby list served by `source` stays fresh enough to reuse.
    /// - Parameters:
    ///   - counts: today's requests per service (`ApiBudget.counts`), only read for a rationed feed.
    ///   - now/calendar: for the time left today (`ApiBudget` counts per calendar day).
    static func minimumAge(for source: DataSource?, use: Use,
                           counts: @autoclosure () -> [ApiService: Int],
                           now: Date = Date(), calendar: Calendar = .current) -> TimeInterval {
        guard case .feed(let feed)? = source, feed.service.dailyLimit != nil else { return liveAge }
        let remaining = RefreshCadence.remaining(feed.service, counts: counts())
        let even = secondsLeftToday(now: now, calendar: calendar) / Double(max(remaining - margin, 1))
        let ambient = min(max(ambientFloor, even), ceiling)
        switch use {
        case .ambient:
            return ambient
        case .interactive:
            guard remaining >= RefreshCadence.lowRemaining else { return ambient }
            return min(max(interactiveFloor, even / interactiveBurst), ambient)
        }
    }

    /// Seconds until the next calendar day starts (when `ApiBudget` resets its counts).
    static func secondsLeftToday(now: Date, calendar: Calendar = .current) -> TimeInterval {
        let start = calendar.startOfDay(for: now)
        let next = calendar.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400)
        return max(60, next.timeIntervalSince(now))
    }

    /// Whether a cached list is still fresh enough to reuse instead of asking again.
    static func isFresh(time: Date, source: DataSource?, use: Use,
                        counts: @autoclosure () -> [ApiService: Int], now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(time)
        if age < liveAge { return true }
        // Only a rationed feed's list is kept longer, so the counts are read only then.
        guard case .feed(let feed)? = source, feed.service.dailyLimit != nil else { return false }
        return age < minimumAge(for: source, use: use, counts: counts(), now: now)
    }
}
