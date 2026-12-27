#!/bin/bash
# Starts the test servers on a GitHub Mac and makes it ask them for names, for
# tools/tunnels/ios.sh and mac.sh, which read this file with `source`.
[[ -n ${GITHUB_ACTIONS:-} ]] || { echo "This changes the Mac's DNS and trust settings: only for GitHub's machines."; exit 1; }
# shellcheck source=tools/tunnels/lab.sh
source tools/tunnels/lab.sh

DEVICE=$(route -n get default | awk '/interface:/ {print $2}')
ADDRESS=$(ipconfig getifaddr "$DEVICE")
SERVICE=$(networksetup -listnetworkserviceorder | grep -B1 "Device: $DEVICE)" | head -1 | sed 's/^([0-9*]*) //')
UPSTREAM=$(scutil --dns | awk '/nameserver\[0\]/ {print $3; exit}')
echo "$DEVICE ($SERVICE) at $ADDRESS, DNS $UPSTREAM"
start_lab "$ADDRESS" 0.0.0.0 0.0.0.0:53 "$UPSTREAM:53"
sudo networksetup -setdnsservers "$SERVICE" 127.0.0.1
trap 'sudo networksetup -setdnsservers "$SERVICE" empty; grep "^SAY " "$LAB_LOG" | cut -c5-' EXIT
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder || true
sleep 2
curl -sS --cacert "$LAB_DIR/ca.pem" https://control.lab.test:8900/exits >/dev/null && echo "The test servers answer."
