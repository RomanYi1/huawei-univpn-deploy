#!/bin/bash
# install-lima.sh — 在 macOS 上用 Lima 虚拟机跑客户端（不依赖 Docker）
#
# 这是「安装包方案」的参考实现：安装器内部就是调这个脚本。
# 与 univpn-macos.sh（Docker 版）的区别：运行时换成 Lima，用户不需要装 Docker。
#
# 前置：
#   - macOS 12+
#   - Homebrew（脚本用它装 lima），或自行提供 limactl
#
# 用法：
#   ./install-lima.sh --pkg /path/to/univpn-arm64.deb
#   ./install-lima.sh --pkg /path/to/univpn-amd64.deb --arch x86_64
#
# ⚠️ 参考实现，未在真机端到端验证。生产使用前请按 docs/06-packaging.md
#    补齐签名、镜像分发与凭据存储。
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

VM_NAME="${VM_NAME:-univpn}"
CONF_DIR="${CONF_DIR:-$HOME/.config/univpn}"
ENV_FILE="$CONF_DIR/.env"
LOG_DIR="$CONF_DIR/logs"
HOST_PORT="${HOST_PORT:-10880}"
GUEST_ARCH="${GUEST_ARCH:-aarch64}"     # aarch64 = 原生；x86_64 = 需要 qemu 模拟
PKG=""

C_OK=$'\033[32m'; C_BAD=$'\033[31m'; C_WARN=$'\033[33m'; C_0=$'\033[0m'
say()  { printf '%s\n' "$*"; }
ok()   { printf '  %s✓%s %s\n' "$C_OK" "$C_0" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_WARN" "$C_0" "$*"; }
die()  { printf '%s✗ %s%s\n' "$C_BAD" "$*" "$C_0" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --pkg)  PKG="$2"; shift 2 ;;
        --arch) GUEST_ARCH="$2"; shift 2 ;;
        --name) VM_NAME="$2"; shift 2 ;;
        -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "未知参数: $1" ;;
    esac
done

[ "$(uname -s)" = "Darwin" ] || die "这个脚本只用于 macOS"

# ---------------------------------------------------------------- Lima
ensure_lima() {
    if command -v limactl >/dev/null 2>&1; then
        ok "limactl 已存在: $(command -v limactl)"
        return
    fi
    if command -v brew >/dev/null 2>&1; then
        say "安装 lima（brew）..."
        brew install lima || die "brew install lima 失败"
        return
    fi
    die "没有 limactl 也没有 brew。请先装 Homebrew，或从 https://lima-vm.io 下载 limactl"
}

# ---------------------------------------------------------------- 配置
ensure_conf() {
    mkdir -p "$CONF_DIR" "$LOG_DIR"
    if [ ! -f "$ENV_FILE" ]; then
        cp "$ROOT/linux/env.example" "$ENV_FILE"
        chmod 600 "$ENV_FILE"
        warn "已生成配置模板: $ENV_FILE"
        warn "填好网关/账号/密码，然后重新运行本脚本"
        exit 1
    fi
}

# ---------------------------------------------------------------- VM
vm_exists() { limactl list --format '{{.Name}}' 2>/dev/null | grep -qx "$VM_NAME"; }

create_vm() {
    if vm_exists; then
        ok "虚拟机 $VM_NAME 已存在"
        return
    fi

    local img_arch="arm64"
    [ "$GUEST_ARCH" = "x86_64" ] && img_arch="amd64"

    local yaml
    yaml=$(mktemp /tmp/lima-univpn-XXXXXX.yaml)
    cat > "$yaml" <<EOF
# Lima 配置：单 VM，端口转发 SOCKS5，挂载日志目录
vmType: qemu
arch: $GUEST_ARCH
cpus: 2
memory: 3GiB
disk: 20GiB
images:
  - location: "https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-$img_arch.qcow2"
    arch: "$GUEST_ARCH"
mounts:
  - location: "$LOG_DIR"
    mountPoint: "/var/log/univpn"
    writable: true
portForwards:
  - guestIP: "127.0.0.1"
    guestPort: 1080
    hostIP: "127.0.0.1"
    hostPort: $HOST_PORT
containerd:
  system: false
  user: false
EOF

    say "创建虚拟机 $VM_NAME（arch=$GUEST_ARCH）..."
    limactl start --name="$VM_NAME" --tty=false "$yaml" || die "虚拟机创建失败"
    rm -f "$yaml"
    ok "虚拟机已启动"
}

