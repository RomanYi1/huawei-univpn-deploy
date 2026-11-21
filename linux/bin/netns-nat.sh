#!/bin/bash
# 在命名空间内补 NAT / MSS，使宿主机能通过 ns 访问 VPN 内网
# 由驱动在隧道建立后调用；重复执行安全
set -u

NS=${NS:-vpn}
TUN=${TUN_DEVICE:-cnem_vnic}

# 隧道不存在就跳过
ip netns exec "$NS" ip link show "$TUN" >/dev/null 2>&1 || exit 0

ip netns exec "$NS" sysctl -qw net.ipv4.ip_forward=1

# 从 ns 出去、走隧道的流量做源地址转换，
# 这样内网看到的源就是隧道 IP，回程不会丢
ip netns exec "$NS" iptables -t nat -C POSTROUTING -o "$TUN" -j MASQUERADE 2>/dev/null \
    || ip netns exec "$NS" iptables -t nat -A POSTROUTING -o "$TUN" -j MASQUERADE

# 隧道 MTU 比 1500 小（实测 1300），做 MSS 钳制避免大包卡死
ip netns exec "$NS" iptables -t mangle -C FORWARD -o "$TUN" -p tcp --tcp-flags SYN,RST SYN \
    -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null \
    || ip netns exec "$NS" iptables -t mangle -A FORWARD -o "$TUN" -p tcp --tcp-flags SYN,RST SYN \
    -j TCPMSS --clamp-mss-to-pmtu

exit 0
