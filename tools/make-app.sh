#!/usr/bin/env bash
# make-app.sh — build "build/OS-9 Terminal.app". The Command Line Tools are enough.
#
#   tools/make-app.sh          # build it
#   tools/make-app.sh --open   # and open it
#
# SIGN_ID signs it with a certificate, as tools/release.sh does; otherwise it is for this Mac.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
version="$(<VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid VERSION: $version" >&2; exit 1; }
swift build -c release --product OS9Terminal
app="build/OS-9 Terminal.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp assets/AppIcon.icns LICENSE "$app/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/OS9Terminal" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>OS-9 Terminal</string>
    <key>CFBundleIdentifier</key><string>local.os9-terminal</string>
    <key>CFBundleExecutable</key><string>OS9Terminal</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>GPL-3.0</string>
</dict></plist>
PLIST
plutil -lint -s "$app/Contents/Info.plist"
if [ -n "${SIGN_ID:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$app"
else
    codesign --force --sign - "$app"
fi
echo "$root/$app"
if [ "${1:-}" = --open ]; then open "$app"; fi
