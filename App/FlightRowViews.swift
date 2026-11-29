// List rows, badges, chips and map markers for nearby aircraft. Shared by the Mac main window and
// the iPhone radar, so both draw flights the same way.

import SwiftUI

struct FlightRow: View {
    let f: Flight
    let phase: RunwayPhase?
    /// The spotting log had never seen this aircraft's type before.
    var firstSighting = false
    @Environment(\.displayOptions) private var o
    @Environment(\.openFlightDetail) private var openDetail

    /// The route, with the scheduled destination struck through while diverting ("AUS → ~~EWR~~ ORD").
    private func routeText(_ r: FlightRowText.RouteParts) -> Text {
        var t = Text("\(r.from) → ")
        if let replaced = r.replaced { t = t + Text(replaced).strikethrough() + Text(" ") }
        return t + Text(r.to)
    }

    /// What follows the route (or stands in for it): the type, or the airline without a route.
    private func plainSubtitle() -> Text {
        guard let r = FlightRowText.routeParts(f) else { return Text(FlightRowText.subtitle(f)) }
        return f.typeCode.isEmpty ? routeText(r) : routeText(r) + Text(" · \(f.typeCode)")
    }

    /// The second line: the runway phase in a tinted capsule ahead of the route, or the usual subtitle.
    @ViewBuilder private var subtitle: some View {
        if let p = FlightRowText.phaseSubtitle(f, phase: phase, options: o) {
            HStack(spacing: 5) {
                PhaseTag(text: p.tag, caution: phase?.isCaution == true)
                if let r = FlightRowText.routeParts(f) { routeText(r) } else if !p.rest.isEmpty { Text(p.rest) }
            }
        } else {
            plainSubtitle()
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            FlightBadge(f: f, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    // The identifier never truncates for a chip: chips shrink to an icon first.
                    Text(f.displayNumber).font(.headline).lineLimit(1).layoutPriority(2)
                    if let s = f.situation {
                        ViewThatFits(in: .horizontal) {
                            SituationChip(situation: s)
                            SituationChip(situation: s, compact: true)
                        }
                    } else if firstSighting {
                        ViewThatFits(in: .horizontal) {
                            FirstSightingChip()
                            FirstSightingChip(compact: true)
                        }
                    }
                }
                subtitle
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 3) {
                    Text(o.altitude(f.altitude))
                    ClimbGlyph(state: ClimbState(verticalRate: f.verticalRate))
                }
                Text("\(o.distance(f.distance)) \(f.direction)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, ClimbGlyph.width + 3)
            }
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightRowText.accessibilityLabel(f))
        .accessibilityValue([FlightRowText.accessibilityValue(f, units: o.units), phase?.tag(o), firstSighting ? "first sighting of this type" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAction(named: "Open Details") { openDetail(f) }
    }
}

/// Climb/descent arrow in a fixed-width slot, so altitudes line up whether or not one is shown.
struct ClimbGlyph: View {
    static let width: CGFloat = 9
    let state: ClimbState

    var body: some View {
        Group {
            switch state {
            case .climbing: Image(systemName: "arrow.up")
            case .descending: Image(systemName: "arrow.down")
            case .level: Color.clear
            }
        }
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(.secondary)
        .frame(width: Self.width)
        .accessibilityHidden(true)
    }
}

/// A compact situation label for a list row: "⚠ EMERGENCY", "◆ DIVERT MKE" in a red or orange capsule.
/// The row's accessibility label already speaks it.
struct SituationChip: View {
    let situation: FlightSituation
    /// Just the symbol, when the row is short of room.
    var compact = false
    var body: some View {
        Label(situation.tag, systemImage: situation.symbol)
            .labelStyle(compact ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(situation.tint))
            .fixedSize()
            .help(situation.spoken)
            .accessibilityHidden(true)
    }
}

/// "First sighting": a type the spotting log had never seen. The row's accessibility value speaks it.
struct FirstSightingChip: View {
    /// Just a star, when the row is short of room.
    var compact = false
    var body: some View {
        Group {
            if compact { Image(systemName: "star.fill") } else { Text("First sighting") }
        }
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().strokeBorder(Color.accentColor, lineWidth: 1))
            .fixedSize()
            .help("The first time your logbook has seen this aircraft type")
            .accessibilityHidden(true)
    }
}

/// A runway phase in a list row ("Final 28C · 6 nm"): a tinted capsule that stays legible on
/// glass and in Dark Mode, orange for go-arounds and other cautions.
struct PhaseTag: View {
    let text: String
    let caution: Bool

    var body: some View {
        let tint = caution ? Color.orange : Color.blue
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.18)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 0.5))
            .fixedSize()
    }
}

/// Type-erased label style, so a chip can switch between title-and-icon and icon-only.
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// The airline logo, or a neutral disc with the aircraft's class symbol, always the same size so
/// rows line up.
struct FlightBadge: View {
    let f: Flight
    let size: CGFloat
    @Environment(\.displayOptions) private var o
    @Environment(\.colorScheme) private var scheme

    /// True when the cached logo reads well at badge size (not a wide wordmark, not too dark).
    private func isLegible(_ logo: LogoStore.Logo) -> Bool {
        if case .logo = FlightMarkKind.resolve(f, logo: logo.url, logoSize: logo.size, brightness: logo.brightness,
                                               darkBackground: scheme == .dark) { return true }
        return false
    }

