#!/bin/bash
# deploy.sh — 一键部署 + 一键连接
#
#   一条命令做完：准备客户端 → 装脚本与服务 → 写配置 → 启动 → 验证
#
# 用法：
#   交互式（推荐第一次用）：
#       sudo ./deploy.sh
#
#   全参数（适合脚本/批量）：
#       sudo ./deploy.sh --yes \
#            --gateway 203.0.113.10 --port 1445 \
#            --user alice --password-stdin \
#            --routes 10.20.0.0/24 --health 10.20.0.10:443 \
#            --pkg /root/univpn.deb
#
#   只改配置、不重装：
#       sudo ./deploy.sh --configure-only
#
#   配好之后单独连接/断开：
#       sudo univpn-ctl start | stop | status | check
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE=/etc/univpn/.env
TEMPLATE="$HERE/env.example"

GW=""; PORT=""; USERNAME=""; PASSWORD=""; ROUTES=""; HEALTH=""
PKG=""; FROM_ROOTFS=""; ASSUME_YES=0; DO_START=1; CONFIG_ONLY=0
PASSWORD_STDIN=0; FORCE_REINSTALL=0

C_OK=$'\033[32m'; C_BAD=$'\033[31m'; C_WARN=$'\033[33m'; C_DIM=$'\033[2m'; C_B=$'\033[1m'; C_0=$'\033[0m'

step()  { printf '\n%s==> %s%s\n' "$C_B" "$*" "$C_0"; }
info()  { printf '    %s\n' "$*"; }
ok()    { printf '    %s✓%s %s\n' "$C_OK" "$C_0" "$*"; }
warn()  { printf '    %s!%s %s\n' "$C_WARN" "$C_0" "$*"; }
die()   { printf '\n%s✗ %s%s\n' "$C_BAD" "$*" "$C_0" >&2; exit 1; }

usage() { sed -n '2,40p' "$0" | sed -n '/^set /q;p' | sed 's/^# \{0,1\}//'; exit 0; }

# ---------------------------------------------------------------- 参数
while [ $# -gt 0 ]; do
    case "$1" in
        --gateway)        GW="$2"; shift 2 ;;
        --port)           PORT="$2"; shift 2 ;;
        --user)           USERNAME="$2"; shift 2 ;;
        --password)       PASSWORD="$2"; shift 2 ;;
        --password-stdin) PASSWORD_STDIN=1; shift ;;
        --routes)         ROUTES="$2"; shift 2 ;;
        --health)         HEALTH="$2"; shift 2 ;;
        --pkg)            PKG="$2"; shift 2 ;;
        --from-rootfs)    FROM_ROOTFS="$2"; shift 2 ;;
        --yes|-y)         ASSUME_YES=1; shift ;;
        --no-start)       DO_START=0; shift ;;
        --configure-only) CONFIG_ONLY=1; shift ;;
        --reinstall)      FORCE_REINSTALL=1; shift ;;
        -h|--help)        usage ;;
        *) die "未知参数: $1（-h 看用法）" ;;
    esac
done

[ "$(id -u)" = "0" ] || die "请用 root 运行：sudo $0 ..."

# ---------------------------------------------------------------- 环境检查
step "环境检查"
info "主机    $(hostname -s)"
info "系统    $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}" || uname -s)"
info "架构    $(uname -m)"
info "内核    $(uname -r)"

[ -f /proc/1/comm ] || die "看起来不是 Linux"

# 有 systemd 才继续
command -v systemctl >/dev/null 2>&1 || die "缺少 systemd，本项目依赖 systemd 管理服务"
ok "systemd 可用"

# ip / ip netns
command -v ip >/dev/null 2>&1 || die "缺少 iproute2（ip 命令）"
ip netns list >/dev/null 2>&1 || die "当前内核不支持 network namespace（ip netns 不可用）"
ok "network namespace 可用"

# /dev/net/tun
if [ ! -e /dev/net/tun ]; then
    info "创建 /dev/net/tun"
    mkdir -p /dev/net
    mknod /dev/net/tun c 10 200 2>/dev/null || warn "/dev/net/tun 创建失败，TUN 可能不可用"
    chmod 600 /dev/net/tun 2>/dev/null || true
fi
[ -e /dev/net/tun ] && ok "TUN 设备就绪" || warn "TUN 设备缺失"

# 默认路由基线（部署前后对比，用来证明 SSH 安全）
BASELINE_ROUTE=$(ip route show default | head -1)
info "当前默认路由  ${BASELINE_ROUTE:-<无>}"

# ---------------------------------------------------------------- 准备客户端
step "准备客户端运行环境"
if [ -d /opt/univpn-x86 ] && [ "$FORCE_REINSTALL" = "0" ]; then
    ok "/opt/univpn-x86 已存在，跳过（要重建加 --reinstall）"
