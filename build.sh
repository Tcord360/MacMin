#!/bin/bash
# Builds a universal (Apple silicon + Intel) "Dock Minimize.app" and "DockMinimize.dmg" next to this script.
# Needs the Xcode Command Line Tools:  xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="Dock Minimize.app"
rm -rf "$APP" build DockMinimize.dmg
mkdir -p build "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
if [ -n "${BUILD_NUMBER:-}" ]; then
    plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

# App icon: AppIcon.png (1024×1024) -> AppIcon.icns
mkdir -p "$APP/Contents/Resources" build/AppIcon.iconset
for size in 16 32 128 256 512; do
    sips -z $size $size AppIcon.png --out "build/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double AppIcon.png --out "build/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 \
        -target "$arch-apple-macos13.0" \
        -framework Cocoa -framework SwiftUI -framework ApplicationServices -framework ServiceManagement \
        main.swift AppDefaults.swift Minimizer.swift SettingsView.swift Updater.swift -o "build/DockMinimize-$arch"
done
lipo -create -output "$APP/Contents/MacOS/DockMinimize" build/DockMinimize-arm64 build/DockMinimize-x86_64

# Sign with the stable certificate when CI provides one (keeps the Accessibility permission
# across updates); otherwise ad-hoc.
if [ -n "${SIGN_IDENTITY:-}" ] && codesign --force --sign "$SIGN_IDENTITY" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$APP"; then
    echo "Signed with certificate $SIGN_IDENTITY"
else
    [ -n "${SIGN_IDENTITY:-}" ] && echo "::warning::Certificate signing failed, falling back to ad-hoc"
    # Ad-hoc, but with a fixed designated requirement (bundle identifier) instead of the
    # default per-build hash, so macOS sees every build as the same app and keeps its permissions.
    codesign --force --sign - --requirements '=designated => identifier "local.dockminimize"' "$APP"
fi
codesign -d -r- "$APP" 2>&1 | grep designated || true

# Disk image with a drag-to-Applications shortcut
mkdir -p build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname "Dock Minimize" -srcfolder build/dmg -ov -format UDZO DockMinimize.dmg

echo
echo "Built: $(pwd)/$APP and $(pwd)/DockMinimize.dmg"
