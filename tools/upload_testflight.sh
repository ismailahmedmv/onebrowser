#!/bin/bash
# Signs the archive that tools/archive_ios.sh or tools/archive_mac.sh made and
# sends it to TestFlight:
#   tools/upload_testflight.sh OneBrowser.xcarchive
#   tools/upload_testflight.sh --check OneBrowser.xcarchive    only the checks, without a key
# The build is for testers in the team only. Apple won't give it to outside
# testers or the App Store.
#
# Apple keeps the certificate and signs with it, so an App Store Connect key with
# the Admin role is all this needs. It comes in three environment variables:
#   ASC_KEY_ID      the key's ID, 10 letters and digits
#   ASC_ISSUER_ID   the issuer ID above the list of keys
#   ASC_KEY_P8      the whole text of the AuthKey_….p8 file
# On GitHub they are secrets of the environment "testflight" (MAINTENANCE.md).
set -euo pipefail
stop() { echo "$*" >&2; exit 1; }

CHECK=
if [[ ${1:-} == --check ]]; then CHECK=1; shift; fi
ARCHIVE=${1:?the archive to upload}

# The archive comes from a computer that ran other people's build code, and the
# key works for every app of the team. So sign One Browser, and nothing else.
APP=$ARCHIVE/Products/Applications/PrivacyBrowser.app
INFO=$APP/Info.plist
# A Mac app keeps everything in Contents, and holds the Tor Project's tor.
MAC=
if [[ -d $APP/Contents ]]; then MAC=1; INFO=$APP/Contents/Info.plist; fi
[[ -f $INFO ]] || stop "There is no archive of One Browser at $ARCHIVE."
[[ $(ls "$ARCHIVE/Products/Applications") == PrivacyBrowser.app &&
  $(plutil -extract ApplicationProperties.ApplicationPath raw "$ARCHIVE/Info.plist") == Applications/PrivacyBrowser.app &&
  $(plutil -extract CFBundleIdentifier raw "$INFO") == app.onebrowser ]] ||
  stop "The archive holds something other than One Browser."
# Everything the app needs is built into it. App Store Connect also refuses
# frameworks that weren't signed in the archive.
NESTED=$(find "$APP" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.app' \) ! -path "$APP")
if [[ $MAC ]]; then
  # Its own signature, but only on tor and the library tor comes with.
  NESTED=$(grep -vxE "$APP/Contents/MacOS/libevent[-0-9.a-z]*\.dylib" <<< "$NESTED" || true)
  PROGRAMS=$(find "$APP/Contents/MacOS" -type f ! -name '*.dylib' -exec basename {} \; | sort | xargs)
  [[ $PROGRAMS == "PrivacyBrowser tor" ]] || stop "The Mac app holds other programs than it should: $PROGRAMS"
  # Apple refuses these.
  CLOSED=$(find "$APP" ! -type l ! -perm -044)
  [[ -z $CLOSED ]] || stop "Not every user of a Mac could read these: $CLOSED"
fi
[[ -z $NESTED ]] || stop "The app has code inside it that needs its own signature: $NESTED"

# An option that Xcode no longer knows could be left out without a word.
HELP=$(xcodebuild -help 2>&1)
for option in testFlightInternalTestingOnly app-store-connect destination signingStyle teamID; do
  [[ $HELP == *"$option"* ]] || stop "This Xcode doesn't know the export option $option any more."
done
if [[ $CHECK ]]; then
  echo "Ready to sign and upload."
  exit 0
fi

# Say which one is wrong, never what is in it.
[[ ${ASC_KEY_ID:-} =~ ^[A-Z0-9]{10}$ ]] || stop "ASC_KEY_ID is missing or isn't a key ID (10 letters and digits)."
[[ ${ASC_ISSUER_ID:-} =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] || stop "ASC_ISSUER_ID is missing or isn't an issuer ID."

umask 077
WORK=$(mktemp -d "${RUNNER_TEMP:-/tmp}/testflight.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
printf '%s\n' "${ASC_KEY_P8:-}" | tr -d '\r' > "$WORK/key.p8"
export -n ASC_KEY_P8
unset ASC_KEY_P8
openssl pkey -in "$WORK/key.p8" -noout 2> /dev/null ||
  stop "ASC_KEY_P8 is missing or incomplete. It is the whole text of the .p8 file, with its BEGIN and END lines."

cat > "$WORK/options.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>28N8SZTF84</string>
</dict></plist>
PLIST

# The files Xcode adds while signing have to be readable by every user of a Mac, or
# Apple refuses the app. $WORK, with the key in it, stays closed to others.
umask 022

# Anyone can read the log of a run on GitHub, so show only what went wrong, and
# leave out names and addresses.
if ! xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/export" \
  -exportOptionsPlist "$WORK/options.plist" -allowProvisioningUpdates \
  -authenticationKeyPath "$WORK/key.p8" -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" > "$WORK/log" 2>&1; then
  echo "Apple didn't take the build:" >&2
  { grep -iE 'error|ITMS-|NSLocalized|suggestion' "$WORK/log" || tail -n 20 "$WORK/log"; } |
    sed -E -e 's/(Apple|iPhone|iOS|Mac|3rd Party Mac) (Distribution|Installer|Developer Installer|Development|Developer|Team Provisioning Profile): [^"()]*/\1 \2: … /g' \
      -e 's/([Tt]eam) "[^"]*"/\1 "…"/g' -e 's/[[:alnum:]._%+-]+@[[:alnum:].-]+/…/g' -e "s/$ASC_KEY_ID/…/g" -e "s/$ASC_ISSUER_ID/…/g" |
    awk '!seen[$0]++ && ++n <= 40' >&2 || true
  if grep -qi 'cloud signing permission\|cloud-managed distribution' "$WORK/log"; then
    echo "The key needs the Admin role. With a lower one, Apple doesn't sign for the App Store." >&2
  elif grep -qi 'agreement' "$WORK/log"; then
    echo "The Account Holder has to accept Apple's new agreement in App Store Connect (Business) first." >&2
  fi
  exit 1
fi
echo "Uploaded. It shows in App Store Connect > TestFlight after Apple has processed it."