elif [ -z "$PKG" ] && [ -z "$FROM_ROOTFS" ]; then
    die "需要官方客户端安装包：加 --pkg <文件> 或 --from-rootfs <路径>"
else
    ARGS=()
    [ -n "$PKG" ] && ARGS+=(--pkg "$PKG")
    [ -n "$FROM_ROOTFS" ] && ARGS+=(--from-rootfs "$FROM_ROOTFS")
    [ "$FORCE_REINSTALL" = "1" ] && ARGS+=(--force)
    "$HERE/bootstrap.sh" "${ARGS[@]}" || die "客户端环境准备失败"
    ok "客户端就绪"
fi

# ---------------------------------------------------------------- 安装服务
if [ "$CONFIG_ONLY" = "0" ]; then
    step "安装脚本与 systemd 服务"
    "$HERE/install.sh" >/tmp/univpn_install.log 2>&1 || {
        cat /tmp/univpn_install.log
        die "安装失败"
    }
    ok "已安装到 /opt/univpn/bin"
    ok "已安装 systemd 单元"
else
    step "只更新配置（跳过安装）"
fi

# ---------------------------------------------------------------- 收集配置
step "配置"

# 已有配置作为默认值
existing() {
    [ -r "$ENV_FILE" ] || return 0
    grep -E "^$1=" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f2- || true
}
[ -z "$GW" ]       && GW=$(existing VPN_GATEWAY)
[ -z "$PORT" ]     && PORT=$(existing VPN_PORT)
[ -z "$USERNAME" ] && USERNAME=$(existing VPN_USERNAME)
[ -z "$ROUTES" ]   && ROUTES=$(existing EXTRA_ROUTES)
[ -z "$HEALTH" ]   && HEALTH=$(existing HEALTH_TARGET)
PORT=${PORT:-1445}

ask() {
    # ask <提示> <默认值> <变量名>
    local prompt=$1 default=$2 __varname=$3 value
    if [ "$ASSUME_YES" = "1" ]; then
        printf -v "$__varname" '%s' "$default"
        return
    fi
    if [ -n "$default" ]; then
        read -r -p "    $prompt [$default]: " value || true
        value=${value:-$default}
    else
        read -r -p "    $prompt: " value || true
    fi
    printf -v "$__varname" '%s' "$value"
}

ask "VPN 网关地址" "$GW" GW
ask "VPN 端口" "$PORT" PORT
ask "账号" "$USERNAME" USERNAME
ask "要访问的内网网段（逗号分隔，可留空）" "$ROUTES" ROUTES
ask "健康探测目标 host:port（可留空，留空只检查接口）" "$HEALTH" HEALTH

[ -n "$GW" ] || die "网关地址不能为空"
[ -n "$USERNAME" ] || die "账号不能为空"

# 密码：--password > --password-stdin > 交互输入
if [ "$PASSWORD_STDIN" = "1" ]; then
    IFS= read -r PASSWORD || true
elif [ -z "$PASSWORD" ]; then
    if [ ! -t 0 ]; then
        die "非交互环境请用 --password 或 --password-stdin"
    fi
    printf '    密码（输入不回显）: '
    read -r -s PASSWORD || true
    printf '\n'
fi
[ -n "$PASSWORD" ] || die "密码不能为空"

# 配置值里不能有换行（.env 是逐行解析的）
case "$PASSWORD" in *$'\n'*) die "密码不能包含换行" ;; esac

# ---------------------------------------------------------------- 写配置
write_env() {
    mkdir -p /etc/univpn
    if [ ! -f "$ENV_FILE" ]; then
        [ -f "$TEMPLATE" ] && cp "$TEMPLATE" "$ENV_FILE" || : > "$ENV_FILE"
    fi

    set_kv() {
        local key=$1 val=$2 tmp
        tmp=$(mktemp)
        if grep -qE "^$key=" "$ENV_FILE"; then
            # 值走环境变量传给 awk，避免密码里的反斜杠被 awk 当转义序列吃掉
            KVAL="$val" awk -v k="$key" '
                BEGIN { v = ENVIRON["KVAL"]; done = 0 }
                $0 ~ "^" k "=" && done == 0 { print k "=" v; done = 1; next }
                { print }
            ' "$ENV_FILE" > "$tmp"
        else
            cp "$ENV_FILE" "$tmp"
            printf '%s=%s\n' "$key" "$val" >> "$tmp"
        fi
        mv "$tmp" "$ENV_FILE"
    }

    set_kv VPN_GATEWAY "$GW"
    set_kv VPN_PORT "$PORT"
    set_kv VPN_USERNAME "$USERNAME"
    set_kv VPN_PASSWORD "$PASSWORD"
    set_kv EXTRA_ROUTES "$ROUTES"
    set_kv HEALTH_TARGET "$HEALTH"
    grep -qE '^HEALTH_FAIL_MAX=' "$ENV_FILE" || echo 'HEALTH_FAIL_MAX=3' >> "$ENV_FILE"
    grep -qE '^HEALTH_INTERVAL=' "$ENV_FILE"  || echo 'HEALTH_INTERVAL=60' >> "$ENV_FILE"
    grep -qE '^TUN_DEVICE=' "$ENV_FILE"       || echo 'TUN_DEVICE=cnem_vnic' >> "$ENV_FILE"
    chmod 600 "$ENV_FILE"
}
write_env
ok "配置已写入 $ENV_FILE（权限 600）"
[ -n "$ROUTES" ] && info "内网网段  $ROUTES"
[ -n "$HEALTH" ] && info "健康探测  $HEALTH"

