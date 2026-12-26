# shellcheck shell=bash
# Sourced by the Android build scripts: finds the SDK and its newest NDK.
if [[ -z ${ANDROID_HOME:-} ]]; then export ANDROID_HOME="$HOME/Library/Android/sdk"; fi
if [[ -z ${ANDROID_NDK_HOME:-} ]]; then
  ANDROID_NDK_HOME=$(ls -d "$ANDROID_HOME"/ndk/* 2>/dev/null | sort -V | tail -1 || true)
  export ANDROID_NDK_HOME
fi
[[ -d $ANDROID_NDK_HOME ]] || { echo "Android NDK not found. Android Studio > SDK Manager > SDK Tools > NDK."; exit 1; }
