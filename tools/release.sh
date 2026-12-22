#!/usr/bin/env bash
# release.sh — build the signed and notarised macOS release ZIP.
#
#   tools/release.sh
#
# See docs/releasing.md for assembling both platform packages. Once, beforehand:
#   - a "Developer ID Application" certificate in the keychain, with its private key
#   - xcrun notarytool store-credentials os9-terminal
#     which asks for your Apple ID, team ID and an app-specific password
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
fail() { echo "release.sh: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
git fetch -q origin main
revision="$(git rev-parse HEAD)"
[ "$revision" = "$(git rev-parse origin/main)" ] || fail "this is not GitHub's main"
found="$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / { print $2 }')"
[ -n "$found" ] || fail "no Developer ID Application certificate in the keychain"
export SIGN_ID="${SIGN_ID:-$(head -1 <<<"$found")}"
xcrun notarytool history --keychain-profile os9-terminal >/dev/null ||
    fail "run: xcrun notarytool store-credentials os9-terminal"

tools/make-app.sh
app="build/OS-9 Terminal.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
artifact_dir="build/release/$revision"
mkdir -p "$artifact_dir"
zip="$artifact_dir/OS-9-Terminal-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile os9-terminal --wait | tee build/notary.log
grep -q "status: Accepted" build/notary.log ||
    fail "Apple did not accept it: xcrun notarytool log ID --keychain-profile os9-terminal"
# Apple's ticket goes in the app, for a Mac that is offline. So zip it again.
xcrun stapler staple "$app"
rm "$zip"
ditto -c -k --keepParent "$app" "$zip"

# As it comes out of the zip, and as a Mac that downloaded it would judge it.
check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
codesign --verify --strict --deep "$check/OS-9 Terminal.app"
spctl --assess --type execute -v "$check/OS-9 Terminal.app"
shasum -a 256 "$zip"
printf 'macOS asset for %s: %s\n' "$revision" "$zip"
