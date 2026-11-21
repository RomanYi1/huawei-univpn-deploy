#!/bin/bash
# 网络守卫：确保宿主机默认路由始终正确，管理通道（SSH）永不中断
#
# 两件事：
#   1) 默认路由守护
#      正常情况下客户端跑在 netns 里，宿主机路由表根本不会被碰。
#      这是「万一」的第二道保险：只要有东西改写了宿主机默认路由
#      （客户端逃出命名空间、或别的程序误操作），立刻恢复。
#   2) 内网路由守护
#      隧道起来后，宿主机要靠一条指向 veth 的路由才能访问内网。
#      这条路由偶尔会被清掉，这里发现缺失就补回来。
#
# 基准信息第一次运行时从当前默认路由自动学习，存到
# /etc/univpn/netguard.base（格式: "<网关> <网卡>"），之后一直沿用。
set -u

LOG=/var/log/univpn/netguard.log
BASE_FILE=/etc/univpn/netguard.base
ENV_FILE=/etc/univpn/.env
NS=${NS:-vpn}
VETH_H=${VETH_H:-vpn0}
mkdir -p /var/log/univpn /etc/univpn

log() {
    echo "[$(date '+%F %T')] $*" >> "$LOG"
    if [ -f "$LOG" ] && [ "$(stat -c%s "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ]; then
        tail -500 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
}

current() {
    ip route show default 2>/dev/null | head -1 | \
        awk '{gw=""; dev=""; for(i=1;i<=NF;i++){if($i=="via")gw=$(i+1); if($i=="dev")dev=$(i+1)} print gw, dev}'
}

# ---------------------------------------------------------------- 1. 默认路由
GW=""; DEV=""
if [ -r "$BASE_FILE" ]; then
    read -r GW DEV < "$BASE_FILE" || true
fi
if [ -z "${GW:-}" ] || [ -z "${DEV:-}" ]; then
    read -r GW DEV <<< "$(current)"
    if [ -n "${GW:-}" ] && [ -n "${DEV:-}" ]; then
        printf '%s %s\n' "$GW" "$DEV" > "$BASE_FILE"
        log "已学习默认路由基准: via $GW dev $DEV"
    fi
fi

if [ -n "${GW:-}" ] && [ -n "${DEV:-}" ]; then
    CUR_GW=""; CUR_DEV=""
    read -r CUR_GW CUR_DEV <<< "$(current)"
    if [ "$CUR_GW" != "$GW" ] || [ "$CUR_DEV" != "$DEV" ]; then
        log "默认路由异常，当前: ${CUR_GW:-<无>} ${CUR_DEV:-<无>} → 恢复为 via $GW dev $DEV"
        # 摘掉指向隧道的默认路由
        while ip route show default 2>/dev/null | grep -q "dev cnem_vnic"; do
            ip route del default dev cnem_vnic 2>/dev/null || break
        done
        [ -n "$CUR_GW" ] && ip route del default via "$CUR_GW" 2>/dev/null || true
        ip route replace default via "$GW" dev "$DEV" metric 300 2>/dev/null \
            || ip route add default via "$GW" dev "$DEV" metric 300 2>/dev/null
        if ip route show default 2>/dev/null | grep -q "via $GW dev $DEV"; then
            log "默认路由已恢复"
        else
            log "默认路由恢复失败，请人工介入"
        fi
    fi
fi

# ---------------------------------------------------------------- 2. 内网路由
# 只有在隧道真的存在（ns 里 cnem_vnic 有 IP）时才需要
if ip netns list 2>/dev/null | grep -qw "$NS" \
   && ip netns exec "$NS" ip -4 -o addr show cnem_vnic 2>/dev/null | grep -q inet; then
    NS_ADDR=198.18.13.2
    EXTRA=""
    [ -r "$ENV_FILE" ] && EXTRA=$(grep -E '^EXTRA_ROUTES=' "$ENV_FILE" | cut -d= -f2-)
    for net in $(echo "$EXTRA" | tr ',' ' '); do
        [ -z "$net" ] && continue
        if ! ip route show "$net" 2>/dev/null | grep -q "via $NS_ADDR"; then
            ip route replace "$net" via "$NS_ADDR" dev "$VETH_H" 2>/dev/null
            if ip route show "$net" 2>/dev/null | grep -q "via $NS_ADDR"; then
                log "内网路由已补回: $net -> $NS_ADDR"
            else
                log "内网路由补回失败: $net"
            fi
        fi
    done
fi

exit 0
