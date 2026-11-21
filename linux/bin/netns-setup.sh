#!/bin/bash
# 建立 VPN 网络命名空间及与宿主机之间的通路
#
# 结构：
#   宿主机 (bondX, 默认路由永远不动)
#      │ veth 对 198.18.13.1/30 ↔ 198.18.13.2/30
#      └── netns "vpn"：官方客户端 + cnem_vnic 全部在里面
#
# veth 网段选 198.18.13.0/30（RFC 2544 基准测试段）的原因：
#   公司 VPN 会下发 10.0.0.0/8、172.16.0.0/16 这类大段路由，
#   早期用 10.200.0.0/30 会被隧道路由覆盖，导致 ns -> 宿主机
#   的回程流量跑进隧道、转发链路直接断掉。此网段不会与任何
#   企业内网/公网段冲突。
#
# 客户端无论怎么改路由，都只影响 ns 内部，宿主机管理通道不受影响。
#
# 防火墙要点（踩过的坑）：
#   firewalld 的 NAT 是「按出口网卡」在 nat_POSTROUTING_ZONES 里分派的，
#   写在 zone 上的 masquerade 只会对「从该 zone 网卡出去」的包生效，
#   ns -> bondX 这种转发流量永远走不到，因此必须用 firewalld 的
#   direct 规则（落盘在 /etc/firewalld/direct.xml），reload / 重启都不会丢。
#   早期直接用 iptables 加规则被 firewalld reload 清空，是上一版失败的原因。
set -u

NS=${NS:-vpn}
VETH_H=${VETH_H:-vpn0}
VETH_N=${VETH_N:-vpn1}
HOST_ADDR=198.18.13.1
NS_ADDR=198.18.13.2
PREFIX=30
HOST_IP=$HOST_ADDR/$PREFIX
NS_IP=$NS_ADDR/$PREFIX
NET=198.18.13.0/$PREFIX
ZONE=${ZONE:-univpn}

log() { echo "[netns-setup] $*"; }

# 出口网卡（宿主机默认路由所在接口）
UPDEV=$(ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1)
[ -z "$UPDEV" ] && { log "找不到默认路由接口，退出"; exit 1; }
log "宿主机出口网卡: $UPDEV"

# ---------------------------------------------------------------- 1. 命名空间
if ! ip netns list 2>/dev/null | grep -qw "$NS"; then
    ip netns add "$NS"
    log "已创建命名空间 $NS"
else
    log "命名空间 $NS 已存在"
fi

# ---------------------------------------------------------------- 2. veth 对
if ! ip link show "$VETH_H" >/dev/null 2>&1; then
    ip link add "$VETH_H" type veth peer name "$VETH_N"
    log "已创建 veth 对 $VETH_H <-> $VETH_N"
fi
# 把 ns 侧塞进去（若还在宿主机）
if ip link show "$VETH_N" >/dev/null 2>&1; then
    ip link set "$VETH_N" netns "$NS"
fi

# ---------------------------------------------------------------- 3. 地址与状态
# 宿主机侧：清掉历史遗留地址（换过网段时），只保留当前网段
for a in $(ip -4 -o addr show dev "$VETH_H" 2>/dev/null | awk '{print $4}'); do
    [ "$a" = "$HOST_IP" ] || ip addr del "$a" dev "$VETH_H" 2>/dev/null || true
done
ip addr show "$VETH_H" 2>/dev/null | grep -q "$HOST_IP" || ip addr add "$HOST_IP" dev "$VETH_H"
ip link set "$VETH_H" up

ip netns exec "$NS" ip link set lo up
for a in $(ip netns exec "$NS" ip -4 -o addr show dev "$VETH_N" 2>/dev/null | awk '{print $4}'); do
    [ "$a" = "$NS_IP" ] || ip netns exec "$NS" ip addr del "$a" dev "$VETH_N" 2>/dev/null || true
done
ip netns exec "$NS" ip addr show "$VETH_N" 2>/dev/null | grep -q "$NS_IP" \
    || ip netns exec "$NS" ip addr add "$NS_IP" dev "$VETH_N"
ip netns exec "$NS" ip link set "$VETH_N" up

