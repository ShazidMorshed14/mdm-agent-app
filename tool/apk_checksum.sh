#!/usr/bin/env bash
# Prints the value for the backend's AGENT_APK_SIGNATURE_CHECKSUM:
# base64url( SHA-256 of the APK's signing certificate ), no padding.
#
#   ./tool/apk_checksum.sh build/app/outputs/flutter-apk/app-release.apk
set -euo pipefail

APK="${1:-build/app/outputs/flutter-apk/app-release.apk}"
[ -f "$APK" ] || { echo "APK not found: $APK" >&2; exit 1; }

SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
APKSIGNER="$(ls -d "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)"
[ -n "$APKSIGNER" ] || { echo "apksigner not found under $SDK/build-tools (install Android SDK Build-Tools)" >&2; exit 1; }

# apksigner needs Java — use Android Studio's bundled one when none is installed.
if ! java -version >/dev/null 2>&1; then
  export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
  export PATH="$JAVA_HOME/bin:$PATH"
fi

HEX="$("$APKSIGNER" verify --print-certs "$APK" 2>/dev/null | grep -m1 'certificate SHA-256 digest' | sed 's/.*digest: *//')"
[ -n "$HEX" ] || { echo "Could not read the signing certificate of $APK" >&2; exit 1; }

echo "$HEX" | xxd -r -p | base64 | tr '+/' '-_' | tr -d '='