# ---------------------------------------------------------------- 启动
if [ "$DO_START" = "0" ]; then
    step "已跳过启动"
    info "稍后手动启动： sudo univpn-ctl start"
    exit 0
fi

step "启动连接"
systemctl reset-failed univpn 2>/dev/null || true
systemctl restart univpn || warn "systemctl restart 返回非零，继续观察隧道"

printf '    等待隧道建立'
TUN_IP=""
for i in $(seq 1 120); do
    if TUN_IP=$(ip netns exec vpn ip -4 -o addr show cnem_vnic 2>/dev/null \
                | awk '{print $4}' | head -1) && [ -n "$TUN_IP" ]; then
        printf '\n'
        ok "隧道已建立  $TUN_IP（用时 ${i}s）"
        break
    fi
    printf '.'
    sleep 1
done

if [ -z "$TUN_IP" ]; then
    printf '\n'
    warn "120 秒内没等到隧道，最近的日志："
    tail -20 /var/log/univpn/vpn.log 2>/dev/null | sed 's/^/      /' || true
    printf '\n'
    info "排查建议："
    info "  1) 命名空间能否出公网： ip netns exec vpn ping -c2 223.5.5.5"
    info "  2) 网关端口是否可达：   ip netns exec vpn timeout 5 bash -c 'exec 3<>/dev/tcp/$GW/$PORT && echo OK'"
    info "  3) 是否别处登录了同账号（一个账号只能一台机器在线）"
    exit 1
fi

# ---------------------------------------------------------------- 验证
step "验证"

NEW_ROUTE=$(ip route show default | head -1)
if [ "$NEW_ROUTE" = "$BASELINE_ROUTE" ]; then
    ok "宿主机默认路由未被改动：$NEW_ROUTE"
else
    warn "宿主机默认路由变了！"
    info "部署前: ${BASELINE_ROUTE:-<无>}"
    info "部署后: ${NEW_ROUTE:-<无>}"
    info "已触发守卫恢复，如果 SSH 还在说明守卫起了作用"
fi

if [ -n "$ROUTES" ]; then
    for net in $(echo "$ROUTES" | tr ',' ' '); do
        [ -z "$net" ] && continue
        if ip route show "$net" 2>/dev/null | grep -q "dev vpn0"; then
            ok "宿主机路由 $net → vpn0 已就绪"
        else
            warn "宿主机路由 $net 缺失（守卫会在 10 秒内补回）"
        fi
    done
fi

if [ -n "$HEALTH" ]; then
    case "$HEALTH" in
        *:*)
            h=${HEALTH%%:*}; p=${HEALTH##*:}
            if timeout 8 bash -c "exec 3<>/dev/tcp/$h/$p" 2>/dev/null; then
                ok "宿主机可访问 $HEALTH"
            else
                warn "宿主机访问 $HEALTH 失败（隧道内可能通，见 univpn-ctl status）"
            fi
            ;;
    esac
fi

"$HERE/bin/univpn-ctl.sh" check >/dev/null 2>&1 && ok "univpn-ctl check → OK" || warn "univpn-ctl check → FAIL"

printf '\n'
"$HERE/bin/univpn-ctl.sh" status 2>/dev/null | sed 's/^/  /'

cat <<EOF

${C_OK}部署完成。${C_0}常用命令：

    sudo univpn-ctl status      # 看状态
    sudo univpn-ctl check       # 只输出 OK / FAIL（适合监控）
    sudo univpn-ctl start|stop|restart
    sudo journalctl -u univpn -f

开机自启：已启用（systemctl is-enabled univpn）
每晚重启：已启用（univpn-restart.timer，00:00）
路由守卫：已启用（netguard.timer，每 10 秒）

改动配置后： sudo vi $ENV_FILE && sudo systemctl restart univpn

EOF
