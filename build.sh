#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
arch="$(uname -m)"
app="$PWD/DualShock Control.app"
staging="$(mktemp -d "$PWD/.build-XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
cp Assets/Attribution.txt "$staging/Contents/Resources/"
for asset in Controller.usdz Studio.hdr SoftShadow.png; do
    if [[ -f "Assets/$asset" ]]; then
        cp "Assets/$asset" "$staging/Contents/Resources/"
    fi
done
cp Info.plist "$staging/Contents/Info.plist"
plutil -lint "$staging/Contents/Info.plist"
swiftc -swift-version 5 -O -target "$arch-apple-macos15.0" Sources/*.swift \
    -o "$staging/Contents/MacOS/DualShockControl"
codesign --force --sign - "$staging"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$staging"/Contents/Resources/* "$app/Contents/Resources/"
mv -f "$staging/Contents/MacOS/DualShockControl" "$app/Contents/MacOS/"
cp "$staging/Contents/Info.plist" "$app/Contents/"
cp -R "$staging/Contents/_CodeSignature" "$app/Contents/"
xattr -cr "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
