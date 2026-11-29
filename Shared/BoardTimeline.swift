// The frames of a widget timeline: aircraft dead-reckoned from when their positions were measured,
// for a limited time only, then shown as stale. Pure logic (no WidgetKit) so it can be unit tested.

import Foundation

enum BoardTimeline {
    /// Seconds between moving frames.
    static let step: TimeInterval = 15
    /// How long stale frames keep counting "Updated N min ago" before the timeline ends.
    static let staleSpan: TimeInterval = 900

    /// When frames are drawn for data fetched at `dataTime`: every `step` seconds while the data
    /// is younger than `Flight.maxProjection`, then once a minute (on the minute of its age, so
    /// "Updated N min ago" stays right) until `staleSpan` after `now`.
    static func frameDates(now: Date, dataTime: Date?) -> [Date] {
        let base = dataTime ?? now
        let liveEnd = base.addingTimeInterval(Flight.maxProjection)
        var dates: [Date] = [now]
        var t = now.addingTimeInterval(step)
        while t <= liveEnd { dates.append(t); t += step }
        let end = now.addingTimeInterval(staleSpan)
        var minute = max(2, Int(now.timeIntervalSince(base) / 60) + 1)
        // The first stale frame, just past the cap, then each new minute of age.
        if liveEnd > now { dates.append(liveEnd.addingTimeInterval(1)) }
        while true {
            let d = base.addingTimeInterval(Double(minute) * 60)
            if d > end { break }
            if d > (dates.last ?? now) { dates.append(d) }
            minute += 1
        }
        return dates
    }

    /// When the timeline wants new data: when the data goes stale (at least a minute from now).
    static func reloadDate(now: Date, dataTime: Date?) -> Date {
        max(now.addingTimeInterval(60), (dataTime ?? now).addingTimeInterval(Flight.maxProjection))
    }

    /// The board at `date`: each flight dead-reckoned from its position time (at most
    /// `Flight.maxProjection`), flights that reached the ground or left the radius dropped (and
    /// taken off `total`), nearest first, with `asOf` set so the staleness is worked out for `date`.
    static func frame(_ model: PanelModel, at date: Date, observerLat: Double, observerLon: Double) -> PanelModel {
        var m = model
        m.asOf = date
        let moved = model.flights.map {
            $0.projected(to: date, fallback: model.updated, observerLat: observerLat, observerLon: observerLon)
        }
        let kept = moved.filter { $0.altitude > 0 && $0.distance <= Double(model.radiusNM) }
            .sorted { $0.distance < $1.distance }
        m.flights = kept
        if let total = model.total { m.total = max(kept.count, total - (moved.count - kept.count)) }
        m.featuredIndex = 0
        return m
    }
}
