// Per-aircraft memory for path situations (diversions): a single position that looks like a
// descent toward another airport is usually vectoring, a stale schedule or a step-down, so the
// signal must hold over several consecutive samples before any surface labels it or alerts.
// `RouteResolver.resolve` feeds it, so the list, panel, widget, detail and alerts all agree.

import Foundation

/// Counts consecutive samples in which each aircraft showed the same diversion signal.
final class SituationTracker: @unchecked Sendable {
    /// The tracker every surface in this process shares.
    static let shared = SituationTracker()

    /// Consecutive samples needed before a diversion is shown or alerted.
    let requiredSamples: Int
    /// Calls closer together than this are the same sample seen by another surface, not a new one.
    let minimumSpacing: TimeInterval
    /// A gap longer than this between samples starts the count again.
    let maximumGap: TimeInterval

    private struct Streak {
        var airport: String
        var count: Int
        var last: Date
        var position: GeoPoint
    }

    private var streaks: [String: Streak] = [:]
    private let lock = NSLock()

    init(requiredSamples: Int = 3, minimumSpacing: TimeInterval = 5, maximumGap: TimeInterval = 5 * 60) {
        self.requiredSamples = requiredSamples
        self.minimumSpacing = minimumSpacing
        self.maximumGap = maximumGap
    }

    /// Records one sample for aircraft `hex`: the airport its diversion signal points at, or nil
    /// when there's no signal (which ends any streak). Returns whether the signal toward `airport`
    /// has now persisted for `requiredSamples` consecutive samples.
    ///
    /// A repeat of the same position, or a call within `minimumSpacing` of the last counted one,
    /// doesn't count again (several surfaces resolve the same poll).
    @discardableResult
    func observe(hex: String, airport: String?, at position: GeoPoint, now: Date = Date()) -> Bool {
        let key = hex.lowercased()
        lock.lock()
        defer { lock.unlock() }
        prune(now: now)
        guard let airport else {
            streaks[key] = nil
            return false
        }
        if var s = streaks[key], s.airport == airport, now.timeIntervalSince(s.last) <= maximumGap {
            let isNewSample = s.position != position && now.timeIntervalSince(s.last) >= minimumSpacing
            if isNewSample {
                s.count += 1
                s.last = now
                s.position = position
                streaks[key] = s
            }
            return s.count >= requiredSamples
        }
        streaks[key] = Streak(airport: airport, count: 1, last: now, position: position)
        return requiredSamples <= 1
    }

    /// Consecutive samples so far for `hex` (for tests and diagnostics).
    func count(hex: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return streaks[hex.lowercased()]?.count ?? 0
    }

    /// Forgets every aircraft.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        streaks.removeAll()
    }

    /// Drops streaks that went stale, so the table stays small.
    private func prune(now: Date) {
        guard streaks.count > 64 else { return }
        streaks = streaks.filter { now.timeIntervalSince($0.value.last) <= maximumGap }
    }
}
