#!/usr/bin/env python3
"""
T5 华为 UniVPN 客户端驱动（aarch64 + qemu 模拟 amd64 官方客户端）

职责：
  1. 启动特权守护 UniVPNPromoteService
  2. 用 pty 驱动官方客户端 UniVPNCS 完成登录
  3. 连接建立后持续监控：接口消失 / 客户端退出 / 健康探测失败 → 自动重连
  4. 写状态文件供 univpn-ctl 查询
  5. 收到 SIGTERM 时优雅退出并清理接口

配置：/etc/univpn/.env
状态：/run/univpn/status.json
日志：/var/log/univpn/vpn.log
"""
import errno
import json
import os
import pty
import re
import select
import shutil
import signal
import socket
import subprocess
import sys
import time

# ---------- 常量 ----------
# 客户端根目录：
#   aarch64 上用 qemu 跑 x86_64 客户端 → /opt/univpn-x86（含完整 x86 rootfs）
#   x86_64  上客户端直接装在系统里  → 设为 "/"（或用 UNIVPN_ROOTFS 覆盖）
ROOTFS = os.environ.get("UNIVPN_ROOTFS", "/opt/univpn-x86")
UDIR = ROOTFS + "/usr/local/UniVPN" if ROOTFS != "/" else "/usr/local/UniVPN"
# 只有需要模拟时才用 qemu；置空表示原生执行
QEMU = os.environ.get("UNIVPN_QEMU", "/usr/local/bin/qemu-x86_64-static")
CLIENT = UDIR + "/serviceclient/UniVPNCS"
PROMOTE = UDIR + "/promote/UniVPNPromoteService"
RUN_DIR = "/opt/univpn-run"
STATE_DIR = "/run/univpn"
LOG_DIR = "/var/log/univpn"
STATUS_FILE = STATE_DIR + "/status.json"
LOG_FILE = LOG_DIR + "/vpn.log"
ENV_FILE = "/etc/univpn/.env"

CONN_NAME = "HUAWEIVPN"

stop_requested = False


def now():
    return time.strftime("%Y-%m-%d %H:%M:%S")


def log(msg):
    line = "[%s] %s" % (now(), msg)
    print(line, flush=True)
    try:
        # 简单日志轮转：超过 5MB 就截断
        if os.path.exists(LOG_FILE) and os.path.getsize(LOG_FILE) > 5 * 1024 * 1024:
            shutil.move(LOG_FILE, LOG_FILE + ".1")
    except Exception:
        pass
    try:
        with open(LOG_FILE, "a") as f:
            f.write(line + "\n")
    except Exception:
        pass


def write_status(state, **kw):
    data = {"state": state, "updated": now(), "interface": TUN}
    data.update(kw)
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        tmp = STATUS_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        os.replace(tmp, STATUS_FILE)
    except Exception as e:
        log("写状态失败: %s" % e)


def ensure_profile(cfg):
    """按当前配置渲染官方客户端所需的 profile.ini / sysconfig.ini"""
    base = os.path.join(RUN_DIR, "UniVPN")
    cdir = os.path.join(base, "config")
    os.makedirs(cdir, exist_ok=True)
    os.makedirs(os.path.join(base, "log"), exist_ok=True)

    gw = cfg.get("VPN_GATEWAY", "")
    port = cfg.get("VPN_PORT", "443")
    prof = os.path.join(cdir, CONN_NAME + ".ini")
    with open(prof, "w") as f:
        f.write("""[GLOBAL]
sign_certificate =
encryp_certificate =
iConnectionType = 1
Description =
GatewayAddress = %s
GatewayPort = %s
TunnelMode = 2
PreflinkEnable = 1
DefaultGateway = 0
iroutecoverEnable = 0
icertificateEnable = 0
igmalgorithmEnable = 0
PreflinkTotal = 0
""" % (gw, port))

    sysc = os.path.join(base, "sysconfig.ini")
    with open(sysc, "w") as f:
        f.write("""[GLOBAL]
ClientName = UniVPN
ClientVersion = 10781.13.0.0522
ClientCustomized = false
ClientLogLevel = 1

[ADVANCED]
ClientDetectLatestVersion = 0
ClientAutoBoot = 0
ClientLanguageID = 1033
ClientServerCheck = 1
ClientShowLogFlag = 0
ClientLastAccessSession =
ClientSwitchNetwork = 0
ClientTcpBufferSize = 0

[PROXY]
ProxyType = 0
ProxyAddr =
ProxyPort = 0
ProxyUser =
ProxyInfo =

[Session0]
ConnectType = 1
RemPwd = 0
AutoLogin = 0
LastLoginAddr =
ProfileName = %s.ini
ProfileUser =
ProfileInfo =
""" % CONN_NAME)
    log("客户端配置已渲染: %s:%s -> %s" % (gw, port, prof))


