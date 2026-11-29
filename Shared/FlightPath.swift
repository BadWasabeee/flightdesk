// What a flight's path looks like on a map, worked out once for the Mac detail, the Mac radar and
// the iPhone map: one best flown track (recorded history plus the live trail, outliers dropped,
// gently smoothed, ending exactly at the aircraft), coloured by altitude; the route still ahead;
// and a low-key dotted link from the origin to where the known track starts.
//
// Foundation only (no MapKit), so it compiles into every target and is unit-tested. The map rules
// learned the hard way apply to everything produced here: no repeated consecutive vertices, no
// geodesic contours (great circles are densified instead), lines split at the antimeridian, and a
// cap on vertex counts.

import Foundation

// MARK: - Altitude colours

/// The altitude colour ramp for the flown track: warm near the ground, through green and blue,
/// to violet at FL400 and above. Chosen to stay saturated enough to read on light and dark maps.
enum AltitudeRamp {
    struct RGB: Equatable, Sendable {
        var r: Double
        var g: Double
        var b: Double
    }

    /// Colour stops by altitude in feet, lowest first.
    static let stops: [(feet: Double, rgb: RGB)] = [
        (0, RGB(r: 0.93, g: 0.36, b: 0.13)),        // ground and take-off: orange-red
        (4_000, RGB(r: 0.96, g: 0.62, b: 0.07)),    // amber
        (10_000, RGB(r: 0.78, g: 0.78, b: 0.10)),   // yellow-olive
        (18_000, RGB(r: 0.20, g: 0.74, b: 0.36)),   // green
        (26_000, RGB(r: 0.05, g: 0.66, b: 0.78)),   // teal
        (34_000, RGB(r: 0.20, g: 0.45, b: 0.96)),   // blue
        (40_000, RGB(r: 0.62, g: 0.32, b: 0.95)),   // violet
    ]

    /// The colour for `feet`, interpolated between stops and clamped to the ramp's ends.
    static func color(feet: Double) -> RGB {
        guard feet.isFinite else { return stops[0].rgb }
        guard let upper = stops.firstIndex(where: { $0.feet >= feet }) else { return stops[stops.count - 1].rgb }
        guard upper > 0 else { return stops[0].rgb }
        let a = stops[upper - 1], b = stops[upper]
        let t = (feet - a.feet) / (b.feet - a.feet)
        return RGB(r: a.rgb.r + (b.rgb.r - a.rgb.r) * t,
                   g: a.rgb.g + (b.rgb.g - a.rgb.g) * t,
                   b: a.rgb.b + (b.rgb.b - a.rgb.b) * t)
    }
}

// MARK: - Track processing

enum FlightPath {
    /// A position step implying more than this ground speed is a bad report, not the aircraft.
    static let maxSpeedKT = 700.0
    /// Most vertices kept in a flown track.
    static let trackVertexCap = 1_500
    /// Most vertices in the route ahead or the dotted link from the origin.
    static let routeVertexCap = 600
    /// Longest straight piece drawn; longer gaps (oceanic, no coverage) follow the great circle.
    static let maxStraightNM = 25.0
    /// Corners where both neighbouring segments are at most this long are rounded off.
    static let smoothingSegmentNM = 3.0
    /// Points closer than this to the simplified line are dropped (well under a pixel at any useful zoom).
    static let simplifyToleranceNM = 0.02
    /// How far ahead of the marker stray reports are trimmed (see `ending`).
    static let aheadTrimNM = 5.0

