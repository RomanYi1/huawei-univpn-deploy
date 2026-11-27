#!/bin/bash
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
unset DOCKER_HOST DOCKER_CONTEXT
brew=/opt/homebrew/bin/brew
colima=/opt/homebrew/bin/colima
docker=/opt/homebrew/bin/docker
python=/opt/homebrew/opt/python@3.13/bin/python3.13
python_alt=/Library/Frameworks/Python.framework/Versions/3.13/bin/python3
context=colima-netinfo-vpn
has_rosetta() {
    [[ -e /Library/Apple/usr/share/rosetta/rosetta ]] ||
        /usr/sbin/pkgutil --pkg-info com.apple.pkg.RosettaUpdateAuto >/dev/null 2>&1
}
probe() {
    /usr/bin/perl -e 'alarm 8; exec @ARGV or die $!' "$@" >/dev/null 2>&1
}
flag() {
    local key=$1
    shift
    if "$@"; then printf '%s=ready\n' "$key"; else printf '%s=missing\n' "$key"; fi
}
has_python() { [[ -x "$python" || -x "$python_alt" ]]; }
vm_ready() { [[ -x "$docker" ]] && probe "$docker" --context "$context" info; }
image_ready() {
    [[ "$(/usr/bin/perl -e 'alarm 8; exec @ARGV or die $!' "$docker" --context "$context" \
        image inspect --format '{{.Os}}/{{.Architecture}}' netinfo-vpn:1 2>/dev/null)" == linux/amd64 ]]
}
case "${1:-}" in
status)
    flag brew test -x "$brew"
    flag colima test -x "$colima"
    flag docker test -x "$docker"
    flag python has_python
    flag rosetta has_rosetta
    if vm_ready; then
        echo vm=ready
        if image_ready; then
            echo image=ready
        else
            echo image=missing
        fi
    else
        echo vm=stopped
        echo image=unknown
    fi
    ;;
install)
    [[ -x "$brew" ]] || { echo '请先完成 Homebrew 安装。'; exit 1; }
    packages=()
    [[ -x "$colima" ]] || packages+=(colima)
    [[ -x "$docker" ]] || packages+=(docker)
    has_python || packages+=(python@3.13)
    if [[ ${packages[*]:-} ]]; then "$brew" install "${packages[@]}"; fi
    ;;
rosetta)
    has_rosetta || /usr/sbin/softwareupdate --install-rosetta --agree-to-license
    ;;
start)
    vm_ready || "$colima" start netinfo-vpn --activate=false --arch aarch64 --vm-type vz --vz-rosetta \
      --cpu 2 --memory 2 --disk 12 --mount none --network-address --network-mode shared --network-preferred-route=false
    ;;
import)
    [[ -f "${2:-}" ]] || { echo '找不到所选镜像。'; exit 1; }
    vm_ready || { echo '请先启动 Netinfo 虚拟机。'; exit 1; }
    "$docker" --context "$context" load -i "$2"
    image_ready ||
        { echo '需要标签为 netinfo-vpn:1 的 Linux amd64 镜像。'; exit 1; }
    ;;
*) exit 64 ;;
esac
