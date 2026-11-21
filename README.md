# huawei-univpn-deploy

在**无图形界面的服务器**上跑华为 UniVPN（SSL VPN），同时保证 **SSH 管理通道绝不中断**。

核心原则只有一条：

> **永远不去改宿主机的默认路由。**

一旦默认路由被 VPN 客户端改写，SSH 回程包就会跑进隧道，远程立刻失联、只能等人到现场。
本项目把这条原则做成三套落地实现，按平台选一套即可。

---

## 平台能力矩阵

| 平台 | 实现方式 | 宿主机默认路由 | 系统级直通 | 需要 GUI | 验证状态 |
|---|---|---|---|---|---|
| Linux x86_64 | 原生客户端 + 网络命名空间（netns） | **不动**（客户端被关在 ns 里） | ✅ 宿主机可直接访问内网 | 否 | 架构同 aarch64，未单独实测 |
| Linux aarch64 | qemu 用户态模拟 + netns | **不动** | ✅ | 否 | ✅ **已实测**（openEuler 22.03，640 核） |
| macOS | 容器内跑客户端 + 本地 SOCKS5 代理 | **不动**（连隧道网卡都不建在宿主上） | ⚠️ 按应用走代理 | 否（有 CLI） | ✅ **已实测**（「华为 VPN.app」） |
| Windows | 同 macOS：容器/WSL2 + SOCKS5 | **不动** | ⚠️ 按应用走代理 | 否（PowerShell） | ⚠️ 设计可用，未实测 |

三种实现的取舍：

- **Linux** 有网络命名空间，可以把客户端连同 TUN 网卡一起关进去，再用 veth + SNAT
  接回宿主机 —— 结果是「宿主机自己就能 `curl` 到内网」，最接近装了个真 VPN。
- **macOS / Windows** 没有网络命名空间，所以换个思路：客户端跑在容器里，只在
  本地开一个 SOCKS5 端口，谁需要内网谁走代理。宿主机网络**一个字节都不改**，
  风险为零，代价是「全局直通」变成了「按应用走代理」。

---

## 快速开始

### Linux

```bash
git clone <this-repo> && cd huawei-univpn-deploy/linux

# 1. 准备运行环境（把官方客户端 + qemu 装到 /opt/univpn-x86）
sudo ./bootstrap.sh --pkg /path/to/univpn-package   # 或 --from-rootfs /path/to/rootfs.tar

# 2. 安装 systemd 服务
sudo ./install.sh

# 3. 填配置
sudo vi /etc/univpn/.env      # 网关 / 端口 / 账号 / 密码 / 要访问的网段
sudo systemctl restart univpn

# 4. 看状态
univpn-ctl status
```

详细步骤见 [docs/03-linux-quickstart.md](docs/03-linux-quickstart.md)。

### macOS

见 [macos/README.md](macos/README.md)。已验证的形态是一个封装好的 `.app`：
容器内跑客户端，本地起 SOCKS5，专用浏览器走代理，宿主网络不动。

### Windows

见 [windows/README.md](windows/README.md)。思路与 macOS 一致，用 Docker Desktop
或 WSL2 承载 Linux 客户端，本地映射 SOCKS5 端口。

---

## 目录结构

```
huawei-univpn-deploy/
├── linux/
│   ├── bootstrap.sh        准备 /opt/univpn-x86（qemu + x86_64 rootfs）
│   ├── install.sh          安装脚本与 systemd 单元
│   ├── env.example         配置模板
│   ├── bin/
│   │   ├── univpn-driver.py    pty 驱动官方客户端登录 + 监控 + 自动重连
│   │   ├── univpn-ctl.sh       start/stop/restart/status/check/logs
│   │   ├── netns-setup.sh      建 netns、veth、NAT（防火墙持久化）
│   │   ├── netns-nat.sh        隧道内 SNAT + MSS 钳制
│   │   ├── netns-route.sh      宿主机到内网的路由
│   │   ├── netguard.sh         默认路由 / 内网路由守卫
│   │   ├── entry-netns.sh      systemd 入口（netns 模式）
│   │   └── entry-inner.sh      ns 内伪造 CPU 核数后启动驱动
│   └── systemd/            univpn / netguard / 每晚重启 三组单元
├── macos/
├── windows/
└── docs/
```

---

## 它解决了什么

| 问题 | 现象 | 解决方式 |
|---|---|---|
| 客户端改写默认路由 | 一连 VPN，SSH 立刻断，只能现场恢复 | 关进 netns，宿主机路由表碰不到 |
| firewalld 下 NAT 不生效 | ns 里连不通网关 | 用 firewalld direct 规则（`direct.xml` 持久化） |
| veth 网段被隧道路由覆盖 | 连上了但宿主机访问不了内网 | veth 改用 RFC 2544 基准段 `198.18.13.0/30` |
| 健康检查误判 | 隧道周期性闪断 | TCP 探测 + 连续失败阈值 |
| 同账号多机互踢 | 两台机器轮流掉线 | 一个账号只给一台机器用 |

详细复盘见 [docs/05-field-notes.md](docs/05-field-notes.md)。

---

## 能力边界

- **不管账号开通**。账号、密码、可访问网段由公司 IT 下发，本项目只负责把客户端跑起来。
- **不绕过网关策略**。客户端仍然是官方客户端，握手、认证、加密全部走官方实现。
- **需要官方客户端**。仓库不包含任何华为/联软的二进制分发包，请自备并遵守其许可。
- **一台机器一个账号**。同一账号多机同时在线会被网关互相踢下线。

## 许可

MIT，见 [LICENSE](LICENSE)。
