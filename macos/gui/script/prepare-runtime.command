#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
fail() { echo; echo "安装未完成：$*"; read -r -p '按回车关闭。' _; exit 1; }
trap 'fail "上一项操作失败，请保留终端错误信息后重试。"' ERR
[ "$(uname -m)" = arm64 ] || fail '此安装包仅适用于 Apple 芯片 Mac（M1/M2/M3/M4 等），不支持 Intel Mac。'
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || fail '需要 macOS 14 或更新版本。'
echo 'Netinfo VPN 运行环境准备'
echo '请先把 DMG 中的 Netinfo VPN 拖到「应用程序」。'
echo '首次安装需要联网、管理员授权、约 4 GB 可用空间；不会自动连接 VPN。'
app='/Applications/Netinfo VPN.app'
[ -d "$app" ] || fail '请先把 Netinfo VPN 拖到「应用程序」。'
/usr/bin/codesign --verify --deep --strict "$app"
image="${1:-$HOME/Downloads/netinfo-vpn-image.tar.gz}"
[ -f "$image" ] || fail '请将团队提供的 netinfo-vpn-image.tar.gz 放入「下载」目录。'
echo '安装前请向镜像提供方核对以下 SHA-256：'
/usr/bin/shasum -a 256 "$image"
read -r -p '继续安装请输入 y：' answer
[ "$answer" = y ] || exit 0
if [ ! -x /opt/homebrew/bin/brew ]; then
 echo '请先通过 Homebrew 官方网站安装 Homebrew，然后再次双击本安装程序。'
 /usr/bin/open 'https://brew.sh/'
 fail '尚未安装 Homebrew。官方安装过程由你在本机完成。'
fi
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
/opt/homebrew/bin/brew install colima docker python@3.13
if [ ! -e /Library/Apple/usr/share/rosetta/rosetta ]; then
 echo 'VPN 核心需要 Apple Rosetta。接下来由 Apple 显示许可协议，请按系统提示处理。'
 /usr/sbin/softwareupdate --install-rosetta
fi
/opt/homebrew/bin/colima start netinfo-vpn --activate=false --arch aarch64 --vm-type vz --vz-rosetta --cpu 2 --memory 2 --disk 12 --mount none --network-address --network-mode shared --network-preferred-route=false
/opt/homebrew/bin/docker --context colima-netinfo-vpn load -i "$image"
/opt/homebrew/bin/docker --context colima-netinfo-vpn image inspect netinfo-vpn:1 >/dev/null
echo '运行环境就绪。请在 Netinfo VPN 中填写网关和账号，并向管理员核对服务器指纹。'
/usr/bin/open "$app" || true
read -r -p '按回车关闭安装窗口。' _
