#!/bin/bash
# The release check: one command on the Mac before every major release.
#
#   tools/release/check.sh              everything
#   tools/release/check.sh --no-device  skip the accessibility audits, which need
#                                       a simulator and an emulator or phone
#                                       (on a Mac the unit tests still use the simulator)
#
# Runs every step even when one fails, then prints a summary and writes it
# to build/release/check-<date>.log. Exit code 0 only if every step passed.
# A missing tool counts as a failure, so nothing is skipped by accident.
# One-time setup: brew install gitleaks swiftlint detekt   (see MAINTENANCE.md)
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
DEVICE=1
[[ ${1:-} == --no-device ]] && DEVICE=0
OUT=build/release
mkdir -p "$OUT"
LOG=$OUT/check-$(date +%Y-%m-%d).log
: >"$LOG"
RESULTS=()
mac() { [[ $(uname) == Darwin ]]; }
have() { command -v "$1" >/dev/null 2>&1; }

# step "name" command...  runs it, logs the output, records PASS/FAIL.
step() {
  local name=$1; shift
  printf '\n== %s\n' "$name" | tee -a "$LOG"
  if "$@" 2>&1 | tee -a "$LOG"; then
    RESULTS+=("PASS  $name")
  else
    RESULTS+=("FAIL  $name")
  fi
}
missing() { echo "$1 isn't installed: $2"; return 1; }
skipped() { RESULTS+=("SKIP  $1 ($2)"); printf '\n== %s: skipped, %s\n' "$1" "$2" | tee -a "$LOG"; }

# ---- 1. Secrets: keys and passwords must never reach the repo ----
secrets() {
  have gitleaks || { missing gitleaks "brew install gitleaks"; return; }
  # Every commit on every branch, then files not committed yet.
  gitleaks git --no-banner --redact --log-opts="--all" . &&
    gitleaks dir --no-banner --redact .
}
step "Secret scan (gitleaks)" secrets

# ---- 2. Tests ----
step "Unit tests (tools/build.sh test)" tools/build.sh test

# ---- 3. Code checkers ----
swift_lint() {
  have swiftlint || { missing swiftlint "brew install swiftlint"; return; }
  swiftlint lint --quiet
}
kotlin_detekt() {
  have detekt || { missing detekt "brew install detekt"; return; }
  detekt --input android/app/src --config android/detekt.yml --build-upon-default-config
}
android_lint() {
  (cd android && ./gradlew --no-daemon -q :app:lintRelease) || {
    echo "Report: android/app/build/reports/lint-results-release.html"; return 1; }
}
step "SwiftLint" swift_lint
step "detekt (Kotlin)" kotlin_detekt
step "Android Lint (includes accessibility)" android_lint

# ---- 4. Dependencies with known security problems ----
go_vulns() {
  have go || { missing go "brew install go"; return; }
  (cd netcore && go run golang.org/x/vuln/cmd/govulncheck@v1.11.0 ./...)
}
step "Go engine vulnerabilities (govulncheck)" go_vulns
echo "(Android and GitHub Actions libraries: Dependabot alerts on GitHub, Security tab.)" | tee -a "$LOG"

# ---- 5. The downloadable lists: complete, right format, and reachable by phones ----
published_lists() {
  local lists=${ONEBROWSER_LISTS:-../onebrowser-lists}
  [[ -f $lists/tools/check_lists.py ]] || {
    echo "No up-to-date checkout of onebrowser-lists at $lists: clone or pull it there, or set ONEBROWSER_LISTS."; return 1; }
  ONEBROWSER_APP=$PWD python3 "$lists/tools/sync_from_app.py" --check &&
    python3 "$lists/tools/check_lists.py" --live
}
step "Published lists (what phones download)" published_lists

# ---- 6. Accessibility audits in the real app ----
if [[ $DEVICE == 0 ]]; then
  skipped "iOS accessibility audit" "--no-device"
  skipped "Android accessibility checks" "--no-device"
else
  ios_a11y() {
    mac || { echo "Needs a Mac with Xcode."; return 1; }
    local dd; dd=$(mktemp -d)
    (cd ios && xcodegen generate -q && xcodebuild test -project PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
      -destination "platform=iOS Simulator,name=${IOS_SIMULATOR:-iPhone 17}" -derivedDataPath "$dd" \
      -only-testing:PrivacyBrowserUITests/AccessibilityAuditTests -quiet)
    local status=$?
    rm -rf "$dd"   # the Mac is short on space
    return "$status"
  }
  android_a11y() {
    have adb || { missing adb "install Android Studio's platform tools"; return; }
    if ! grep -q 'device$' <<<"$(adb devices)"; then
      echo "No emulator or phone connected: start one in Android Studio (Device Manager) and run again."
      return 1
    fi
    (cd android && ./gradlew --no-daemon -q :app:connectedDebugAndroidTest \
      -Pandroid.testInstrumentationRunnerArguments.class=app.privacybrowser.AccessibilityUiTest)
  }
  step "iOS accessibility audit (XCUITest)" ios_a11y
  step "Android accessibility checks (ATF)" android_a11y
fi

# ---- 7. What testers and users said (needs the store keys; never fails the check) ----
if [[ -f ${ASC_CONFIG:-$HOME/.store-keys/asc.json} || -f ${PLAY_SERVICE_ACCOUNT:-$HOME/.store-keys/play.json} ]]; then
  printf '\n== Store report\n' | tee -a "$LOG"
  python3 tools/release/store_report.py 2>&1 | tee -a "$LOG"
  RESULTS+=("INFO  Store report written to $OUT (read it before releasing)")
else
  skipped "Store report" "no keys in ~/.store-keys yet, see MAINTENANCE.md"
fi

printf '\n== Summary\n' | tee -a "$LOG"
failed=0
for r in "${RESULTS[@]}"; do
  echo "$r" | tee -a "$LOG"
  [[ $r == FAIL* ]] && failed=1
done
echo "Log: $LOG" | tee -a "$LOG"
echo "Still by hand: Play pre-launch report, Xcode Organizer crashes, Accessibility Scanner/Inspector pass (MAINTENANCE.md)." | tee -a "$LOG"
exit $failed
