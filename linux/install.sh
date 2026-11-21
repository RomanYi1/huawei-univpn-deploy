#!/bin/bash
# install.sh — 安装 univpn 脚本与 systemd 单元
#
# 用法：
#   ./install.sh              安装并启用（不开机自启的话加 --no-enable）
#   ./install.sh --no-enable  只安装，不 enable
#   ./install.sh --uninstall  卸载（保留 /etc/univpn/.env）
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DST=/opt/univpn/bin
UNIT_DST=/etc/systemd/system
ENV_FILE=/etc/univpn/.env
ENABLE=1
UNINSTALL=0

log()  { printf '\033[36m[install]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[install] 警告:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m[install] 错误:\033[0m %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --no-enable) ENABLE=0; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        -h|--help)   sed -n '2,8p' "$0"; exit 0 ;;
        *) die "未知参数: $1" ;;
    esac
done

[ "$(id -u)" = "0" ] || die "请用 root 运行"

# ---------------------------------------------------------------- 卸载
if [ "$UNINSTALL" = "1" ]; then
    log "停止并禁用服务"
    systemctl disable --now univpn 2>/dev/null || true
    systemctl disable --now netguard.timer 2>/dev/null || true
    systemctl disable --now univpn-restart.timer 2>/dev/null || true
    pkill -f UniVPNCS 2>/dev/null || true
    pkill -f UniVPNPromoteService 2>/dev/null || true
    for n in vpn0; do ip link del "$n" 2>/dev/null || true; done
    ip netns del vpn 2>/dev/null || true

    log "删除单元与脚本"
    rm -f "$UNIT_DST"/univpn.service \
          "$UNIT_DST"/netguard.service "$UNIT_DST"/netguard.timer \
          "$UNIT_DST"/univpn-restart.service "$UNIT_DST"/univpn-restart.timer
    rm -rf "$BIN_DST"
    systemctl daemon-reload
    log "卸载完成。配置保留在 $ENV_FILE，rootfs 保留在 /opt/univpn-x86"
    exit 0
fi

# ---------------------------------------------------------------- 预检
[ -d /opt/univpn-x86 ] || die "/opt/univpn-x86 不存在，请先运行 ./bootstrap.sh"

if [ "$(uname -m)" = "x86_64" ] && [ ! -d /opt/univpn-x86/usr/local/UniVPN ]; then
    warn "未在 /opt/univpn-x86 下找到 usr/local/UniVPN，客户端可能不可用"
fi

for f in univpn-driver.py univpn-ctl.sh netns-setup.sh netns-nat.sh netns-route.sh \
         netguard.sh entry-netns.sh entry-inner.sh; do
    [ -f "$SRC/bin/$f" ] || die "缺文件: bin/$f"
done

# ---------------------------------------------------------------- 安装脚本
log "安装脚本到 $BIN_DST"
mkdir -p "$BIN_DST" /etc/univpn /var/log/univpn /run/univpn

for f in "$SRC"/bin/*.sh "$SRC"/bin/*.py; do
    [ -f "$f" ] || continue
    install -m 755 "$f" "$BIN_DST/$(basename "$f")"
done

# ---------------------------------------------------------------- 配置
if [ ! -f "$ENV_FILE" ]; then
    install -m 600 "$SRC/env.example" "$ENV_FILE"
    log "已生成配置模板 $ENV_FILE（记得填账号密码）"
else
    log "配置已存在，保留不动: $ENV_FILE"
fi

# ---------------------------------------------------------------- systemd
log "安装 systemd 单元"
for u in univpn.service netguard.service netguard.timer \
         univpn-restart.service univpn-restart.timer; do
    install -m 644 "$SRC/systemd/$u" "$UNIT_DST/$u"
done
systemctl daemon-reload

if [ "$ENABLE" = "1" ]; then
    log "启用开机自启与定时器"
    systemctl enable univpn >/dev/null 2>&1 || warn "enable univpn 失败"
    systemctl enable --now netguard.timer >/dev/null 2>&1 || warn "启用 netguard.timer 失败"
    systemctl enable --now univpn-restart.timer >/dev/null 2>&1 || warn "启用 univpn-restart.timer 失败"
fi

# 首次运行时把当前默认路由记为守卫基准
"$BIN_DST/netguard.sh" >/dev/null 2>&1 || true
[ -f /etc/univpn/netguard.base ] && \
    log "路由守卫基准: $(cat /etc/univpn/netguard.base)"

cat <<EOF

────────────────────────────────────────────────
 安装完成
────────────────────────────────────────────────
 配置    $ENV_FILE
 脚本    $BIN_DST
 日志    /var/log/univpn/vpn.log

 下一步：
   1. vi $ENV_FILE        填入网关/账号/密码/内网网段
   2. systemctl start univpn
   3. univpn-ctl status

 如果 univpn-ctl 不在 PATH 里：
   ln -sf $BIN_DST/univpn-ctl.sh /usr/local/bin/univpn-ctl
────────────────────────────────────────────────
EOF

if ! command -v univpn-ctl >/dev/null 2>&1; then
    ln -sf "$BIN_DST/univpn-ctl.sh" /usr/local/bin/univpn-ctl 2>/dev/null || true
    log "已创建 /usr/local/bin/univpn-ctl"
fi
