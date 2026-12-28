#!/bin/bash
# Starts the test servers (netcore/lab_test.go) for tools/tunnels/android.sh
# and ios.sh, which read this file with `source`:
#   start_lab ADDRESS BIND DNS UPSTREAM
# ADDRESS is this computer as the app sees it, BIND the address to listen on,
# DNS where to answer for lab.test, UPSTREAM who answers for every other name.
# Needs sudo, because a web site and DNS live on low ports. Made for GitHub's
# throwaway machines: it leaves certificates and DNS settings behind.
LAB_DIR=$(mktemp -d)
LAB_LOG=$LAB_DIR/lab.log

start_lab() {
  (cd netcore && go test -c -o "$LAB_DIR/lab" .)
  (cd netcore && sudo env LAB_DIR="$LAB_DIR" LAB_HOST="$1" LAB_BIND="$2" LAB_DNS="$3" LAB_UPSTREAM_DNS="$4" \
    "$LAB_DIR/lab" -test.run 'TestLab$' -test.timeout 0 >"$LAB_LOG" 2>&1 &)
  for _ in $(seq 60); do
    [[ -e $LAB_DIR/ready ]] && return
    sleep 1
  done
  cat "$LAB_LOG"
  echo "Listening on this computer:"
  sudo lsof -nP -iTCP -sTCP:LISTEN || true
  sudo lsof -nP -iTCP:443 || true
  echo "The test servers didn't start."
  return 1
}
