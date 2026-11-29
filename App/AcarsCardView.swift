import SwiftUI

// MARK: - ACARS card

/// ACARS messages heard for the flight, for the detail sidebar. Decoded and readable messages
/// show by default, newest first, with repeats of the same kind collapsed into one row with a
/// count; undecoded messages and link maintenance wait behind "Show raw messages (N)".
/// Drop-in replacement for the detail's former `AcarsSection(state:route:)`.
struct AcarsCard: View {
    let state: AcarsState
    /// The route decoded from the messages, for the waypoint chips.
    let route: AcarsRoute?
    @State private var showRaw = false
    @State private var expanded: Set<String> = []
    @State private var limit = AcarsCard.pageSize

    private static let pageSize = 20
    private static let creditURL = URL(string: "https://airframes.io")!

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            switch state {
            case .loading:
                skeleton
            case .unavailable:
                AcarsCardBox {
                    note("ACARS messages couldn’t be loaded", symbol: "exclamationmark.triangle",
                         detail: "Airframes.io didn’t respond. FlightDesk will try again in a couple of minutes.")
                }
            case .none:
                AcarsCardBox {
                    note("No ACARS heard for this aircraft", symbol: "antenna.radiowaves.left.and.right",
                         detail: "Airframes.io has no recent messages from it. ACARS is picked up by volunteer receivers, so coverage varies from place to place.")
                }
            case .loaded(let f):
                loaded(f)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("ACARS")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if case .loaded(let f) = state, case let n = f.presentation.visibleCount, n > 0 {
                Text("\(n)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .accessibilityLabel(n == 1 ? "1 decoded message" : "\(n) decoded messages")
            }
            Spacer()
            Link("via Airframes.io", destination: Self.creditURL)
                .font(.caption)
                .help("Data provided by Airframes.io and its community of feeders")
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder private func loaded(_ f: AcarsFlight) -> some View {
        let p = f.presentation
        if !f.times.isEmpty { AcarsTimesRow(times: f.times) }
        if let route, !route.waypoints.isEmpty { AcarsWaypointChips(waypoints: route.waypoints) }
        if p.visible.isEmpty {
            AcarsCardBox {
                note(p.rawCount == 0 ? "No ACARS heard for this flight yet" : "Nothing decoded yet",
                     symbol: "antenna.radiowaves.left.and.right",
                     detail: p.rawCount == 0
                        ? "ACARS is picked up by volunteer receivers, so coverage varies from place to place."
                        : "FlightDesk heard messages it can’t put into plain English. They’re under Show raw messages.")
            }
        } else {
            groups(Array(p.visible.prefix(limit)))
            if p.visible.count > limit {
                Button("Show \(min(Self.pageSize, p.visible.count - limit)) More") { limit += Self.pageSize }
                    .linkButtonStyle()
                    .font(.caption)
                    .padding(.horizontal, 2)
            }
        }
        if p.rawCount > 0 {
            DisclosureGroup(isExpanded: $showRaw) {
                groups(p.raw)
                    .padding(.top, 4)
            } label: {
                Text("Show raw messages (\(p.rawCount))")
                    .font(.caption)
                    .help("Link maintenance and messages FlightDesk can’t decode, as sent")
            }
            .font(.caption)
            .padding(.horizontal, 2)
        }
    }

    private func groups(_ groups: [AcarsMessageGroup]) -> some View {
        AcarsCardBox {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                VStack(spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                        if i > 0 { Divider() }
                        AcarsGroupRow(group: g, now: ctx.date, isExpanded: expanded.contains(g.id)) {
                            if expanded.remove(g.id) == nil { expanded.insert(g.id) }
                        }
                    }
                }
            }
        }
    }

