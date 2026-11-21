#!/bin/bash
# bootstrap.sh — 准备 UniVPN 客户端的运行环境（/opt/univpn-x86）
#
# 做四件事：
#   1. 把官方 Linux 客户端展开到 /opt/univpn-x86
#   2. aarch64 上安装 qemu-x86_64-static（用户态模拟 x86_64）
#   3. 修正 ld-linux-x86-64.so.2 的绝对软链（容器导出 rootfs 的常见坑）
#   4. 校验客户端主程序
#
# 用法：
#   bootstrap.sh --pkg /path/univpn_arm64.deb
#   bootstrap.sh --pkg /path/univpn.run
#   bootstrap.sh --from-rootfs /path/rootfs.tar.gz
#   bootstrap.sh --from-rootfs /path/x86root        (已是目录)
#
# 可选：
#   --dest DIR     目标目录，默认 /opt/univpn-x86
#   --qemu PATH    手动指定 qemu-x86_64-static
#   --force        目标已存在时清空重建
set -euo pipefail

DEST=/opt/univpn-x86
PKG=""
ROOTFS=""
QEMU_SRC=""
FORCE=0

log()  { printf '\033[36m[bootstrap]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[bootstrap] 警告:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m[bootstrap] 错误:\033[0m %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --pkg)         PKG="$2"; shift 2 ;;
        --from-rootfs) ROOTFS="$2"; shift 2 ;;
        --dest)        DEST="$2"; shift 2 ;;
        --qemu)        QEMU_SRC="$2"; shift 2 ;;
        --force)       FORCE=1; shift ;;
        -h|--help)     sed -n '2,20p' "$0"; exit 0 ;;
        *) die "未知参数: $1" ;;
    esac
done

[ "$(id -u)" = "0" ] || die "请用 root 运行（sudo $0 ...）"
[ -n "$PKG" ] || [ -n "$ROOTFS" ] || die "必须指定 --pkg 或 --from-rootfs（-h 看用法）"

ARCH=$(uname -m)
log "主机架构: $ARCH"

# ---------------------------------------------------------------- 目标目录
if [ -e "$DEST" ]; then
    if [ "$FORCE" = "1" ]; then
        warn "清空已存在的 $DEST"
        rm -rf "$DEST"
    else
        die "$DEST 已存在。确认要覆盖请加 --force"
    fi
fi
mkdir -p "$DEST"

# ---------------------------------------------------------------- 展开客户端
extract_deb() {
    local deb=$1 tmp
    tmp=$(mktemp -d)
    if command -v dpkg-deb >/dev/null 2>&1; then
        dpkg-deb -x "$deb" "$tmp"
    else
        # 没有 dpkg-deb 时用 ar + tar 手工拆
        ( cd "$tmp" && ar x "$deb" )
        local data
        data=$(ls "$tmp"/data.tar.* 2>/dev/null | head -1)
        [ -n "$data" ] || die "无法从 .deb 中解出 data.tar.*"
        tar -xf "$data" -C "$tmp"
        rm -f "$data" "$tmp"/control.tar.* "$tmp"/debian-binary
    fi
    cp -a "$tmp/." "$DEST/"
    rm -rf "$tmp"
}

extract_run() {
    local run=$1 tmp
    tmp=$(mktemp -d)
    log "尝试以 makeself 方式解包（不执行安装脚本）"
    if ! sh "$run" --noexec --target "$tmp/x" >/dev/null 2>&1; then
        rm -rf "$tmp"
        die "$(basename "$run") 无法在 $ARCH 上解包。
请在一台 x86_64 机器上执行安装后打包 rootfs，再用 --from-rootfs 导入。
参考：docker create --platform linux/amd64 debian:12 > /tmp/cid
      docker export \$(cat /tmp/cid) -o rootfs.tar"
    fi
    # .run 里真正的安装内容通常在 usr/local/UniVPN 下
    if [ -d "$tmp/x/usr" ]; then
        cp -a "$tmp/x/." "$DEST/"
    else
        cp -a "$tmp/x" "$DEST/usr-local-univpn"
        warn "未找到 usr/ 目录，内容已放到 $DEST/usr-local-univpn，请自行调整"
    fi
    rm -rf "$tmp"
}

