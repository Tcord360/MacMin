#!/bin/bash
# Builds a universal (Apple silicon + Intel) "Dock Minimize.app" and "DockMinimize.dmg" next to this script.
# Needs the Xcode Command Line Tools:  xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="Dock Minimize.app"
rm -rf "$APP" build DockMinimize.dmg
mkdir -p build "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 \
        -target "$arch-apple-macos13.0" \
        -framework Cocoa -framework SwiftUI -framework ApplicationServices -framework ServiceManagement \
        main.swift Minimizer.swift SettingsView.swift -o "build/DockMinimize-$arch"
done
lipo -create -output "$APP/Contents/MacOS/DockMinimize" build/DockMinimize-arm64 build/DockMinimize-x86_64

codesign --force --sign - "$APP"

# Disk image with a drag-to-Applications shortcut
mkdir -p build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname "Dock Minimize" -srcfolder build/dmg -ov -format UDZO DockMinimize.dmg

echo
echo "Built: $(pwd)/$APP and $(pwd)/DockMinimize.dmg"