# ---------------------------------------------------------------- 客户端
provision_vm() {
    [ -n "$PKG" ] || die "需要 --pkg 指定官方客户端安装包"
    [ -f "$PKG" ] || die "找不到 $PKG"

    say "推送客户端与脚本到虚拟机..."
    limactl copy "$PKG" "$VM_NAME:/tmp/pkg.deb" || die "复制客户端失败"
    limactl copy "$ENV_FILE" "$VM_NAME:/tmp/univpn.env" || die "复制配置失败"

    local tmpd
    tmpd=$(mktemp -d)
    cp -R "$ROOT/linux" "$tmpd/linux"
    rm -rf "$tmpd/linux/pkg"
    limactl copy "$tmpd/linux" "$VM_NAME:/tmp/" || die "复制脚本失败"
    rm -rf "$tmpd"

    say "在虚拟机内部执行部署..."
    limactl shell "$VM_NAME" -- sudo bash -lc '
        set -e
        install -m 600 /tmp/univpn.env /etc/univpn/.env
        cd /tmp/linux
        chmod +x ./*.sh bin/*.sh
        ./bootstrap.sh --pkg /tmp/pkg.deb --force
        ./install.sh
        echo "--- 环境已就绪 ---"
        ls /opt/univpn/bin
    ' || die "虚拟机内部署失败"
    ok "客户端与脚本安装完成"
}

start_service() {
    say "启动 VPN 服务..."
    limactl shell "$VM_NAME" -- sudo systemctl enable univpn >/dev/null 2>&1 || true
    limactl shell "$VM_NAME" -- sudo systemctl restart univpn

    printf '  等待隧道建立'
    local i ip
    for i in $(seq 1 120); do
        ip=$(limactl shell "$VM_NAME" -- sudo ip netns exec vpn ip -4 -o addr show cnem_vnic 2>/dev/null | awk '{print $4}')
        if [ -n "$ip" ]; then
            printf '\n'
            ok "隧道已建立 $ip"
            return 0
        fi
        printf '.'
        sleep 1
    done
    printf '\n'
    warn "120 秒内没等到隧道，日志："
    limactl shell "$VM_NAME" -- sudo tail -20 /var/log/univpn/vpn.log 2>/dev/null
    return 1
}

verify_proxy() {
    local target code
    target=$(grep -E '^HEALTH_TARGET=' "$ENV_FILE" 2>/dev/null | cut -d= -f2-)
    [ -z "$target" ] && return 0
    case "$target" in
        *:*)
            code=$(curl -s -o /dev/null -w '%{http_code}' -k --max-time 15 \
                   --socks5-hostname "127.0.0.1:$HOST_PORT" "https://$target/" 2>/dev/null)
            if [ -n "$code" ] && [ "$code" != "000" ]; then
                ok "经代理访问 $target → HTTP $code"
            else
                warn "经代理访问 $target 失败（隧道内可能通，见 univpn-ctl status）"
            fi
            ;;
    esac
}

# ---------------------------------------------------------------- 主流程
say "==> 检查环境"
ensure_lima
ensure_conf

say "==> 准备虚拟机"
create_vm

say "==> 部署客户端"
provision_vm

say "==> 启动连接"
start_service

say "==> 验证"
verify_proxy

cat <<EOF

${C_OK}完成${C_0}。常用命令：

    ./install-lima.sh                         # 再次运行 = 重新部署（配置改动后用它）
    limactl stop $VM_NAME                     # 关虚拟机
    limactl start $VM_NAME                    # 开虚拟机
    limactl shell $VM_NAME -- sudo univpn-ctl status

代理地址： socks5h://127.0.0.1:$HOST_PORT
让当前终端走代理：
    export ALL_PROXY=socks5h://127.0.0.1:$HOST_PORT

EOF
