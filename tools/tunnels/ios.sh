#!/bin/bash
# Tests country profiles, Tor and private DNS in the real iPhone app, on a
# simulator, against test servers on this Mac:
#   tools/tunnels/ios.sh                     all of TunnelUITests
#   tools/tunnels/ios.sh test06Leaks ...     only these
# GitHub runs this (.github/workflows/tunnels.yml). It takes over the Mac's
# DNS, so it refuses to run anywhere else. Needs what tools/test_ios.sh needs.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=tools/tunnels/mac-dns.sh
source tools/tunnels/mac-dns.sh

cat > "$LAB_DIR/trust.sh" <<END
#!/bin/bash
xcrun simctl boot "\$1" 2>/dev/null || true
xcrun simctl bootstatus "\$1" >/dev/null
xcrun simctl keychain "\$1" add-root-cert "$LAB_DIR/ca.pem"
END
chmod +x "$LAB_DIR/trust.sh"
export PREPARE_SIMULATOR=$LAB_DIR/trust.sh TEST_RUNNER_LAB=1
TESTS=()
for test in "$@"; do
  # test12, and tests written as app:NAME, are with the app's own tabs, not its
  # screens (TunnelTests.swift).
  case $test in
    app:*) TESTS+=("PrivacyBrowserTests/TunnelTests/${test#app:}") ;;
    test12*) TESTS+=("PrivacyBrowserTests/TunnelTests/$test") ;;
    *) TESTS+=("PrivacyBrowserUITests/TunnelUITests/$test") ;;
  esac
done
(( ${#TESTS[@]} )) || TESTS=(PrivacyBrowserUITests/TunnelUITests PrivacyBrowserTests/TunnelTests/test12ASiteRuleCoversThePage PrivacyBrowserTests/TunnelTests/test10TorAndCountries)
tools/test_ios.sh iPhone "${TESTS[@]}"
