#!/bin/bash
# Tests country profiles, Tor and private DNS in the Mac app's own tabs,
# against test servers on this Mac:
#   tools/tunnels/mac.sh                     all of TunnelTests
#   tools/tunnels/mac.sh test06Leaks ...     only these
# GitHub runs this (.github/workflows/tunnels.yml).
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=tools/tunnels/mac-dns.sh
source tools/tunnels/mac-dns.sh
# The app and its engine trust what the Mac trusts. A certificate the Mac has no
# settings for yet can be added without a dialog. Should one come after all,
# nobody is there to answer it, so this gives up after a minute.
perl -e 'alarm 60; exec @ARGV' sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$LAB_DIR/ca.pem" \
  || echo "Adding the certificate failed: $?"
security verify-cert -c "$LAB_DIR/ca.pem"

TESTS=()
for test in "$@"; do TESTS+=("PrivacyBrowserTests/TunnelTests/$test"); done
(( ${#TESTS[@]} )) || TESTS=(PrivacyBrowserTests/TunnelTests)
TEST_RUNNER_LAB=1 ONLY_TESTS="${TESTS[*]}" tools/build_mac.sh
