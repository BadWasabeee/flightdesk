// "Current Location" vs a pinned place, shared by the Mac and iPhone apps (and read by widgets).
// Pure decisions only: LiveStore owns the CLLocationManager and applies what these return.

import Foundation

/// Location permission, reduced to what the follow logic needs.
enum LocationPermission: Equatable, Sendable {
    case notDetermined, denied, granted
}

/// Whether the location follows the device or stays on a chosen place, plus the transitions.
///
/// Invariant: nothing but the user's own "Use Current Location" ever turns a pinned place back into
/// following. In particular the authorization callback CoreLocation sends on every launch must
/// never move a pinned place.
struct LocationMode: Equatable, Sendable {
    /// True: follows the device ("Current Location"). False: pinned to a place the user chose.
    private(set) var followsDevice: Bool
    /// Set by "Use Current Location" until the next fix: that fix is applied however small the move
    /// (so the name becomes the real place), and progress is shown.
    private(set) var awaitingRequestedFix = false

    init(followsDevice: Bool) { self.followsDevice = followsDevice }

    /// The mode on launch. `stored` is the shared setting (nil if never saved); `legacyFollows` the
    /// iPhone's old per-app flag; `hasLocation` whether a place was ever set.
    ///
    /// A first run (no place yet) follows the device. An older install with a place but no stored
    /// mode keeps the iPhone's old flag; on the Mac, which used to re-read the location on every
    /// launch when allowed, it follows only if permission is already granted (otherwise pinned).
    static func initial(stored: Bool?, legacyFollows: Bool?, hasLocation: Bool, permission: LocationPermission) -> LocationMode {
        if let stored { return LocationMode(followsDevice: stored) }
        guard hasLocation else { return LocationMode(followsDevice: true) }
        if let legacyFollows { return LocationMode(followsDevice: legacyFollows) }
        return LocationMode(followsDevice: permission == .granted)
    }

    /// The user chose a place (search, coordinates): pin it.
    mutating func pin() {
        followsDevice = false
        awaitingRequestedFix = false
    }

    /// The user tapped "Use Current Location": follow the device from now on.
    mutating func follow() {
        followsDevice = true
        awaitingRequestedFix = true
    }

    /// A fix was applied or failed; the request is done.
    mutating func requestFinished() { awaitingRequestedFix = false }

    enum Tracking: Equatable, Sendable {
        /// Pinned: don't watch the device at all.
        case off
        /// Following but permission was never asked: ask (when-in-use only).
        case requestPermission
        /// Following with permission: watch for moves.
        case track
        /// Following but permission is off: say so, keep the last place.
        case denied
    }

    /// What to do with the location manager for `permission` (on launch, on each authorization
    /// callback and when the mode changes). A pinned place always gets `.off`.
    func tracking(for permission: LocationPermission) -> Tracking {
        guard followsDevice else { return .off }
        switch permission {
        case .notDetermined: return .requestPermission
        case .denied: return .denied
        case .granted: return .track
        }
    }
}

/// Whether a new device fix should move the location.
enum LocationMove: Equatable, Sendable {
    /// Ignore it (pinned, too small, too stale or too inaccurate).
    case ignore
    /// Move to it.
    case move
    /// Keep the position, but the name is still bare coordinates: try naming it again.
    case rename

    /// Smallest move that changes the location, in km. Smaller moves would only reset the board.
    static let thresholdKm = 1.0
    /// Fixes less accurate than this (metres) are ignored once there's a location.
    static let worstAccuracy = 5_000.0
    /// Fixes older than this (CoreLocation's cached first fix) are ignored once there's a location.
    static let maxAge: TimeInterval = 120

    /// Decides what to do with a fix at `fix`, `accuracy` metres (negative = invalid), `age` seconds old.
    /// `current` is the stored location, `currentNamed` whether its name is a real place (not coordinates).
    static func decide(fix: GeoPoint, accuracy: Double, age: TimeInterval, current: GeoPoint?, currentNamed: Bool,
                       mode: LocationMode) -> LocationMove {
        guard mode.followsDevice, accuracy >= 0 else { return .ignore }
        guard let current else { return .move }
        if mode.awaitingRequestedFix { return .move }
        guard accuracy <= worstAccuracy, age <= maxAge else { return .ignore }
        let km = FlightService.gcDistance(current.lat, current.lon, fix.lat, fix.lon) * 1.852
        // A move within the fix's own uncertainty is noise.
        if km > max(thresholdKm, accuracy / 1000) { return .move }
        return currentNamed ? .ignore : .rename
    }

    /// True if `name` is a real place rather than the "39.74, -104.99" fallback.
    static func isNamed(_ name: String) -> Bool { name.contains(where: \.isLetter) }
}

/// Lets something happen at most once per `interval`. Used for reverse geocoding (CLGeocoder is
/// rate limited) and for location-driven widget reloads.
struct RateGate: Equatable, Sendable {
    let interval: TimeInterval
    private(set) var last: Date?

    init(interval: TimeInterval) { self.interval = interval }

    /// Seconds until it may happen again (0 = now).
    func delay(now: Date) -> TimeInterval {
        guard let last else { return 0 }
        return max(0, interval - now.timeIntervalSince(last))
    }

    func isOpen(now: Date) -> Bool { delay(now: now) == 0 }

    /// Records that it happened at `now`.
    mutating func record(_ now: Date) { last = now }

    /// Reverse geocoding: no more than once a minute.
    static func geocoding() -> RateGate { RateGate(interval: 60) }
    /// Widget reloads caused by the location following the device: no more than every 15 minutes.
    static func widgetReloads() -> RateGate { RateGate(interval: 15 * 60) }
}

/// Keeps the radar map where the user left it when the location follows them.
enum MapFollow {
    /// The new map centre after the location moved from `old` to `new`, keeping the zoom; nil to leave
    /// the map alone. It pans only while `old` is still near the middle of the view (within
    /// `tolerance` of the span from the centre, which allows for the iPhone's sheet offset);
    /// otherwise the user has panned away to look at something else.
    static func center(current: GeoPoint, latitudeDelta: Double, longitudeDelta: Double,
                       old: GeoPoint, new: GeoPoint, tolerance: Double = 0.3) -> GeoPoint? {
        let userPanned = abs(old.lat - current.lat) > latitudeDelta * tolerance
            || abs(old.lon - current.lon) > longitudeDelta * tolerance
        guard !userPanned else { return nil }
        // Same offset from the observer as before.
        return GeoPoint(lat: current.lat + (new.lat - old.lat), lon: current.lon + (new.lon - old.lon))
    }
}
