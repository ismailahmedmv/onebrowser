#!/bin/sh
# Copies the page scripts in tools/pagescripts into the iOS and Android apps.
# These folders are the only copies the apps use; edit here, then run:
#   sh tools/pagescripts/sync.sh
set -eu
cd "$(dirname "$0")/../.."
ios=ios/PrivacyBrowser/Resources/PageScripts
android=android/app/src/main/assets/pagescripts
mkdir -p "$ios" "$android"
for f in tools/pagescripts/*.js; do
  cp "$f" "$ios/"
  cp "$f" "$android/"
done
echo "Copied $(ls tools/pagescripts/*.js | wc -l) page scripts"
