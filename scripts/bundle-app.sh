#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="orvios"
ARCH="${ARCH:-universal}"
BUILD_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
ZIP_PATH="${BUILD_DIR}/${APP_NAME}.app.zip"

mkdir -p "$BUILD_DIR"

echo "==> Building ${APP_NAME}, orvios-smc & OrviosFotMobWidget (${ARCH}, release)..."
if [[ "$ARCH" == "universal" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  swift build -c release --arch "$ARCH"
  BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"
fi

BIN_PATH="${BIN_DIR}/${APP_NAME}"
HELPER_BIN_PATH="${BIN_DIR}/orvios-smc"
WIDGET_BIN_PATH="${BIN_DIR}/OrviosFotMobWidget"
test -x "$BIN_PATH"
test -x "$HELPER_BIN_PATH"
test -x "$WIDGET_BIN_PATH"

WIDGET_APPEX="${APP_BUNDLE}/Contents/PlugIns/OrviosFotMobWidget.appex"
WIDGET_ENTITLEMENTS="${ROOT_DIR}/Resources/FotMobWidget.entitlements"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE" "$ZIP_PATH"
mkdir -p \
  "${APP_BUNDLE}/Contents/MacOS" \
  "${APP_BUNDLE}/Contents/Helpers" \
  "${APP_BUNDLE}/Contents/PlugIns" \
  "${APP_BUNDLE}/Contents/Resources" \
  "${WIDGET_APPEX}/Contents/MacOS"

cp "$BIN_PATH" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "$HELPER_BIN_PATH" "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
chmod 755 "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
cp "$WIDGET_BIN_PATH" "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"
chmod 755 "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${ROOT_DIR}/Resources/FotMobWidget-Info.plist" "${WIDGET_APPEX}/Contents/Info.plist"

PLIST="${APP_BUNDLE}/Contents/Info.plist"
WIDGET_PLIST="${WIDGET_APPEX}/Contents/Info.plist"
if [[ -n "${ORVIOS_BUILD_COMMIT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildCommit" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildCommit string ${ORVIOS_BUILD_COMMIT}" "$PLIST"
fi
if [[ -n "${ORVIOS_BUILD_SHORT_COMMIT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildShortCommit" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildShortCommit string ${ORVIOS_BUILD_SHORT_COMMIT}" "$PLIST"
fi
if [[ -n "${ORVIOS_BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${ORVIOS_BUILD_NUMBER}" "$PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${ORVIOS_BUILD_NUMBER}" "$WIDGET_PLIST"
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildNumber" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildNumber integer ${ORVIOS_BUILD_NUMBER}" "$PLIST"
fi
if [[ -n "${ORVIOS_BUILD_DATE:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildDate" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildDate string ${ORVIOS_BUILD_DATE}" "$PLIST"
fi

echo "==> Generating AppIcon.icns..."
swift "${ROOT_DIR}/scripts/generate-icon.swift" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

if [[ -n "${ORVIOS_CODESIGN_IDENTITY:-}" ]]; then
  echo "==> Signing ${APP_BUNDLE} with identity '${ORVIOS_CODESIGN_IDENTITY}'..."
  SIGN_ARGS=(--force --sign "${ORVIOS_CODESIGN_IDENTITY}")
  if [[ -n "${ORVIOS_CODESIGN_KEYCHAIN:-}" ]]; then
    SIGN_ARGS+=(--keychain "${ORVIOS_CODESIGN_KEYCHAIN}")
  fi
  if [[ "${ORVIOS_CODESIGN_IDENTITY}" == "Developer ID Application:"* || "${ORVIOS_CODESIGN_HARDENED:-0}" == "1" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
  fi
  codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
  codesign "${SIGN_ARGS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign "${SIGN_ARGS[@]}" "$APP_BUNDLE"
else
  echo "==> Ad-hoc signing ${APP_BUNDLE}..."
  codesign --force --sign - "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
  codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign --force --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"
echo "==> Designated requirement:"
codesign -d -r- "$APP_BUNDLE" 2>&1 || true

echo "==> Verifying binary architectures..."
lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
lipo -info "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
lipo -info "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"

echo "==> Packaging ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Done: ${APP_BUNDLE} and ${ZIP_PATH}"
