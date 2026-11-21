#!/bin/bash
# 启动驱动 —— 用于「没有网络命名空间」的场景
#
#   * 容器内运行（macOS / Windows 的容器方案）
#   * Linux x86_64 原生部署（客户端直接装在系统里，不需要 qemu）
#
# 与 netns 模式的差别：不建 ns、不做 veth/NAT，
# 客户端就在当前（容器/宿主）网络栈里建 TUN。
# 容器场景下这是安全的——它改的是容器自己的路由表，碰不到宿主机。
#
# 相关环境变量：
#   UNIVPN_ROOTFS  客户端根目录。原生安装填 "/"，qemu 模式填 /opt/univpn-x86
#   UNIVPN_QEMU    qemu 可执行文件路径；置空表示原生执行
set -u

export UNIVPN_ROOTFS="${UNIVPN_ROOTFS:-/}"
export UNIVPN_QEMU="${UNIVPN_QEMU:-}"

exec /opt/univpn/bin/entry-inner.sh
