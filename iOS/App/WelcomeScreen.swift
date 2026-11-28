// First-run welcome on iPhone: what FlightDesk does, then where to watch. Location access is
// only requested when the user taps Use My Location; Choose a Place goes to the place search
// instead. Either way the Radar tab follows, with its "Set Your Location" empty state until a
// place is known.

import SwiftUI

struct WelcomeScreen: View {
    /// Called with the user's choice; the app records that the welcome was seen.
    var onChoice: (Choice) -> Void

    enum Choice {
        case useMyLocation
        case choosePlace
    }

    /// `UserDefaults.standard` key set once the welcome has been dismissed.
    static let seenKey = "onboarding.welcomeSeen"

    /// Whether to show the welcome: first run, with no place chosen yet.
    static func isNeeded(defaults: UserDefaults = .standard, hasLocation: Bool) -> Bool {
        !defaults.bool(forKey: seenKey) && !hasLocation
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    feature("dot.radiowaves.left.and.right", tint: .blue, title: "Live radar",
                            detail: "Every aircraft around you on a map and in a list: flight, route, altitude and the runway it’s using.")
                    feature("airplane.circle", tint: .orange, title: "Flight details",
                            detail: "Tap any aircraft for its path, arrival weather and the ACARS messages it sends.")
                    feature("square.grid.2x2.fill", tint: .purple, title: "Widgets",
                            detail: "The nearest flights on your Home Screen and Lock Screen.")
                    feature("book.fill", tint: .green, title: "Logbook",
                            detail: "The aircraft you’ve seen, with a badge for every new type.")
                }
                .frame(maxWidth: 440, alignment: .leading)
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { actions }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "airplane")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.accentColor.gradient))
                .accessibilityHidden(true)
            Text("Welcome to FlightDesk")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
            Text("See what’s flying overhead, live.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }

    private func feature(_ symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Text("FlightDesk needs a place to watch. It uses your location only to find the aircraft near you.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button { onChoice(.useMyLocation) } label: {
                Label("Use My Location", systemImage: "location.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button { onChoice(.choosePlace) } label: {
                Text("Choose a Place").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
    }
}

#Preview {
    WelcomeScreen { _ in }
}
