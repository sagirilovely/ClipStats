#!/bin/bash
# 下载官方 7-Zip macOS 二进制，合成 universal 7zz，并校验 SHA256。
# 产物：build/tools/7zz、build/tools/7zip-license.txt
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${SEVENZIP_VERSION:-26.06}"
TOOLS="build/tools"
mkdir -p "$TOOLS"

if [ -x "$TOOLS/7zz" ] && [ -f "$TOOLS/7zip-license.txt" ] \
   && [ "$(cat "$TOOLS/7zz.version" 2>/dev/null || true)" = "$VERSION" ]; then
  echo "7zz $VERSION 已就绪：$TOOLS/7zz"
  exit 0
fi

ARM_URL="https://github.com/ip7z/7zip/releases/download/${VERSION}/7z${VERSION//./}-mac.tar.xz"
X64_URL="https://github.com/ip7z/7zip/releases/download/${VERSION}/7z${VERSION//./}-mac-x64.tar.xz"
ARM_SHA="b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd"
X64_SHA="3af68b124052da7fc2a246c96b0bea6a68bfee389baa788f4cead1a133445586"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "▸ 下载 7-Zip ${VERSION}（arm64 + x86_64）"
curl -fL --retry 3 --connect-timeout 20 -o "$tmp/arm.tar.xz" "$ARM_URL"
curl -fL --retry 3 --connect-timeout 20 -o "$tmp/x64.tar.xz" "$X64_URL"

echo "▸ 校验 SHA256"
echo "${ARM_SHA}  $tmp/arm.tar.xz" | shasum -a 256 -c -
echo "${X64_SHA}  $tmp/x64.tar.xz" | shasum -a 256 -c -

mkdir -p "$tmp/arm" "$tmp/x64"
tar -xf "$tmp/arm.tar.xz" -C "$tmp/arm"
tar -xf "$tmp/x64.tar.xz" -C "$tmp/x64"

[ -x "$tmp/arm/7zz" ] || { echo "arm64 包中缺少 7zz" >&2; exit 1; }
[ -x "$tmp/x64/7zz" ] || { echo "x86_64 包中缺少 7zz" >&2; exit 1; }

lipo -create "$tmp/arm/7zz" "$tmp/x64/7zz" -output "$TOOLS/7zz"
chmod +x "$TOOLS/7zz"
cp "$tmp/arm/License.txt" "$TOOLS/7zip-license.txt"
xattr -c "$TOOLS/7zz" 2>/dev/null || true
printf '%s' "$VERSION" > "$TOOLS/7zz.version"

echo "▸ 架构：$(lipo -archs "$TOOLS/7zz")"
echo "▸ 大小：$(du -h "$TOOLS/7zz" | awk '{print $1}')"
echo "✔ 7zz 就绪：$TOOLS/7zz"
