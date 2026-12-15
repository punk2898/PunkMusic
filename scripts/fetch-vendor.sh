#!/bin/zsh
# 拉取 app 内置的 yt-dlp + ffmpeg（通用二进制，不进 git）
# 构建前跑一次：scripts/fetch-vendor.sh
set -e
cd "$(dirname "$0")/.."
mkdir -p Resources/bin
TMP=$(mktemp -d)

echo "▸ yt-dlp（官方 universal）…"
curl -sL -o Resources/bin/yt-dlp \
  "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"
chmod +x Resources/bin/yt-dlp

echo "▸ ffmpeg（martin-riedl.de 静态构建，arm64 + x86_64 合成 universal）…"
curl -sL -o "$TMP/arm.zip" "https://ffmpeg.martin-riedl.de/redirect/latest/macos/arm64/release/ffmpeg.zip"
curl -sL -o "$TMP/x64.zip" "https://ffmpeg.martin-riedl.de/redirect/latest/macos/amd64/release/ffmpeg.zip"
unzip -o -q "$TMP/arm.zip" -d "$TMP/arm"
unzip -o -q "$TMP/x64.zip" -d "$TMP/x64"
lipo -create "$TMP/arm/ffmpeg" "$TMP/x64/ffmpeg" -output Resources/bin/ffmpeg
chmod +x Resources/bin/ffmpeg
rm -rf "$TMP"

Resources/bin/yt-dlp --version
Resources/bin/ffmpeg -version | head -1
echo "✅ Resources/bin 就绪"
