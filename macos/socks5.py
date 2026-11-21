#!/usr/bin/env python3
"""极简 SOCKS5 服务（仅 CONNECT，无认证），零第三方依赖。

用途：容器内跑 UniVPN 客户端后，把内网出口以 SOCKS5 暴露给宿主机应用。
比装 danted/microsocks 省事，也避免引入额外组件。

用法:
    python3 socks5.py --listen 0.0.0.0 --port 1080
"""
import argparse
import select
import socket
import struct
import sys
import threading


def log(*a):
    print("[socks5]", *a, flush=True)


def pipe(a, b):
    """双向转发，直到任意一端关闭。"""
    try:
        while True:
            r, _, _ = select.select([a, b], [], [], 300)
            if not r:
                break
            for s in r:
                data = s.recv(65536)
                if not data:
                    return
                (b if s is a else a).sendall(data)
    except OSError:
        pass
    finally:
        for s in (a, b):
            try:
                s.close()
            except OSError:
                pass


def read_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise OSError("peer closed")
        buf += chunk
    return buf


def handle(conn, addr):
    try:
        conn.settimeout(30)
        # --- 握手 ---
        ver, nmethods = read_exact(conn, 2)
        if ver != 5:
            return
        read_exact(conn, nmethods)          # 忽略客户端支持的方法
        conn.sendall(b"\x05\x00")           # 选「无认证」

        # --- 请求 ---
        ver, cmd, rsv, atyp = read_exact(conn, 4)
        if ver != 5 or cmd != 1:
            conn.sendall(b"\x05\x07\x00\x01" + b"\x00" * 6)   # 不支持的命令
            return

        if atyp == 1:                        # IPv4
            host = socket.inet_ntoa(read_exact(conn, 4))
        elif atyp == 3:                      # 域名（SOCKS5 里传的是 ASCII/punycode）
            ln = read_exact(conn, 1)[0]
            host = read_exact(conn, ln).decode("ascii", "replace")
        elif atyp == 4:                      # IPv6
            host = socket.inet_ntop(socket.AF_INET6, read_exact(conn, 16))
        else:
            conn.sendall(b"\x05\x08\x00\x01" + b"\x00" * 6)
            return

        port = struct.unpack("!H", read_exact(conn, 2))[0]

        # --- 连接目标 ---
        try:
            remote = socket.create_connection((host, port), timeout=20)
        except OSError as e:
            log("连接失败 %s:%s (%s)" % (host, port, e))
            conn.sendall(b"\x05\x05\x00\x01" + b"\x00" * 6)
            return

        conn.sendall(b"\x05\x00\x00\x01" + b"\x00" * 6)
        conn.settimeout(None)
        remote.settimeout(None)
        pipe(conn, remote)
    except (OSError, IndexError):
        pass
    finally:
        try:
            conn.close()
        except OSError:
            pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--listen", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=1080)
    args = ap.parse_args()

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.listen, args.port))
    srv.listen(128)
    log("监听 %s:%d" % (args.listen, args.port))

    while True:
        try:
            conn, addr = srv.accept()
        except OSError:
            continue
        threading.Thread(target=handle, args=(conn, addr), daemon=True).start()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
