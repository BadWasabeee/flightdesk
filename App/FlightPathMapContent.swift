// How a flight's path is drawn, identically on the Mac detail, the Mac radar and the iPhone map.
// The geometry comes from `FlightPathOverlay` (Shared/FlightPath.swift); this file only styles it.
//
// - Flown track: a smooth line coloured by altitude (`AltitudeRamp`, ground → FL400), over a
//   casing that separates it from light and dark maps. The colour is drawn as consecutive solid
//   runs of one altitude band each: MapKit lays a polyline's gradient out in screen space, not
//   along the line, so a gradient stroke can't follow altitude.
// - Route ahead: one solid, thin, neutral line from the aircraft to the destination, under the
//   flown track. No dashes: dash patterns restart at every vertex and shift with zoom, which looked
//   broken along densified great circles and where ACARS legs join.
// - Origin link: the same neutral line, fainter and thinner, from the origin to where the known
//   track starts (or to the aircraft before any track exists).
//
// MapKit rules learned the hard way: no MapCircle, no repeated consecutive vertices, no geodesic
// contour style, lines split at the antimeridian (all handled by `FlightPathOverlay`).

import MapKit
import SwiftUI

extension AltitudeRamp {
    static func swiftUIColor(feet: Double) -> Color {
        let c = color(feet: feet)
        return Color(red: c.r, green: c.g, blue: c.b)
    }
}

/// Line widths and colours shared by every map that draws a flight's path.
enum FlightPathStyle {
    static let flownWidth: CGFloat = 4
    static let casingWidth: CGFloat = 7
    static let aheadWidth: CGFloat = 2.5
    static let leadWidth: CGFloat = 2

    /// Under the flown line: a light rim on light maps, a dark one on dark maps.
    static func casing(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.6) : Color.white.opacity(0.9)
    }

    /// The neutral colour of the route ahead and the origin link.
    static func neutral(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white : Color(red: 0.16, green: 0.18, blue: 0.24)
    }

    static func aheadOpacity(_ scheme: ColorScheme, estimate: Bool) -> Double {
        (scheme == .dark ? 0.62 : 0.55) * (estimate ? 0.6 : 1)
    }

    static func leadOpacity(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.4 : 0.38 }
}

/// A flight's path: origin link, route ahead and the flown track, in that order (the flown track on top).
struct FlightPathContent: MapContent {
    let overlay: FlightPathOverlay
    let scheme: ColorScheme

    var body: some MapContent {
        let neutral = FlightPathStyle.neutral(scheme)
        ForEach(Array(overlay.lead.enumerated()), id: \.offset) { _, line in
            MapPolyline(coordinates: line.map(\.coordinate))
                .stroke(neutral.opacity(FlightPathStyle.leadOpacity(scheme)),
                        style: StrokeStyle(lineWidth: FlightPathStyle.leadWidth, lineCap: .round, lineJoin: .round))
                .mapOverlayLevel(level: .aboveRoads)
        }
        ForEach(Array((overlay.ahead + overlay.heading).enumerated()), id: \.offset) { _, line in
            MapPolyline(coordinates: line.map(\.coordinate))
                .stroke(neutral.opacity(FlightPathStyle.aheadOpacity(scheme, estimate: overlay.aheadIsEstimate)),
                        style: StrokeStyle(lineWidth: FlightPathStyle.aheadWidth, lineCap: .round, lineJoin: .round))
                .mapOverlayLevel(level: .aboveRoads)
        }
        ForEach(Array(overlay.flown.enumerated()), id: \.offset) { _, line in
            MapPolyline(coordinates: line.points.map(\.coordinate))
                .stroke(FlightPathStyle.casing(scheme),
                        style: StrokeStyle(lineWidth: FlightPathStyle.casingWidth, lineCap: .round, lineJoin: .round))
                .mapOverlayLevel(level: .aboveRoads)
        }
        // The coloured runs sit a level above every casing and secondary line. MapKit re-adds an
        // overlay whose data changed on top of the others, so declaration order alone isn't kept.
        ForEach(Array(overlay.flown.flatMap(\.runs).enumerated()), id: \.offset) { _, run in
            MapPolyline(coordinates: run.points.map(\.coordinate))
                .stroke(AltitudeRamp.swiftUIColor(feet: run.altitudeFt),
                        style: StrokeStyle(lineWidth: FlightPathStyle.flownWidth, lineCap: .round, lineJoin: .round))
                .mapOverlayLevel(level: .aboveLabels)
        }
    }
}

/// The runway in use and, on final, its extended centreline (from `ApproachAnalyzer`). Drawn under
/// the flown track, which runs along them.
struct RunwayHighlightContent: MapContent {
    let highlight: RunwayHighlight

    var body: some MapContent {
        if highlight.centreline.count > 1 {
            MapPolyline(coordinates: highlight.centreline.map(\.coordinate))
                .stroke(Color.primary.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        if highlight.runway.count > 1 {
            MapPolyline(coordinates: highlight.runway.map(\.coordinate))
                .stroke(Color.white, style: StrokeStyle(lineWidth: 9, lineCap: .butt))
            MapPolyline(coordinates: highlight.runway.map(\.coordinate))
                .stroke(Color(white: 0.25), style: StrokeStyle(lineWidth: 6, lineCap: .butt))
        }
    }
}

/// Origin and destination markers for a flight: a small ringed dot with the airport code beneath.
/// During a diversion or return the scheduled destination is struck through and the new one added.
struct FlightAirportsContent: MapContent {
    let flight: Flight?
    /// Departure read from the recorded track, used when the route is unknown.
    var departedFrom: Airport? = nil
    var destinationEstimated = false

    var body: some MapContent {
        if let f = flight, let r = f.route {
            AirportMarkContent(airport: r.from, role: "Departure")
            if let s = f.pathSituation, let to = s.newDestination {
                AirportMarkContent(airport: r.to, role: "Scheduled destination", struck: true)
                if to.code != r.from.code { AirportMarkContent(airport: to, role: s.headline) }
            } else {
                AirportMarkContent(airport: r.to, role: destinationEstimated ? "Estimated destination" : "Destination")
            }
        } else if let origin = departedFrom {
            AirportMarkContent(airport: origin, role: "Departure")
        }
    }
}

struct AirportMarkContent: MapContent {
    let airport: Airport
    let role: String
    var struck = false

    var body: some MapContent {
        Annotation("", coordinate: airport.geoPoint.coordinate, anchor: .center) {
            VStack(spacing: 2) {
                Circle()
                    .fill(Color.platformBackground)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Color.primary.opacity(0.85), lineWidth: 2.25))
                Text(airport.code)
                    .font(.system(size: 11, weight: .bold))
                    .strikethrough(struck)
                    .foregroundStyle(.primary)
                    .shadow(color: Color.platformBackground, radius: 1.5)
                    .shadow(color: Color.platformBackground, radius: 1.5)
            }
            .opacity(struck ? 0.55 : 1)
            // Keep the dot (not the code) on the airport.
            .offset(y: 8)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(role) airport, \(airport.code)\(airport.city.isEmpty ? "" : ", \(airport.city)")")
        }
        .annotationTitles(.hidden)
    }
}
