# Release for macOS and Raspberry Pi

Start after the PR has merged and its checks pass. `VERSION` supplies the GitHub tag,
macOS bundle version and Debian package version. Update it before preparing a new release.
Build both assets from the same clean revision of `origin/main`.

## macOS on Blair’s MacBook Pro

Use the Apple silicon build environment with Swift 6, a Developer ID Application certificate
and the `os9-terminal` notarytool keychain profile.

```sh
git fetch origin main
git rev-parse HEAD origin/main
tools/test.sh --sim
tools/release.sh
```

The script checks that HEAD matches `origin/main`, signs and notarizes the app, staples the
ticket and verifies the extracted ZIP. It writes
`build/release/<commit>/OS-9-Terminal-<version>.zip`.

## Raspberry Pi on RPi-500Plus

Check out the macOS build’s exact commit on 64-bit Raspberry Pi OS based on Debian 13.
Install the build dependencies from the [README](../README.md).

```sh
git rev-parse HEAD
tools/package-debian.sh
```

The script runs the portable and Linux serial tests, builds a Debian package with CPack,
and prints its metadata and checksum. It writes
`build/release/<commit>/os9-terminal_<version>_arm64.deb`.
Install it on the target and record the results in the [progress log](progress.md).

## Assemble the release

Copy the Debian package into the Mac’s matching `build/release/<commit>/` directory.
Check the Debian package against the checksum printed on the Pi. Use release notes that
identify the tested platforms and any remaining verification gaps.

```sh
revision="$(git rev-parse HEAD)"
version="$(cat VERSION)"
asset_dir="build/release/$revision"
(
    cd "$asset_dir"
    shasum -a 256 "OS-9-Terminal-$version.zip" "os9-terminal_${version}_arm64.deb" > SHA256SUMS
)
gh release create "v$version" \
    "$asset_dir/OS-9-Terminal-$version.zip" \
    "$asset_dir/os9-terminal_${version}_arm64.deb" \
    "$asset_dir/SHA256SUMS" \
    --target "$revision" --title "OS-9 Terminal $version" --notes-file NOTES --draft
```

Review the three assets in the draft before publishing. GitHub includes source archives
from the release tag.
