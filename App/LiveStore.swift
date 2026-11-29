import Foundation
import SwiftUI
import CoreLocation
import WidgetKit
#if os(macOS)
import AppKit
#endif

/// Owns the location (shared with the widget), the live panel data and the widget refresh pump.
@MainActor
final class LiveStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var settings = AppSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            onSettingsChange?()
            scheduleSettingsReload()
            if settings.radius != oldValue.radius || settings.includeGA != oldValue.includeGA {
                Task { await refresh() }
            }
            if settings.widgetRefreshSeconds != oldValue.widgetRefreshSeconds { scheduleWidgetPump() }
            if settings.rotate != oldValue.rotate {
                scheduleRotation()
                if !settings.rotate { model.featuredIndex = 0 }
            }
        }
    }
    @Published var model = PanelModel()
    @Published var placeName = Shared.location?.name ?? ""
    @Published var locationStatus = ""
    @Published var lastWidgetReload: Date?

    var onSettingsChange: (() -> Void)?
    /// True while something visible (panel or settings preview) wants live updates.
    var wantsLive: () -> Bool = { false }
    /// Receives each fetched flight list (spotter alerts, menu-bar readout).
    var onFlights: (([Flight]) -> Void)?
    /// True when `onFlights` needs data even while nothing is visible.
    var wantsBackgroundFlights: () -> Bool = { false }

    /// Set while the app is in the background on iOS: the widget pump stops fetching until it's back.
    var isPaused = false
    /// Whether `start()` may ask for location access by itself. The iPhone turns this off so the
    /// welcome screen (or "Use Current Location") owns the first prompt.
    var asksForLocationAtStart = true

    private let locationManager = CLLocationManager()
    private var timers: [Timer] = []
    private var widgetTimer: Timer?
    private var rotateTimer: Timer?

    func start() {
        startLocation()
        Task { await refresh() }
        timers.append(Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.wantsLive() else { return }
                await self.refresh()
            }
        })
        scheduleRotation()
        scheduleWidgetPump()
        // A recorded track corrected a route (detail view or radar selection): show it everywhere now.
        NotificationCenter.default.addObserver(forName: RouteCorrection.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task {
                    await self.refresh()
                    self.reloadWidgets()
                }
            }
        }
    }

    // MARK: Data

    func refresh() async {
        guard let loc = Shared.location else {
            model.status = "No location set — open Settings"
            return
        }
        do {
            let result = try await FlightService.nearbyResult(lat: loc.lat, lon: loc.lon,
                                                              radiusNM: settings.radius.nm, includeGA: settings.includeGA)
            let flights = result.flights
            let keepID = model.featured?.id
            // A list served from the shared cache (or the fallback when every source failed) keeps
            // its own time, so the panel can say how old it is.
            var m = PanelModel(flights: flights, placeName: loc.name, radiusNM: settings.radius.nm, updated: result.time)
            m.total = result.total
            m.restingUntil = result.restingUntil
            m.placePinned = !locationMode.followsDevice
            // Nearest first; only a rotating panel keeps its place in the cycle.
            m.featuredIndex = settings.rotate ? (flights.firstIndex { $0.id == keepID } ?? 0) : 0
            m.runwayPhases = RunwayPhase.listPhases(for: flights, previous: model.runwayPhases, phase: ApproachAnalyzer.listPhase)
            m.status = flights.isEmpty ? "Quiet skies — nothing within \(settings.display.radius(settings.radius.nm))" : ""
            model = m
            SpottingLogStore.shared.record(flights)
            onFlights?(flights)
        } catch {
            model.status = FeedError.status(for: error)
            model.restingUntil = (error as? FeedError)?.restingUntil
            // Past the fallback age the old list is more misleading than useful: show the notice.
            if (model.dataAge() ?? 0) > NearbyCache.fallbackAge { model.flights = []; model.total = nil }
        }
    }

    /// The featured-flight rotation timer runs only while rotation is on (it then does nothing
    /// unless the panel or preview is on screen).
    private func scheduleRotation() {
        rotateTimer?.invalidate()
        rotateTimer = nil
        guard settings.rotate else { return }
        rotateTimer = Timer.scheduledTimer(withTimeInterval: 7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rotate() }
        }
    }

    private func rotate() {
        guard settings.rotate, wantsLive() else { return }
        let n = min(5, model.flights.count)
        guard n > 1 else { return }
        withAnimation(.easeInOut(duration: 0.4)) { model.featuredIndex = (model.featuredIndex + 1) % n }
    }

    // MARK: Widgets

    /// Reloads every widget now (settings, location, Refresh). The next pump tick takes the data
    /// as its new baseline instead of reloading again.
    func reloadWidgets() {
        widgetBaselines = [:]
        Shared.widgetKinds.forEach { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
        lastWidgetReload = Date()
    }

    /// Push settings changes to the widgets right away (debounced while dragging/typing).
    private var settingsReloadTask: Task<Void, Never>?
    private func scheduleSettingsReload() {
        settingsReloadTask?.cancel()
        settingsReloadTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { reloadWidgets() }
        }
    }

    /// What each widget area showed at the last reload, by `WidgetArea.id`.
    private var widgetBaselines: [String: (time: Date, flights: [Flight])] = [:]
    /// Number of installed FlightDesk widgets, re-checked every few minutes.
    private var installedWidgets: (count: Int, checked: Date)?

    /// Every `widgetRefreshSeconds`: fetch fresh data for the areas widgets show (through the shared
    /// cache, which the widget then reuses) and reload the widgets only when it changed meaningfully.
    /// The same fetch feeds spotter alerts and the menu-bar readout.
    private func scheduleWidgetPump() {
        widgetTimer?.invalidate()
        widgetTimer = Timer.scheduledTimer(withTimeInterval: Double(max(10, settings.widgetRefreshSeconds)), repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.widgetPumpTick() }
        }
    }

    private var appWidgetArea: WidgetArea? {
        Shared.location.map { WidgetArea(lat: $0.lat, lon: $0.lon, radiusNM: settings.radius.nm, includeGA: settings.includeGA) }
    }

    /// Areas to keep fresh: those widgets recorded, or the app's own until a widget has drawn.
    private func widgetAreas() async -> [WidgetArea] {
        let now = Date()
        if now.timeIntervalSince(installedWidgets?.checked ?? .distantPast) > 600 {
            let count = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
                WidgetCenter.shared.getCurrentConfigurations { result in
                    // On error assume widgets exist, so they keep updating.
                    done.resume(returning: (try? result.get())?.filter { Shared.widgetKinds.contains($0.kind) }.count ?? 1)
                }
            }
            installedWidgets = (count, now)
        }
        guard installedWidgets?.count != 0 else { return [] }
        let recorded = WidgetDemand.current(now: now)
        return recorded.isEmpty ? appWidgetArea.map { [$0] } ?? [] : recorded
    }

    private func widgetPumpTick() async {
        guard !isPaused else { return }
        var appAreaFlights: [Flight]?
        var fresh: [String: [Flight]] = [:]
        var changed = false
        let appArea = appWidgetArea
        for area in await widgetAreas() {
            guard let all = try? await FlightService.allNearby(lat: area.lat, lon: area.lon, radiusNM: area.radiusNM) else { continue }
            if area.lat == appArea?.lat, area.lon == appArea?.lon, area.radiusNM == appArea?.radiusNM { appAreaFlights = all }
            let shown = WidgetRefresh.shown(all, includeGA: area.includeGA)
            fresh[area.id] = shown
            let now = Date()
            if let base = widgetBaselines[area.id] {
                if WidgetRefresh.isMeaningfulChange(drawn: base.flights, drawnAt: base.time, fresh: shown, now: now, observer: area.observer) {
                    changed = true
                }
            } else {
                // First look since a reload: the widget just drew about this.
                widgetBaselines[area.id] = (now, shown)
            }
        }
        if changed {
            Shared.widgetKinds.forEach { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
            lastWidgetReload = Date()
            let now = Date()
            widgetBaselines = fresh.mapValues { (now, $0) }
        }
        // The spotting log takes the app area's list whenever it was fetched anyway.
        if let all = appAreaFlights { recordInLog(all) }
        // Spotter alerts and the menu-bar readout see every aircraft in range (GA included) while hidden.
        guard let onFlights, wantsBackgroundFlights(), let loc = Shared.location else { return }
        // They take routes and diversions from the enriched panel list, so keep it from going stale
        // (it shares the feed download; route lookups are cached).
        if Date().timeIntervalSince(model.updated ?? .distantPast) > 60 { await refresh() }
        if appAreaFlights == nil {
            appAreaFlights = try? await FlightService.allNearby(lat: loc.lat, lon: loc.lon, radiusNM: settings.radius.nm)
            if let all = appAreaFlights { recordInLog(all) }
        }
        if let all = appAreaFlights { onFlights(all) }
    }

    /// Background lists carry no routes: the log takes them from the panel's enriched list (no lookups).
    private func recordInLog(_ flights: [Flight]) {
        guard SpottingLogStore.shared.isEnabled else { return }
        let known = Dictionary(model.flights.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        SpottingLogStore.shared.record(FlightListFilter.merging(flights, known: known))
    }

    // MARK: Location

    /// "Current Location" (follows the device) or a pinned place. Saved in the app group, where the
    /// widgets read it for their header hint.
    @Published private(set) var locationMode = LocationMode(followsDevice: true) {
        didSet {
            guard locationMode.followsDevice != oldValue.followsDevice else { return }
            Shared.followsDevice = locationMode.followsDevice
            model.placePinned = !locationMode.followsDevice
        }
    }
    var followsDevice: Bool { locationMode.followsDevice }
    /// Location permission, kept current for Settings.
    @Published private(set) var permission: LocationPermission = .notDetermined
    /// Bumped whenever the stored location moves (also when the name stays the same).
    @Published private(set) var locationRevision = 0
    /// True when the latest move came from following the device: the board, selection and map zoom
    /// are kept (the map pans only if the user hasn't moved it), rather than reset as for a new place.
    private(set) var lastMoveFollowed = false

    /// True while the device is being watched for moves.
    private var isTracking = false
    #if os(macOS)
    private var locationPoll: Timer?
    private var wakeObserver: NSObjectProtocol?
    #endif
    private var geocodeGate = RateGate.geocoding()
    private var widgetLocationGate = RateGate.widgetReloads()
    private var deferredWidgetReload: Task<Void, Never>?
    private var deferredRename: Task<Void, Never>?
    /// Bumped by every location change, so a slow geocode for an older fix (or a fix that arrived
    /// before the user pinned a place) is dropped.
    private var locationGeneration = 0

    /// Reads the saved mode (a first run follows the device) and starts watching if it follows.
    private func startLocation() {
        permission = Self.permission(locationManager.authorizationStatus)
        let legacy = UserDefaults.standard.object(forKey: "location.followsDevice") as? Bool
        locationMode = LocationMode.initial(stored: Shared.followsDevice, legacyFollows: legacy,
                                            hasLocation: Shared.location != nil, permission: permission)
        Shared.followsDevice = locationMode.followsDevice
        model.placePinned = !locationMode.followsDevice
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
        #if os(macOS)
        // Asleep the Mac may have moved (a laptop taken to another city): look again on wake,
        // once the network is back.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, self.isTracking else { return }
                self.locationManager.requestLocation()
            }
        }
        #endif
        updateTracking()
    }

    /// Full change of place (a manual pick or "Use Current Location"): a new board, reframed map
    /// and widgets reloaded now. `followed` marks a quiet move while following the device instead.
    func setLocation(lat: Double, lon: Double, name: String, followed: Bool = false) {
        locationGeneration += 1
        Shared.setLocation(lat: lat, lon: lon, name: name)
        WidgetDemand.clear()
        lastMoveFollowed = followed
        placeName = name
        locationStatus = ""
        if followed {
            // Keep the flights on screen until the new fetch replaces them.
            model.placeName = name
        } else {
            model = PanelModel()
            model.placePinned = !locationMode.followsDevice
        }
        locationRevision += 1
        Task { await refresh() }
        if followed {
            reloadWidgetsForLocation()
        } else {
            deferredWidgetReload?.cancel(); deferredWidgetReload = nil
            widgetLocationGate.record(Date())
            reloadWidgets()
        }
    }

    func setManualLocation(_ text: String) async -> Bool {
        locationStatus = "Searching…"
        geocodeGate.record(Date())
        guard let r = await FlightService.resolve(text) else {
            locationStatus = "Couldn’t find “\(text)”. Try a nearby city, an airport code or coordinates like 39.74, -104.99."
            return false
        }
        locationMode.pin()
        updateTracking()
        setLocation(lat: r.lat, lon: r.lon, name: r.name)
        return true
    }

    /// "Use Current Location": follow the device from now on, starting with a fresh fix.
    func requestCurrentLocation() {
        locationMode.follow()
        locationStatus = permission == .denied ? Self.deniedMessage : Self.findingMessage
        if isTracking { requestFreshFix() } else { updateTracking() }
    }

    #if os(iOS)
    /// FlightDesk came to the front: watch for moves while it's on screen.
    func resumeFollowing() {
        locationManager.stopMonitoringSignificantLocationChanges()
        updateTracking()
    }

    /// FlightDesk left the screen: stop the GPS. With Always access (never asked for) the location
    /// still follows big moves for the widgets.
    func suspendFollowing() {
        stopTracking()
        if followsDevice, locationManager.authorizationStatus == .authorizedAlways,
           CLLocationManager.significantLocationChangeMonitoringAvailable() {
            locationManager.startMonitoringSignificantLocationChanges()
        }
    }
    #endif

    /// Starts or stops watching the device to match the mode and permission. Pinned never watches,
    /// so an authorization callback can't move a chosen place.
    private func updateTracking() {
        switch locationMode.tracking(for: permission) {
        case .off:
            stopTracking()
            if locationStatus == Self.deniedMessage || locationStatus == Self.findingMessage { locationStatus = "" }
        case .requestPermission:
            stopTracking()
            // Hosts that turn off `asksForLocationAtStart` (the iPhone, whose welcome screen owns
            // the first prompt) ask only once the user chose "Use Current Location", not on launch,
            // scene activation or the authorization callback CoreLocation sends at start.
            guard asksForLocationAtStart || locationMode.awaitingRequestedFix else { return }
            locationManager.requestWhenInUseAuthorization()
        case .denied:
            stopTracking()
            if locationMode.awaitingRequestedFix || Shared.location == nil { locationStatus = Self.deniedMessage }
        case .track:
            startTracking()
        }
    }

    private func startTracking() {
        guard !isTracking else {
            if locationMode.awaitingRequestedFix { requestFreshFix() }
            return
        }
        #if os(iOS)
        guard !isPaused else { return }
        // Cheap: cell/Wi-Fi accuracy, and only told about moves of a kilometre or more.
        locationManager.distanceFilter = 1_000
        locationManager.startUpdatingLocation()
        #else
        if CLLocationManager.significantLocationChangeMonitoringAvailable() {
            locationManager.startMonitoringSignificantLocationChanges()
        }
        locationManager.requestLocation()
        locationPoll = Timer.scheduledTimer(withTimeInterval: 12 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isTracking else { return }
                self.locationManager.requestLocation()
            }
        }
        #endif
        isTracking = true
    }

    private func stopTracking() {
        guard isTracking else { return }
        isTracking = false
        #if os(iOS)
        locationManager.stopUpdatingLocation()
        #else
        locationManager.stopMonitoringSignificantLocationChanges()
        locationPoll?.invalidate()
        locationPoll = nil
        #endif
    }

    /// A fix now, while already tracking.
    private func requestFreshFix() {
        #if os(iOS)
        // Restarting delivers a fix straight away (requestLocation mustn't overlap updates).
        locationManager.stopUpdatingLocation()
        locationManager.startUpdatingLocation()
        #else
        locationManager.requestLocation()
        #endif
    }

    private func handleFix(_ fix: GeoPoint, accuracy: Double, age: TimeInterval) {
        let current = Shared.location
        let decision = LocationMove.decide(fix: fix, accuracy: accuracy, age: age,
                                           current: current.map { GeoPoint(lat: $0.lat, lon: $0.lon) },
                                           currentNamed: current.map { LocationMove.isNamed($0.name) } ?? false,
                                           mode: locationMode)
        let requested = locationMode.awaitingRequestedFix
        guard decision != .ignore else { return }
        locationMode.requestFinished()
        switch decision {
        case .ignore: break
        case .rename:
            if locationStatus == Self.findingMessage { locationStatus = "" }
            scheduleRename()
        case .move where requested || current == nil:
            // Asked for (or the first place ever): name it now and treat it as a new place.
            geocodeGate.record(Date())
            let generation = locationGeneration
            Task {
                let name = await FlightService.placeName(lat: fix.lat, lon: fix.lon)
                guard self.followsDevice, generation == self.locationGeneration else { return }
                self.setLocation(lat: fix.lat, lon: fix.lon, name: name)
            }
        case .move:
            followMove(to: fix)
        }
    }

    /// A quiet move while following: named now if the geocoder allows, else under the old name
    /// until it does.
    private func followMove(to fix: GeoPoint) {
        let now = Date()
        if geocodeGate.isOpen(now: now) {
            geocodeGate.record(now)
            locationGeneration += 1
            let generation = locationGeneration
            Task {
                let name = await FlightService.placeName(lat: fix.lat, lon: fix.lon)
                guard self.followsDevice, generation == self.locationGeneration else { return }
                self.setLocation(lat: fix.lat, lon: fix.lon, name: name, followed: true)
            }
        } else {
            let name = Shared.location?.name ?? ""
            setLocation(lat: fix.lat, lon: fix.lon,
                        name: name.isEmpty ? String(format: "%.2f, %.2f", fix.lat, fix.lon) : name, followed: true)
            scheduleRename()
        }
    }

    /// Re-names the stored location (same position) once the geocoder allows, without resetting anything.
    private func scheduleRename() {
        guard deferredRename == nil else { return }
        let wait = geocodeGate.delay(now: Date())
        deferredRename = Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            defer { self.deferredRename = nil }
            guard !Task.isCancelled, self.followsDevice, let loc = Shared.location else { return }
            self.geocodeGate.record(Date())
            let generation = self.locationGeneration
            let name = await FlightService.placeName(lat: loc.lat, lon: loc.lon)
            guard self.followsDevice, generation == self.locationGeneration, name != loc.name else { return }
            Shared.setLocation(lat: loc.lat, lon: loc.lon, name: name)
            self.placeName = name
            self.model.placeName = name
            self.reloadWidgetsForLocation()
        }
    }

    /// Widgets follow the device too, but location alone reloads them at most every 15 minutes
    /// (a later move is caught up when the wait ends).
    private func reloadWidgetsForLocation() {
        let wait = widgetLocationGate.delay(now: Date())
        guard wait > 0 else {
            widgetLocationGate.record(Date())
            reloadWidgets()
            return
        }
        guard deferredWidgetReload == nil else { return }
        deferredWidgetReload = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self.deferredWidgetReload = nil
            self.widgetLocationGate.record(Date())
            self.reloadWidgets()
        }
    }

    private static func permission(_ status: CLAuthorizationStatus) -> LocationPermission {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        default: return .granted
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            // CoreLocation calls this on every launch: `updateTracking` leaves a pinned place alone.
            self.permission = Self.permission(status)
            self.updateTracking()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last else { return }
        let fix = GeoPoint(lat: l.coordinate.latitude, lon: l.coordinate.longitude)
        let accuracy = l.horizontalAccuracy
        let age = -l.timestamp.timeIntervalSinceNow
        Task { @MainActor in self.handleFix(fix, accuracy: accuracy, age: age) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            // Background lookups fail quietly (the next one may work); only a requested one says so.
            guard self.locationMode.awaitingRequestedFix else { return }
            self.locationMode.requestFinished()
            if (error as? CLError)?.code == .denied { return }
            self.locationStatus = "Couldn’t get \(DeviceName.this)’s location. Search for a place instead."
        }
    }

    private static let findingMessage = "Finding your location…"
    #if os(macOS)
    static let deniedMessage = "Location access is off for FlightDesk. Turn it on in System Settings, or search for a place."
    #else
    static let deniedMessage = "Location access is off for FlightDesk. Turn it on in Settings, or search for a place."
    #endif
}
