#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 ]] || { echo '请在 Apple 芯片 Mac 上打包。' >&2; exit 1; }
./script/build_and_run.sh --build-only
app='dist/Netinfo VPN.app'
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Netinfo VPN.app"
ln -s /Applications "$stage/Applications"
install -m 755 script/prepare-runtime.command "$stage/准备运行环境.command"
cp README.md "$stage/先读我.md"
hdiutil create -ov -srcfolder "$stage" -volname 'Netinfo VPN' -format UDZO -fs HFS+ \
  "dist/Netinfo-VPN-$version-macOS-AppleSilicon.dmg"
(
  cd dist
  shasum -a 256 "Netinfo-VPN-$version-macOS-AppleSilicon.dmg" > SHA256.txt
)
