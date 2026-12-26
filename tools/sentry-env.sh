# shellcheck shell=bash
# Source this before a release build so crash reports get real names and
# line numbers:   source tools/sentry-env.sh
# Reads the Sentry upload token from ~/.sentry/onebrowser.token (on the Mac,
# never in the repo) and the org from android/gradle.properties. Projects:
# onebrowser-apple (iPhone, iPad, Mac), onebrowser-android, onebrowser-windows.
# Without a token, builds still work; reports just show raw addresses.
_root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
_prop() { sed -n "s/^$1=//p" "$_root/android/gradle.properties" | tr -d '[:space:]'; }
SENTRY_ORG="$(_prop sentryOrg)"
export SENTRY_ORG
if [[ -r "$HOME/.sentry/onebrowser.token" ]]; then
  SENTRY_AUTH_TOKEN="$(tr -d '[:space:]' < "$HOME/.sentry/onebrowser.token")"
  export SENTRY_AUTH_TOKEN
else
  echo "No ~/.sentry/onebrowser.token: crash symbols won't be uploaded." >&2
fi
unset -f _prop; unset _root
