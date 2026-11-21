# Linux 部署

两条路：**一键部署**（推荐）或**分步执行**（想自己控每一步时用）。

## 0. 前提

- 一台能出公网的 Linux 服务器（x86_64 或 aarch64）
- 华为 UniVPN 的官方 Linux 客户端包（`.deb` / `.run` / 已解包的 rootfs）
- VPN 账号、密码、网关地址与端口（从公司 IT 或已有的 Mac/Windows 客户端里取）

> 仓库不包含任何官方二进制。请自备安装包，并遵守其许可。

---

## 一、一键部署

```bash
cd linux
sudo ./deploy.sh
```

### 它会做什么

```
1. 环境检查     systemd / ip netns / /dev/net/tun / 记录默认路由基线
2. 准备客户端   没有 /opt/univpn-x86 就调 bootstrap.sh（aarch64 自动装 qemu）
3. 安装服务     脚本 → /opt/univpn/bin，单元 → /etc/systemd/system
4. 问配置       网关 / 端口 / 账号 / 密码 / 内网网段 / 健康探测目标
5. 启动连接     systemctl restart univpn，最多等 120 秒
6. 验证         默认路由有没有变、内网路由在不在、门户通不通
7. 打印状态     以及后续常用命令
```

### 交互式示例

```
==> 环境检查
    主机    gpu-node-1
    系统    openEuler 22.03 (LTS-SP4)
    架构    aarch64
    当前默认路由  default via 10.0.0.1 dev eth0 proto static metric 300

==> 配置
    VPN 网关地址: 203.0.113.10
    VPN 端口 [1445]:
    账号: alice
    要访问的内网网段（逗号分隔，可留空）: 10.20.0.0/24
    健康探测目标 host:port（可留空）: 10.20.0.10:443
    密码（输入不回显）:

==> 启动连接
    等待隧道建立................
    ✓ 隧道已建立  172.30.2.147/24（用时 16s）

==> 验证
    ✓ 宿主机默认路由未被改动：default via 10.0.0.1 dev eth0
    ✓ 宿主机路由 10.20.0.0/24 → vpn0 已就绪
    ✓ 宿主机可访问 10.20.0.10:443
    ✓ univpn-ctl check → OK
```

### 全参数模式

适合写进 Ansible / Shell 脚本批量部署：

```bash
sudo ./deploy.sh --yes \
     --gateway 203.0.113.10 --port 1445 \
     --user alice --password-stdin \
     --routes 10.20.0.0/24 --health 10.20.0.10:443 \
     --pkg /root/univpn-arm64.deb <<< 'your-password'
```

| 参数 | 说明 |
|---|---|
| `--gateway` | 网关地址（必填） |
| `--port` | 端口，默认 1445 |
| `--user` | 账号（必填） |
| `--password` / `--password-stdin` | 密码。推荐 stdin，不会出现在 `ps` / shell history 里 |
| `--routes` | 网关没下发、但需要经隧道访问的网段 |
| `--health` | 健康探测目标，`host:port` 走 TCP |
| `--pkg` / `--from-rootfs` | 客户端安装包；`/opt/univpn-x86` 已存在时可省略 |
| `--yes` | 非交互，缺参数直接报错 |
| `--configure-only` | 只改配置并重启，不重装 |
| `--no-start` | 只部署不启动 |
| `--reinstall` | 强制重建客户端目录 |

### 重复执行

`deploy.sh` 是幂等的：

- `/opt/univpn-x86` 已存在 → 跳过准备
- `/etc/univpn/.env` 已存在 → 以现有值作为交互默认值
- 服务已装 → 覆盖脚本、重启服务

改完配置只需：

```bash
sudo ./deploy.sh --configure-only
```

---

## 二、分步执行

想自己控制每一步，或者排障时用：

```bash
# 1. 准备客户端运行环境
sudo ./bootstrap.sh --pkg /path/to/univpn_xxx_arm64.deb

# 2. 安装脚本与 systemd 单元
sudo ./install.sh

# 3. 填配置
sudo vi /etc/univpn/.env
sudo chmod 600 /etc/univpn/.env

# 4. 启动
sudo systemctl restart univpn

# 5. 看状态
univpn-ctl status
```

### bootstrap.sh 的几种来源

```bash
# 官方 .deb
sudo ./bootstrap.sh --pkg /path/univpn.deb

# 官方 .run（makeself 包）
sudo ./bootstrap.sh --pkg /path/univpn.run

# 从 docker export 的 rootfs
sudo ./bootstrap.sh --from-rootfs /path/rootfs.tar

# 从已解开的目录
sudo ./bootstrap.sh --from-rootfs /path/x86root
```

机器上没有 docker 时，在**任意一台 x86_64 机器**上准备 rootfs 再拷过来：

```bash
docker create --platform linux/amd64 debian:12 > /tmp/cid
docker export $(cat /tmp/cid) -o rootfs.tar
```

---

## 三、验证

```bash
univpn-ctl status
```

正常输出：

```
 服务进程 : 运行中  (pid 12345)
 连接状态 : 已连接
 建立时间 : 2026-11-21 16:58:46
 隧道接口 : cnem_vnic  地址 172.30.2.147/24
 内网路由 : 6 条
 连通测试 : 10.20.0.10:443 可达
 运行模式 : 网络命名空间 (vpn) — 宿主机路由不受影响
```

再手工确认两件最关键的事：

```bash
# 1) 宿主机默认路由还是原来那条（最关键）
ip route show default

# 2) 宿主机能直接访问内网
curl -k -o /dev/null -w '%{http_code}\n' https://10.20.0.10/
```

---

## 四、日常运维

```bash
univpn-ctl status          # 完整状态
univpn-ctl check           # 只输出 OK / FAIL（退出码 0/1，适合监控脚本）
univpn-ctl start|stop|restart
univpn-ctl logs 50
```

### 三个 systemd 单元

```bash
systemctl is-enabled univpn                  # 开机自启
systemctl is-enabled univpn-restart.timer    # 每晚 00:00 restart
systemctl is-enabled netguard.timer          # 每 10 秒路由守卫
```

不想要哪个就关掉：

```bash
sudo systemctl disable --now univpn-restart.timer
sudo systemctl disable --now netguard.timer
```

> netns 隔离本身已经足够安全，netguard 只是兜底。
> 但如果你会在同一台机器上手动跑别的 VPN 客户端，建议留着它。

---

## 五、卸载

```bash
sudo ./install.sh --uninstall
```

会停服务、删单元与脚本，**保留** `/etc/univpn/.env` 和 `/opt/univpn-x86`。
要彻底清理再手动删这两个目录。
