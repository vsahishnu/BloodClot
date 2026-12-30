#!/usr/bin/env bash
# Builds target/BloodStain.app.
#
#   scripts/package-mac.sh              build and sign
#   scripts/package-mac.sh --install    also copy it to /Applications
#   scripts/package-mac.sh --zip        also pack it for a release, with its checksum
#
# Signs with the certificate "BloodStain" (scripts/make-cert.sh), or the one named in SIGN_ID. Without
# one only a plain build works, signed ad hoc: installed over a signed app, it would lose its permissions.
# VERSION defaults to 0.1.1.
set -euo pipefail
cd "$(dirname "$0")/.."
install=0
zip=0
for arg in "$@"; do
  case "$arg" in
    --install) install=1 ;;
    --zip) zip=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# By fingerprint: a self-signed certificate isn't "valid" to find-identity -v, and names can repeat.
id="$(security find-identity -p codesigning | grep "\"${SIGN_ID:-BloodStain}\"" | head -1 | awk '{print $2}' || true)"
if [ -z "$id" ] && [ "$((install + zip))" -gt 0 ]; then
  echo "No certificate called ${SIGN_ID:-BloodStain}. Run scripts/make-cert.sh once, then try again." >&2
  exit 1
fi

blood="$(command -v blood || echo "$HOME/.blood/bin/blood")"
version="${VERSION:-0.1.1}"
app="target/BloodStain.app"
mkdir -p target
"$blood" build stain.main -o target/stain

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/stain "$app/Contents/MacOS/BloodStain"
icons="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$icons"
trap 'rm -rf "$(dirname "$icons")"' EXIT
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" assets/AppIcon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" assets/AppIcon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
cp -R assets/art assets/fonts "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>BloodStain</string>
  <key>CFBundleDisplayName</key><string>BloodStain</string>
  <key>CFBundleIdentifier</key><string>app.bloodstain</string>
  <key>CFBundleExecutable</key><string>BloodStain</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>app.bloodstain</string>
    <key>CFBundleURLSchemes</key><array><string>bloodstain</string></array>
  </dict></array>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Picture</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.png</string><string>public.jpeg</string><string>public.heic</string><string>public.tiff</string><string>org.webmproject.webp</string></array>
  </dict></array>
</dict>
</plist>
PLIST
plutil -lint -s "$app/Contents/Info.plist"

if [ -n "$id" ]; then
  codesign --force --sign "$id" "$app"
else
  codesign --force --sign - "$app"
  echo "Signed ad hoc: macOS will ask for its permissions again after each rebuild. Run scripts/make-cert.sh once to avoid that." >&2
fi
codesign --verify --deep --strict "$app"
echo "Built $app"

if [ "$zip" -eq 1 ]; then
  name="BloodStain-$version-arm64.zip"
  rm -f "target/$name" "target/$name.sha256"
  # Unlike zip, ditto keeps what the signature covers.
  ditto -c -k --keepParent "$app" "target/$name"
  (cd target && shasum -a 256 "$name" > "$name.sha256")
  echo "Packed target/$name"
fi

if [ "$install" -eq 1 ]; then
  # Filled in place: without admin rights macOS lets you change your own app there, but not remove or add one.
  mkdir -p /Applications/BloodStain.app
  rsync -a --delete "$app/" /Applications/BloodStain.app/
  codesign --verify --deep --strict /Applications/BloodStain.app
  echo "Installed /Applications/BloodStain.app"
fi
