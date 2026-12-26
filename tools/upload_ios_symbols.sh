#!/bin/bash
# Uploads the symbol files (dSYMs) of an iPhone/iPad or Mac archive to Sentry,
# so crash reports show file names and line numbers. Run after archiving:
#   tools/upload_ios_symbols.sh build/OneBrowser-Mac.xcarchive
# Needs sentry-cli (brew install getsentry/tools/sentry-cli) and the token in
# ~/.sentry/onebrowser.token (see tools/sentry-env.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
ARCHIVE=${1:?usage: tools/upload_ios_symbols.sh path/to/App.xcarchive}
source tools/sentry-env.sh
[[ -n ${SENTRY_AUTH_TOKEN:-} && -n $SENTRY_ORG ]] || { echo "Set sentryOrg in android/gradle.properties and the token first."; exit 1; }
command -v sentry-cli >/dev/null || { echo "sentry-cli isn't installed: brew install getsentry/tools/sentry-cli"; exit 1; }
sentry-cli debug-files upload --project onebrowser-apple "$ARCHIVE/dSYMs"
echo "Symbols uploaded."
