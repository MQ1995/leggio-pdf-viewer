#!/bin/zsh
# Builds build/Leggio.app. Only needs the Command Line Tools.
set -euo pipefail
cd "${0:A:h}"
# Built and signed outside Documents: file syncing there can add attributes that codesign rejects.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Leggio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
swiftc -O -wmo -swift-version 5 -target arm64-apple-macos14.0 -module-name Leggio \
    -I Vendor/pdfium/include -L Vendor/pdfium/lib \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/Reader/*.swift -o "$app/Contents/MacOS/Leggio"
cp Info.plist "$app/Contents/Info.plist"
cp Assets/Leggio.icns "$app/Contents/Resources/"
cp Vendor/pdfium/lib/libpdfium.dylib "$app/Contents/Frameworks/"
cp -R Vendor/pdfium/licenses Vendor/pdfium/LICENSE "$app/Contents/Resources/"
xattr -cr "$app"
codesign --force --sign - "$app/Contents/Frameworks/libpdfium.dylib"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mkdir -p build
rm -rf build/Leggio.app
ditto --noextattr --norsrc "$app" build/Leggio.app
echo "Built build/Leggio.app"
