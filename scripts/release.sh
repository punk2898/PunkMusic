#!/bin/zsh
# Punk Music 一键发版：构建 → 加固签名 → 公证 → 装订 → DMG
# 用法：scripts/release.sh [--skip-notary]
set -e
cd "$(dirname "$0")/.."

IDENTITY="Developer ID Application: NEXORA INFINITE PTE. LTD. (R494546D74)"
PROFILE="punk-notary"            # xcrun notarytool store-credentials 存的名字
APP="build/Build/Products/Release/Punk Music.app"
SKIP_NOTARY=false
[[ "$1" == "--skip-notary" ]] && SKIP_NOTARY=true

echo "▸ 构建 Release…"
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project PunkMusic.xcodeproj -scheme PunkMusic \
  -configuration Release -derivedDataPath build build -quiet

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
echo "▸ 版本 $VERSION，加固签名…"
# 先签内置二进制（yt-dlp 是 PyInstaller，需要放宽的 entitlements），再签 app 本体
for bin in "$APP/Contents/Resources/bin/"*(N); do
  codesign --force --options runtime --timestamp \
    --entitlements scripts/vendor.entitlements --sign "$IDENTITY" "$bin"
done
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

if ! $SKIP_NOTARY; then
  echo "▸ 公证 app（上传 Apple 扫描，通常 1-5 分钟）…"
  ZIP=$(mktemp -t punk).zip
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
  rm -f "$ZIP"
  echo "▸ 装订公证票据…"
  xcrun stapler staple "$APP"
fi

echo "▸ 打 DMG…"
mkdir -p dist
DMG="dist/PunkMusic-$VERSION.dmg"
rm -f "$DMG"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Punk Music" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
rm -rf "$STAGE"
codesign --force --sign "$IDENTITY" "$DMG"

if ! $SKIP_NOTARY; then
  echo "▸ 公证 DMG…"
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

echo "✅ 完成：$DMG"
