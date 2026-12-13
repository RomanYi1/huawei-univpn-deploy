#!/bin/bash
set -euo pipefail
resources="$(cd "$(dirname "$0")" && pwd)"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
. "$resources/dependencies.sh"
if [[ "${1:-}" == prepare ]]; then
    # Serialize across multiple app instances for this user.
    /bin/mkdir -p "$dependency_root"
    exec /usr/bin/perl -MFcntl=:flock -e '
        open my $lock, ">>", shift or die $!;
        flock $lock, LOCK_EX | LOCK_NB or die "Another setup is running\n";
        system @ARGV;
        exit($? == -1 ? 1 : $? & 127 ? 1 : $? >> 8);
    ' "$dependency_root/.setup.lock" /bin/bash "$0" prepare-locked "${2:-}"
fi
export PATH="$bundle/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset DOCKER_HOST DOCKER_CONTEXT
profile=netinfo-offline
context=colima-$profile
docker="$bundle/bin/docker"
colima="$bundle/bin/colima"
probe() {
    /usr/bin/perl -e 'alarm 8; exec @ARGV or die $!' "$@" >/dev/null 2>&1
}
vm_ready() { probe "$docker" --context "$context" info; }
image_ready() {
    probe "$docker" --context "$context" image inspect netinfo-vpn:1
}
case "$1" in
status)
    if runtime_present; then echo bundle=ready; else echo bundle=missing; fi
    if vm_ready; then
        echo vm=ready
        if image_ready; then echo image=ready; else echo image=missing; fi
    else
        echo vm=stopped
        echo image=unknown
    fi
    if [[ -f "$HOME/.colima/$profile/netinfo-offline-v1.ready" ]] && vm_ready && image_ready; then
        echo setup=ready
    else
        echo setup=missing
    fi
    ;;
prepare-locked)
    ensure_dependencies "${2:-}"
    echo '正在从安装包初始化 Netinfo VPN 虚拟机…'
    if ! vm_ready; then
        "$colima" start "$profile" --activate=false --arch aarch64 --vm-type vz \
            --vz-rosetta=false --binfmt=false --mount none --network-address \
            --network-mode shared --network-preferred-route=false --root-disk 8 --disk 4 \
            --disk-image "$bundle/base.img.gz" --force-disk-image
    fi
    marker="$HOME/.colima/$profile/netinfo-offline-v1.ready"
    if [[ ! -f "$marker" ]] || ! image_ready; then
        rm -f "$marker"
        echo '正在准备虚拟机内的 VPN 运行环境…'
        printf '%s\n' ':netinfo-x86_64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-x86_64:FP' |
            "$colima" -p "$profile" ssh -- sudo tee /etc/binfmt.d/netinfo-x86_64.conf >/dev/null
        "$colima" -p "$profile" ssh -- sudo systemctl restart systemd-binfmt
        "$docker" --context "$context" load -i "$bundle/netinfo-vpn-image.tar.gz"
        "$docker" --context "$context" run --pull never --rm --network none \
            --platform linux/amd64 --entrypoint /bin/sh netinfo-vpn:1 \
            -c 'test -x /entrypoint.single.sh && command -v microsocks >/dev/null'
        touch "$marker"
    fi
    echo '离线环境已就绪。'
    ;;
*) exit 64 ;;
esac
