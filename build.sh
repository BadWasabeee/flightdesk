#!/bin/zsh
# Build, sign and install FlightDesk (menu-bar app + desktop widget).
#
#   ./build.sh              build Release, install to ~/Applications and launch
#   ./build.sh --no-open    build and install only
#   ./build.sh --test       run the unit tests and check the iPhone app builds (simulator, unsigned)
#   ./build.sh --ios        build the iPhone app for the simulator, install it on a booted iPhone
#                           simulator (booting one if needed) and launch it
#
# App Store (see docs/APP_STORE.md):
#   ./build.sh --check-appstore     compile the AppStore configuration for Mac and iPhone, unsigned
#   ./build.sh --archive mac|ios    archive the AppStore configuration into build/archives
#   ./build.sh --upload mac|ios [path.xcarchive]
#                                   export the newest (or given) archive and upload it to App Store
#                                   Connect. Uses an App Store Connect API key when ASC_KEY_ID,
#                                   ASC_ISSUER_ID and ASC_KEY_PATH are set, else the Apple ID
#                                   signed in to Xcode.
#   ./build.sh --bump-build         increment the build number (Config/Version.xcconfig)
#   ./build.sh --set-version 1.2.0  set the marketing version
set -euo pipefail
cd "$(dirname "$0")"

die() { print -u2 "error: $*"; exit 1; }

VERSION_FILE=Config/Version.xcconfig
setting() { sed -n "s/^$1 *= *//p" "$2" 2>/dev/null | tail -1 | sed 's/[[:space:]]*$//'; }

# Version and build number need nothing else (no Xcode, no project).
case "${1:-}" in
  --bump-build)
    build=$(setting CURRENT_PROJECT_VERSION $VERSION_FILE)
    [[ "$build" == <-> ]] || die "CURRENT_PROJECT_VERSION in $VERSION_FILE isn't a whole number: $build"
    sed -i '' "s/^CURRENT_PROJECT_VERSION *=.*/CURRENT_PROJECT_VERSION = $((build + 1))/" $VERSION_FILE
    print "Build number $build → $((build + 1)) ($(setting MARKETING_VERSION $VERSION_FILE))"
    exit 0 ;;
  --set-version)
    v="${2:-}"
    [[ "$v" =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]] || die "usage: ./build.sh --set-version 1.2.0"
    sed -i '' "s/^MARKETING_VERSION *=.*/MARKETING_VERSION = $v/" $VERSION_FILE
    print "Version $v (build $(setting CURRENT_PROJECT_VERSION $VERSION_FILE))"
    exit 0 ;;
esac

command -v xcodegen >/dev/null || die "xcodegen not found — install it with: brew install xcodegen"

# WidgetKit and App Intents need full Xcode 26+, not just the Command Line Tools.
if ! xcodebuild -version >/dev/null 2>&1; then
  for x in /Applications/Xcode.app /Applications/Xcode-beta.app ~/Downloads/Xcode-beta.app; do
    [[ -d "$x" ]] && export DEVELOPER_DIR="$x/Contents/Developer" && break
  done
  xcodebuild -version >/dev/null 2>&1 || die "Xcode not found. Install Xcode 26 or later."
fi

# Widgets must be signed with a real team. Create Config/Local.xcconfig from your
# Apple Development certificate on first run.
if [[ ! -f Config/Local.xcconfig && "${1:-}" != (--test|--ios|--check-appstore|--archive|--upload) ]]; then
  team=$(security find-certificate -c "Apple Development" -p 2>/dev/null \
         | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1)
  [[ -n "$team" ]] || die "No Apple Development certificate found. Sign in to Xcode › Settings › Accounts, create one, then re-run (or create Config/Local.xcconfig with DEVELOPMENT_TEAM = <TeamID>)."
  print "DEVELOPMENT_TEAM = $team" > Config/Local.xcconfig
  print "Created Config/Local.xcconfig for team $team"
fi

xcodegen generate --quiet

# MARK: App Store

if [[ "${1:-}" == "--check-appstore" ]]; then
  xcodebuild -project FlightDesk.xcodeproj -scheme FlightDesk -configuration AppStore -destination 'generic/platform=macOS' \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO build -quiet
  print "Mac App Store configuration builds"
  xcodebuild -project FlightDesk.xcodeproj -scheme FlightDeskiOS -configuration AppStore -destination 'generic/platform=iOS' \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO build -quiet
  print "iPhone App Store configuration builds"
  exit 0
