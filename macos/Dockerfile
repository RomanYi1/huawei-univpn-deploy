# syntax=docker/dockerfile:1
# macOS / Windows 的容器方案：在 linux/amd64 容器里跑官方客户端
#
# 构建前把官方客户端安装包放到同目录的 pkg/ 下：
#   pkg/univpn-linux-amd64-*.deb      或
#   pkg/univpn-linux-amd64-*.run
#
# 构建（在仓库根目录执行，构建上下文是根目录）：
#   mkdir -p macos/pkg && cp <官方安装包> macos/pkg/
#   docker build --platform linux/amd64 -f macos/Dockerfile -t huawei-univpn:local .

FROM --platform=linux/amd64 debian:12-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LC_ALL=C \
    TZ=Asia/Shanghai

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        iproute2 \
        iptables \
        procps \
        psmisc \
        python3 \
        libssl3 \
        libxml2 \
        zlib1g \
        curl \
    && rm -rf /var/lib/apt/lists/*

# ---- 安装官方客户端（由使用者自备，仓库不附带）----
COPY macos/pkg/ /tmp/pkg/
RUN set -eux; \
    pkg=$(ls /tmp/pkg/*.deb /tmp/pkg/*.run 2>/dev/null | head -1); \
    [ -n "$pkg" ] || { echo "pkg/ 下没有 .deb 或 .run 安装包"; exit 1; }; \
    case "$pkg" in \
        *.deb) dpkg -i "$pkg" || apt-get -y -f install ;; \
        *.run) chmod +x "$pkg"; "$pkg" --quiet ;; \
    esac; \
    rm -rf /tmp/pkg; \
    test -x /usr/local/UniVPN/serviceclient/UniVPNCS

# ---- 驱动与代理（复用 linux/ 下的同一份驱动）----
COPY linux/bin/univpn-driver.py /opt/univpn/bin/univpn-driver.py
COPY linux/bin/entry-inner.sh   /opt/univpn/bin/entry-inner.sh
COPY linux/bin/entry-host.sh    /opt/univpn/bin/entry-host.sh
COPY macos/socks5.py            /opt/univpn/bin/socks5.py
COPY macos/entrypoint.sh        /opt/univpn/bin/entrypoint.sh
RUN chmod +x /opt/univpn/bin/*.sh

# 原生执行（容器本身就是 amd64），不需要 qemu
ENV UNIVPN_ROOTFS=/ \
    UNIVPN_QEMU=

EXPOSE 1080

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s \
    CMD pgrep -f UniVPNCS >/dev/null || exit 1

ENTRYPOINT ["/opt/univpn/bin/entrypoint.sh"]
