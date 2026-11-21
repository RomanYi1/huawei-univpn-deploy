#!/bin/bash
# 启动驱动（Linux netns 模式的第二段）
#
# 做两件事：
#   1. 伪造 /sys/devices/system/cpu/online
#      官方客户端会读这个文件，核数很多的机器上（实测 640 核）
#      解析后越界段错误。用一个伪造的小核数文件覆盖它，
#      挂载只发生在私有挂载命名空间里，不影响宿主机。
#   2. 启动驱动
#
# 若环境不允许 unshare（部分容器），自动降级为直接启动。
set -u

FAKE_CPUS="${FAKE_CPUS:-0-63}"
STATE_DIR=/run/univpn
DRIVER=/opt/univpn/bin/univpn-driver.py
PY="${PYTHON:-/usr/bin/python3}"
[ -x "$PY" ] || PY=$(command -v python3)

mkdir -p "$STATE_DIR"
printf '%s\n' "$FAKE_CPUS" > "$STATE_DIR/cpu_online"

if unshare -m --propagation private true 2>/dev/null; then
    exec unshare -m --propagation private /bin/bash -c '
        mount --bind /run/univpn/cpu_online /sys/devices/system/cpu/online 2>/dev/null || true
        exec "$0" "$1"
    ' "$PY" "$DRIVER"
else
    echo "[entry-inner] unshare 不可用，跳过 CPU 伪装直接启动" >&2
    exec "$PY" "$DRIVER"
fi
