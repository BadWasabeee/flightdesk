import SwiftUI
import MapKit

/// Main window content: a searchable aircraft list beside either the live radar map or the full
/// detail of one flight (one click on a plane or row opens it). Settings replaces both: its
/// tabs fill the sidebar and the selected pane the content area, with Back returning to either.
struct MainWindowView: View {
    @ObservedObject var store: LiveStore
    @ObservedObject var radar: RadarModel

    /// The user's board settings in the Standard look, which follows the system appearance.
    private var display: DisplayOptions {
        var o = store.settings.display
        o.style = .standard
        return o
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $radar.sidebar) {
            Group {
                if radar.settingsTab != nil {
                    SettingsSidebar(radar: radar)
                } else if radar.showsLogbook {
                    LogbookList(model: radar.logbook)
                } else {
                    FlightList(radar: radar,
                               flights: radar.listFlights,
                               total: radar.flights.count,
                               feed: radar.feed,
                               radius: store.settings.radius,
                               includeGA: store.settings.includeGA,
                               hasLocation: !store.placeName.isEmpty || Shared.location != nil,
                               locationStatus: store.locationStatus)
                        // On the list, not the split view, so Settings' sidebar has no search field.
                        .searchable(text: $radar.query, placement: .sidebar, prompt: "Callsign, reg, type, airport")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter(radar: radar) }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 420)
        } detail: {
            content
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .onExitCommand {
            // Esc while typing just ends editing; it only navigates back from outside a text field.
            if let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                window.makeFirstResponder(nil)
                return
            }
            withAnimation(MainWindowController.motion) { _ = radar.cancel() }
        }
        .environment(\.displayOptions, display)
        .frame(minWidth: 900, minHeight: 600)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        ZStack {
            if let tab = radar.settingsTab {
                SettingsPane(tab: tab, store: store)
                    .transition(.opacity)
            } else if radar.showsLogbook {
                LogbookContent(radar: radar, model: radar.logbook)
                    .transition(.opacity)
            } else if let detail = radar.detail {
                FlightDetailView(model: detail, startDistance: radar.detailDistance ?? radar.mapDistance,
                                 onDistanceChange: { [radar] in radar.detailDistance = $0 },
                                 zoomRequests: radar.mapZoom.eraseToAnyPublisher())
                    .id(detail.hex)
                    .environment(\.openFlightDetail) { [radar] f in
                        withAnimation(MainWindowController.motion) { radar.showDetail(hex: f.id, snapshot: f) }
                    }
                    .environment(\.closeFlightDetail) { [radar] in
                        withAnimation(MainWindowController.motion) { radar.closeDetail() }
                    }
                    .transition(.opacity)
            } else {
                RadarMap(radar: radar, radiusNM: store.settings.radius.nm, placeName: store.placeName,
                         locationStatus: store.locationStatus)
                    .transition(.opacity)
            }
        }
    }

    // MARK: Title

    private var title: String {
        if radar.settingsTab != nil { return "Settings" }
        if radar.showsLogbook { return "Logbook" }
        return detailTitle ?? "FlightDesk"
    }

    /// The shown flight's number (or hex while loading), nil on the map.
    private var detailTitle: String? {
        guard let detail = radar.detail else { return nil }
        let number = radar.detailFlight?.displayNumber ?? ""
        return number.isEmpty ? detail.hex.uppercased() : number
    }

    private var subtitle: String {
        if let tab = radar.settingsTab { return tab.title }
        if radar.showsLogbook { return "Stored only on this Mac" }
        if radar.detail != nil {
            guard let f = radar.detailFlight else { return "Loading…" }
            if let r = f.route, let to = f.destination {
                let route = "\(r.from.city.isEmpty ? r.from.code : r.from.city) → \(to.city.isEmpty ? to.code : to.city)"
                return [route, f.situation?.title].compactMap { $0 }.joined(separator: " · ")
            }
            return [FlightRowText.operatorName(f), f.typeCode].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        guard !store.placeName.isEmpty else { return "No location set" }
        return "\(store.placeName) · \(feedSummary)"
    }

    private var feedSummary: String {
        let radius = display.radius(store.settings.radius.nm)
        switch radar.feed {
        case .loading: return "Looking for aircraft…"
        case .noLocation: return "No location set"
        case .offline: return radar.flights.isEmpty ? "Offline" : "Offline · \(count(radar.flights.count)) last seen"
        case .empty, .live: return "\(count(radar.flights.count)) within \(radius)"
        case .stale:
            let note = radar.staleNote() ?? "Not updating"
            return "\(count(radar.flights.count)) within \(radius) · \(note)"
        }
    }

    private func count(_ n: Int) -> String { n == 0 ? "No aircraft" : "\(n) aircraft" }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if radar.settingsTab != nil || radar.showsLogbook || radar.detail != nil {
            ToolbarItem(placement: .navigation) {
                Button { withAnimation(MainWindowController.motion) { _ = radar.goBack() } } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
                .help(backHelp)
            }
        }
        if radar.settingsTab == nil && radar.showsLogbook {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    let log = SpottingLogStore.shared
                    radar.logbook.export(radar.logbook.visible(in: log, db: SpotterAlerts.shared.database))
                } label: {
                    Label("Export CSV…", systemImage: "square.and.arrow.up")
                }
                .help("Export the aircraft shown to a CSV file")
            }
        } else if radar.settingsTab == nil {
            radarActions
        }
    }

    /// Where Back goes: from Settings to the flight or map underneath, from a flight to the map.
    private var backHelp: String {
        if radar.settingsTab != nil, radar.showsLogbook { return "Back to the logbook (⌘[)" }
        if radar.settingsTab != nil, let flight = detailTitle { return "Back to \(flight) (⌘[)" }
        return "Back to the map (⌘[)"
    }

    /// Radius, Airlines Only and Refresh (hidden in Settings, which has its own radius control).
    @ToolbarContentBuilder
    private var radarActions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Radius", selection: $store.settings.radius) {
                ForEach(SearchRadius.allCases, id: \.self) { Text(display.radius($0.nm)).tag($0) }
            }
            .pickerStyle(.menu)
            .help("Search radius")
            Toggle(isOn: Binding(get: { !store.settings.includeGA }, set: { store.settings.includeGA = !$0 })) {
                Label("Airlines Only", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help(store.settings.includeGA ? "Show only airline flights" : "Show all aircraft, including private and general aviation")
            Button { Task { await radar.refresh() } } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help(refreshHelp)
        }
    }

    private var refreshHelp: String {
        guard let t = radar.updated else { return "Refresh now (⌘R)" }
        return "Refresh now (⌘R) · updated \(t.formatted(date: .omitted, time: .standard))"
    }
}

