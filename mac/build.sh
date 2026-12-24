#!/bin/bash
set -euo pipefail
app="build/volume/Pull Browser.app"
image="Pull-Browser-24.0.0-macOS-Universal-Beta.dmg"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/Pull.iconset
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.pages.pullbrowser.mac</string>
<key>CFBundleName</key><string>Pull Browser</string>
<key>CFBundleDisplayName</key><string>Pull Browser</string>
<key>CFBundleExecutable</key><string>Pull</string>
<key>CFBundleVersion</key><string>24.0.0</string>
<key>CFBundleShortVersionString</key><string>24.0.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Pull.icns</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHumanReadableCopyright</key><string>Pull Browser · macOS beta</string>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos14.0" mac/main.swift -framework AppKit -framework WebKit -o "build/Pull-$arch"
done
bin="$app/Contents/MacOS/Pull"
lipo -create build/Pull-arm64 build/Pull-x86_64 -output "$bin"
lipo "$bin" -verify_arch arm64 x86_64
base64 -D -i mac/icon.b64 -o build/icon.png
for px in 16 32 128 256 512; do
  sips -z "$px" "$px" build/icon.png --out "build/Pull.iconset/icon_${px}x${px}.png" >/dev/null
  big=$((px*2))
  sips -z "$big" "$big" build/icon.png --out "build/Pull.iconset/icon_${px}x${px}@2x.png" >/dev/null
done
iconutil -c icns build/Pull.iconset -o "$app/Contents/Resources/Pull.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
"$bin" --smoke-test
ln -s /Applications build/volume/Applications
cat > "build/volume/Read Me.txt" <<'INFO'
Pull Browser 24.0.0 · Mac beta
macOS 14 Sonoma or newer on Apple silicon or Intel

This test build is ad-hoc signed. It has no Apple Developer ID signature or Apple notarization. macOS may block it. Keep your security settings enabled.

Drag Pull Browser into Applications. Start with a local profile, then use Command-T for a new tab and Command-L for the address bar. Hold Command and click two to four tabs in the sidebar, then click Split View. Command-Shift-S toggles the layout.

Profiles use separate persistent WebKit data stores on this Mac. The app keeps a local list of your open web addresses. Close sensitive tabs before quitting. Profiles do not sync with Windows or a Pull account. This beta does not include Windows extensions, queue monitoring, account tools, proxy management or automatic updates.
INFO
hdiutil create -volname "Pull Browser 24 Beta" -srcfolder build/volume -format UDZO -ov "$image"
hdiutil verify "$image"
shasum -a 256 "$image"
