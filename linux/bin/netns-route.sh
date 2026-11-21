#!/bin/bash
# 把宿主机发往指定内网网段的流量引到 ns 中
# 用法: netns-route.sh add|del [网段...]
#
# 注意：加完必须校验。曾出现过 ip route replace 返回 0 但路由没生效的瞬态
# 情况（veth 刚建好、系统还在处理），所以这里带重试。
set -u

NS=${NS:-vpn}
VETH_H=${VETH_H:-vpn0}
NS_ADDR=${NS_ADDR:-198.18.13.2}
ACTION=${1:-add}
shift || true

# 没指定就取配置里的 EXTRA_ROUTES
if [ $# -eq 0 ]; then
    CFG=/etc/univpn/.env
    EXTRA=""
    [ -r "$CFG" ] && EXTRA=$(grep -E '^EXTRA_ROUTES=' "$CFG" | cut -d= -f2-)
    set -- $(echo "$EXTRA" | tr ',' ' ')
fi

fail=0
for net in "$@"; do
    [ -z "$net" ] && continue

    if [ "$ACTION" = "del" ]; then
        ip route del "$net" via "$NS_ADDR" dev "$VETH_H" 2>/dev/null || true
        continue
    fi

    ok=0
    for try in 1 2 3 4 5; do
        if ip route show "$net" 2>/dev/null | grep -q "via $NS_ADDR"; then
            ok=1; break
        fi
        err=$(ip route replace "$net" via "$NS_ADDR" dev "$VETH_H" 2>&1)
        if ip route show "$net" 2>/dev/null | grep -q "via $NS_ADDR"; then
            ok=1; break
        fi
        [ -n "$err" ] && echo "[netns-route] 第 $try 次失败: $err" >&2
        sleep 1
    done

    if [ "$ok" = "1" ]; then
        echo "[netns-route] $net -> $NS_ADDR ($VETH_H)"
    else
        echo "[netns-route] 添加失败: $net（宿主机将无法访问该网段）" >&2
        fail=1
    fi
done

exit "$fail"
