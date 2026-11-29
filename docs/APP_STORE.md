# Publishing FlightDesk on the App Store

FlightDesk ships to the **Mac App Store** and the **App Store** (iPhone) as one free
**Universal Purchase**: the Mac and iPhone apps share a bundle identifier, so one App Store
Connect record covers both and a download on one platform counts for the other.

Everything in the repository is ready. The steps below need an active Apple Developer Program
membership; until then `./build.sh --archive` / `--upload` stop with an explanation.

Store metadata (name, subtitle, description, keywords, What's New, review notes) and the
screenshots live in [`AppStore/`](../AppStore/). This file covers signing, building and submitting.

## What the App Store build is

The **AppStore** build configuration is Release plus:

| | GitHub build (Debug, Release) | App Store build (AppStore) |
| --- | --- | --- |
| Compile condition | none | `APPSTORE` (`BuildFlavor.appStore`, `Shared/BuildFlavor.swift`) |
| Airline logos | Soaring Symbols, then community logo sets and Kiwi.com | Soaring Symbols only; other airlines get the airline-code tile |
| Live positions | your receiver › your FlightDesk server › adsb.fi › adsb.lol | your receiver › your FlightDesk server › adsb.lol; adsb.fi only after the user turns it on in Settings › Sources (its open data is for personal, non-commercial use) |
| Bundle ID prefix | `BUNDLE_ID_PREFIX` | `APPSTORE_BUNDLE_ID_PREFIX` |
| Signing | manual (Mac), automatic (iPhone), development | automatic, exported with Apple Distribution |

adsb.lol allows about 500 requests a day per address. In the App Store build every window,
widget, Siri request and alert shares one cached list per area, and while adsb.lol is serving,
refreshes are spread over the rest of the day (`Shared/FeedPacing.swift`): about every 2–3
minutes for an always-on desktop panel or widget, about every 30 s while the main window, the
iPhone radar or a flight's detail is open. FlightDesk stops by itself 60 requests before the
limit (`ApiBudget`), and a simulated heavy day (panel visible 07:00–midnight plus two hours in
the main window) uses about 410. A user's receiver, FlightDesk server or the adsb.fi opt-in
brings back 12–20 s updates.

In both builds, plane-alert-db's joke category names ("Toy Soldiers", "Dictator Alert", …)
are shown under neutral names (`PlaneAlertCategory` in `Shared/SpotterRules.swift`).

### Identifiers

With `APPSTORE_BUNDLE_ID_PREFIX = com.example`:

| What | Identifier |
| --- | --- |
| Mac app and iPhone app (Universal Purchase) | `com.example.flightdesk` |
| Mac widget | `com.example.flightdesk.widget` |
| iPhone widget | `com.example.flightdesk.ios.widget` |
| Mac App Group | `<TeamID>.com.example.flightdesk` (team-prefixed: valid for the Mac App Store, nothing to register) |
| iPhone App Group | `group.com.example.flightdesk` (registered by automatic signing) |
| iPhone keychain group (server token, app + widget) | `<TeamID>.com.example.flightdesk.shared` (covered by the profile's `<TeamID>.*`; nothing to register) |

On the Mac the server token stays in the login keychain with an access list naming the app
and its widget (`Shared/Keychain.swift`), which works the same in development and store builds.

## Before you start

1. The Apple Developer Program membership is **active** (developer.apple.com › Account shows
   your membership, not just a Personal Team).
2. The Account Holder has accepted the latest agreements in App Store Connect › **Business**.
   A free app needs only the standard agreement. In-app purchases (planned later) will also
   need the Paid Applications agreement, tax and banking.
3. Xcode 26 or later is signed in with your Apple ID (Xcode › Settings › Accounts) and the
   team shows **Apple Developer Program**.
4. Pick your bundle identifier prefix, for example `com.yourdomain`. It's permanent once the
   app record exists.

## 1. Fill in Config/Local.xcconfig

`Config/Local.xcconfig` is git-ignored. Start from the example:

```sh
cp -n Config/Local.xcconfig.example Config/Local.xcconfig   # or edit the one build.sh created
```

Set:

```
DEVELOPMENT_TEAM = <your Team ID>
BUNDLE_ID_PREFIX = local                       # self-built Debug/Release copies
APPSTORE_BUNDLE_ID_PREFIX = com.yourdomain     # App Store builds
```

Keeping the two prefixes different lets a self-built copy and the TestFlight / App Store copy
live side by side (separate containers, settings and widgets). Never commit this file.

## 2. Bundle IDs and App Groups

**Easiest: let automatic signing create them.** The first `./build.sh --archive` runs Xcode
with `-allowProvisioningUpdates`, which registers the App IDs, the iPhone App Group and the
profiles. Skip to step 3.

**Or create them by hand** at developer.apple.com › Certificates, Identifiers & Profiles ›
Identifiers:

1. App Groups › `+` › `group.com.yourdomain.flightdesk`.
2. App IDs › `+` › App › Explicit `com.yourdomain.flightdesk`, description "FlightDesk",
   capability **App Groups** (assign `group.com.yourdomain.flightdesk`). One App ID serves both
   platforms.
3. App IDs › `com.yourdomain.flightdesk.widget` and `com.yourdomain.flightdesk.ios.widget`,
   each with **App Groups**.

The Mac App Group (team-prefixed) and the keychain group need no registration.

## 3. Create the App Store Connect app record (Universal Purchase)

App Store Connect › Apps › `+` › **New App**:

| Field | Value |
| --- | --- |
| Platforms | tick **iOS** and **macOS** (one record = Universal Purchase) |
| Name | FlightDesk (must be unique on the store; have a fallback such as "FlightDesk: Flight Tracker") |
| Primary language | English (U.S.) or your choice |
| Bundle ID | `com.yourdomain.flightdesk` (appears once step 2 or the first archive has registered it) |
| SKU | anything unique to you, e.g. `flightdesk` |
| User access | Full access |

Then fill in the fields only App Store Connect holds (text and screenshots come from `AppStore/`):

- **App Information:** category **Travel** (primary; the binaries declare
  `public.app-category.travel`), secondary e.g. Utilities or Weather; content rights (the app
  shows third-party data: live positions, routes, photos, logos); age rating questionnaire.
- **Pricing and Availability:** price **Free**; countries. Leave the iPhone app's
  "available on Apple silicon Macs" off, since the native Mac app is part of the same purchase.
- **App Privacy:** a privacy policy URL (required) and the data questionnaire. Match the
  privacy manifests in `Config/Privacy`: **Location › Coarse Location**, used for **App
  Functionality**, **not linked** to the user, **not used for tracking** (a position rounded to
  about 1 km is sent to the ADS-B feeds to find nearby aircraft). Nothing else is collected:
  no accounts, analytics or ads.
- **Each platform's version page** (iOS App and macOS App in the sidebar): screenshots,
  description, keywords, support URL (required), marketing URL (optional), copyright, and
  **App Review Information** (contact details; no sign-in is needed; review notes from
  `AppStore/`, for example "Set a location in Settings › General, such as a busy airport, to see
  traffic; an ADS-B receiver is optional").
- **Export compliance** is answered by the binaries (`ITSAppUsesNonExemptEncryption = NO`).

## 4. Create an App Store Connect API key (optional but recommended)

Without a key, archive and upload use the Apple ID signed in to Xcode. A key avoids sign-in
prompts and works headless:

1. App Store Connect › Users and Access › **Integrations** › App Store Connect API › Team Keys › `+`.
2. Name it (e.g. "FlightDesk uploads") and give it the **Admin** role, so Xcode can create
   certificates and profiles as well as upload (**App Manager** is enough once they exist).
3. Download `AuthKey_<KEYID>.p8` (only possible once) and keep it outside the repository:

   ```sh
   mkdir -p ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```

4. Note the **Key ID** and the **Issuer ID** (top of the keys page), and export them in the shell
   you build from (or your shell profile / password manager):

   ```sh
   export ASC_KEY_ID=<Key ID>
   export ASC_ISSUER_ID=<Issuer ID>
   export ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_<Key ID>.p8
   ```

## 5. Archive and upload

```sh
./build.sh --test                 # unit tests + iPhone build
./build.sh --check-appstore       # the AppStore configuration compiles for both platforms
./build.sh --bump-build           # every upload needs a new build number
./build.sh --archive mac && ./build.sh --upload mac
./build.sh --archive ios && ./build.sh --upload ios
```

- Archives go to `build/archives/FlightDesk-<mac|ios>-<version>-<build>.xcarchive`; the logs
  are next to them (`archive-mac.log`, `upload-ios.log`, …).
- `--upload` exports the newest archive for that platform (or the path you pass as the third
  argument) with `Config/ExportOptions.plist` (method `app-store-connect`, destination
  `upload`, automatic signing; your team ID is added at export time) and sends it to App Store
  Connect.
- The version is `MARKETING_VERSION` and the build number `CURRENT_PROJECT_VERSION`, both in
  `Config/Version.xcconfig`, shared by every target. Change the version with
  `./build.sh --set-version 1.1.0`. The Mac and iPhone builds can use the same numbers.
- If Apple refuses (no active membership, missing agreement, no app record, a key without
  access), the script says so and points back here.

## 6. TestFlight

1. Each upload appears under **TestFlight** once processing finishes (usually 5–30 minutes).
   Export compliance is already answered.
2. **Internal testing:** create a group, add yourself (and up to 100 team members). On the Mac,
   install with the TestFlight app from the Mac App Store; on iPhone, with TestFlight.
3. **External testing** (optional): fill in Test Information (beta description, feedback
   email, privacy policy URL) and submit the build for Beta App Review.
4. Check on a clean install, for both platforms: location prompt, local network prompt (only
   when a receiver is set), widgets, Siri/Shortcuts, Settings › Sources (adsb.lol default,
   adsb.fi switch), Requests Today staying well under 500 by evening, and launch at login on the Mac.

## 7. Submit for review

1. On each platform's version page, choose the build under **Build**.
2. Check the metadata and screenshots from `AppStore/` are in place for every required size.
3. **Add for Review** on both platforms, then **Submit** (one submission can carry both).
4. Choose a release option: manual release is safest for the first version.

## Store compliance: what's already in place

- App Sandbox (Mac app and widget) with only the entitlements in use: outgoing network,
  App Group, location (Mac app) and user-selected files (logbook CSV export).
- No background modes on iPhone; location is When In Use only.
- Usage strings: location (Mac and iPhone), local network (apps and widgets).
- App Transport Security: HTTPS only, plus `NSAllowsLocalNetworking` for a receiver or
  FlightDesk server on the user's own network.
- Privacy manifests (`Config/Privacy/App`, `Config/Privacy/Widget`, used by both platforms):
  UserDefaults (CA92.1, 1C8F.1), file timestamps (C617.1), coarse location for app
  functionality; no tracking.
- `ITSAppUsesNonExemptEncryption = NO`; category Travel; icons from `App/AppIcon.icon`.
- Launch at login uses `SMAppService`. Debug menus, snapshot tools and test hooks are compiled
  out of Release and AppStore builds (`#if DEBUG`).

## Troubleshooting

| Message | Cause |
| --- | --- |
| "Set APPSTORE_BUNDLE_ID_PREFIX in Config/Local.xcconfig" | Step 1 isn't done. |
| "No Account for Team" / "No signing certificate" / "Personal development teams … do not support" | The membership isn't active yet, or Xcode is signed in with a different Apple ID. |
| "Cannot determine the Apple ID" / "Unable to authenticate" | Check `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH`, or sign in to Xcode. |
| Upload accepted but no app appears | The app record (step 3) doesn't exist or uses another bundle ID. |
| "The bundle version must be higher" | Run `./build.sh --bump-build` and archive again. |
