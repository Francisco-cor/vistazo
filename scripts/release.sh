#!/bin/bash
# Builds a signed and notarized Vistazo for other Macs, and the Homebrew cask for it.
#   scripts/release.sh          leaves build/release/Vistazo-<version>.zip and vistazo.rb
# It publishes nothing. It needs, once:
#   1. A "Developer ID Application" certificate, from the paid Apple Developer Program.
#   2. xcrun notarytool store-credentials vistazo   (NOTARY_PROFILE to use another name)
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-vistazo}"
APP=build/Vistazo.app
OUT=build/release

SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
[[ -n "$SIGN_IDENTITY" ]] || { echo "There is no Developer ID Application certificate in the keychain. Apple does not notarize without one." >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo "Build releases on Apple silicon, to include the helper for the models on the Mac." >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "There are changes without a commit. A release must match the public code." >&2; exit 1; }
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null || { echo "Save the credentials first: xcrun notarytool store-credentials $PROFILE" >&2; exit 1; }

export SIGN_IDENTITY
scripts/build-app.sh
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ZIP="$OUT/Vistazo-$VERSION.zip"
rm -rf "$OUT"
mkdir -p "$OUT"

# Apple rejects the whole app if one program inside lacks these.
for program in "$APP" "$APP/Contents/Helpers/vistazo-ocr" "$APP/Contents/Helpers/vistazo-mlx.app"; do
  about="$(codesign -dvv "$program" 2>&1)"
  grep -q '^Timestamp=' <<<"$about" && grep -q 'flags=.*runtime' <<<"$about" || { echo "No timestamp or hardened runtime: $program" >&2; exit 1; }
done

ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
# Fails if Apple did not accept it. With the ticket inside, it also opens without a connection.
xcrun stapler staple "$APP"
rm "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute --verbose "$APP"

cat > "$OUT/vistazo.rb" <<R
cask "vistazo" do
  version "$VERSION"
  sha256 "$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"

  url "https://github.com/Francisco-cor/vistazo/releases/download/v#{version}/Vistazo-#{version}.zip"
  name "Vistazo"
  desc "Capture, annotate and ask AI about the screen"
  homepage "https://github.com/Francisco-cor/vistazo"

  depends_on arch: :arm64
  depends_on macos: ">= :sequoia"

  app "Vistazo.app"

  uninstall quit: "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")"

  zap trash: "~/Library/Application Support/Vistazo"
end
R
echo "Ready: $ZIP and $OUT/vistazo.rb"
echo "Next: publish the zip in the GitHub release v$VERSION, and the cask in Casks/ of a homebrew-tap repository."
