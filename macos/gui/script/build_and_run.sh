#!/bin/bash
set -euo pipefail
MODE="${1:-run}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

swift build -c release
APP_BUNDLE="$ROOT_DIR/dist/Netinfo VPN.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/HuaweiVPN" "$APP_BUNDLE/Contents/MacOS/HuaweiVPN"
cp default-profile.json "$APP_BUNDLE/Contents/Resources/default-profile.json"
rm -rf "$APP_BUNDLE/Contents/Resources/OfflineRuntime"
cp dist/Dependencies-SHA256.txt "$APP_BUNDLE/Contents/Resources/"
printf '%s\n' "${NETINFO_DEPENDENCIES_URL:-}" > "$APP_BUNDLE/Contents/Resources/Dependencies-URL.txt"
cp script/dependencies.sh "$APP_BUNDLE/Contents/Resources/"
cp script/runtime.sh "$APP_BUNDLE/Contents/Resources/runtime.sh"
cp backend.py "$APP_BUNDLE/Contents/Resources/backend.py"
cp host_network.py "$APP_BUNDLE/Contents/Resources/host_network.py"
cp AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HuaweiVPN</string>
<key>CFBundleIdentifier</key><string>local.netinfo-vpn.manager</string>
<key>CFBundleName</key><string>Netinfo VPN</string>
<key>CFBundleDisplayName</key><string>Netinfo VPN</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.5.0</string>
<key>CFBundleVersion</key><string>6</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>NSHumanReadableCopyright</key><string>本机非官方多连接管理工具，使用已安装的官方 UniVPN Linux 核心。</string>
</dict></plist>
PLIST
rm -rf "$APP_BUNDLE/Contents/Resources/__pycache__"
codesign --force --deep --sign - "$APP_BUNDLE"
case "$MODE" in
  run) open -n "$APP_BUNDLE" ;;
  --verify|verify) open -n "$APP_BUNDLE"; sleep 2; pgrep -x HuaweiVPN >/dev/null ;;
  --debug|debug) lldb -- "$APP_BUNDLE/Contents/MacOS/HuaweiVPN" ;;
  --logs|logs) open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate 'process == "HuaweiVPN"' ;;
  --telemetry|telemetry) open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate 'subsystem == "local.netinfo-vpn.manager"' ;;
  --build-only) ;;
  *) echo "usage: $0 [run|--verify|--debug|--logs|--telemetry|--build-only]" >&2; exit 2 ;;
esac