# ns 内到宿主机的那一段必须走 veth（不能被隧道路由抢走）
ip netns exec "$NS" ip route replace "$NET" dev "$VETH_N" src "$NS_ADDR" scope link
ip netns exec "$NS" ip route replace "$HOST_ADDR/32" dev "$VETH_N" scope link
ip netns exec "$NS" ip route replace default via "$HOST_ADDR" dev "$VETH_N"
log "veth 地址就绪: 宿主 $HOST_IP / ns $NS_IP"

# ---------------------------------------------------------------- 4. 转发开关
sysctl -qw net.ipv4.ip_forward=1
ip netns exec "$NS" sysctl -qw net.ipv4.ip_forward=1

# ---------------------------------------------------------------- 5. 防火墙
# 三个要素：
#   a) ns 侧流量能被转发出去（forward ACCEPT）
#   b) 出公网时做源地址转换（MASQUERADE），否则回程包找不到路
#   c) 规则必须持久化，不能被 firewalld reload 清掉
fw_direct_rules() {
    local rules=(
        "ipv4 nat POSTROUTING 0 -s $NET -o $UPDEV -j MASQUERADE"
        "ipv4 filter FORWARD 0 -i $VETH_H -o $UPDEV -j ACCEPT"
        "ipv4 filter FORWARD 0 -i $UPDEV -o $VETH_H -m state --state RELATED,ESTABLISHED -j ACCEPT"
    )
    local r added=0
    for r in "${rules[@]}"; do
        # 持久化（落 /etc/firewalld/direct.xml）
        # shellcheck disable=SC2086
        firewall-cmd --permanent --direct --query-rule $r >/dev/null 2>&1 \
            || { firewall-cmd --permanent --direct --add-rule $r >/dev/null 2>&1 && added=1; }
        # 运行时（立即生效）
        # shellcheck disable=SC2086
        firewall-cmd --direct --query-rule $r >/dev/null 2>&1 \
            || firewall-cmd --direct --add-rule $r >/dev/null 2>&1
    done
    return $added
}

fw_firewalld() {
    # zone：让 vpn0 有明确的归属（默认 target 为 DROP 的机器上也能转发）
    firewall-cmd --permanent --new-zone="$ZONE" >/dev/null 2>&1
    firewall-cmd --permanent --zone="$ZONE" --set-target=ACCEPT >/dev/null 2>&1
    firewall-cmd --permanent --zone="$ZONE" --add-interface="$VETH_H" >/dev/null 2>&1

    # 运行时 zone 可能还没加载（首次创建），补一次 reload
    if ! firewall-cmd --zone="$ZONE" --list-all >/dev/null 2>&1; then
        firewall-cmd --reload >/dev/null 2>&1
    fi
    firewall-cmd --zone="$ZONE" --add-interface="$VETH_H" >/dev/null 2>&1

    if fw_direct_rules; then
        log "已新增 direct 规则，执行一次 reload 使其生效"
        firewall-cmd --reload >/dev/null 2>&1
    fi
    log "firewalld 规则就绪（zone=$ZONE, 出口=$UPDEV, direct.xml 持久化）"
}

fw_iptables_fallback() {
    iptables -t nat -C POSTROUTING -s "$NET" -o "$UPDEV" -j MASQUERADE 2>/dev/null \
        || iptables -t nat -A POSTROUTING -s "$NET" -o "$UPDEV" -j MASQUERADE
    iptables -C FORWARD -i "$VETH_H" -o "$UPDEV" -j ACCEPT 2>/dev/null \
        || iptables -A FORWARD -i "$VETH_H" -o "$UPDEV" -j ACCEPT
    iptables -C FORWARD -i "$UPDEV" -o "$VETH_H" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null \
        || iptables -A FORWARD -i "$UPDEV" -o "$VETH_H" -m state --state RELATED,ESTABLISHED -j ACCEPT
    log "firewalld 未运行，已用 iptables 直接下发规则"
}

if systemctl is-active --quiet firewalld 2>/dev/null; then
    fw_firewalld
else
    fw_iptables_fallback
fi

# ---------------------------------------------------------------- 6. 自检
if ip netns exec "$NS" ping -c 1 -W 2 -q 223.5.5.5 >/dev/null 2>&1; then
    log "自检通过：命名空间可访问公网"
else
    log "警告：命名空间暂时访问不了公网，客户端可能连不上（检查 $UPDEV 的 NAT 规则）"
fi

log "完成"
