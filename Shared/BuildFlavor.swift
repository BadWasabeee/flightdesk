// Which distribution this binary was built for. The App Store build (the `AppStore` build
// configuration, which sets the `APPSTORE` compile condition) uses only openly licensed data by
// default; Debug and Release are the GitHub (self-built) flavor. Code that differs takes the
// flavor as a parameter (defaulting to `BuildFlavor.current`) so both flavors are unit tested.

import Foundation

enum BuildFlavor: String, CaseIterable, Sendable {
    /// Built from source (GitHub): the wider set of community logo sources, adsb.fi first.
    case github
    /// The Mac App Store / App Store build: Soaring Symbols logos only, adsb.lol by default.
    case appStore

    static let current: BuildFlavor = {
        #if APPSTORE
        return .appStore
        #else
        return .github
        #endif
    }()
}

/// The user's choice of public live feeds, shared with the widget through the app group.
enum FeedSettings {
    static let adsbFiOptInKey = "feeds.adsbFi.optIn"

    /// App Store builds: the user turned on adsb.fi (personal, non-commercial use) in Settings ›
    /// Sources. Ignored by the GitHub build, which always uses adsb.fi.
    static var adsbFiOptIn: Bool {
        get { Shared.defaults.bool(forKey: adsbFiOptInKey) }
        set { Shared.defaults.set(newValue, forKey: adsbFiOptInKey) }
    }

    /// Part of the nearby-cache key, so turning adsb.fi on or off takes effect at once.
    static var cacheTag: String { offersAdsbFiToggle() && adsbFiOptIn ? "|fi" : "" }

    /// Whether Settings › Sources offers the adsb.fi switch.
    static func offersAdsbFiToggle(flavor: BuildFlavor = .current) -> Bool { flavor == .appStore }
}
