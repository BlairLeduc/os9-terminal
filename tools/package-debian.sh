#!/usr/bin/env bash
# Build and test the arm64 package in a fresh directory on Raspberry Pi OS.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
fail() { echo "package-debian.sh: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
[ "$(dpkg --print-architecture)" = arm64 ] || fail "the release package requires a Debian arm64 environment"
revision="$(git rev-parse HEAD)"
version="$(<VERSION)"
export SOURCE_DATE_EPOCH="$(git show -s --format=%ct "$revision")"

mkdir -p build
build_dir="$(mktemp -d "$root/build/debian-arm64.XXXXXX")"
cmake -S . -B "$build_dir" -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=ON -DOS9_BUILD_DESKTOP=ON
cmake --build "$build_dir"
ctest --test-dir "$build_dir" --output-on-failure --no-tests=error
(cd "$build_dir" && cpack -G DEB)

name="os9-terminal_${version}_arm64.deb"
package="$build_dir/$name"
[ "$(dpkg-deb -f "$package" Architecture)" = arm64 ] || fail "unexpected package architecture"
[ "$(dpkg-deb -f "$package" Version)" = "$version" ] || fail "unexpected package version"
dpkg-deb --info "$package"
artifact_dir="build/release/$revision"
mkdir -p "$artifact_dir"
cp "$package" "$artifact_dir/$name"
sha256sum "$artifact_dir/$name"
printf 'Debian asset for %s: %s\n' "$revision" "$artifact_dir/$name"