    var body: some View {
        Group {
            if o.showLogos, let logo = LogoStore.logo(for: f.logoKey?.id) {
                if isLegible(logo) {
                    Image(platformImage: logo.image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    // Wordmarks and dark logos become the shared airline-code tile.
                    FlightMark(flight: f, size: size)
                }
            } else {
                let kind = AircraftClass(typeCode: f.typeCode)
                Circle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: kind.symbol)
                            .font(.system(size: size * 0.42 * min(1.15, kind.iconScale + 0.15), weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(kind == .rotorcraft ? 0 : -45))
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Map

/// An aircraft on the radar map: its class symbol rotated to its track, optionally labelled with
/// its flight number. The icon is always centred on the aircraft's position.
struct AircraftMarker: View {
    let f: Flight
    let selected: Bool
    let showsLabel: Bool
    @Environment(\.displayOptions) private var o

    private static let labelHeight: CGFloat = 14
    private var halo: Color { Color.platformBackground }

    /// Whether `a` and `b` draw the same marker (help text and VoiceOver included): a moved
    /// position alone doesn't count, since the map places the annotation.
    static func drawsSame(_ a: Flight, _ b: Flight) -> Bool {
        a.id == b.id && a.typeCode == b.typeCode && a.callsign == b.callsign && a.reg == b.reg
            && a.track.map { Int($0.rounded()) } == b.track.map { Int($0.rounded()) }
            && a.altitude / 100 == b.altitude / 100 && Int(a.distance) == Int(b.distance)
            && a.route == b.route && a.pathSituation == b.pathSituation && a.squawk == b.squawk
            && a.aircraft == b.aircraft && ClimbState(verticalRate: a.verticalRate) == ClimbState(verticalRate: b.verticalRate)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Mirrors the label so the icon stays at the annotation's centre.
            if showsLabel { Color.clear.frame(height: Self.labelHeight) }
            icon
            if showsLabel { label.frame(height: Self.labelHeight) }
        }
        .fixedSize()
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightRowText.accessibilityLabel(f))
        .accessibilityValue(FlightRowText.accessibilityValue(f, units: o.units))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var kind: AircraftClass { AircraftClass(typeCode: f.typeCode) }
    /// Red for emergencies, orange for diversions and returns; nil for ordinary flights.
    private var alertTint: Color? { f.situation?.tint }

    /// The symbol points east; the map is always north-up.
    private var rotation: Angle { .degrees(kind == .rotorcraft ? 0 : (f.track ?? 90) - 90) }

    @ViewBuilder
    private var icon: some View {
        if selected {
            Image(systemName: kind.symbol)
                .font(.system(size: min(20, 16 * kind.iconScale), weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(rotation)
                .frame(width: 32, height: 32)
                .background(Circle().fill(alertTint ?? Color.accentColor))
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .contentShape(Circle())
        } else {
            Image(systemName: kind.symbol)
                .font(.system(size: 15 * kind.iconScale, weight: alertTint == nil ? .semibold : .heavy))
                .foregroundStyle(alertTint ?? (f.looksLikeAirline ? Color.primary : Color.primary.opacity(0.7)))
                .rotationEffect(rotation)
                .shadow(color: halo, radius: 1)
                .shadow(color: halo, radius: 1)
                .frame(width: 26, height: 26)
                // A ring makes unusual flights stand out among dozens of icons.
                .background { if let alertTint { Circle().strokeBorder(alertTint, lineWidth: 1.5).padding(1) } }
                .contentShape(Circle())
        }
    }

    @ViewBuilder
    private var label: some View {
        if selected {
            Text(f.displayNumber)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .background(Capsule().fill(alertTint ?? Color.accentColor))
                .contentShape(Rectangle())
        } else {
            Text(f.displayNumber)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(alertTint ?? Color.primary)
                .shadow(color: halo, radius: 1)
                .shadow(color: halo, radius: 1)
                .contentShape(Rectangle())
        }
    }

    private var helpText: String {
        let detail = [f.situation?.title ?? "", FlightRowText.subtitle(f), o.altitude(f.altitude)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return "\(f.displayNumber) — \(detail)\nDouble-click for details"
    }
}

/// A capsule at the top of the map for loading, offline and empty states.
struct MapStatusBanner: View {
    let feed: RadarFeedState
    let hasFlights: Bool
    let radius: String
    /// "Updated 3 min ago" or "Feeds resting until 18:40", for the stale state.
    var staleNote: String? = nil

    var body: some View {
        Group {
            switch feed {
            case .loading where !hasFlights:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Looking for aircraft…")
                }
            case .offline:
                Label(hasFlights ? "Can’t reach flight data · positions are estimated" : "Can’t reach flight data · retrying",
                      systemImage: "wifi.exclamationmark")
            case .empty:
                Label("No aircraft within \(radius) right now", systemImage: "airplane")
            case .stale:
                // Short enough for one line on a phone; the list header says positions are estimated.
                Label(staleNote ?? "Not updating", systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            default:
                EmptyView()
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            if feed != .live && !(feed == .loading && hasFlights) && feed != .noLocation {
                Capsule().fill(.regularMaterial).shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