    private func note(_ title: String, symbol: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol).font(.callout)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var skeleton: some View {
        AcarsCardBox {
            VStack(alignment: .leading, spacing: 14) {
                ForEach([150.0, 110, 170], id: \.self) { width in
                    VStack(alignment: .leading, spacing: 6) {
                        bar(width: width, height: 10)
                        bar(width: nil, height: 8)
                        bar(width: width + 40, height: 8)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading ACARS messages")
    }

    private func bar(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color.primary.opacity(0.07))
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
            .frame(height: height)
    }
}

// MARK: - Rows

/// One group: its newest message in full, with a count when the same kind repeated; expanding
/// lists the earlier ones by time.
private struct AcarsGroupRow: View {
    let group: AcarsMessageGroup
    let now: Date
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AcarsMessageRow(message: group.latest, count: group.count, now: now, isExpanded: isExpanded, toggle: toggle)
            if group.count > 1 {
                Button(isExpanded ? "Hide earlier" : "Show \(group.count - 1) earlier", action: toggle)
                    .linkButtonStyle()
                    .font(.caption)
                if isExpanded {
                    ForEach(group.messages.dropFirst()) { m in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(DetailFormat.ago(m.time, now: now))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(minWidth: 70, alignment: .leading)
                            Text(m.decodedText ?? m.summary ?? m.text)
                                .font(.system(.caption2, design: .monospaced))
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
    }
}

/// One ACARS message: what it is, which way and over which link, when, what it says (when it
/// could be decoded) and its text as sent.
private struct AcarsMessageRow: View {
    let message: AcarsMessage
    /// Messages of this kind the row stands for.
    let count: Int
    let now: Date
    let isExpanded: Bool
    let toggle: () -> Void
    @State private var showText = false

    /// Something was decoded, so the text as sent moves behind a disclosure.
    private var isDecoded: Bool { message.summary != nil || message.decodedText != nil || !message.fields.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let d = message.direction {
                    Image(systemName: d == .downlink ? "arrow.up" : "arrow.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .help(d == .downlink ? "Air-to-ground (downlink)" : "Ground-to-air (uplink)")
                }
                Text(message.plainLabel).font(.callout.weight(.semibold)).lineLimit(1)
                if count > 1 {
                    Text("×\(count)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let label = message.label {
                    Text(label).font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                Text(message.link)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.secondary.opacity(0.5), lineWidth: 0.5))
                Text(DetailFormat.ago(message.time, now: now))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .help(timeHelp)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenHeader)
            if let summary = message.summary {
                Text(summary)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !message.fields.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                    ForEach(Array(message.fields.enumerated()), id: \.offset) { _, field in
                        GridRow {
                            Text(field.name).foregroundStyle(.secondary)
                            Text(field.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
            if let inner = message.decodedText {
                text(inner, label: "Decoded text")
            }
            if !message.text.isEmpty {
                if isDecoded {
                    DisclosureGroup("Raw", isExpanded: $showText) {
                        Text(message.text)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Raw text: \(message.text)")
                    }
                    .font(.caption)
                } else {
                    text(message.text, label: "Text")
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    /// `text` in monospace, three lines at first with Show More when it's longer.
    @ViewBuilder private func text(_ text: String, label: String) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .lineLimit(isExpanded ? nil : 3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("\(label): \(text)")
        if count == 1, text.count > 120 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 3 {
            Button(isExpanded ? "Show Less" : "Show More", action: toggle)
                .linkButtonStyle()
                .font(.caption)
        }
    }

    private var timeHelp: String {
        var parts = ["\(message.time.formatted(date: .abbreviated, time: .standard)) (\(AcarsMessage.utc(message.time)))"]
        if let station = message.station { parts.append("Heard by \(station)") }
        return parts.joined(separator: " · ")
    }

    private var spokenHeader: String {
        var parts = [message.plainLabel]
        if count > 1 { parts.append("\(count) messages") }
        if let label = message.label { parts.append("label \(label)") }
        switch message.direction {
        case .downlink?: parts.append("air to ground")
        case .uplink?: parts.append("ground to air")
        case nil: break
        }
        parts.append(message.link)
        parts.append(DetailFormat.ago(message.time, now: now))
        return parts.joined(separator: ", ")
    }
}

// MARK: - Times and route

/// Out · Off · On · In times reported over ACARS, in local time.
private struct AcarsTimesRow: View {
    let times: [OOOIEvent: Date]

    var body: some View {
        AcarsCardBox {
            HStack(spacing: 0) {
                ForEach(OOOIEvent.allCases, id: \.self) { e in
                    VStack(spacing: 2) {
                        Text(e.title).font(.caption).foregroundStyle(.secondary)
                        Text(times[e].map { $0.formatted(date: .omitted, time: .shortened) } ?? "—")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(times[e] == nil ? .tertiary : .primary)
                    }
                    .frame(maxWidth: .infinity)
                    .help(times[e].map { AcarsMessage.utc($0) } ?? "Not reported")
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Gate and runway times: " + OOOIEvent.allCases.compactMap { e in
            times[e].map { "\(e.title) \($0.formatted(date: .omitted, time: .shortened))" }
        }.joined(separator: ", "))
    }
}

/// The route waypoints the messages name, as chips: solid when placed on the map, dashed when
/// the name isn't in the bundled navigation data.
private struct AcarsWaypointChips: View {
    let waypoints: [RouteWaypoint]
    private static let maxShown = 40

    var body: some View {
        let placed = waypoints.filter { $0.point != nil }.count
        VStack(alignment: .leading, spacing: 4) {
            Text("Route (\(placed) of \(waypoints.count) waypoints located)").font(.caption).foregroundStyle(.secondary)
            AcarsFlowLayout(spacing: 4) {
                ForEach(Array(waypoints.prefix(Self.maxShown).enumerated()), id: \.offset) { _, w in
                    chip(w)
                }
                if waypoints.count > Self.maxShown {
                    Text("+\(waypoints.count - Self.maxShown)").font(.caption).foregroundStyle(.secondary).padding(.vertical, 2)
                }
            }
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route waypoints: " + waypoints.map { $0.point == nil ? "\($0.label), not located" : $0.label }
            .joined(separator: ", "))
    }

    private func chip(_ w: RouteWaypoint) -> some View {
        let placed = w.point != nil
        return Text(w.label)
            .font(.caption.monospaced())
            .foregroundStyle(placed ? .primary : .secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(placed ? Color.accentColor.opacity(0.14) : Color.clear))
            .overlay(Capsule().strokeBorder(placed ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.45),
                                            style: StrokeStyle(lineWidth: 0.75, dash: placed ? [] : [2, 2])))
            .help(placed ? w.name : "\(w.name) isn’t in FlightDesk’s navigation data, so it isn’t drawn")
            .textSelection(.enabled)
    }
}

// MARK: - Layout helpers

/// The detail's rounded card background (matching its `DetailCard` without a title).
private struct AcarsCardBox<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }
}

/// Lays subviews out left to right, wrapping onto new rows.
private struct AcarsFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = layout(subviews, width: width)
        let used = frames.map(\.maxX).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (frame, view) in zip(layout(subviews, width: bounds.width), subviews) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func layout(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}
