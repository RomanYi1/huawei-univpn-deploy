#!/bin/bash
# univpn-ctl — T5 华为 UniVPN 控制脚本
# 用法: univpn-ctl {start|stop|restart|status|check|logs}
set -u

SERVICE=univpn
ENV_FILE=/etc/univpn/.env
STATUS_FILE=/run/univpn/status.json
LOG_FILE=/var/log/univpn/vpn.log
TUN_DEFAULT=cnem_vnic

c_ok="\033[32m"; c_bad="\033[31m"; c_warn="\033[33m"; c_dim="\033[2m"; c_0="\033[0m"

# netns 模式：接口和路由都在命名空间内，查询要进去
NS=vpn
if ip netns list 2>/dev/null | grep -qw "$NS"; then
    NSMODE=1
    NETEXEC="ip netns exec $NS"
else
    NSMODE=0
    NETEXEC=""
fi

# 读配置里的接口名和健康目标
TUN=$TUN_DEFAULT
HEALTH=""
if [ -r "$ENV_FILE" ]; then
    t=$(grep -E '^TUN_DEVICE=' "$ENV_FILE" 2>/dev/null | cut -d= -f2)
    [ -n "${t:-}" ] && TUN=$t
    h=$(grep -E '^HEALTH_TARGET=' "$ENV_FILE" 2>/dev/null | cut -d= -f2)
    [ -n "${h:-}" ] && HEALTH=$h
fi

svc_active() { systemctl is-active --quiet "$SERVICE" 2>/dev/null; }

iface_ip() {
    $NETEXEC ip -4 -o addr show "$TUN" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="inet") print $(i+1)}'
}

# 健康探测：支持 host:port（TCP）和纯地址（ping）
probe_health() {
    local t=${1:-}
    [ -z "$t" ] && return 0
    case "$t" in
        *:*)
            local h=${t%:*} p=${t##*:}
            timeout 5 bash -c "exec 3<>/dev/tcp/$h/$p" >/dev/null 2>&1
            ;;
        *)
            ping -c1 -W3 "$t" >/dev/null 2>&1
            ;;
    esac
}

do_status() {
    echo "───────────────────────────────────────────"
    echo " 华为 UniVPN 状态  ($(hostname -s) / qemu 模拟官方客户端)"
    echo "───────────────────────────────────────────"

    # 1. 服务状态
    if svc_active; then
        printf " 服务进程 : ${c_ok}运行中${c_0}  (pid %s)\n" "$(systemctl show -p MainPID --value $SERVICE 2>/dev/null)"
    else
        printf " 服务进程 : ${c_bad}未运行${c_0}\n"
    fi

    # 2. 驱动状态文件
    if [ -r "$STATUS_FILE" ]; then
        state=$(python3 -c "import json;print(json.load(open('$STATUS_FILE')).get('state',''))" 2>/dev/null)
        since=$(python3 -c "import json;print(json.load(open('$STATUS_FILE')).get('since',''))" 2>/dev/null)
        rc=$(python3 -c "import json;print(json.load(open('$STATUS_FILE')).get('reconnects',''))" 2>/dev/null)
        case "$state" in
            connected)    printf " 连接状态 : ${c_ok}已连接${c_0}\n" ;;
            reconnecting) printf " 连接状态 : ${c_warn}重连中${c_0}\n" ;;
            disconnected) printf " 连接状态 : ${c_warn}未连接（重试中）${c_0}\n" ;;
            stopped)      printf " 连接状态 : ${c_dim}已停止${c_0}\n" ;;
            error)        printf " 连接状态 : ${c_bad}异常${c_0}\n" ;;
            *)            printf " 连接状态 : ${c_warn}%s${c_0}\n" "${state:-未知}" ;;
        esac
        [ -n "${since:-}" ] && echo " 建立时间 : $since"
        [ -n "${rc:-}" ] && [ "$rc" != "0" ] && echo " 重连次数 : $rc"
    else
        printf " 连接状态 : ${c_dim}无状态文件${c_0}\n"
    fi

    # 3. 隧道接口
    IP=$(iface_ip)
    if [ -n "$IP" ]; then
        printf " 隧道接口 : ${c_ok}%s${c_0}  地址 %s\n" "$TUN" "$IP"
    elif $NETEXEC ip link show "$TUN" >/dev/null 2>&1; then
        printf " 隧道接口 : ${c_warn}%s 存在但无 IP${c_0}\n" "$TUN"
    else
        printf " 隧道接口 : ${c_bad}不存在${c_0}\n"
    fi

    # 4. 路由数量
    n=$($NETEXEC ip route 2>/dev/null | grep -c "dev $TUN")
    echo " 内网路由 : $n 条"

    # 5. 健康探测
    if [ -n "${HEALTH:-}" ]; then
        if probe_health "$HEALTH"; then
            printf " 连通测试 : ${c_ok}%s 可达${c_0}\n" "$HEALTH"
        else
            printf " 连通测试 : ${c_bad}%s 不可达${c_0}\n" "$HEALTH"
        fi
    fi
    if [ "$NSMODE" = "1" ]; then
        echo " 运行模式 : 网络命名空间 ($NS) — 宿主机路由不受影响"
    else
        echo " 运行模式 : 宿主机网络（默认路由可能被客户端改写）"
    fi
    echo "───────────────────────────────────────────"
}

case "${1:-status}" in
    start)
        systemctl start "$SERVICE"
        echo -n "启动中"
        for i in $(seq 1 60); do
            if [ -n "$(iface_ip)" ]; then break; fi
            printf "."
            sleep 1
        done
        echo
        do_status
        ;;
    stop)
        systemctl stop "$SERVICE"
        sleep 1
        # 兜底清理
        $NETEXEC ip link show "$TUN" >/dev/null 2>&1 && $NETEXEC ip link del "$TUN" 2>/dev/null
        if [ "$NSMODE" = "1" ]; then
            /opt/univpn/bin/netns-route.sh del 2>/dev/null || true
        fi
        pkill -f UniVPNCS 2>/dev/null
        pkill -f UniVPNPromoteService 2>/dev/null
        echo "已停止"
        ;;
    restart)
        systemctl restart "$SERVICE"
        echo -n "重启中"
        for i in $(seq 1 60); do
            if [ -n "$(iface_ip)" ]; then break; fi
            printf "."
            sleep 1
        done
        echo
        do_status
        ;;
    status)
        do_status
        ;;
    check)
        # 仅做布尔判断，供外部脚本调用；0=正常 1=异常
        if svc_active && [ -n "$(iface_ip)" ] && probe_health "$HEALTH"; then
            echo "OK"
            exit 0
        fi
        echo "FAIL"
        exit 1
        ;;
    logs)
        tail -n "${2:-40}" "$LOG_FILE" 2>/dev/null || echo "暂无日志"
        ;;
    *)
        echo "用法: $0 {start|stop|restart|status|check|logs [行数]}"
        exit 1
        ;;
esac
