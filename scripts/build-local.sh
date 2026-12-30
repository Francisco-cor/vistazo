#!/bin/bash
# Builds the helper that runs MLX models and leaves it in the folder given.
# Only xcodebuild compiles the Metal shaders. The first time takes several minutes.
set -euo pipefail
OUT="$1"
cd "$(dirname "$0")/../Local"
DATA="$PWD/.build/xcode"
xcodebuild build -scheme VistazoLocal -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DATA" -skipPackagePluginValidation -skipMacroValidation -quiet 2>&1 | { grep -E "error:|BUILD FAILED" || true; }
PRODUCTS="$DATA/Build/Products/Release"
[[ -x "$PRODUCTS/vistazo-mlx" && -d "$PRODUCTS/mlx-swift_Cmlx.bundle" ]]

APP="$OUT/vistazo-mlx.app/Contents"
rm -rf "$OUT/vistazo-mlx.app"
mkdir -p "$APP/MacOS" "$APP/Resources"
cp "$PRODUCTS/vistazo-mlx" "$APP/MacOS/"
cp -R "$PRODUCTS"/*.bundle "$APP/Resources/"
cat > "$APP/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>vistazo-mlx</string>
  <key>CFBundleIdentifier</key><string>io.github.francisco-cor.vistazo.mlx</string>
  <key>CFBundleName</key><string>vistazo-mlx</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSBackgroundOnly</key><true/>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
P
