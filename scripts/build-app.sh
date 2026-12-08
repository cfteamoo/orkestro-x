#!/bin/bash
# Build "Orkestro X.app" and the .dmg (macOS, Apple Silicon). Used by the Release workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(tr -d '[:space:]' < VERSION)"
SHORT="${VERSION%.0}"
APP="build/Orkestro X.app"

swift build -c release --arch arm64 --product OrkestroX
# SSH, SFTP and FTP run in this helper, one process per tab.
swift build -c release --arch arm64 --product orkestro-ssh-ftp-helper
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/OrkestroX" "$APP/Contents/MacOS/Orkestro X"
# SwiftPM resource bundles (if a dependency has any).
for b in "$BIN"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done

iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
# macOS 26 icon (Icon Composer format, Resources/AppIcon.icon): the system gives it depth and
# glass and follows the Dock's dark and tinted looks. If actool can't compile it, the flat .icns
# above stays and the build goes on.
ICON_NAME=""
mkdir -p build/icon
if xcrun actool Resources/AppIcon.icon --compile build/icon --platform macosx \
     --minimum-deployment-target 26.0 --app-icon AppIcon \
     --output-partial-info-plist build/icon/partial.plist > build/icon/log.txt 2>&1 \
   && [ -f build/icon/Assets.car ]; then
  cp build/icon/Assets.car "$APP/Contents/Resources/"
  [ -f build/icon/AppIcon.icns ] && cp build/icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  ICON_NAME="<key>CFBundleIconName</key><string>AppIcon</string>"
  echo "App icon: compiled from AppIcon.icon"
else
  echo "::warning::actool could not compile AppIcon.icon; the flat .icns is used"
  cat build/icon/log.txt || true
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.cfteamoo.orkestro.native</string>
  <key>CFBundleName</key><string>Orkestro X</string>
  <key>CFBundleDisplayName</key><string>Orkestro X</string>
  <key>CFBundleExecutable</key><string>Orkestro X</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  ${ICON_NAME}
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${SHORT}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Orkestro X connects to servers on your local network.</string>
  <key>NSHumanReadableCopyright</key><string>© cfteamoo</string>
</dict>
</plist>
PLIST

# Empty .lproj folders: macOS then offers the app's menus in both languages.
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/ru.lproj"

mkdir -p "$APP/Contents/Helpers"
cp "$BIN/orkestro-ssh-ftp-helper" "$APP/Contents/Helpers/orkestro-ssh-ftp-helper"
# Contents/Helpers is next to Contents/MacOS, so the helper finds the bundled libraries at the
# same @executable_path/../Frameworks as the app does.
python3 scripts/bundle-libs.py "$APP" "$APP/Contents/Helpers/orkestro-ssh-ftp-helper"
[ -d native/rdp-helper/dist ] && cp -R native/rdp-helper/dist/. "$APP/Contents/Helpers/"

codesign --force --deep -s - "$APP"
codesign --verify --deep "$APP"
# The helper must start (its libraries are found): without it no SSH, SFTP or FTP tab opens.
# With its input closed it ends at once.
NETHELPER="$APP/Contents/Helpers/orkestro-ssh-ftp-helper"
"$NETHELPER" < /dev/null
echo "orkestro-ssh-ftp-helper starts"
# Its sandbox, with the helper as it is in the app: what it must and must not be able to do,
# once as for SSH and SFTP (the server's port only) and once as for FTP (any port).
BOX="$(mktemp -d)"
INHOME="$HOME/orkestro-x-net-sandbox-test-$$.txt"
mkdir -p "$BOX/private"
echo secret > "$BOX/private/key"
echo mine > "$INHOME"
for KIND in ssh ftp; do
  if ! "$NETHELPER" --boxtest "$KIND" "$BOX/private/key" "$BOX/outside" "$INHOME"; then
    rm -rf "$BOX" "$INHOME"
    echo "::error::The sandbox of orkestro-ssh-ftp-helper failed its check ($KIND)"
    exit 1
  fi
  if [ -e "$BOX/outside" ]; then
    rm -rf "$BOX" "$INHOME"
    echo "::error::orkestro-ssh-ftp-helper wrote a file from inside its sandbox"
    exit 1
  fi
done
rm -rf "$BOX" "$INHOME"
echo "orkestro-ssh-ftp-helper: sandbox test passed"

mkdir -p dist
DMG="dist/Orkestro-X-${SHORT}-arm64.dmg"
rm -f "$DMG"
# The folder the image is made from is removed afterwards, also when a step fails.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Orkestro X ${SHORT}" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
echo "built $DMG"
