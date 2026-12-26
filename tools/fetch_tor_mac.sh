#!/bin/bash
# Fetches the Tor Project's prebuilt tor for Apple-silicon Macs (the Tor
# Expert Bundle) into ios/Frameworks/tor-macos/. The Mac app's "Bundle tor"
# build step copies it into the app, where the network engine runs it.
# Not committed (like Onecore.xcframework); run on the Mac before building.
#
#   tools/fetch_tor_mac.sh                    the version pinned in tools/tor-mac.lock
#   tools/fetch_tor_mac.sh --update [VERSION] pin a new version (default: newest stable)
#
# Run --update again for every Tor security release (see MAINTENANCE.md).
# A new version is pinned only after its signature checks out, so that step
# needs gpg (brew install gnupg). Fetching a pinned version doesn't.
set -euo pipefail
cd "$(dirname "$0")/.."
DIST=https://dist.torproject.org/torbrowser
ARCHIVE=https://archive.torproject.org/tor-package-archive/torbrowser
OUT=ios/Frameworks/tor-macos
LOCK=tools/tor-mac.lock
# The Tor Browser Developers' signing key (https://support.torproject.org).
SIGNER=EF6E286DDA85EA2A4BA7DE684E2C6E8793298290

pinned() { sed -n "s/^$1=//p" "$LOCK" | tr -d '[:space:]'; }
VERSION=$(pinned version)
SHA=$(pinned sha256)

if [[ ${1:-} == --update ]]; then
  VERSION=${2:-}
  SHA=
  if [[ -z $VERSION ]]; then
    # Newest stable release folder, e.g. 15.0.3 (alphas end in a letter).
    VERSION=$(curl -fsSL "$DIST/" | grep -oE 'href="[0-9]+(\.[0-9]+)+/"' | grep -oE '[0-9]+(\.[0-9]+)+' | sort -V | tail -1)
  fi
elif [[ $# -gt 0 ]]; then
  sed -n '7,8p' "$0"; exit 1
fi
[[ -n $VERSION ]] || { echo "No Tor version: couldn't read it from $LOCK or $DIST."; exit 1; }
FILE="tor-expert-bundle-macos-aarch64-$VERSION.tar.gz"
echo "Tor Expert Bundle $VERSION"

TMP=$(mktemp -d /tmp/tor-mac.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
# The archive keeps old versions, which leave dist when a new one comes out.
fetch() { curl -fsSL "$ARCHIVE/$VERSION/$1" -o "$TMP/$1" || curl -fsSL "$DIST/$VERSION/$1" -o "$TMP/$1"; }
fetch "$FILE"
ACTUAL=$(shasum -a 256 "$TMP/$FILE" | awk '{print $1}')

if [[ -n $SHA ]]; then
  [[ $ACTUAL == "$SHA" ]] || { echo "$FILE doesn't match $LOCK (got $ACTUAL)."; exit 1; }
  echo "Matches $LOCK"
else
  command -v gpg >/dev/null || { echo "Pinning a new Tor version needs gpg: brew install gnupg"; exit 1; }
  fetch sha256sums-signed-build.txt
  fetch sha256sums-signed-build.txt.asc
  # A keyring of its own: a good signature by some other key in yours must not count.
  export GNUPGHOME="$TMP/gnupg"
  mkdir -m 700 "$GNUPGHOME"
  gpg --batch --quiet --auto-key-locate nodefault,wkd --locate-keys torbrowser@torproject.org >/dev/null 2>&1 \
    || { echo "Couldn't get the Tor Browser Developers' key from torproject.org."; exit 1; }
  STATUS=$(gpg --batch --status-fd 1 --verify "$TMP/sha256sums-signed-build.txt.asc" "$TMP/sha256sums-signed-build.txt" 2>/dev/null || true)
  # The last field of VALIDSIG is the main key's fingerprint, whichever subkey signed.
  grep -qE "^\[GNUPG:\] VALIDSIG .* $SIGNER\$" <<<"$STATUS" \
    || { echo "The checksum list isn't signed by the Tor Browser Developers' key ($SIGNER)."; exit 1; }
  EXPECTED=$(awk -v f="$FILE" '$2 == f || $2 == "*" f {print $1}' "$TMP/sha256sums-signed-build.txt")
  [[ -n $EXPECTED && $EXPECTED == "$ACTUAL" ]] || { echo "$FILE doesn't match the signed checksum list."; exit 1; }
  sed -e "s/^version=.*/version=$VERSION/" -e "s/^sha256=.*/sha256=$ACTUAL/" "$LOCK" > "$TMP/lock"
  cp "$TMP/lock" "$LOCK"
  echo "Signature OK. Pinned in $LOCK: commit it."
fi

tar -xzf "$TMP/$FILE" -C "$TMP"
rm -rf "$OUT"
mkdir -p "$OUT"
cp "$TMP/tor/tor" "$OUT/"
cp "$TMP"/tor/*.dylib "$OUT/" 2>/dev/null || true
echo "$VERSION" > "$OUT/VERSION"
"$OUT/tor" --version | head -1
du -sh "$OUT"