fi

if [[ "${1:-}" == (--archive|--upload) ]]; then
  action="${1#--}"
  case "${2:-}" in
    mac) scheme=FlightDesk; destination='generic/platform=macOS' ;;
    ios) scheme=FlightDeskiOS; destination='generic/platform=iOS' ;;
    *) die "usage: ./build.sh --$action mac|ios" ;;
  esac
  platform=$2

  # Signing setup: a team and your own App Store bundle identifier prefix in Config/Local.xcconfig.
  [[ -f Config/Local.xcconfig ]] || die "Config/Local.xcconfig is missing. Copy Config/Local.xcconfig.example and fill it in (docs/APP_STORE.md, step 4)."
  team=$(setting DEVELOPMENT_TEAM Config/Local.xcconfig)
  prefix=$(setting APPSTORE_BUNDLE_ID_PREFIX Config/Local.xcconfig)
  [[ "$team" =~ '^[A-Z0-9]{10}$' ]] || die "Set DEVELOPMENT_TEAM in Config/Local.xcconfig to your 10-character Team ID."
  [[ -n "$prefix" && "$prefix" != (local|com.example|io.github.badwasabeee) ]] \
    || die "Set APPSTORE_BUNDLE_ID_PREFIX in Config/Local.xcconfig to your own reverse-DNS prefix (see Config/Local.xcconfig.example)."

  # App Store Connect API key (optional): all three or none.
  auth=()
  if [[ -n "${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_KEY_PATH:-}" ]]; then
    [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" && -n "${ASC_KEY_PATH:-}" ]] \
      || die "Set all of ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH, or none of them to use the Apple ID signed in to Xcode."
    [[ -f "$ASC_KEY_PATH" ]] || die "ASC_KEY_PATH doesn't point to a file: $ASC_KEY_PATH"
    auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  else
    print "No App Store Connect API key in the environment; using the Apple ID signed in to Xcode."
  fi

  mkdir -p build/archives
  log="build/archives/$action-$platform.log"

  # Runs xcodebuild with its output in $log; on failure explains the usual cause before exiting.
  run_signed() {
    if "$@" >"$log" 2>&1; then return 0; fi
    grep -E "error:|Error Domain|\*\* .* FAILED" "$log" | sort -u | tail -15 >&2 || true
    if grep -qiE "No Account for Team|no accounts registered|Personal development teams|not (a member of|enrolled in) the Apple Developer Program|Program License Agreement|No (signing certificate|profiles for).*(Distribution|App Store)|Cannot create .*(Distribution|App Store)|requires a development team|does not support the .* capability|Failed to Use Accounts|Unable to authenticate|NOT_AUTHORIZED|FORBIDDEN|not authorized|No App Store Connect access|app record|Cannot determine the Apple ID" "$log"; then
      print -u2 ""
      print -u2 "error: Apple didn't allow App Store signing or upload for team $team."
      print -u2 "       Most likely the Apple Developer Program membership isn't active yet, the app records"
      print -u2 "       don't exist in App Store Connect, or the API key / Xcode account lacks access."
      print -u2 "       Follow docs/APP_STORE.md, then run this again. Full log: $log"
    else
      print -u2 "error: xcodebuild failed. Full log: $log"
    fi
    exit 1
  }

  version=$(setting MARKETING_VERSION $VERSION_FILE)
  build=$(setting CURRENT_PROJECT_VERSION $VERSION_FILE)

  if [[ $action == archive ]]; then
    archive="build/archives/FlightDesk-$platform-$version-$build.xcarchive"
    rm -rf "$archive"
    print "Archiving FlightDesk $version ($build) for $platform…"
    run_signed xcodebuild -project FlightDesk.xcodeproj -scheme $scheme -configuration AppStore \
      -destination "$destination" -archivePath "$archive" -allowProvisioningUpdates "${auth[@]}" archive
    print "Archived $archive"
    print "Next: ./build.sh --upload $platform"
    exit 0
  fi

  archive="${3:-}"
  if [[ -z "$archive" ]]; then
    archives=(build/archives/FlightDesk-$platform-*.xcarchive(N/om))   # newest first
    archive="${archives[1]:-}"
    [[ -n "$archive" ]] || die "No $platform archive in build/archives. Run ./build.sh --archive $platform first."
  fi
  [[ -d "$archive" ]] || die "No archive at $archive"
  export_options=build/archives/ExportOptions.plist
  cp Config/ExportOptions.plist $export_options
  /usr/libexec/PlistBuddy -c "Add :teamID string $team" $export_options
  print "Uploading $archive to App Store Connect…"
  run_signed xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist $export_options \
    -exportPath "build/archives/export-$platform" -allowProvisioningUpdates "${auth[@]}"
  print "Uploaded. It appears in App Store Connect › TestFlight once processing finishes (usually 5–30 minutes)."
  exit 0
fi

if [[ "${1:-}" == "--test" ]]; then
  xcodebuild -project FlightDesk.xcodeproj -scheme FlightDesk -destination 'platform=macOS' \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO test -quiet
  print "Tests passed"
  xcodebuild -project FlightDesk.xcodeproj -scheme FlightDeskiOS -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO build -quiet
  print "iPhone app builds"
  exit 0
fi

if [[ "${1:-}" == "--ios" ]]; then
  IOS_ID="$(setting BUNDLE_ID_PREFIX Config/Local.xcconfig)"
  [[ -n "$IOS_ID" ]] || IOS_ID="$(setting BUNDLE_ID_PREFIX Config/Base.xcconfig)"
  IOS_ID="$IOS_ID.flightdesk"   # shared with the Mac app (Universal Purchase)
  # A booted iPhone simulator, else boot one (prefer iPhone 17 Pro on the newest iOS).
  udid=$(xcrun simctl list devices booted | sed -n 's/^ *iPhone[^(]*(\([0-9A-F-]\{36\}\)) (Booted).*/\1/p' | head -1)
  if [[ -z "$udid" ]]; then
    udid=$(xcrun simctl list devices available | awk '/^-- iOS/{os=$0} /iPhone 17 Pro \(/{print os "|" $0}' \
           | sort -t'|' -k1,1V | tail -1 | sed -n 's/.*(\([0-9A-F-]\{36\}\)).*/\1/p')
    [[ -n "$udid" ]] || udid=$(xcrun simctl list devices available | sed -n 's/^ *iPhone[^(]*(\([0-9A-F-]\{36\}\)).*/\1/p' | tail -1)
    [[ -n "$udid" ]] || die "No iPhone simulator found. Add one in Xcode › Settings › Components."
    xcrun simctl boot "$udid"
    open "${DEVELOPER_DIR:-$(xcode-select -p)}/Applications/Simulator.app" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b >/dev/null
  fi
  xcodebuild -project FlightDesk.xcodeproj -scheme FlightDeskiOS -configuration Debug \
    -destination "id=$udid" -derivedDataPath build build -quiet
  xcrun simctl install "$udid" build/Build/Products/Debug-iphonesimulator/FlightDesk.app
  xcrun simctl launch --terminate-running-process "$udid" "$IOS_ID" >/dev/null
  print "Running FlightDesk on the simulator ($udid)"
  exit 0
fi

xcodebuild -project FlightDesk.xcodeproj -scheme FlightDesk -configuration Release \
  -derivedDataPath build -destination 'platform=macOS' build -quiet

APP="build/Build/Products/Release/FlightDesk.app"
mkdir -p ~/Applications
pkill -x FlightDesk 2>/dev/null || true
rm -rf ~/Applications/FlightDesk.app
cp -R "$APP" ~/Applications/
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Forget the copies in build/ so Finder, Spotlight and the widget gallery use the installed app (and its icon).
for c in Debug Release; do [[ -d "build/Build/Products/$c/FlightDesk.app" ]] && "$LSR" -u "build/Build/Products/$c/FlightDesk.app" 2>/dev/null || true; done
touch ~/Applications/FlightDesk.app
"$LSR" -f ~/Applications/FlightDesk.app
print "Installed ~/Applications/FlightDesk.app"
[[ "${1:-}" == "--no-open" ]] || open ~/Applications/FlightDesk.app
