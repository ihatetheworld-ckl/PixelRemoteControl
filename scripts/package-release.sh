#!/bin/bash
set -euo pipefail
pixelmirror_root="$(cd "$(dirname "$0")/.." && pwd)"
pixelmirror_build="${PIXELMIRROR_BUILD_DIR:-/private/tmp/PixelRemoteControl-build}"
pixelmirror_app="$pixelmirror_build/app-staging/Pixel Mirror.app"
cd "$pixelmirror_root"
if [[ ! -d "$pixelmirror_app" ]]; then bash scripts/build-app.sh; fi
codesign --verify --deep --strict "$pixelmirror_app"
pixelmirror_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$pixelmirror_app/Contents/Info.plist")"
pixelmirror_arch="$(lipo -archs "$pixelmirror_app/Contents/MacOS/PixelMirror")"
if [[ "$pixelmirror_arch" == *" "* ]]; then pixelmirror_arch=universal; fi
pixelmirror_name="PixelMirror-${pixelmirror_version}-${pixelmirror_arch}"
pixelmirror_stage="$(mktemp -d "$pixelmirror_build/dmg.XXXXXX")"
trap 'rm -rf "$pixelmirror_stage"' EXIT
ditto --norsrc --noextattr "$pixelmirror_app" "$pixelmirror_stage/Pixel Mirror.app"
ln -s /Applications "$pixelmirror_stage/Applications"
cp "$pixelmirror_app/Contents/Resources/AppIcon.icns" "$pixelmirror_stage/.VolumeIcon.icns"
if command -v SetFile >/dev/null; then SetFile -a C "$pixelmirror_stage"; fi
mkdir -p dist
hdiutil create -volname 'Pixel Mirror' -srcfolder "$pixelmirror_stage" \
    -ov -format UDZO "dist/${pixelmirror_name}.dmg"
ditto -c -k --norsrc --noextattr --keepParent "$pixelmirror_app" "dist/${pixelmirror_name}.zip"
(
    cd dist
    shasum -a 256 "${pixelmirror_name}.dmg" "${pixelmirror_name}.zip" > SHA256SUMS
)
printf 'Release assets: dist/%s.{dmg,zip} and dist/SHA256SUMS\n' "$pixelmirror_name"
