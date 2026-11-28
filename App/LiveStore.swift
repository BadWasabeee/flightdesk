import Foundation
import SwiftUI
import CoreLocation
import WidgetKit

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

    private let locationManager = CLLocationManager()
    private var timers: [Timer] = []
    private var widgetTimer: Timer?
    private var rotateTimer: Timer?

    func start() {
        locationManager.delegate = self
        if Shared.location == nil { requestCurrentLocation() }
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

    func setLocation(lat: Double, lon: Double, name: String) {
        Shared.setLocation(lat: lat, lon: lon, name: name)
        WidgetDemand.clear()
        placeName = name
        locationStatus = ""
        model = PanelModel()
        Task { await refresh() }
        reloadWidgets()
    }

    func setManualLocation(_ text: String) async -> Bool {
        locationStatus = "Searching…"
        guard let r = await FlightService.resolve(text) else {
            locationStatus = "Couldn’t find “\(text)”. Try a nearby city, an airport code or coordinates like 39.74, -104.99."
            return false
        }
        #if os(iOS)
        followsDevice = false
        #endif
        setLocation(lat: r.lat, lon: r.lon, name: r.name)
        return true
    }

    #if os(iOS)
    /// The location follows the iPhone (refreshed whenever FlightDesk comes to the front) rather
    /// than a place chosen in Settings.
    @Published private(set) var followsDevice = UserDefaults.standard.bool(forKey: "location.followsDevice") {
        didSet { UserDefaults.standard.set(followsDevice, forKey: "location.followsDevice") }
    }

    /// Updates a device-following location quietly (no status text) when access is already granted.
    func refreshDeviceLocationIfFollowing() {
        guard followsDevice else { return }
        switch locationManager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            wantsCurrentLocation = true
            locationManager.requestLocation()
        default: break
        }
    }
    #endif

    /// True between asking for the current location and getting it (iOS reports authorization on
    /// every launch, which mustn't overwrite a manually chosen place).
    private var wantsCurrentLocation = false

    func requestCurrentLocation() {
        wantsCurrentLocation = true
        #if os(iOS)
        followsDevice = true
        #endif
        locationStatus = "Finding your location…"
        switch locationManager.authorizationStatus {
        case .notDetermined: locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            locationStatus = Self.deniedMessage
        default: locationManager.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            #if os(macOS)
            case .authorizedAlways, .authorized: manager.requestLocation()
            #else
            // Only ask for a fix after the user chose "current location" (a manual place stays put).
            case .authorizedAlways, .authorizedWhenInUse:
                if self.wantsCurrentLocation { manager.requestLocation() }
            #endif
            case .denied, .restricted: self.locationStatus = Self.deniedMessage
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        Task { @MainActor in
            self.wantsCurrentLocation = false
            #if os(iOS)
            // A fresh fix a few hundred metres from the last one isn't worth resetting the board for.
            // (Unless the last name is only coordinates: reverse geocoding failed then, so try again.)
            if let old = Shared.location, old.name.contains(where: \.isLetter),
               FlightService.gcDistance(old.lat, old.lon, c.latitude, c.longitude) < 0.3 {
                self.locationStatus = ""
                return
            }
            #endif
            let name = await FlightService.placeName(lat: c.latitude, lon: c.longitude)
            self.setLocation(lat: c.latitude, lon: c.longitude, name: name)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.locationStatus = "Couldn’t get \(DeviceName.this)’s location. Search for a place instead." }
    }

    #if os(macOS)
    private static let deniedMessage = "Location access is off for FlightDesk. Turn it on in System Settings, or search for a place."
    #else
    private static let deniedMessage = "Location access is off for FlightDesk. Turn it on in Settings, or search for a place."
    #endif
}
