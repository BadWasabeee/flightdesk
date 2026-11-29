// The radar's live data and navigation state. Shared by the Mac main window and the iPhone radar.

import Combine
import Foundation
import MapKit
import SwiftUI

/// Where the radar's data stands, for the window's status text and empty states.
enum RadarFeedState: Equatable {
    /// Before the first fetch has returned.
    case loading
    /// The latest fetch returned aircraft.
    case live
    /// The latest fetch returned nothing in the radius.
    case empty
    /// The latest fetch failed; any aircraft shown are from the last good fetch, dead-reckoned.
    case offline
    /// No location has been set.
    case noLocation
}

/// Live data for the main window: every aircraft in the search radius, refetched every 12 s
/// while the window is on screen and dead-reckoned along its heading in between. Also owns the
/// window's navigation: the flight detail shown in place of the map, and Settings above either.
@MainActor
final class RadarModel: ObservableObject {
    /// All aircraft in the radius, at their estimated current positions.
    @Published private(set) var flights: [Flight] = []
    @Published private(set) var feed = RadarFeedState.loading
    /// When the last fetch succeeded.
    @Published private(set) var updated: Date?
    @Published private(set) var isRefreshing = false
    @Published var selection: Flight.ID? {
        didSet { if selection != oldValue { selectionChanged() } }
    }
    /// The selected aircraft; keeps its last known state after it leaves the radius.
    @Published private(set) var selected: Flight?
    /// Live positions of the selected aircraft since it was selected, oldest first.
    @Published private(set) var trail: [TimedPoint] = [] { didSet { rebuildSelectedTrack() } }
    /// Recorded tracks by hex, oldest point first. Only the selected aircraft's is fetched (the
    /// OpenSky anonymous quota is small), at most once per selection.
    @Published private(set) var tracks: [String: [TimedPoint]] = [:] { didSet { rebuildSelectedTrack() } }
    /// The selected aircraft's best flown track (its recorded track and live trail merged and
    /// cleaned up, see `FlightPath.bestTrack`), cached for the map.
    private(set) var selectedTrack: [TimedPoint] = []
    /// Runway phases of flights below `ApproachAnalyzer.listCeilingFt`, by hex, worked out once per
    /// fetch (not per dead-reckoned frame).
    @Published private(set) var runwayPhases: [String: RunwayPhase] = [:]
    /// When `runwayPhases` was worked out (the reference for touchdown times).
    private(set) var runwayPhasesTime = Date()
    /// Routes decoded from ACARS by a detail shown in this window, by hex (kept after it closes).
    @Published private(set) var acarsRoutes: [String: AcarsRoute] = [:]
    @Published var query = ""
    @Published var sort: FlightSort {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey) }
    }
    @Published var sidebar: NavigationSplitViewVisibility = .all
    /// The flight detail shown instead of the map, if any.
    @Published private(set) var detail: FlightDetailModel?
    /// The detail's live flight (mirrored so the window title can follow it).
    @Published private(set) var detailFlight: Flight?
    /// Bumped to ask the map to frame the search radius again.
    @Published private(set) var recenterRequests = 0
    /// The Settings pane shown in place of the map or detail, if any.
    @Published private(set) var settingsTab: SettingsTab?
    /// True while the Logbook replaces the radar list and map (Settings can still open above it).
    @Published private(set) var showsLogbook = false
    /// The Logbook's selection, filters and sort.
    let logbook = LogbookModel()

    /// The map's last camera region, kept so the map comes back where it was after a detail.
    var mapRegion: MKCoordinateRegion?
    /// The radar map's last camera distance (its scale): a detail opened from it starts at the same scale.
    var mapDistance: Double?
    /// The open detail map's camera distance, so switching to another plane keeps the zoom.
    var detailDistance: Double?
    /// Location and radius the map was last framed for.
    var framedKey: String?
    /// The location the map was last framed for (to follow a moving device without reframing).
    var framedObserver: GeoPoint?

    let store: LiveStore
    /// The latest fetch, before merging and projection.
    private var live: [Flight] = []
    /// When `live` last changed. The feed is cached for 20 s, so a refetch can return the same data.
    private var liveTime = Date.distantPast
    /// Route/aircraft details by hex, from the store's enriched flights and selection lookups.
    private var known: [String: Flight] = [:]
    private var lookedUp: Set<String> = []
    private var refreshAgain = false
    private var poll: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []
    private var detailSubscription: AnyCancellable?
    private var acarsRouteSubscription: AnyCancellable?
    /// Sidebar visibility before Settings opened (Settings always shows its sidebar), restored on leaving.
    private var sidebarBeforeSettings: NavigationSplitViewVisibility?
    private var trackTask: Task<Void, Never>?

    private static let fetchEvery = 4
    private static let tick: Duration = .seconds(3)
    /// Seconds between fetches, asked before each wait; nil keeps the fixed 12 s (`fetchEvery` ticks).
    /// The iPhone sets this from `RefreshCadence` so polling backs off when the free feeds are rationed.
    var cadence: (() -> TimeInterval)?
    private static let sortKey = "radar.sort"
    private static let trailLimit = 300

    init(store: LiveStore) {
        self.store = store
        sort = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(FlightSort.init(rawValue:)) ?? .distance
        if Shared.location == nil { feed = .noLocation }
        // @Published sinks fire before the new value is stored, so act on the next turn.
        store.$model.map(\.flights).removeDuplicates()
            .sink { [weak self] in self?.absorb($0) }
            .store(in: &subscriptions)
        store.$settings.map { "\($0.radius.nm)|\($0.includeGA)" }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in Task { await self?.refreshIfActive() } }
            .store(in: &subscriptions)
        store.$locationRevision.dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                // Following the device: keep the list and selection until the new fetch replaces them.
                if self.store.lastMoveFollowed {
                    self.publish()
                    Task { await self.refreshIfActive() }
                    return
                }
                self.selection = nil
                self.live = []
                self.feed = .loading
                self.publish()
                Task { await self.refreshIfActive() }
            }
            .store(in: &subscriptions)
    }

    var isActive: Bool { poll != nil }

    /// Starts or stops polling (and the detail's polling); the window turns it on while it's visible.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        guard active else {
            poll?.cancel(); poll = nil
            detail?.stop()
            return
        }
        if settingsTab == nil && !showsLogbook { detail?.start() }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let ticks = self?.cadence.map { max(1, Int(($0() / 3).rounded())) } ?? Self.fetchEvery
                for _ in 0..<ticks {
                    try? await Task.sleep(for: Self.tick)
                    guard !Task.isCancelled, let self else { return }
                    self.publish()
                }
            }
        }
        loadSelectedTrack()
    }

    /// Fetches now. A request made while one is in flight runs again once it finishes, so a
    /// radius or location change is never lost.
    func refresh() async {
        if isRefreshing { refreshAgain = true; return }
        isRefreshing = true
        repeat {
            refreshAgain = false
            await fetch()
        } while refreshAgain
        isRefreshing = false
    }

    func recenter() { recenterRequests += 1 }

    private func refreshIfActive() async {
        if isActive { await refresh() }
    }

    private func fetch() async {
        guard let loc = Shared.location else {
            live = []
            feed = .noLocation
            publish()
            return
        }
        let settings = store.settings
        do {
            let fresh = try await FlightService.nearby(lat: loc.lat, lon: loc.lon, radiusNM: settings.radius.nm,
                                                       includeGA: settings.includeGA, limit: 250, enrich: 0)
            if fresh != live { live = fresh; liveTime = Date() }
            let ids = Set(fresh.map(\.id))
            known = known.filter { ids.contains($0.key) }
            lookedUp.formIntersection(ids)
            tracks = tracks.filter { ids.contains($0.key) || $0.key == selection }
            // Routes the window already knows go into the spotting log; it never looks any up.
            if SpottingLogStore.shared.isEnabled { SpottingLogStore.shared.record(FlightListFilter.merging(fresh, known: known)) }
            updated = Date()
            feed = fresh.isEmpty ? .empty : .live
            let phases = RunwayPhase.listPhases(for: FlightListFilter.merging(fresh, known: known), previous: runwayPhases,
                                                phase: ApproachAnalyzer.listPhase)
            runwayPhasesTime = liveTime
            if phases != runwayPhases { runwayPhases = phases }
            if let id = selection, let f = fresh.first(where: { $0.id == id }), trail.last?.point != f.geoPoint {
                trail = Array((trail + [TimedPoint(point: f.geoPoint, time: liveTime, altitudeFt: Double(f.altitude))]).suffix(Self.trailLimit))
            }
        } catch {
            feed = .offline
        }
        publish()
    }

    private func rebuildSelectedTrack() {
        selectedTrack = selection.map { FlightPath.bestTrack(history: tracks[$0] ?? [], live: trail) } ?? []
    }

    /// The selected aircraft's path for the radar map (no detail open), drawn like the detail's:
    /// the flown track ending at `f` (where the map draws it) and the route ahead from there, along
    /// its decoded ACARS route when a detail decoded one.
    func pathOverlay(for f: Flight) -> FlightPathOverlay {
        let plan = acarsRoutes[f.id].flatMap {
            $0.plan(aircraft: f.geoPoint, origin: f.route?.from.geoPoint, destination: f.route?.to.geoPoint)
        }
        let live = TimedPoint(point: f.geoPoint, time: Date(), altitudeFt: Double(f.altitude))
        return FlightPathOverlay.make(track: f.id == selection ? selectedTrack : [], live: live,
                                      origin: f.route?.from.geoPoint,
                                      ahead: FlightPath.ahead(from: f.geoPoint, flight: f, plan: plan), liveTrack: f.track)
    }

    /// Remembers route and aircraft details from the store's enriched flights.
    private func absorb(_ enriched: [Flight]) {
        for f in enriched where f.route != nil || f.aircraft != nil { known[f.id] = f }
        publish()
    }

    private func selectionChanged() {
        selected = flights.first { $0.id == selection } ?? (selection != nil && selection == detail?.hex ? detailFlight : nil)
        trail = live.first { $0.id == selection }.map { [TimedPoint(point: $0.geoPoint, time: liveTime, altitudeFt: Double($0.altitude))] } ?? []
        // Picking another aircraft in the list while a detail is open switches the detail to it.
        if let id = selection, detail != nil, id != detail?.hex { showDetail(hex: id, snapshot: nil) }
        lookUpSelection()
        trackTask?.cancel()
        trackTask = nil
        loadSelectedTrack()
    }

    /// Fetches the selected aircraft's recorded track for the map's flown path, unless it's cached,
    /// already loading, or the map isn't showing (the detail fetches its own).
    private func loadSelectedTrack() {
        guard isActive, let f = selected, tracks[f.id] == nil, trackTask == nil, detail == nil, settingsTab == nil,
              !showsLogbook else { return }
        let id = f.id
        trackTask = Task { [weak self] in
            let track = await FlightDetailService.track(hex: id, current: f.geoPoint)
            guard let self, !Task.isCancelled else { return }
            self.trackTask = nil
            guard let track, self.selection == id else { return }
            self.tracks[id] = track.points
            // The track's departure airport can correct the route: here, and (shared) everywhere else.
            let scheduled = await LookupCache.shared.cachedRoute(f.callsign)
            await FlightService.learnRoute(from: track, for: f, scheduled: scheduled)
            self.applyRoute(await FlightService.verifiedRoute(scheduled, for: f), to: f)
        }
    }

    /// Replaces the remembered route (and any diversion) for `f` with a fresh resolution.
    private func applyRoute(_ r: RouteResolution, to f: Flight) {
        var k = known[f.id] ?? f
        k.route = r.route
        k.pathSituation = r.situation
        known[f.id] = k
        publish()
    }

    /// Looks up route and aircraft details for a newly selected aircraft the store hasn't enriched.
    private func lookUpSelection() {
        guard let f = selected, f.route == nil || f.aircraft == nil, !lookedUp.contains(f.id) else { return }
        lookedUp.insert(f.id)
        Task {
            let found = await FlightDetailService.enrichment(for: f)
            let resolved = await FlightService.verifiedRoute(found.route, for: f)
            var k = known[f.id] ?? f
            if k.route == nil {
                k.route = resolved.route
                k.pathSituation = resolved.situation
            }
            k.aircraft = k.aircraft ?? found.aircraft
            known[f.id] = k
            publish()
        }
    }

    private func publish() {
        let merged = FlightListFilter.merging(live, known: known)
        let age = min(60, Date().timeIntervalSince(liveTime))
        let next: [Flight]
        if let o = Shared.location {
            next = merged.map { $0.projected(by: age, observerLat: o.lat, observerLon: o.lon) }
        } else {
            next = merged
        }
        if next != flights { flights = next }
        if let id = selection, let f = flights.first(where: { $0.id == id }), f != selected { selected = f }
    }

    // MARK: Detail

    /// Shows the detail for the aircraft with `hex` in place of the map (leaving Settings), and selects it.
    func showDetail(hex: String, snapshot: Flight?) {
        let id = flights.first { $0.id.caseInsensitiveCompare(hex) == .orderedSame }?.id ?? hex
        guard detail?.hex != id else { closeLogbook(); closeSettings(); return }
        let snap = snapshot ?? flights.first { $0.id == id } ?? detail?.nearby.first { $0.id == id }
        detail?.stop()
        let model = FlightDetailModel(hex: id, snapshot: snap, nearby: flights)
        detailFlight = snap
        detail = model
        detailSubscription = model.$flight.dropFirst().sink { [weak self] f in
            guard let self else { return }
            self.detailFlight = f
            // The list and map show the route (and diversion) the detail resolved.
            if let f, f.route != self.known[id]?.route || f.pathSituation != self.known[id]?.pathSituation {
                self.known[id] = f
                self.publish()
            }
            if self.selection == id, !self.flights.contains(where: { $0.id == id }) { self.selected = f }
        }
        acarsRouteSubscription = model.$acarsRoute.compactMap { $0 }.sink { [weak self] route in
            self?.remember(route, for: id)
        }
        if selection != id { selection = id }
        closeLogbook()
        closeSettings()
        if isActive { model.start() }
    }

    /// Keeps the newest few decoded routes, so the map can draw the selected aircraft's.
    private func remember(_ route: AcarsRoute, for id: String) {
        var routes = acarsRoutes
        routes[id] = route
        if routes.count > 20, let oldest = routes.min(by: { $0.value.updated < $1.value.updated })?.key { routes[oldest] = nil }
        acarsRoutes = routes
    }

    /// Back to the map, keeping the selection.
    func closeDetail() {
        guard let detail else { return }
        detail.stop()
        detailSubscription = nil
        acarsRouteSubscription = nil
        self.detail = nil
        detailFlight = nil
        detailDistance = nil
        loadSelectedTrack()
    }

    // MARK: Settings

    /// Shows Settings at `tab` above whatever the window was showing; the detail underneath pauses.
    /// The Settings tab last shown, reopened by the sidebar's Settings button.
    private(set) var lastSettingsTab = SettingsTab.general

    func showSettings(_ tab: SettingsTab) {
        if settingsTab == nil {
            detail?.stop()
            sidebarBeforeSettings = sidebar
            sidebar = .all
        }
        settingsTab = tab
        lastSettingsTab = tab
    }

    /// Back from Settings to the map or detail it was opened over.
    func closeSettings() {
        guard settingsTab != nil else { return }
        settingsTab = nil
        if let previous = sidebarBeforeSettings { sidebar = previous }
        sidebarBeforeSettings = nil
        if isActive && !showsLogbook { detail?.start() }
        loadSelectedTrack()
    }

    // MARK: Logbook

    /// Shows the Logbook in place of the radar list and map (leaving Settings); the detail underneath pauses.
    func showLogbook() {
        closeSettings()
        guard !showsLogbook else { return }
        detail?.stop()
        showsLogbook = true
        sidebar = .all
    }

    /// Back from the Logbook to the map or detail it was opened over.
    func closeLogbook() {
        guard showsLogbook else { return }
        showsLogbook = false
        if isActive && settingsTab == nil { detail?.start() }
        loadSelectedTrack()
    }

    /// The back action (toolbar chevron, ⌘[): Settings first, then a detail. Returns false when
    /// there was nowhere to go back to.
    @discardableResult
    func goBack() -> Bool {
        if settingsTab != nil { closeSettings() } else if showsLogbook { closeLogbook() } else if detail != nil { closeDetail() } else { return false }
        return true
    }

    /// The Esc key: back from Settings or a detail, else clear the selection, else clear the search.
    /// Returns false when there was nothing to cancel.
    @discardableResult
    func cancel() -> Bool {
        if goBack() { return true }
        if selection != nil { selection = nil } else if !query.isEmpty { query = "" } else { return false }
        return true
    }
}