def load_env():
    cfg = {}
    try:
        with open(ENV_FILE) as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                cfg[k.strip()] = v.strip().strip('"').strip("'")
    except FileNotFoundError:
        log("配置文件不存在: %s" % ENV_FILE)
        sys.exit(1)
    return cfg


def iface_ip(name):
    """返回接口的 IPv4 地址，没有则 None"""
    try:
        out = subprocess.run(["ip", "-4", "-o", "addr", "show", name],
                             capture_output=True, text=True, timeout=5).stdout
        for line in out.splitlines():
            parts = line.split()
            if "inet" in parts:
                return parts[parts.index("inet") + 1]
    except Exception:
        pass
    return None


def iface_exists(name):
    return os.path.exists("/sys/class/net/" + name)


def cleanup_iface():
    if iface_exists(TUN):
        log("清理残留接口 %s" % TUN)
        subprocess.run(["ip", "link", "del", TUN],
                       capture_output=True, timeout=10)


def promote_running():
    r = subprocess.run(["pgrep", "-f", "UniVPNPromoteService"],
                       capture_output=True)
    return r.returncode == 0


def launch_argv(path):
    """构造启动命令：需要模拟时套 qemu，原生执行时直接跑。"""
    if QEMU and os.path.exists(QEMU):
        return [QEMU, "-L", ROOTFS, path]
    return [path]


def start_promote():
    if promote_running():
        return True
    log("启动 UniVPNPromoteService")
    env = dict(os.environ)
    env.update({"HOME": RUN_DIR, "USER": "root"})
    with open("/var/log/univpn/promote.log", "ab") as lf:
        subprocess.Popen(launch_argv(PROMOTE),
                         env=env, stdout=lf, stderr=lf,
                         start_new_session=True)
    for _ in range(10):
        time.sleep(0.5)
        if promote_running():
            return True
    log("UniVPNPromoteService 启动失败")
    return False


