#!/usr/bin/env bash
#
# AirliftSilence x Erosion - unsigned .ipa builder
#
# Needs macOS + Xcode 26 (iOS 26 SDK). Produces an unsigned ipa that you then
# sign with Sideloadly / AltStore / ESign using your own certificate.
#
#   ./build_ipa.sh              # Release
#   ./build_ipa.sh --debug      # Debug
#   SIGN_WITH_ENTITLEMENTS=1 ./build_ipa.sh   # also ldid the app group entitlements
#
set -euo pipefail
cd "$(dirname "$0")"

APP="Erosion"
SCHEME="Erosion"
PROJECT="$APP.xcodeproj"
CONFIG="Release"
if [ "${1:-}" = "--debug" ]; then
  CONFIG="Debug"
fi

BUILD_DIR="build"
DD="$BUILD_DIR/DerivedData"
OUT="$(pwd)/$APP-unsigned.ipa"

echo "[*] $APP ipa build ($CONFIG)"

command -v xcodebuild >/dev/null 2>&1 || {
  echo "[!] xcodebuild not found - this script must run on macOS with Xcode installed." >&2
  exit 1
}

SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo 0)"
echo "[*] iPhoneOS SDK: $SDK_VER"
if [ "${SDK_VER%%.*}" -lt 26 ]; then
  echo "[!] iOS SDK >= 26.0 required (deployment target is 26.0). Update Xcode." >&2
  exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "[*] Building..."
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGN_ENTITLEMENTS="" \
  build

APP_PATH="$DD/Build/Products/$CONFIG-iphoneos/$APP.app"
[ -d "$APP_PATH" ] || { echo "[!] build product missing: $APP_PATH" >&2; exit 1; }

echo "[*] Stripping any signature / provisioning leftovers..."
rm -rf "$APP_PATH/_CodeSignature" "$APP_PATH/embedded.mobileprovision"

if [ "${SIGN_WITH_ENTITLEMENTS:-0}" = "1" ]; then
  if command -v ldid >/dev/null 2>&1; then
    echo "[*] Applying app-group entitlements with ldid..."
    ldid -S"$APP/$APP.entitlements" "$APP_PATH"
  else
    echo "[!] ldid not found; leaving unsigned (brew install ldid)." >&2
  fi
fi

echo "[*] Checking bundled silent audio..."
for f in StartDisclosureWithTone.m4a StopDisclosure.caf; do
  hit="$(find "$APP_PATH" -name "$f" -print -quit)"
  if [ -n "$hit" ]; then
    echo "    ok: ${hit#"$APP_PATH"/}"
  else
    echo "[!] missing in bundle: $f" >&2
    exit 1
  fi
done

echo "[*] Packaging..."
rm -rf "$BUILD_DIR/Payload" "$OUT"
mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP_PATH" "$BUILD_DIR/Payload/"
( cd "$BUILD_DIR" && zip -qry "$OUT" Payload )

echo ""
echo "[+] $OUT"
echo "    $(du -h "$OUT" | cut -f1)"
echo ""
echo "    Install: Sideloadly / AltStore / ESign -> sign with your certificate."
echo "    App Group entitlement is required by worse_query; use a cert/profile that has it."
