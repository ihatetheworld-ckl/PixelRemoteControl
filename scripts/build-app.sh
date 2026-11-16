#!/bin/bash
set -euo pipefail
pixelmirror_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$pixelmirror_root"
pixelmirror_build="${PIXELMIRROR_BUILD_DIR:-/private/tmp/PixelRemoteControl-build}"
export CLANG_MODULE_CACHE_PATH="${pixelmirror_build}/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift build --disable-sandbox --scratch-path "$pixelmirror_build" --cache-path "$pixelmirror_build/cache" -c release --product PixelMirror
pixelmirror_bin="$(swift build --disable-sandbox --scratch-path "$pixelmirror_build" --cache-path "$pixelmirror_build/cache" -c release --show-bin-path)"
# Sign outside File Provider storage: iCloud can immediately recreate FinderInfo on .app directories.
pixelmirror_app="$pixelmirror_build/app-staging/Pixel Mirror.app"
rm -rf "$pixelmirror_app"
mkdir -p "$pixelmirror_app/Contents/MacOS" "$pixelmirror_app/Contents/Resources/LICENSES"
swift scripts/generate-app-icon.swift "$pixelmirror_build/icon"
iconutil -c icns "$pixelmirror_build/icon/AppIcon.iconset" -o "$pixelmirror_build/icon/AppIcon.icns"
swift scripts/generate-app-icon.swift "$pixelmirror_build/icon-dark" --dark
iconutil -c icns "$pixelmirror_build/icon-dark/AppIcon.iconset" -o "$pixelmirror_build/icon-dark/AppIconDark.icns"
mkdir -p "$pixelmirror_build/native-icon"
xcrun actool Assets/AppIcon.icon --compile "$pixelmirror_build/native-icon" --platform macosx \
    --minimum-deployment-target 14.0 --app-icon AppIcon \
    --output-partial-info-plist "$pixelmirror_build/native-icon/Partial.plist" --output-format human-readable-text
cp "$pixelmirror_build/native-icon/Assets.car" "$pixelmirror_app/Contents/Resources/"
assetutil --info "$pixelmirror_build/native-icon/Assets.car" > "$pixelmirror_build/native-icon/renditions.json"
python3 - "$pixelmirror_build/native-icon/renditions.json" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))
appearances = {item.get('Appearance') for item in items if item.get('AssetType') == 'IconImageStack'}
assert {'NSAppearanceNameAqua', 'NSAppearanceNameDarkAqua'} <= appearances, 'Missing native light/dark icon appearances'
PY
cp "$pixelmirror_build/icon/AppIcon.icns" "$pixelmirror_app/Contents/Resources/"
cp "$pixelmirror_build/icon-dark/AppIconDark.icns" "$pixelmirror_app/Contents/Resources/"
cp "$pixelmirror_bin/PixelMirror" "$pixelmirror_app/Contents/MacOS/PixelMirror"
cp Tools/scrcpy-server-v5.0.1 "$pixelmirror_app/Contents/Resources/"
cp Tests/Fixtures/real_h264_v5_0_1.bin "$pixelmirror_app/Contents/Resources/"
cp LICENSES/scrcpy-Apache-2.0.txt "$pixelmirror_app/Contents/Resources/LICENSES/"
cat > "$pixelmirror_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PixelMirror</string>
<key>CFBundleIdentifier</key><string>me.ihtw.PixelMirror</string>
<key>CFBundleName</key><string>Pixel Mirror</string>
<key>CFBundleDisplayName</key><string>Pixel Mirror</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.5.0</string>
<key>CFBundleVersion</key><string>7</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>在同一 Wi-Fi 中发现、配对并连接你选择的 Pixel，显示和操作手机画面。</string>
<key>NSBonjourServices</key><array><string>_adb-tls-connect._tcp</string><string>_adb-tls-pairing._tcp</string></array>
</dict></plist>
PLIST
# Finder/iCloud may add these to a previously opened build. Only clean generated bundle metadata.
xattr -dr com.apple.FinderInfo "$pixelmirror_app" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$pixelmirror_app" 2>/dev/null || true
codesign --force --sign - "$pixelmirror_app"
codesign --verify --deep --strict "$pixelmirror_app"
mkdir -p "$pixelmirror_root/dist"
pixelmirror_archive="$pixelmirror_root/dist/PixelMirror.zip"
ditto -c -k --norsrc --noextattr --keepParent "$pixelmirror_app" "$pixelmirror_archive"
printf 'Built development app: %s\nArchive: %s\n' "$pixelmirror_app" "$pixelmirror_archive"
