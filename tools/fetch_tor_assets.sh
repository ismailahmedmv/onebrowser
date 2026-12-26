#!/bin/bash
# Fetches what Tor needs that isn't in the libraries:
#  - GeoIP files, so "exit country" works (ExitNodes {de}). ~10 MB, not committed.
#  - The Tor Project's built-in bridges, the fallback when the app can't ask
#    for fresh ones. Committed; refresh before each release.
#
#   tools/fetch_tor_assets.sh            both
#   tools/fetch_tor_assets.sh --geoip    only the GeoIP files
#   tools/fetch_tor_assets.sh --missing  what isn't here yet; the builds do this
set -euo pipefail
cd "$(dirname "$0")/.."

IOS_TOR=ios/PrivacyBrowser/Resources/Tor
ANDROID_TOR=android/app/src/main/assets/tor
mkdir -p "$IOS_TOR" "$ANDROID_TOR"

WHAT=${1:-}
if [[ $WHAT == --missing ]]; then
  if ! grep -q snowflake ios/PrivacyBrowser/Resources/tor-bridges.json \
    || ! grep -q snowflake android/app/src/main/assets/tor-bridges.json; then
    WHAT=
  elif [[ -s $IOS_TOR/geoip && -s $IOS_TOR/geoip6 && -s $ANDROID_TOR/geoip && -s $ANDROID_TOR/geoip6 ]]; then
    exit 0
  else
    WHAT=--geoip
  fi
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Tor's newest country files change without notice, so they come from the Tor
# Expert Bundle that is already pinned by hash for Windows: the files are the
# same on every system, and move forward with each Tor update.
pinned() { sed -n "s/^$1=//p" tools/tor-windows.lock | tr -d '[:space:]'; }
VERSION=$(pinned version)
SHA=$(pinned sha256)
[[ -n $VERSION && -n $SHA ]] || { echo "tools/tor-windows.lock has no version and hash."; exit 1; }
FILE="tor-expert-bundle-windows-x86_64-$VERSION.tar.gz"
curl -fsSL "https://archive.torproject.org/tor-package-archive/torbrowser/$VERSION/$FILE" -o "$TMP/$FILE" \
  || curl -fsSL "https://dist.torproject.org/torbrowser/$VERSION/$FILE" -o "$TMP/$FILE"
ACTUAL=$(shasum -a 256 "$TMP/$FILE" | awk '{print $1}')
[[ $ACTUAL == "$SHA" ]] || { echo "$FILE doesn't match tools/tor-windows.lock (got $ACTUAL)."; exit 1; }
tar -xzf "$TMP/$FILE" -C "$TMP" data/geoip data/geoip6
for f in geoip geoip6; do
  cp "$TMP/data/$f" "$IOS_TOR/$f"
  cp "$TMP/data/$f" "$ANDROID_TOR/$f"
done
if [[ $WHAT == --geoip ]]; then
  echo "Tor country files updated."
  exit 0
fi

# Only the types the engine runs are kept (BridgeTransports in netcore/bridges.go).
BRIDGES=$TMP/tor-bridges.json
curl -fsSL -X POST -H 'Content-Type: application/vnd.api+json' -d '{}' \
  https://bridges.torproject.org/moat/circumvention/builtin -o "$BRIDGES"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d={k: d[k] for k in ("snowflake", "webtunnel") if d.get(k)}; assert "snowflake" in d, d; json.dump(d, open(sys.argv[1], "w"), indent=1); print({k: len(v) for k, v in d.items()})' "$BRIDGES"
cp "$BRIDGES" ios/PrivacyBrowser/Resources/tor-bridges.json
cp "$BRIDGES" android/app/src/main/assets/tor-bridges.json
echo "Tor assets updated."
