#!/bin/bash
# univpn-macos.sh — macOS 上以容器方式跑华为 UniVPN，并把内网出口暴露成 SOCKS5
#
# 宿主机路由表、DNS 全都不改。只有显式走代理的应用才能访问内网。
#
# 用法:
#   ./univpn-macos.sh build     构建镜像（需要先把官方安装包放到 macos/pkg/）
#   ./univpn-macos.sh start     启动并连接
#   ./univpn-macos.sh stop      断开并移除容器
#   ./univpn-macos.sh restart
#   ./univpn-macos.sh status    看状态 + 代理连通性
#   ./univpn-macos.sh env       打印可直接 eval 的代理环境变量
#   ./univpn-macos.sh logs      跟踪日志
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

IMAGE="${IMAGE:-huawei-univpn:local}"
NAME="${NAME:-huawei-univpn}"
CONF_DIR="${CONF_DIR:-$HOME/.config/univpn}"
ENV_FILE="$CONF_DIR/.env"
LOG_DIR="$CONF_DIR/logs"
HOST_PORT="${HOST_PORT:-10880}"
CONTAINER_PORT=1080

c_ok=$'\033[32m'; c_bad=$'\033[31m'; c_warn=$'\033[33m'; c_dim=$'\033[2m'; c_0=$'\033[0m'
say() { printf '%s\n' "$*"; }
die() { printf '%s错误:%s %s\n' "$c_bad" "$c_0" "$*" >&2; exit 1; }

need_docker() {
    command -v docker >/dev/null 2>&1 || die "未找到 docker。macOS 上请先装 Docker Desktop 或 Colima"
    docker info >/dev/null 2>&1 || die "docker 守护进程没起来（Docker Desktop 是否已启动？）"
}

ensure_conf() {
    mkdir -p "$CONF_DIR" "$LOG_DIR"
    if [ ! -f "$ENV_FILE" ]; then
        cp "$ROOT/linux/env.example" "$ENV_FILE"
        chmod 600 "$ENV_FILE"
        say "${c_warn}已生成配置模板:${c_0} $ENV_FILE"
        say "填好网关/账号/密码后重新执行 start"
        exit 1
    fi
}

# 从配置里取健康探测目标
health_target() {
    local t
    t=$(grep -E '^HEALTH_TARGET=' "$ENV_FILE" 2>/dev/null | cut -d= -f2-)
    printf '%s' "${t:-}"
}

cmd_build() {
    need_docker
    if ! ls "$HERE"/pkg/*.deb "$HERE"/pkg/*.run >/dev/null 2>&1; then
        die "请先把官方 Linux 客户端安装包放到 $HERE/pkg/
  支持 .deb / .run，例如 univpn-linux-amd64-*.deb"
    fi
    say "构建镜像 $IMAGE（linux/amd64）..."
    docker build --platform linux/amd64 -f "$HERE/Dockerfile" -t "$IMAGE" "$ROOT" || die "构建失败"
    say "${c_ok}构建完成${c_0}"
}

cmd_start() {
    need_docker
    ensure_conf
    docker image inspect "$IMAGE" >/dev/null 2>&1 || die "镜像 $IMAGE 不存在，先执行 ./univpn-macos.sh build"

    docker rm -f "$NAME" >/dev/null 2>&1 || true

    say "启动容器 $NAME ..."
    docker run -d --name "$NAME" \
        --platform linux/amd64 \
        --cap-add NET_ADMIN \
        --device=/dev/net/tun \
        --sysctl net.ipv4.ip_forward=1 \
        -e SOCKS_PORT="$CONTAINER_PORT" \
        -v "$ENV_FILE:/etc/univpn/.env:ro" \
        -v "$LOG_DIR:/var/log/univpn" \
        -p "127.0.0.1:$HOST_PORT:$CONTAINER_PORT" \
        --restart unless-stopped \
        "$IMAGE" >/dev/null || die "容器启动失败"

    printf '等待隧道建立'
    local i
    for i in $(seq 1 90); do
        if docker exec "$NAME" ip -4 -o addr show cnem_vnic 2>/dev/null | grep -q inet; then
            say ""; say "${c_ok}隧道已建立${c_0}"
            cmd_status
            return 0
        fi
        printf '.'
        sleep 1
    done
    say ""
    say "${c_bad}90 秒内没等到隧道${c_0}，看看日志："
    docker logs --tail 30 "$NAME" 2>&1
    return 1
}

cmd_stop() {
    need_docker
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    say "已停止并移除容器 $NAME"
}

cmd_status() {
    need_docker
    if ! docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
        say "${c_dim}容器未运行${c_0}"
        return 1
    fi

    local ip
    ip=$(docker exec "$NAME" ip -4 -o addr show cnem_vnic 2>/dev/null | awk '{print $4}')
    say "容器     : 运行中"
    say "隧道     : ${ip:-未建立}"
    say "代理     : socks5h://127.0.0.1:$HOST_PORT"

    local t code
    t=$(health_target)
    if [ -n "$t" ]; then
        # 把 host:port 转成 https 探测地址；纯 IP 就用 http 探端口
        case "$t" in
            *:*)
                local h=${t%%:*} p=${t##*:}
                code=$(curl -s -o /dev/null -w '%{http_code}' -k --max-time 12 \
                        --socks5-hostname "127.0.0.1:$HOST_PORT" "https://$h:$p/" 2>/dev/null)
                ;;
            *)
                code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 12 \
                        --socks5-hostname "127.0.0.1:$HOST_PORT" "http://$t/" 2>/dev/null)
                ;;
        esac
        if [ -n "$code" ] && [ "$code" != "000" ]; then
            say "连通测试 : ${c_ok}$t 可达 (HTTP $code)${c_0}"
        else
            say "连通测试 : ${c_bad}$t 不可达${c_0}"
        fi
    fi
    say "${c_dim}宿主机路由未改动，只有走代理的应用能访问内网${c_0}"
}

cmd_env() {
    cat <<EOF
export ALL_PROXY=socks5h://127.0.0.1:$HOST_PORT
export HTTPS_PROXY=socks5h://127.0.0.1:$HOST_PORT
export HTTP_PROXY=socks5h://127.0.0.1:$HOST_PORT
export NO_PROXY=localhost,127.0.0.1
EOF
}

cmd_logs() {
    need_docker
    docker logs -f --tail 50 "$NAME"
}

case "${1:-status}" in
    build)   cmd_build ;;
    start)   cmd_start ;;
    stop)    cmd_stop ;;
    restart) cmd_stop; cmd_start ;;
    status)  cmd_status ;;
    env)     cmd_env ;;
    logs)    cmd_logs ;;
    *) die "用法: $0 {build|start|stop|restart|status|env|logs}" ;;
esac
