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

echo "==> Building ${APP_NAME} (${ARCH}, release)..."
if [[ "$ARCH" == "universal" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
else
  swift build -c release --arch "$ARCH"
  BIN_PATH="$(swift build -c release --arch "$ARCH" --show-bin-path)/${APP_NAME}"
fi

test -x "$BIN_PATH"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE" "$ZIP_PATH"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "$BIN_PATH" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

PLIST="${APP_BUNDLE}/Contents/Info.plist"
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
  SIGN_ARGS=(--force --deep --sign "${ORVIOS_CODESIGN_IDENTITY}")
  if [[ "${ORVIOS_CODESIGN_IDENTITY}" == "Developer ID Application:"* || "${ORVIOS_CODESIGN_HARDENED:-0}" == "1" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
  fi
  codesign "${SIGN_ARGS[@]}" "$APP_BUNDLE"
else
  echo "==> Ad-hoc signing ${APP_BUNDLE}..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Verifying binary architectures..."
lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

echo "==> Packaging ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Done: ${APP_BUNDLE} and ${ZIP_PATH}"