extension RadarModel {
    /// Opens `f`'s detail in the window, with the window's transition.
    func open(_ f: Flight) {
        withAnimation(MainWindowController.motion) { showDetail(hex: f.id, snapshot: f) }
    }
}

// MARK: - Sidebar

private struct FlightList: View {
    @ObservedObject var radar: RadarModel
    let flights: [Flight]
    let total: Int
    let feed: RadarFeedState
    let radius: SearchRadius
    let includeGA: Bool
    let hasLocation: Bool
    let locationStatus: String
    @ObservedObject private var log = SpottingLogStore.shared
    @ObservedObject private var alerts = SpotterAlerts.shared
    @Environment(\.displayOptions) private var o
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Rows currently drawn by the list (roughly the visible ones), so selecting a plane on the
    /// map only scrolls when its row is off screen.
    @State private var onScreen: Set<Flight.ID> = []

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                if alerts.showsOptInCard, !flights.isEmpty {
                    // "Want alerts like this?": only its Turn On button asks for notification permission.
                    AlertOptInCard()
                        .selectionDisabled()
                        .listRowSeparator(.hidden)
                        .padding(.vertical, 4)
                }
                if !flights.isEmpty {
                    Section {
                        ForEach(flights) { f in
                            FlightRow(f: f, phase: radar.runwayPhases[f.id],
                                      firstSighting: log.firstTypeSightings.contains(f.id))
                                .tag(f.id)
                                .onAppear { onScreen.insert(f.id) }
                                .onDisappear { onScreen.remove(f.id) }
                        }
                    } header: {
                        header
                    }
                }
            }
            .contextMenu(forSelectionType: Flight.ID.self) { ids in
                if let f = flight(ids) { FlightMenu(f: f, radar: radar) }
            } primaryAction: { ids in
                if let f = flight(ids) { radar.open(f) }
            }
            .onKeyPress(.space) {
                guard let id = radar.selection, let f = radar.flights.first(where: { $0.id == id }) else { return .ignored }
                radar.open(f)
                return .handled
            }
            .onChange(of: radar.selection) { _, id in
                // A row clicked in the list is already in view; one picked on the map may not be.
                guard let id, !onScreen.contains(id) else { return }
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .center) }
            }
            // Rows hold still while the pointer is over the list; the newest order applies on leaving.
            .onHover { radar.holdListOrder($0) }
            .onDisappear { radar.holdListOrder(false) }
            .environment(\.openFlightDetail) { [radar] f in radar.open(f) }
            .overlay { emptyState }
        }
    }

    /// Selecting a row (click or arrow keys) shows that flight's detail in the window, and the
    /// detail follows the selection as it moves, like Mail's message list.
    private var selection: Binding<Flight.ID?> {
        Binding(get: { radar.selection }, set: { id in
            guard let id else { radar.selection = nil; return }
            if let f = flight([id]), radar.detail?.hex != id { radar.open(f) } else { radar.selection = id }
        })
    }

    private func flight(_ ids: Set<Flight.ID>) -> Flight? {
        guard let id = ids.first else { return nil }
        return radar.flights.first { $0.id == id } ?? (radar.selected?.id == id ? radar.selected : nil)
    }

    private var header: some View {
        HStack {
            Text(flights.count == total ? "\(total) aircraft" : "\(flights.count) of \(total) aircraft")
                .monospacedDigit()
            Spacer()
            Menu {
                Picker("Sort By", selection: $radar.sort) {
                    ForEach(FlightSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text("Sort: \(radar.sort.title)")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Sort by \(radar.sort.title)")
            .help("Sort the list")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !hasLocation {
            ContentUnavailableView {
                Label("No Location", systemImage: "location.slash")
            } description: {
                Text(locationStatus.isEmpty ? "Choose where you are to see the aircraft flying nearby." : locationStatus)
            } actions: {
                Button("Use Current Location") { radar.store.requestCurrentLocation() }
                Button("Choose a Place…") { (NSApp.delegate as? AppDelegate)?.openSettings(tab: .general) }
            }
        } else if flights.isEmpty && total > 0 {
            ContentUnavailableView.search(text: radar.query)
        } else if flights.isEmpty {
            switch feed {
            case .offline:
                ContentUnavailableView {
                    Label("Can’t Reach the Flight Feed", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("FlightDesk will keep trying.")
                } actions: {
                    Button("Try Again") { Task { await radar.refresh() } }
                }
            case .empty:
                ContentUnavailableView {
                    Label("Quiet Skies", systemImage: "airplane")
                } description: {
                    Text("No aircraft within \(o.radius(radius.nm)) right now.")
                } actions: {
                    if let wider = SearchRadius.allCases.last, wider != radius {
                        Button("Search Within \(o.radius(wider.nm))") { radar.store.settings.radius = wider }
                    }
                    if !includeGA {
                        Button("Include Private & GA") { radar.store.settings.includeGA = true }
                    }
                }
            case .loading, .live, .stale, .noLocation:
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for aircraft…").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Settings

/// The Settings tabs, in the sidebar while Settings is shown.
private struct SettingsSidebar: View {
    @ObservedObject var radar: RadarModel

    var body: some View {
        List(selection: Binding(get: { radar.settingsTab }, set: { if let tab = $0 { radar.showSettings(tab) } })) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
        }
        .accessibilityLabel("Settings")
    }
}

/// One Settings tab's form, centred at a readable width over a full-bleed background.
private struct SettingsPane: View {
    let tab: SettingsTab
    let store: LiveStore

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings(store: store)
            case .widget: WidgetSettings(store: store)
            case .alerts: SpotterSettingsView(store: store)
            case .sources: SourcesSettings(store: store)
            }
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: SettingsMetrics.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .id(tab)
    }
}

/// Actions for one aircraft (list and map context menus).
private struct FlightMenu: View {
    let f: Flight
    let radar: RadarModel

    var body: some View {
        Button("Open Details") { radar.open(f) }
        Button("Open in New Window") { FlightDetail.showInNewWindow(hex: f.id, snapshot: f) }
        Divider()
        if let number = f.secondaryNumber { Button("Copy Flight Number") { copy(number) } }
        if !f.callsign.isEmpty { Button("Copy Callsign") { copy(f.callsign) } }
        if let reg = f.registration { Button("Copy Registration") { copy(reg) } }
        Button("Copy ICAO Hex") { copy(f.id.uppercased()) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - Map

private struct RadarMap: View {
    @ObservedObject var radar: RadarModel
    let radiusNM: Int
    /// Passed so the map redraws when the location changes.
    let placeName: String
    let locationStatus: String
    @State private var camera: MapCameraPosition
    @State private var region: MKCoordinateRegion?
    @State private var mapSize: CGSize = .zero
    @State private var labelled: Set<String> = []
    @State private var hovered: String?
    @Environment(\.displayOptions) private var o
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(radar: RadarModel, radiusNM: Int, placeName: String, locationStatus: String) {
        self.radar = radar
        self.radiusNM = radiusNM
        self.placeName = placeName
        self.locationStatus = locationStatus
        _camera = State(initialValue: radar.mapRegion.map { .region($0) } ?? .automatic)
        _region = State(initialValue: radar.mapRegion)
    }

    private var observer: GeoPoint? { Shared.location.map { GeoPoint(lat: $0.lat, lon: $0.lon) } }

    private var framingKey: String {
        "\(observer.map { "\($0.lat),\($0.lon)" } ?? "")|\(radiusNM)"
    }

    private var motion: Animation? { reduceMotion ? nil : .default }

    var body: some View {
        let selected = radar.flights.first { $0.id == radar.selection }
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            if let observer {
                // A polygon, not MapCircle: MapCircle stopped the map rendering tiles while on screen.
                MapPolygon(coordinates: FlightMath.removingRepeats(FlightMath.circle(around: observer, radiusNM: Double(radiusNM)))
                    .map(coordinate))
                    .foregroundStyle(Color.blue.opacity(0.04))
                    .stroke(Color.blue.opacity(0.55), lineWidth: 1.5)
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: observer.lat + Double(radiusNM) / 60,
                                                                  longitude: observer.lon), anchor: .center) {
                    Text(o.radius(radiusNM))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.blue.opacity(0.85)))
                        .accessibilityLabel("Search radius \(o.radius(radiusNM))")
                }
                .annotationTitles(.hidden)
                Annotation("You", coordinate: coordinate(observer), anchor: .center) {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(radius: 1)
                        .accessibilityLabel("Your location")
                }
            }
            if let selected {
                // The selected aircraft's path, drawn as in its detail (shared with the iPhone map).
                FlightPathContent(overlay: radar.pathOverlay(for: selected), scheme: scheme)
                FlightAirportsContent(flight: selected)
            }
            // The selected aircraft is drawn last so it sits on top.
            ForEach(radar.flights.filter { $0.id != radar.selection }) { aircraft($0, selected: false) }
            if let selected { aircraft(selected, selected: true) }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls {
            MapZoomStepper()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            region = context.region
            radar.mapRegionChanged(context.region)
            radar.mapDistance = context.camera.distance
            relabel()
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { mapSize = geo.size; relabel() }
                    .onChange(of: geo.size) { _, size in mapSize = size; relabel() }
            }
        }
        .overlay(alignment: .topLeading) {
            if observer != nil { recenterButton.padding(10) }
        }
        .overlay(alignment: .top) { MapStatusBanner(feed: radar.feed, hasFlights: !radar.flights.isEmpty, radius: o.radius(radiusNM), staleNote: radar.staleNote()).padding(.top, 10) }
        .overlay {
            if observer == nil { NoLocationCard(store: radar.store, status: locationStatus) }
        }
        .onChange(of: framingKey, initial: true) {
            guard radar.framedKey != framingKey else { return }
            let old = radar.framedObserver, sameRadius = radar.framedKey?.hasSuffix("|\(radiusNM)") == true
            radar.framedKey = framingKey
            radar.framedObserver = observer
            // Following the device: keep the zoom, pan only if the user hasn't moved the map.
            if radar.store.lastMoveFollowed, sameRadius, let old, let observer, let r = region {
                follow(from: old, to: observer, in: r)
            } else {
                frameRadius()
            }
        }
        .onChange(of: radar.recenterRequests) { frameRadius() }
        .onReceive(radar.mapZoom) { factor in
            guard let r = region else { return }
            let span = MKCoordinateSpan(latitudeDelta: min(150, r.span.latitudeDelta * factor),
                                        longitudeDelta: min(300, r.span.longitudeDelta * factor))
            withAnimation(motion) { camera = .region(MKCoordinateRegion(center: r.center, span: span)) }
        }
        // Labels are laid out again on new data or when the camera stops, not on every tick.
        .onChange(of: radar.fetchRevision) { relabel() }
        .onChange(of: radar.selection) { _, id in
            relabel()
            reveal(id)
        }
    }

    private var recenterButton: some View {
        Button(action: frameRadius) {
            Image(systemName: "location")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        .help("Center on your location (⇧⌘L)")
        .accessibilityLabel("Center on your location")
    }

    private func aircraft(_ f: Flight, selected: Bool) -> some MapContent {
        Annotation(f.displayNumber, coordinate: coordinate(f.geoPoint), anchor: .center) {
            RadarAnnotation(f: f, selected: selected, showsLabel: selected || labelled.contains(f.id) || hovered == f.id,
                            radar: radar, hovered: $hovered)
                .equatable()
        }
        .annotationTitles(.hidden)
    }

    /// Picks which aircraft get labels for the current camera, keeping the previous ones where possible.
    private func relabel() {
        guard let r = region, mapSize.width > 0, mapSize.height > 0 else {
            labelled = radar.selection.map { [$0] } ?? []
            return
        }
        let viewport = MapLabelLayout.Viewport(center: GeoPoint(lat: r.center.latitude, lon: r.center.longitude),
                                               latitudeDelta: r.span.latitudeDelta, longitudeDelta: r.span.longitudeDelta,
                                               size: mapSize)
        let items = radar.flights.sorted { $0.distance < $1.distance }
            .map { MapLabelLayout.Item(id: $0.id, point: $0.geoPoint, text: $0.displayNumber) }
        let next = MapLabelLayout.labelled(items, in: viewport, pinned: radar.selection, prefer: labelled)
        if next != labelled { labelled = next }
    }

    /// Pans (keeping the zoom) to an aircraft selected in the list when it's off screen.
    private func reveal(_ id: Flight.ID?) {
        guard let id, let f = radar.flights.first(where: { $0.id == id }), let r = region else { return }
        let inside = abs(f.lat - r.center.latitude) < r.span.latitudeDelta * 0.42
            && abs(f.lon - r.center.longitude) < r.span.longitudeDelta * 0.42
        guard !inside else { return }
        withAnimation(motion) { camera = .region(MKCoordinateRegion(center: coordinate(f.geoPoint), span: r.span)) }
    }

    /// Keeps the zoom and pans with the user's move, unless they've panned the map elsewhere.
    private func follow(from old: GeoPoint, to new: GeoPoint, in r: MKCoordinateRegion) {
        guard let c = MapFollow.center(current: GeoPoint(lat: r.center.latitude, lon: r.center.longitude),
                                       latitudeDelta: r.span.latitudeDelta, longitudeDelta: r.span.longitudeDelta,
                                       old: old, new: new) else { return }
        withAnimation(motion) { camera = .region(MKCoordinateRegion(center: coordinate(c), span: r.span)) }
    }

    /// Fits the search-radius circle around the user.
    private func frameRadius() {
        guard let observer else { return }
        let d = Double(radiusNM) / 60 * 1.15
        let span = MKCoordinateSpan(latitudeDelta: d * 2, longitudeDelta: d * 2 / max(0.2, cos(observer.lat * .pi / 180)))
        withAnimation(motion) { camera = .region(MKCoordinateRegion(center: coordinate(observer), span: span)) }
    }

    private func coordinate(_ p: GeoPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
    }
}

/// One aircraft's map marker with its click, hover and context menu. Equatable on what it draws,
/// so a dead-reckoning tick that only moves the annotation doesn't rebuild the view inside it.
private struct RadarAnnotation: View, Equatable {
    let f: Flight
    let selected: Bool
    let showsLabel: Bool
    let radar: RadarModel
    @Binding var hovered: String?

    static func == (a: Self, b: Self) -> Bool {
        a.selected == b.selected && a.showsLabel == b.showsLabel && AircraftMarker.drawsSame(a.f, b.f)
    }

    var body: some View {
        let id = f.id
        AircraftMarker(f: f, selected: selected, showsLabel: showsLabel)
            .onTapGesture { [radar] in radar.open(radar.flights.first { $0.id == id } ?? f) }
            .onHover { inside in
                if inside { hovered = id } else if hovered == id { hovered = nil }
            }
            .contextMenu { FlightMenu(f: radar.flights.first { $0.id == id } ?? f, radar: radar) }
            .accessibilityAction { [radar] in radar.open(radar.flights.first { $0.id == id } ?? f) }
    }
}

/// Shown over the map until a location is set.
private struct NoLocationCard: View {
    let store: LiveStore
    let status: String

    var body: some View {
        ContentUnavailableView {
            Label("Set Your Location", systemImage: "location.slash")
        } description: {
            Text(status.isEmpty ? "FlightDesk shows the aircraft flying around the place you choose." : status)
        } actions: {
            Button("Use Current Location") { store.requestCurrentLocation() }
                .buttonStyle(.borderedProminent)
            Button("Choose a Place…") { (NSApp.delegate as? AppDelegate)?.openSettings(tab: .general) }
        }
        .frame(maxWidth: 380)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The sidebar's bottom bar: a Settings button that toggles between Settings and the radar, and
/// a Logbook button that toggles between the logbook and the radar.
private struct SidebarFooter: View {
    @ObservedObject var radar: RadarModel

    var body: some View {
        let inSettings = radar.settingsTab != nil
        let inLogbook = radar.showsLogbook && !inSettings
        VStack(spacing: 0) {
            Divider()
            HStack {
                // Leaving Settings is the toolbar's Back (⌘[), like the Logbook and a flight; one way out, not two.
                Button {
                    withAnimation(MainWindowController.motion) { radar.showSettings(radar.lastSettingsTab) }
                } label: {
                    Label("Settings", systemImage: inSettings ? "gearshape.fill" : "gearshape")
                        .labelStyle(.titleAndIcon)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(inSettings)
                .help("Settings (⌘,)")
                Spacer()
                Button {
                    withAnimation(MainWindowController.motion) {
                        if inLogbook { radar.closeLogbook() } else { radar.showLogbook() }
                    }
                } label: {
                    Label(inLogbook ? "Radar" : "Logbook", systemImage: inLogbook ? "dot.radiowaves.left.and.right" : "book")
                        .labelStyle(.titleAndIcon)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(inLogbook ? "Back to the radar" : "Every aircraft you’ve seen, kept on this Mac")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(.bar)
    }
}
