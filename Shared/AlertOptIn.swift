// When FlightDesk may ask for notification permission. It never asks on its own while flights
// are being checked: the first alert found while permission is undecided becomes an in-list
// offer ("Want alerts like this?"), and only that offer's Turn On button, or Settings › Alerts,
// asks. Foundation only, so the rules are unit-tested; App/SpotterAlerts.swift maps
// `UNAuthorizationStatus` onto `NotificationPermission`.

import Foundation

/// Notification permission as the alert logic sees it.
enum NotificationPermission: Equatable, Sendable {
    case notDetermined
    case denied
    /// Authorized or provisional.
    case allowed
}

/// Reads and requests notification permission (`UNUserNotificationCenter` in the app, a fake in tests).
@MainActor
protocol NotificationAuthorizing: AnyObject {
    func currentPermission() async -> NotificationPermission
    /// Shows the system prompt when permission is undecided. Only for an explicit user action.
    func requestPermission() async -> NotificationPermission
}

/// What happens to alerts found in a flight list.
enum AlertDelivery: Equatable, Sendable {
    /// Post them as notifications.
    case post
    /// Permission is undecided: keep the first as an example for the in-list opt-in card.
    case offerOptIn
    /// Notifications are off: drop them (without using up their once-per-aircraft slot).
    case drop
}

/// An alert FlightDesk would have sent, offered as the reason to turn alerts on.
struct AlertOptInOffer: Equatable, Sendable {
    /// The notification's title ("Squawking 7700 · UAL123").
    var title: String
    /// The notification's subtitle, when it has one.
    var subtitle: String
}

enum AlertGate {
    /// What to do with fresh alerts, given the current permission. Never prompts.
    static func delivery(for permission: NotificationPermission) -> AlertDelivery {
        switch permission {
        case .allowed: .post
        case .notDetermined: .offerOptIn
        case .denied: .drop
        }
    }

    /// The permission step of processing a flight list: reads the permission and decides, and
    /// never calls `requestPermission()`.
    @MainActor
    static func admit(candidates: Int, authorizer: NotificationAuthorizing) async -> AlertDelivery {
        guard candidates > 0 else { return .drop }
        return delivery(for: await authorizer.currentPermission())
    }

    /// The opt-in card's (or Settings') Turn On action: the one place that asks.
    @MainActor
    @discardableResult
    static func turnOn(authorizer: NotificationAuthorizing) async -> NotificationPermission {
        let current = await authorizer.currentPermission()
        guard current == .notDetermined else { return current }
        return await authorizer.requestPermission()
    }

    /// Whether the in-list card should show: permission undecided, an example alert waiting, and
    /// the card not dismissed.
    static func showsOffer(_ offer: AlertOptInOffer?, permission: NotificationPermission, dismissed: Bool) -> Bool {
        offer != nil && permission == .notDetermined && !dismissed
    }

    /// `Shared.defaults` key recording that the user dismissed the opt-in card ("Not Now").
    static let dismissedKey = "spotter.optIn.dismissed"
}