class Driver:
    def __init__(self):
        self.pid = None
        self.fd = None
        self.buf = ""

    # ---- 读取 ----
    def _read(self, timeout):
        r, _, _ = select.select([self.fd], [], [], timeout)
        if not r:
            return None
        try:
            d = os.read(self.fd, 8192)
        except OSError as e:
            if e.errno in (errno.EIO, errno.EBADF):
                return b""
            raise
        if not d:
            return b""
        self.buf += d.decode("utf-8", "replace")
        return d

    def expect(self, patterns, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            for p in patterns:
                if p in self.buf:
                    return p
            if self._read(0.3) == b"":
                return None
        return None

    def send(self, s):
        try:
            os.write(self.fd, s.encode())
        except OSError:
            pass

    # ---- 启动客户端并登录 ----
    def connect(self, cfg):
        global stop_requested
        username = cfg.get("VPN_USERNAME", "")
        password = cfg.get("VPN_PASSWORD", "")

        env = dict(os.environ)
        env.update({
            "HOME": RUN_DIR,
            "USER": "root",
            "TERM": "xterm",
            "LC_ALL": "C",
            "LD_LIBRARY_PATH": UDIR + "/serviceclient",
        })

        self.buf = ""
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(UDIR + "/serviceclient")
            try:
                argv = launch_argv(CLIENT)
                os.execve(argv[0], argv, env)
            except Exception:
                os._exit(127)

        log("客户端已启动 pid=%d，等待主菜单" % self.pid)
        if not self.expect(["Connection Name List"], 40):
            log("未出现主菜单，输出尾部: %r" % self.buf[-400:])
            return False

        # 等列表渲染完
        time.sleep(3)
        idx = "3"
        for line in self.buf.splitlines():
            clean = line.replace("\r", "").strip()
            if CONN_NAME in clean and ":" in clean:
                idx = clean.split(":")[0].strip()
                break
        log("选择连接 [%s] %s" % (idx, CONN_NAME))
        self.send(idx + "\r")

        if not self.expect(["1:Connect"], 25):
            log("未出现连接子菜单")
            return False
        time.sleep(0.5)
        self.send("1\r")

        if not self.expect(["login user name", "user name"], 45):
            log("未出现账号输入提示")
            return False
        time.sleep(0.5)
        self.send(username + "\r")
        log("已提交账号 %s" % username)

        if not self.expect(["login user password", "password"], 45):
            log("未出现密码输入提示")
            return False
        time.sleep(0.5)
        self.send(password + "\r")
        log("已提交密码，等待隧道建立")

        # 等待接口出现
        end = time.time() + 120
        while time.time() < end:
            if stop_requested:
                return False
            if iface_exists(TUN) and iface_ip(TUN):
                ip = iface_ip(TUN)
                log("隧道已建立 %s %s" % (TUN, ip))
                return True
            if self._read(0.5) == b"":
                log("客户端在建立隧道前退出，输出尾部: %r" % self.buf[-500:])
                return False
        log("等待隧道超时")
        return False

    # ---- 监控 ----
    def alive(self):
        if self.pid is None:
            return False
        try:
            os.kill(self.pid, 0)
        except OSError:
            return False
        return iface_exists(TUN) and iface_ip(TUN) is not None

    def drain(self):
        """读走客户端输出，防止 pty 缓冲塞满"""
        return self._read(0.2)

    def kill(self):
        if self.pid:
            try:
                os.kill(self.pid, signal.SIGTERM)
            except OSError:
                pass
            for _ in range(10):
                try:
                    os.kill(self.pid, 0)
                except OSError:
                    break
                time.sleep(0.3)
            try:
                os.kill(self.pid, signal.SIGKILL)
            except OSError:
                pass
        if self.fd is not None:
            try:
                os.close(self.fd)
            except OSError:
                pass
        self.pid = None
        self.fd = None


def capture_default_route():
    """记录一条不经隧道的默认路由，用于连接后恢复"""
    try:
        out = subprocess.run(["ip", "route", "show", "default"],
                             capture_output=True, text=True, timeout=5).stdout
        for line in out.splitlines():
            if line.strip() and TUN not in line:
                return line.strip()
    except Exception:
        pass
    return None


def ensure_default_route(orig):
    """如果默认路由被客户端抢走，恢复回来，保证管理通道不中断"""
    if not orig:
        return
    m = re.search(r"via (\S+) dev (\S+)", orig)
    if not m:
        return
    gw, dev = m.group(1), m.group(2)
    mm = re.search(r"metric (\d+)", orig)
    metric = mm.group(1) if mm else "100"

    try:
        cur = subprocess.run(["ip", "route", "show", "default"],
                             capture_output=True, text=True, timeout=5).stdout
    except Exception:
        return

    # 原默认路由还在（网关和网卡都对）→ 健康，直接返回
    healthy = any(("via " + gw) in l and ("dev " + dev) in l
                  for l in cur.splitlines())
    if healthy:
        return

    # 删掉指向隧道的默认路由
    for _ in range(5):
        try:
            lines = subprocess.run(["ip", "route", "show", "default"],
                                   capture_output=True, text=True,
                                   timeout=5).stdout.splitlines()
        except Exception:
            break
        tun_line = next((l for l in lines if TUN in l), None)
        if not tun_line:
            break
        subprocess.run(["ip", "route", "del"] + tun_line.split(),
                       capture_output=True)

    subprocess.run(["ip", "route", "replace", "default", "via", gw,
                    "dev", dev, "metric", metric], capture_output=True)
    log("默认路由被改写，已恢复 via %s dev %s metric %s" % (gw, dev, metric))


def apply_extra_routes(cfg):
    """给网关没下发、但需要访问的网段补路由（走隧道）"""
    raw = cfg.get("EXTRA_ROUTES", "").strip()
    if not raw:
        return
    gw = iface_ip(TUN)
    if not gw:
        log("接口无 IP，跳过补充路由")
        return
    gw = gw.split("/")[0]   # 去掉 /24 掩码，ip route 只接受纯地址
    for cidr in [x.strip() for x in raw.split(",") if x.strip()]:
        # 先删后加，避免重复报错
        subprocess.run(["ip", "route", "del", cidr], capture_output=True)
        r = subprocess.run(["ip", "route", "add", cidr, "via", gw, "dev", TUN],
                           capture_output=True, text=True)
        if r.returncode == 0:
            log("补充路由 %s via %s dev %s" % (cidr, gw, TUN))
        else:
            log("补充路由失败 %s: %s" % (cidr, r.stderr.strip()))


def health_ok(target):
    """探测隧道是否真能过流量。

    内网设备普遍禁 ICMP，所以：
      - target 带端口（host:port）→ TCP connect 探测，最可靠
      - target 只有地址 → ping
      - target 为空 → 直接算通过（只看接口存活）
    """
    if not target:
        return True
    target = target.strip()
    if ":" in target:
        host, _, port = target.rpartition(":")
        try:
            with socket.create_connection((host, int(port)), timeout=5):
                return True
        except Exception:
            return False
    r = subprocess.run(["ping", "-c", "1", "-W", "3", target],
                       capture_output=True)
    return r.returncode == 0


def extra_route_missing(cfg):
    """检查补充路由是否被客户端/系统清掉了（重连后偶发）"""
    raw = cfg.get("EXTRA_ROUTES", "")
    for cidr in [x.strip() for x in raw.split(",") if x.strip()]:
        r = subprocess.run(["ip", "route", "show", cidr], capture_output=True, text=True)
        if not r.stdout.strip():
            return True
    return False


def main():
    global TUN, stop_requested

    cfg = load_env()
    TUN = cfg.get("TUN_DEVICE", "cnem_vnic")
    health_target = cfg.get("HEALTH_TARGET", "")
    health_interval = int(cfg.get("HEALTH_INTERVAL", "60"))
    health_fail_max = int(cfg.get("HEALTH_FAIL_MAX", "3"))
    reconnect_min = int(cfg.get("RECONNECT_MIN", "5"))
    reconnect_max = int(cfg.get("RECONNECT_MAX", "300"))

    os.makedirs(LOG_DIR, exist_ok=True)
    os.makedirs(STATE_DIR, exist_ok=True)
    ensure_profile(cfg)
    orig_default = capture_default_route()
    if orig_default:
        log("记录默认路由: %s" % orig_default)

    def on_term(signum, frame):
        global stop_requested
        stop_requested = True

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)

    log("=" * 50)
    log("驱动启动  网关=%s:%s  账号=%s  接口=%s" % (
        cfg.get("VPN_GATEWAY"), cfg.get("VPN_PORT"),
        cfg.get("VPN_USERNAME"), TUN))

    backoff = reconnect_min
    reconnects = 0
    consecutive_fail = 0

    while not stop_requested:
        cleanup_iface()
        if not start_promote():
            write_status("error", message="特权守护启动失败")
            time.sleep(backoff)
            backoff = min(backoff * 2, reconnect_max)
            continue

        d = Driver()
        started = time.time()
        ok = d.connect(cfg)

        if not ok:
            d.kill()
            consecutive_fail += 1
            write_status("disconnected", message="连接失败",
                         attempts=consecutive_fail)
            log("连接失败，%d 秒后重试" % backoff)
            for _ in range(backoff):
                if stop_requested:
                    break
                time.sleep(1)
            backoff = min(backoff * 2, reconnect_max)
            continue

        # 连接成功：重置退避
        backoff = reconnect_min
        consecutive_fail = 0
        ip = iface_ip(TUN)
        ensure_default_route(orig_default)
        apply_extra_routes(cfg)

        # netns 模式：补 NAT/MSS，并把宿主机发往内网的路由引到本命名空间
        if os.environ.get("UNIVPN_NETNS"):
            r = subprocess.run(["/opt/univpn/bin/netns-nat.sh"], capture_output=True, text=True)
            if r.returncode != 0:
                log("netns-nat 执行异常: %s" % (r.stderr.strip()[:200]))
            r = subprocess.run(["/opt/univpn/bin/netns-route.sh", "add"],
                               capture_output=True, text=True)
            if r.returncode == 0:
                log("netns 模式：宿主机内网路由已就绪 %s"
                    % r.stdout.strip().replace("\n", " "))
            else:
                log("netns 模式：宿主机内网路由下发失败 %s"
                    % (r.stderr or r.stdout).strip().replace("\n", " ")[:200])
        write_status("connected", since=now(), ip=ip,
                     client_pid=d.pid, reconnects=reconnects)
        log("连接就绪，开始监控")

        last_health = time.time()
        last_guard = time.time()
        health_fails = 0
        while not stop_requested and d.alive():
            d.drain()
            if time.time() - last_guard >= 5:
                last_guard = time.time()
                ensure_default_route(orig_default)
                # 客户端重连后可能把自己的路由清掉，发现缺失就补回来
                if extra_route_missing(cfg):
                    log("补充路由丢失，重新下发")
                    apply_extra_routes(cfg)
            if health_target and time.time() - last_health >= health_interval:
                last_health = time.time()
                if health_ok(health_target):
                    if health_fails:
                        log("健康检查恢复 (%s)" % health_target)
                    health_fails = 0
                else:
                    health_fails += 1
                    log("健康检查失败 %d/%d (%s)" % (
                        health_fails, health_fail_max, health_target))
                    # 连续多次失败才判定异常，避免内网抖动/禁 ICMP 造成闪断
                    if health_fails >= health_fail_max:
                        log("连续 %d 次健康检查失败，判定隧道异常" % health_fails)
                        break
            time.sleep(1)

        d.kill()
        cleanup_iface()

        if stop_requested:
            break

        uptime = int(time.time() - started)
        reconnects += 1
        log("连接断开（存活 %d 秒），准备重连（第 %d 次）" % (uptime, reconnects))
        write_status("reconnecting", last_uptime=uptime,
                     reconnects=reconnects)
        time.sleep(3)

    # 退出清理
    Driver().kill() if False else None
    cleanup_iface()
    subprocess.run(["pkill", "-f", "UniVPNPromoteService"], capture_output=True)
    write_status("stopped")
    log("驱动已停止")


if __name__ == "__main__":
    main()
