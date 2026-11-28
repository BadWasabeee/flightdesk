import SwiftUI

/// "Want alerts like this?": shown at the top of a flight list after FlightDesk found something it
/// would have alerted about while notification permission was still undecided. Turn On is the
/// only path, besides Settings › Alerts, that asks for permission. Renders nothing unless
/// `SpotterAlerts.showsOptInCard`, so lists can include it unconditionally.
struct AlertOptInCard: View {
    @ObservedObject private var alerts = SpotterAlerts.shared

    var body: some View {
        if alerts.showsOptInCard, let offer = alerts.optInOffer {
            content(offer)
        }
    }

    private func content(_ offer: AlertOptInOffer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell.badge.fill")
                    .font(.title3)
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Want alerts like this?").font(.headline)
                    Text(offer.subtitle.isEmpty ? offer.title : "\(offer.title) · \(offer.subtitle)")
                        .font(.callout)
                        .lineLimit(2)
                    Text("FlightDesk can notify you about emergencies, diversions and your watchlist.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button("Turn On Alerts") { Task { await alerts.turnOnAlerts() } }
                    .buttonStyle(.borderedProminent)
                Button("Not Now") { withAnimation { alerts.dismissOptIn() } }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Want alerts like this? \(offer.title)")
    }
}
