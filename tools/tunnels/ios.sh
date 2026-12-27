#!/bin/bash
# Tests country profiles, Tor and private DNS in the real iPhone app, on a
# simulator, against test servers on this Mac:
#   tools/tunnels/ios.sh                     all of TunnelUITests
#   tools/tunnels/ios.sh test06Leaks ...     only these
# GitHub runs this (.github/workflows/tunnels.yml). It takes over the Mac's
# DNS, so it refuses to run anywhere else. Needs what tools/test_ios.sh needs.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ -n ${GITHUB_ACTIONS:-} ]] || { echo "This changes the Mac's DNS and trust settings: only for GitHub's machines."; exit 1; }
# shellcheck source=tools/tunnels/lab.sh
source tools/tunnels/lab.sh

DEVICE=$(route -n get default | awk '/interface:/ {print $2}')
ADDRESS=$(ipconfig getifaddr "$DEVICE")
SERVICE=$(networksetup -listnetworkserviceorder | grep -B1 "Device: $DEVICE)" | head -1 | sed 's/^([0-9*]*) //')
UPSTREAM=$(scutil --dns | awk '/nameserver\[0\]/ {print $3; exit}')
echo "$DEVICE ($SERVICE) at $ADDRESS, DNS $UPSTREAM"
start_lab "$ADDRESS" 0.0.0.0:53 "$UPSTREAM:53"
sudo networksetup -setdnsservers "$SERVICE" 127.0.0.1
trap 'sudo networksetup -setdnsservers "$SERVICE" empty; grep "^SAY " "$LAB_LOG" | cut -c5-' EXIT
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder || true
sleep 2
curl -sS --cacert "$LAB_DIR/ca.pem" https://control.lab.test:8900/exits >/dev/null && echo "The test servers answer."

cat > "$LAB_DIR/trust.sh" <<END
#!/bin/bash
xcrun simctl boot "\$1" 2>/dev/null || true
xcrun simctl bootstatus "\$1" >/dev/null
xcrun simctl keychain "\$1" add-root-cert "$LAB_DIR/ca.pem"
END
chmod +x "$LAB_DIR/trust.sh"
export PREPARE_SIMULATOR=$LAB_DIR/trust.sh TEST_RUNNER_LAB=1
TESTS=()
for test in "$@"; do TESTS+=("PrivacyBrowserUITests/TunnelUITests/$test"); done
(( ${#TESTS[@]} )) || TESTS=(PrivacyBrowserUITests/TunnelUITests)
tools/test_ios.sh iPhone "${TESTS[@]}"
