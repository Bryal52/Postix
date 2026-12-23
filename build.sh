#!/bin/sh
# Builds Postix.app, runs its self-test, signs it locally and installs it into /Applications.
# Removes only dist/Postix.app, never the whole dist/ folder. Does not launch the app.
set -e
cd "$(dirname "$0")"
VERSION=1.3.0

swift build -c release --product Postix
swift build -c release --product postix-check
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/"Apple Development: /{print $2; exit}')
# Hardened runtime: other programs can't inject code into Postix or read its memory (tokens, passwords).
# No entitlements on purpose. "allow-jit" would speed up only very heavy scripts, and with it JavaScriptCore can no
# longer stop an endless one (the self-test catches that).
sign() { codesign --force --options runtime --sign "${IDENTITY:--}" "$1"; }

# The program as it ships: without debug symbols (15 MB -> 6 MB) and hardened. The checks run on this very file.
BIN=.build/release/shipped/Postix
mkdir -p .build/release/shipped
cp .build/release/Postix "$BIN"
strip -rSTx "$BIN" 2>/dev/null
sign "$BIN"
# Core tests, then the window check (types into fields, does what buttons do, off screen, fake server).
.build/release/postix-check --selftest
"$BIN" --ui-check "${TMPDIR:-/tmp}/postix-ui-check"

APP=dist/Postix.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Postix"

[ -f Resources/icon-1024.png ] || swift tools/make-icon.swift Resources/icon-1024.png
ICONSET=dist/Postix-AppIcon.iconset
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Postix</string>
  <key>CFBundleIdentifier</key><string>com.umid.postix</string>
  <key>CFBundleName</key><string>Postix</string>
  <key>CFBundleDisplayName</key><string>Postix</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>com.umid.postix.curl</string>
    <key>CFBundleURLSchemes</key><array><string>postix</string></array>
  </dict></array>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST

# Sign with the Apple Development certificate from the login keychain. macOS then ties permissions
# (and Keychain items) to that certificate: they survive rebuilds, and another app cannot inherit them
# just by using the same bundle identifier. Without the certificate the signature is ad hoc and pinned
# to this exact build (macOS asks for permissions again after each rebuild) - never identifier-only.
sign "$APP"
codesign -d -r- "$APP" 2>&1 | grep designated
codesign --verify --strict "$APP"

# Disk image for a GitHub release: the app plus a link to Applications (staged in a temp folder of its own).
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/postix-dmg.XXXXXX")
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Postix $VERSION" -srcfolder "$STAGE" -ov -format UDZO "dist/Postix-$VERSION.dmg"
rm -r "$STAGE"
echo "Disk image dist/Postix-$VERSION.dmg"

# Never replace the app while it is running: the old process would read the new bundle.
if pgrep -x Postix >/dev/null; then
  echo "Postix is running: close it and run ./build.sh again to install. Built: $APP"
  exit 0
fi
rm -rf /Applications/Postix.app
cp -R "$APP" /Applications/
xattr -dr com.apple.quarantine /Applications/Postix.app 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Postix.app
echo "Installed /Applications/Postix.app"