    /// One best track from the recorded history and the live trail: the history, then the live
    /// positions after its end, time-ordered, without placeholders (`.distantPast`), duplicate
    /// reports or repeated positions.
    static func merged(history: [TimedPoint], live: [TimedPoint]) -> [TimedPoint] {
        let valid = { (p: TimedPoint) in p.time != .distantPast && p.point.lat.isFinite && p.point.lon.isFinite && abs(p.point.lat) <= 90 }
        let recorded = history.filter(valid)
        let end = recorded.map(\.time).max() ?? .distantPast
        let all = (recorded + live.filter { valid($0) && $0.time > end })
            .enumerated()
            .sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }
            .map(\.element)
        var out: [TimedPoint] = []
        out.reserveCapacity(all.count)
        for p in all {
            if let last = out.last {
                // The same report twice (within a second), or no movement: keep one, with what it knows.
                if abs(p.time.timeIntervalSince(last.time)) < 1 || distance(last.point, p.point) < 0.01 {
                    if out[out.count - 1].altitudeFt == nil { out[out.count - 1].altitudeFt = p.altitudeFt }
                    continue
                }
            }
            out.append(p)
        }
        return out
    }

    /// Drops reports that imply an impossible jump (> `maxSpeedKT`). A point is judged against the
    /// last one kept; a run of three mutually consistent points after a jump is taken as the truth
    /// (the earlier point was the bad one), so one bad report can't swallow the rest of the track.
    static func removingOutliers(_ points: [TimedPoint], maxSpeedKT: Double = maxSpeedKT) -> [TimedPoint] {
        func plausible(_ a: TimedPoint, _ b: TimedPoint) -> Bool {
            let nm = distance(a.point, b.point)
            if nm < 1 { return true }
            let hours = abs(b.time.timeIntervalSince(a.time)) / 3_600
            return nm <= max(hours, 1.0 / 3_600) * maxSpeedKT
        }
        var out: [TimedPoint] = []
        var pending: [TimedPoint] = []
        for p in points {
            guard let last = out.last else { out.append(p); continue }
            if pending.isEmpty, plausible(last, p) { out.append(p); continue }
            if plausible(last, p) {
                // Back in line with the kept track: the pending points were the jump.
                pending = []
                out.append(p)
                continue
            }
            if let prev = pending.last, !plausible(prev, p) { pending = [] }
            pending.append(p)
            if pending.count >= 3 {
                // Three reports agree with each other but not with what came before.
                if out.count == 1 { out.removeAll() } else { out.removeLast() }
                // Keep everything before the jump that still fits the new run.
                while let l = out.last, !plausible(l, pending[0]) { out.removeLast() }
                out += pending
                pending = []
            }
        }
        return out
    }

    /// Douglas–Peucker simplification in a local plane: drops points closer than `toleranceNM` to
    /// the line through their neighbours. Ends are kept. Expects continuous longitudes (see `unwrapped`).
    static func simplified(_ points: [TimedPoint], toleranceNM: Double = simplifyToleranceNM) -> [TimedPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            var worst = 0.0, index = a
            for i in (a + 1)..<b {
                let d = offLineNM(points[i].point, points[a].point, points[b].point)
                if d > worst { worst = d; index = i }
            }
            if worst > toleranceNM {
                keep[index] = true
                stack.append((a, index))
                stack.append((index, b))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// Chaikin corner cutting on short segments only: corners between two segments of at most
    /// `maxSegmentNM` are rounded (the turn's points move by a fraction of a short segment), while
    /// long straight legs and both ends stay exactly where they were. Altitude and time follow.
    /// Expects continuous longitudes (see `unwrapped`).
    static func smoothed(_ points: [TimedPoint], maxSegmentNM: Double = smoothingSegmentNM, iterations: Int = 2) -> [TimedPoint] {
        var pts = points
        for _ in 0..<max(0, iterations) {
            guard pts.count > 2 else { return pts }
            var out: [TimedPoint] = [pts[0]]
            out.reserveCapacity(pts.count * 2)
            for i in 1..<(pts.count - 1) {
                let a = pts[i - 1], b = pts[i], c = pts[i + 1]
                guard distance(a.point, b.point) <= maxSegmentNM, distance(b.point, c.point) <= maxSegmentNM else {
                    out.append(b)
                    continue
                }
                // Replace the corner with points a quarter of the way along each segment.
                out.append(lerp(b, a, 0.25))
                out.append(lerp(b, c, 0.25))
            }
            out.append(pts[pts.count - 1])
            pts = out
        }
        return pts
    }

    /// Follows the great circle across segments longer than `maxNM`, so long gaps curve like the
    /// aircraft's actual path instead of cutting straight across a Mercator map.
    static func densified(_ points: [TimedPoint], maxNM: Double = maxStraightNM) -> [TimedPoint] {
        guard points.count > 1 else { return points }
        var out: [TimedPoint] = [points[0]]
        out.reserveCapacity(points.count)
        for (a, b) in zip(points, points.dropFirst()) {
            let nm = distance(a.point, b.point)
            if nm > maxNM {
                let n = min(256, Int((nm / maxNM).rounded(.up)))
                for k in 1..<n {
                    let f = Double(k) / Double(n)
                    var p = lerp(a, b, f)
                    p.point = RouteGeometry.intermediate(a.point, b.point, fraction: f)
                    out.append(p)
                }
            }
            out.append(b)
        }
        return out
    }

    /// At most `max` points, evenly thinned, keeping both ends.
    static func capped<T>(_ points: [T], max limit: Int) -> [T] {
        guard limit >= 2, points.count > limit else { return points }
        let step = Double(points.count - 1) / Double(limit - 1)
        return (0..<limit).map { points[Int((Double($0) * step).rounded())] }
    }

    /// The best flown track: merged, outliers dropped, simplified, gently smoothed, long gaps
    /// curved along the great circle, and capped. Longitudes are wrapped to ±180 (split it with
    /// `FlightPathOverlay`, which handles the antimeridian).
    static func bestTrack(history: [TimedPoint], live: [TimedPoint]) -> [TimedPoint] {
        var pts = removingOutliers(merged(history: history, live: live))
        pts = unwrapped(pts)
        pts = smoothed(simplified(pts))
        pts = densified(pts)
        pts = capped(pts, max: trackVertexCap)
        return removingRepeats(pts.map(wrapped))
    }

    /// `track` ending exactly at the live position: reports at or after it are dropped (the live
    /// position is the newest truth), and the gap from the last report is closed (along the great
    /// circle when it's long), so the line always meets the aircraft marker.
    ///
    /// With the aircraft's `heading` (degrees true), reports just ahead of the marker (within
    /// `aheadTrimNM`) are dropped too: a marker drawn at a slightly older or dead-reckoned position
    /// must not get a stub of track poking out in front of it.
    static func ending(_ track: [TimedPoint], at live: TimedPoint, heading: Double? = nil) -> [TimedPoint] {
        var pts = live.time == .distantPast ? track : track.filter { $0.time < live.time }
        if let heading, heading.isFinite {
            while let last = pts.last, distance(last.point, live.point) < aheadTrimNM {
                let bearing = FlightService.initialBearing(live.point.lat, live.point.lon, last.point.lat, last.point.lon)
                guard cos((bearing - heading) * .pi / 180) > 0 else { break }
                pts.removeLast()
            }
        }
        // A report on top of the aircraft is replaced by the aircraft itself.
        while let last = pts.last, distance(last.point, live.point) < 0.01 { pts.removeLast() }
        guard let last = pts.last else { return [live] }
        var end = live
        if end.altitudeFt == nil, !end.onGround { end.altitudeFt = last.altitudeFt }
        return pts.dropLast() + densified([last, end])
    }

    // MARK: Route ahead

    /// Inside this distance of the destination the ACARS route's fixes are ignored: arrival and
    /// approach fixes are flown out of order (vectors, a different runway), so the line goes direct.
    static let terminalNM = 40.0
    /// Within this distance of the destination, fixes farther from it than the aircraft are behind it.
    static let backtrackCheckNM = 250.0

    /// The decoded ACARS fixes still worth drawing ahead of an aircraft at `position`: none in the
    /// terminal area, and near the destination none that would mean flying away from it again.
    static func aheadFixes(from position: GeoPoint, plan: AcarsRoutePlan?, destination: GeoPoint?) -> [RouteWaypoint] {
        guard let plan else { return [] }
        guard let destination else { return plan.ahead }
        let toGo = distance(position, destination)
        guard toGo > terminalNM else { return [] }
        guard toGo <= backtrackCheckNM else { return plan.ahead }
        return plan.ahead.filter { w in w.point.map { distance($0, destination) < toGo } ?? false }
    }

    /// The route still to fly from `position`: through the decoded ACARS fixes still ahead (`plan`,
    /// not during a diversion or return; see `aheadFixes`), else the great circle to where the
    /// aircraft is going (the diversion or return airport when there is one). Empty when unknown.
    /// One continuous line either way, densified along great circles.
    static func ahead(from position: GeoPoint, flight f: Flight, plan: AcarsRoutePlan?) -> [GeoPoint] {
        let usable = f.pathSituation?.newDestination == nil ? plan : nil
        let destination = f.destination?.geoPoint
        let fixes = aheadFixes(from: position, plan: usable, destination: destination).compactMap(\.point)
        if let destination {
            return greatCircles(through: [position] + fixes + [destination])
        }
        // Route unknown but reported over ACARS: run through its fixes to the last one.
        return fixes.isEmpty ? [] : greatCircles(through: [position] + fixes)
    }

    // MARK: Great circles

    /// The great circle from `a` to `b` with a vertex about every `stepNM`, so it looks curved at any
    /// zoom; at least 2 and at most `routeVertexCap` points, without repeats.
    static func greatCircle(from a: GeoPoint, to b: GeoPoint, stepNM: Double = maxStraightNM) -> [GeoPoint] {
        let nm = distance(a, b)
        let count = min(routeVertexCap, max(2, Int((nm / max(1, stepNM)).rounded(.up)) + 1))
        var points = FlightMath.greatCircle(from: a, to: b, count: count)
        // Exactly on the ends (the interpolation is off in the last bits), so lines meet the marker.
        points[0] = a
        points[points.count - 1] = b
        return FlightMath.removingRepeats(points)
    }

    /// `points` joined by densified great circles (an ACARS route through its waypoints), capped.
    static func greatCircles(through points: [GeoPoint]) -> [GeoPoint] {
        var out: [GeoPoint] = Array(points.prefix(1))
        for (a, b) in zip(points, points.dropFirst()) { out += greatCircle(from: a, to: b).dropFirst() }
        return capped(FlightMath.removingRepeats(out), max: routeVertexCap)
    }

    // MARK: Helpers

    static func distance(_ a: GeoPoint, _ b: GeoPoint) -> Double { FlightService.gcDistance(a.lat, a.lon, b.lat, b.lon) }

    /// Longitudes made continuous (no ±360° jumps between neighbours) for planar processing.
    static func unwrapped(_ points: [TimedPoint]) -> [TimedPoint] {
        var out = points
        for i in out.indices.dropFirst() {
            var lon = out[i].point.lon
            let prev = out[i - 1].point.lon
            while lon - prev > 180 { lon -= 360 }
            while lon - prev < -180 { lon += 360 }
            out[i].point.lon = lon
        }
        return out
    }

    static func wrapped(_ p: TimedPoint) -> TimedPoint {
        var q = p
        q.point.lon = wrap(p.point.lon)
        return q
    }

    static func wrap(_ lon: Double) -> Double {
        guard lon < -180 || lon > 180 else { return lon }
        return ((lon + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
    }

    /// Consecutive points closer than ~20 m dropped (MapKit stops drawing on repeated vertices).
    static func removingRepeats(_ points: [TimedPoint]) -> [TimedPoint] {
        var out: [TimedPoint] = []
        out.reserveCapacity(points.count)
        for p in points where p.point.lat.isFinite && p.point.lon.isFinite {
            if let last = out.last, distance(last.point, p.point) < 0.01 { continue }
            out.append(p)
        }
        return out
    }

    /// `a` moved fraction `f` of the way toward `b` (planar in lat/lon, fine for short steps).
    private static func lerp(_ a: TimedPoint, _ b: TimedPoint, _ f: Double) -> TimedPoint {
        let alt: Double? = switch (a.altitudeFt, b.altitudeFt) {
        case let (x?, y?): x + (y - x) * f
        case let (x?, nil): x
        case let (nil, y?): y
        case (nil, nil): nil
        }
        return TimedPoint(point: GeoPoint(lat: a.point.lat + (b.point.lat - a.point.lat) * f,
                                          lon: a.point.lon + (b.point.lon - a.point.lon) * f),
                          time: a.time.addingTimeInterval(b.time.timeIntervalSince(a.time) * f),
                          altitudeFt: alt, onGround: f < 0.5 ? a.onGround : b.onGround)
    }

    /// Distance (nm) of `p` from the straight segment `a`–`b` in a local equirectangular plane.
    private static func offLineNM(_ p: GeoPoint, _ a: GeoPoint, _ b: GeoPoint) -> Double {
        let k = cos(a.lat * .pi / 180)
        let ax = a.lon * k * 60, ay = a.lat * 60
        let bx = b.lon * k * 60 - ax, by = b.lat * 60 - ay
        let px = p.lon * k * 60 - ax, py = p.lat * 60 - ay
        let len2 = bx * bx + by * by
        guard len2 > 1e-12 else { return (px * px + py * py).squareRoot() }
        let t = max(0, min(1, (px * bx + py * by) / len2))
        let dx = px - t * bx, dy = py - t * by
        return (dx * dx + dy * dy).squareRoot()
    }
}

// MARK: - What the map draws

/// Everything drawn for one flight's path, ready for the map: each line already split at the
/// antimeridian, free of repeated vertices and capped.
struct FlightPathOverlay: Equatable, Sendable {
    /// A piece of the flown track (one side of the antimeridian), cut into runs of one altitude
    /// band each. MapKit draws a polyline's gradient in screen space, not along the line, so the
    /// altitude colouring is drawn as consecutive solid runs instead.
    struct FlownLine: Equatable, Sendable {
        var points: [GeoPoint]
        /// Consecutive pieces of `points`, each sharing its last vertex with the next run's first.
        var runs: [Run]
    }

    /// Part of a flown line within one altitude band.
    struct Run: Equatable, Sendable {
        var points: [GeoPoint]
        /// The run's representative altitude (its colour on `AltitudeRamp`).
        var altitudeFt: Double
    }

    /// The flown track, coloured by altitude.
    var flown: [FlownLine] = []
    /// Dotted, low emphasis: from the origin to where the known track starts (or to the aircraft
    /// when there's no track yet, e.g. before take-off).
    var lead: [[GeoPoint]] = []
    /// Dashed: from the aircraft to where it's going.
    var ahead: [[GeoPoint]] = []
    /// Dotted: a short vector along the heading, when the route is unknown.
    var heading: [[GeoPoint]] = []
    /// The destination is a guess (drawn lighter).
    var aheadIsEstimate = false

    var isEmpty: Bool { flown.isEmpty && lead.isEmpty && ahead.isEmpty && heading.isEmpty }

    /// Most coloured runs per flown line (each is a map overlay).
    static let runCap = 96
    /// Finest altitude band, in feet: fine enough that the steps read as a smooth ramp.
    static let bandFt = 500.0
    /// The dotted link from the origin is only drawn when the known track starts farther away than this.
    static let leadMinimumNM = 2.0

    /// Builds the overlay.
    /// - Parameters:
    ///   - track: the best flown track (`FlightPath.bestTrack`), oldest first.
    ///   - live: where the aircraft marker is; the flown line ends exactly here and `ahead` starts here.
    ///   - origin: the departure airport, for the dotted link to where the track starts.
    ///   - ahead: the route from the aircraft to its destination (empty when unknown).
    ///   - heading: a short heading vector, drawn when there's no route ahead.
    ///   - liveTrack: the aircraft's track (degrees), to trim reports just ahead of the marker.
    static func make(track: [TimedPoint], live: TimedPoint?, origin: GeoPoint?, ahead: [GeoPoint],
                     heading: [GeoPoint] = [], aheadIsEstimate: Bool = false, liveTrack: Double? = nil) -> FlightPathOverlay {
        var flownPoints = live.map { FlightPath.ending(track, at: $0, heading: liveTrack) } ?? track
        if flownPoints.count < 2 { flownPoints = [] }
        var overlay = FlightPathOverlay()
        overlay.aheadIsEstimate = aheadIsEstimate
        overlay.flown = splitAtAntimeridian(filledAltitudes(flownPoints, fallback: live?.altitudeFt))
            .map { FlownLine(points: $0.map(\.point), runs: runs(for: $0)) }
        if let origin, let start = flownPoints.first?.point ?? live?.point,
           FlightPath.distance(origin, start) > leadMinimumNM {
            overlay.lead = RouteGeometry.antimeridianSafe(FlightPath.greatCircle(from: origin, to: start))
        }
        if ahead.count > 1 {
            overlay.ahead = RouteGeometry.antimeridianSafe(FlightPath.capped(FlightMath.removingRepeats(ahead), max: FlightPath.routeVertexCap))
        } else if heading.count > 1 {
            overlay.heading = RouteGeometry.antimeridianSafe(heading)
        }
        return overlay
    }

    /// Fills unknown altitudes: 0 on the ground, else interpolated between known neighbours (the
    /// nearest known value at the ends), else `fallback`, else 0.
    static func filledAltitudes(_ points: [TimedPoint], fallback: Double?) -> [TimedPoint] {
        var out = points
        for i in out.indices where out[i].altitudeFt == nil && out[i].onGround { out[i].altitudeFt = 0 }
        let known = out.indices.filter { out[$0].altitudeFt != nil }
        guard let first = known.first, let last = known.last else {
            for i in out.indices { out[i].altitudeFt = fallback ?? 0 }
            return out
        }
        for i in out.indices where out[i].altitudeFt == nil {
            if i < first { out[i].altitudeFt = out[first].altitudeFt; continue }
            if i > last { out[i].altitudeFt = out[last].altitudeFt; continue }
            // Between two known values.
            var lo = i - 1
            while out[lo].altitudeFt == nil { lo -= 1 }
            var hi = i + 1
            while out[hi].altitudeFt == nil { hi += 1 }
            let t = Double(i - lo) / Double(hi - lo)
            out[i].altitudeFt = out[lo].altitudeFt! + (out[hi].altitudeFt! - out[lo].altitudeFt!) * t
        }
        return out
    }

    /// Splits a track where it crosses ±180°, adding a point exactly on the edge to both pieces
    /// (with interpolated altitude), and drops pieces shorter than two points.
    static func splitAtAntimeridian(_ points: [TimedPoint]) -> [[TimedPoint]] {
        var pieces: [[TimedPoint]] = []
        var current: [TimedPoint] = []
        for p in points {
            if let last = current.last, abs(p.point.lon - last.point.lon) > 180 {
                let edge: Double = last.point.lon > 0 ? 180 : -180
                let unwrappedLon = p.point.lon + (last.point.lon > 0 ? 360 : -360)
                let t = (edge - last.point.lon) / (unwrappedLon - last.point.lon)
                var cross = last
                cross.point = GeoPoint(lat: last.point.lat + t * (p.point.lat - last.point.lat), lon: edge)
                if let a = last.altitudeFt, let b = p.altitudeFt { cross.altitudeFt = a + (b - a) * t }
                current.append(cross)
                pieces.append(current)
                cross.point.lon = -edge
                current = [cross]
            }
            current.append(p)
        }
        pieces.append(current)
        return pieces.map(FlightPath.removingRepeats).filter { $0.count > 1 }
    }

    /// Cuts a line into runs of one altitude band: `bandFt` wide, doubled until there are at most
    /// `runCap` runs. A run only moves to another band once the altitude is a quarter band past the
    /// edge, so cruise jitter across a band edge doesn't chop the line up. A segment belongs to the
    /// run of its first vertex; each run ends on the next run's first vertex, so colours meet without gaps.
    static func runs(for points: [TimedPoint]) -> [Run] {
        guard points.count > 1 else { return [] }
        let altitudes = points.map { max(0, $0.altitudeFt ?? 0) }
        var band = bandFt
        while true {
            var result: [Run] = []
            var start = 0
            var level = Int(altitudes[0] / band)
            func close(at end: Int) {
                let slice = start...end
                let mean = slice.dropLast().reduce(0) { $0 + altitudes[$1] } / Double(slice.count - 1)
                result.append(Run(points: slice.map { points[$0].point }, altitudeFt: mean))
            }
            for i in 1..<points.count {
                let lower = Double(level) * band - band / 4, upper = Double(level + 1) * band + band / 4
                if i < points.count - 1, altitudes[i] < lower || altitudes[i] > upper {
                    close(at: i)
                    start = i
                    level = Int(altitudes[i] / band)
                }
            }
            close(at: points.count - 1)
            if result.count <= runCap || band > 50_000 { return result }
            band *= 2
        }
    }
}
