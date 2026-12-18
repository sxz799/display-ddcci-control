#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

mkdir -p Assets .cache-local/swiftpm .cache-local/clang
SWIFTPM_CACHE_PATH="$ROOT/.cache-local/swiftpm" \
CLANG_MODULE_CACHE_PATH="$ROOT/.cache-local/clang" \
swift scripts/render-icon.swift "$ROOT/Assets/DisplayControlLogo.png"
ICONSET="$ROOT/.cache-local/DisplayControl.iconset"
mkdir -p "$ICONSET"
for SIZE in 16 32 64 128 256 512; do
    sips -z "$SIZE" "$SIZE" "$ROOT/Assets/DisplayControlLogo.png" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
    DOUBLE=$((SIZE * 2))
    sips -z "$DOUBLE" "$DOUBLE" "$ROOT/Assets/DisplayControlLogo.png" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
python3 scripts/iconset-to-icns.py "$ICONSET" "$ROOT/Assets/AppIcon.icns"

mkdir -p .cache-local/swiftpm .cache-local/clang
SWIFTPM_CACHE_PATH="$ROOT/.cache-local/swiftpm" \
CLANG_MODULE_CACHE_PATH="$ROOT/.cache-local/clang" \
swift build --disable-sandbox --scratch-path "$ROOT/.cache-local/app-build"

APP="$ROOT/build/DisplayControl.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.cache-local/app-build/debug/DisplayControl" "$APP/Contents/MacOS/DisplayControl"
cp "$ROOT/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>DisplayControl</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleIdentifier</key><string>com.local.display-control</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleName</key><string>显示器控制</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
echo "应用已生成：$APP"
echo "启动方式：open \"$APP\""