if [ -n "$PKG" ]; then
    [ -f "$PKG" ] || die "找不到文件: $PKG"
    case "$PKG" in
        *.deb)                  log "解包 .deb"; extract_deb "$PKG" ;;
        *.run)                  log "解包 .run"; extract_run "$PKG" ;;
        *.tar|*.tar.gz|*.tgz|*.tar.xz)
                                log "解包 tar"; tar -xf "$PKG" -C "$DEST" ;;
        *) die "不认识的包格式: $PKG（支持 .deb / .run / .tar.*）" ;;
    esac
else
    [ -e "$ROOTFS" ] || die "找不到 rootfs: $ROOTFS"
    if [ -d "$ROOTFS" ]; then
        log "复制目录 $ROOTFS → $DEST"
        cp -a "$ROOTFS/." "$DEST/"
    else
        log "解包 rootfs $ROOTFS → $DEST"
        tar -xf "$ROOTFS" -C "$DEST"
    fi
fi

# ---------------------------------------------------------------- qemu
install_qemu() {
    if [ -n "$QEMU_SRC" ]; then
        [ -x "$QEMU_SRC" ] || die "--qemu 指定的文件不可执行: $QEMU_SRC"
        install -m 755 "$QEMU_SRC" /usr/local/bin/qemu-x86_64-static
        log "已安装 $QEMU_SRC → /usr/local/bin/qemu-x86_64-static"
        return
    fi
    if command -v qemu-x86_64-static >/dev/null 2>&1; then
        log "已存在 qemu-x86_64-static: $(command -v qemu-x86_64-static)"
        # 保证 /usr/local/bin 下也能找到（驱动里写的是绝对路径）
        [ -x /usr/local/bin/qemu-x86_64-static ] || \
            ln -sf "$(command -v qemu-x86_64-static)" /usr/local/bin/qemu-x86_64-static
        return
    fi
    log "尝试通过包管理器安装 qemu-user-static"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -qq && apt-get install -y -qq qemu-user-static
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y qemu-user-static
    elif command -v yum >/dev/null 2>&1; then
        yum install -y qemu-user-static
    else
        die "没有可用的包管理器。请手工安装 qemu-x86_64-static 后用 --qemu 指定。"
    fi
    [ -x /usr/local/bin/qemu-x86_64-static ] || \
        ln -sf "$(command -v qemu-x86_64-static)" /usr/local/bin/qemu-x86_64-static
    log "qemu 安装完成"
}

if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
    install_qemu
elif [ "$ARCH" = "x86_64" ]; then
    log "x86_64 主机，不需要 qemu 模拟"
else
    warn "未验证的架构: $ARCH，客户端可能无法运行"
fi

# ---------------------------------------------------------------- 修正 ld-linux
fix_loader() {
    local f target
    for f in "$DEST"/lib64/ld-linux-x86-64.so.2 "$DEST"/lib/ld-linux-x86-64.so.2; do
        [ -L "$f" ] || continue
        target=$(readlink -f "$f" 2>/dev/null || true)
        if [ -n "$target" ] && [ -f "$target" ]; then
            log "修正 $(basename "$f") 的绝对软链"
            rm -f "$f"
            cp "$target" "$f"
        fi
    done
}
fix_loader

# ---------------------------------------------------------------- 校验
CLIENT="$DEST/usr/local/UniVPN/serviceclient/UniVPNCS"
PROMOTE="$DEST/usr/local/UniVPN/promote/UniVPNPromoteService"

if [ ! -f "$CLIENT" ]; then
    warn "没找到客户端主程序: $CLIENT"
    warn "请在 $DEST 下确认目录结构，必要时手工调整。"
    exit 1
fi
chmod +x "$CLIENT" 2>/dev/null || true
[ -f "$PROMOTE" ] && chmod +x "$PROMOTE" 2>/dev/null || true

log "客户端: $CLIENT"

# 试着跑一下 --version 或空跑，确认动态库齐全
if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
    if ! /usr/local/bin/qemu-x86_64-static -L "$DEST" "$CLIENT" --help >/dev/null 2>&1; then
        warn "客户端无法启动（可能是缺库或 qemu 配置问题），请检查："
        warn "  /usr/local/bin/qemu-x86_64-static -L $DEST $CLIENT"
    else
        log "启动自检通过"
    fi
fi

mkdir -p /opt/univpn/bin /etc/univpn /var/log/univpn /run/univpn
log "完成。下一步: ./install.sh"
