#!/bin/bash
# Checks the native libraries in an Android app or bundle:
#   tools/check_android_libs.sh app-debug.apk
# Google Play only takes apps whose 64-bit libraries work on phones with 16 KB
# memory pages. Prints each library's size and page size; exit 1 if one is wrong.
set -euo pipefail
READELF=$(command -v llvm-readelf readelf | head -1 || true)
[[ -n $READELF ]] || { echo "readelf isn't installed: brew install binutils"; exit 1; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
unzip -q "$1" '*.so' -d "$TMP"
BAD=0
while read -r lib; do
  align=$("$READELF" -lW "$lib" | awk '$1 == "LOAD" {print $NF}' | sort -u | tr '\n' ' ')
  note=ok
  if [[ $lib == */arm64-v8a/* || $lib == */x86_64/* ]]; then
    for a in $align; do (( a >= 16384 )) || { note="NOT 16 KB"; BAD=1; }; done
  fi
  printf '%-44s %6s  %s%s\n' "${lib#"$TMP"/}" "$(du -h "$lib" | cut -f1)" "$align" "$note"
done < <(find "$TMP" -name '*.so' | sort)
exit "$BAD"
