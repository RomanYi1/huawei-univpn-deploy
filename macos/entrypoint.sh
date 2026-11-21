#!/bin/bash
# 容器入口：起 SOCKS5 + 起 VPN 驱动
set -u

mkdir -p /run/univpn /var/log/univpn /opt/univpn-run

# 配置检查
if [ ! -r /etc/univpn/.env ]; then
    echo "[entrypoint] 缺少 /etc/univpn/.env" >&2
    echo "[entrypoint] 请用 -v <你的配置>:/etc/univpn/.env:ro 挂进来" >&2
    exit 1
fi

PORT="${SOCKS_PORT:-1080}"
echo "[entrypoint] 启动 SOCKS5 0.0.0.0:$PORT"
python3 /opt/univpn/bin/socks5.py --listen 0.0.0.0 --port "$PORT" &
SOCKS_PID=$!

# 代理挂了就没意义了，跟着退出让容器重启
( while kill -0 "$SOCKS_PID" 2>/dev/null; do sleep 5; done; echo "[entrypoint] socks5 退出"; ) &

exec /opt/univpn/bin/entry-host.sh
