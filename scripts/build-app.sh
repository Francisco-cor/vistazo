#!/bin/bash
# Builds build/Vistazo.app.
#   scripts/build-app.sh             for this Mac
#   scripts/build-app.sh --universal for Apple silicon and Intel
#   scripts/build-app.sh --no-local  without the helper that runs MLX models on the Mac
#   SIGN_IDENTITY="…"                signing identity; by default the first one found, or ad hoc
set -euo pipefail
cd "$(dirname "$0")/.."

FLAGS=(-c release)
LOCAL=$([[ "$(uname -m)" == arm64 ]] && echo 1 || echo 0)
for a in "$@"; do
  case "$a" in
    --universal) FLAGS+=(--arch arm64 --arch x86_64) ;;
    --no-local) LOCAL=0 ;;
    *) echo "Unknown option: $a" >&2; exit 2 ;;
  esac
done
swift build "${FLAGS[@]}"
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)/Vistazo"

APP=build/Vistazo.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp -R Resources/en.lproj Resources/es.lproj "$APP/Contents/Resources/"

if [[ $LOCAL == 1 ]]; then
  mkdir -p "$APP/Contents/Helpers"
  scripts/build-local.sh "$PWD/$APP/Contents/Helpers"
fi

ICONS="$(mktemp -d)"
trap 'rm -rf "$ICONS"' EXIT
swift scripts/make-icon.swift "$ICONS/AppIcon.iconset"
iconutil -c icns "$ICONS/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

# With a stable identity macOS remembers the screen recording permission after a rebuild.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development/ {print $2; exit}')"
fi
if [[ $LOCAL == 1 ]]; then
  codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$APP/Contents/Helpers/vistazo-mlx.app"
fi
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict --deep "$APP"
echo "Built $APP"
