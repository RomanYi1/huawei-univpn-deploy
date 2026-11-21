#!/bin/bash
# UniVPN 启动入口（网络命名空间模式）
#
# 为什么要 namespace：
#   官方客户端在部分账号/策略下会改写宿主机默认路由，
#   导致 SSH/管理通道中断（101 上已实际发生）。
#   放进独立 netns 后，它只能改自己命名空间里的路由，
#   宿主机路由表永远不动，SSH 安全。
set -u

NS=${NS:-vpn}
BASE=/opt/univpn/bin

"$BASE/netns-setup.sh" || exit 1

# 进入命名空间运行驱动；CPU 伪装也在里面做
exec ip netns exec "$NS" "$BASE/entry-inner.sh"
