# huawei-univpn-deploy

在**没有图形界面的服务器**上跑华为 UniVPN（SSL VPN），同时保证 **SSH 管理通道绝不中断**。

核心原则只有一条：

> **永远不去改宿主机的默认路由。**

一旦默认路由被 VPN 客户端改写，SSH 回程包就跑进隧道，远程立刻失联、只能等人到现场。
本项目把这条原则做成三套落地实现，按平台选一套即可。

---

## 开发交接与项目资料

- [开发交接与恢复指南](docs/09-development-handoff.md)：项目背景、当前架构、从 GitHub 恢复构建、运行目录、开发约束、已验证范围、待办与卸载边界。重启开发请先读此文。
- [图形版安装与构建说明](macos/gui/README.md)：核心 DMG 和离线依赖 ZIP 的使用方式。
- docs/01–05：架构、平台能力、Linux 部署与现场排障。
- docs/06–08：历史打包评估和客户端设计稿；未实现部分以交接指南和当前代码为准。

## 安装方式一览

| 平台 | 推荐方式 | 要装 Docker 吗 | 要 VM 吗 | 全局直通 | 状态 |
|---|---|---|---|---|---|
| **Linux** | `sudo ./deploy.sh` 一键部署 | ❌ 不需要 | ❌ 不需要 | ✅ 宿主机可直接访问内网 | ✅ 实测 |
| **macOS 图形版（Apple 芯片）** | Netinfo VPN 核心 DMG + 离线依赖 ZIP | 随依赖包提供 Colima + Docker CLI | ✅ 独立 VM | 支持私有 IPv4 网段分流 | 已验证打包，干净机器待验收 |
| macOS（Lima 脚本） | `./install-lima.sh`（Lima 虚拟机） | ❌ 不需要 | ✅ 自动管理 | ⚠️ SOCKS5 按应用走代理 | ⚠️ 参考实现 |
| macOS（轻量替代） | 官方客户端 + 路由守卫 | ❌ | ❌ | ✅ 但有断连风险 | 未实现 |
| **Windows** | `Install-WSL2.ps1`（WSL2 发行版） | ❌ 不需要 | ✅ 自动管理 | ⚠️ SOCKS5 按应用走代理 | ⚠️ 参考实现 |
| 任意平台（临时） | 容器 + SOCKS5 | ✅ 需要 | — | ⚠️ SOCKS5 | ✅ macOS 已验证 |

> 三条路都做到了「不会把远程连接弄断」；「宿主机全局直通」只有 Linux 有。
> 原因很简单：只有 Linux 有 network namespace，能把客户端和它的 TUN 网卡一起关起来。
> 详见 [docs/02-platform-matrix.md](docs/02-platform-matrix.md)。

**关于做成双击安装包**（`.pkg` / `Setup.exe`）：可行，成本和取舍都算过了。
结论是 Windows 约 4.5~5.5 人日、macOS 约 7.5~8.5 人日，主要成本在代码签名与镜像分发，
不在技术本身。两份可直接评审的实现方案（含包结构、构建流程、里程碑、验收标准）：

- 成本对比 → [docs/06-packaging.md](docs/06-packaging.md)
- macOS 客户端实现方案 → [docs/07-macos-client-design.md](docs/07-macos-client-design.md)
- Windows 客户端实现方案 → [docs/08-windows-client-design.md](docs/08-windows-client-design.md)

> Windows 版建议先做：客户端是 x86_64 原生，不需要模拟；体积 250~400 MB，
> 装完日常操作不需要管理员权限。

---

## Linux：一条命令搞定

```bash
git clone <this-repo> && cd huawei-univpn-deploy/linux
sudo ./deploy.sh
```

脚本会依次做完：

1. 检查环境（systemd / netns / TUN / 默认路由基线）
2. 准备 `/opt/univpn-x86`（aarch64 上自动装 qemu 并修 `ld-linux` 软链）
3. 安装脚本与 systemd 单元
4. 交互式问你要网关 / 端口 / 账号 / 密码 / 内网网段
5. 启动连接，等隧道建立（最多 120 秒）
6. 验证：宿主机默认路由**是否被改动**、内网路由是否就绪、门户是否可达
7. 打印状态与常用命令

全参数模式（适合脚本化、批量部署）：

```bash
sudo ./deploy.sh --yes \
     --gateway 203.0.113.10 --port 1445 \
     --user alice --password-stdin \
     --routes 10.20.0.0/24 --health 10.20.0.10:443 \
     --pkg /root/univpn-arm64.deb
```

| 参数 | 说明 |
|---|---|
| `--gateway` / `--port` | 网关地址与端口（常见 1443/1445/1446/1448） |
| `--user` / `--password` / `--password-stdin` | 账号密码；推荐 stdin，避免出现在 `ps` 里 |
| `--routes` | 网关没下发、但你要访问的网段 |
| `--health` | 健康探测目标，写 `host:port` 走 TCP（内网通常禁 ICMP） |
| `--pkg` / `--from-rootfs` | 官方客户端安装包；已装过可省略 |
| `--configure-only` | 只改配置，不重装 |
| `--no-start` | 只部署，不启动 |
| `--reinstall` | 强制重建客户端环境 |

配好之后日常就三条命令：

```bash
sudo univpn-ctl status     # 看状态 + 连通测试
sudo univpn-ctl check      # 只输出 OK / FAIL，退出码 0/1，适合监控
sudo univpn-ctl start|stop|restart
```

装完默认启用了三样东西：开机自启、每晚 00:00 重启、每 10 秒路由守卫。

分步执行（想自己控制每一步）见 [docs/03-linux-quickstart.md](docs/03-linux-quickstart.md)。

---

## macOS

Apple 芯片 Mac（macOS 26+）可从 [Netinfo VPN 1.5.0](https://github.com/RomanYi1/huawei-univpn-deploy/releases/tag/netinfo-v1.5.0) 下载核心 DMG 和离线依赖 ZIP。把应用拖入「应用程序」，首次打开时在「运行环境」中选择该 ZIP。之后升级兼容版本时只需替换核心应用。详见 [图形版安装说明](macos/gui/README.md)。安装包尚未公证。

### Lima 命令行参考方案


```bash
cd macos
mkdir -p pkg && cp ~/Downloads/univpn-*.deb pkg/
./install-lima.sh --pkg pkg/univpn-*.deb
```

会在 Lima 虚拟机里完成和 Linux 一样的部署，然后把 SOCKS5 转发到 `127.0.0.1:10880`。
宿主机路由表一个字节都不改。

```bash
export ALL_PROXY=socks5h://127.0.0.1:10880
curl -k https://10.20.0.10/
```

已有 Docker 环境的话，`univpn-macos.sh` 那条路更快。细节见 [macos/README.md](macos/README.md)。

---

## Windows

```powershell
cd windows
.\Install-WSL2.ps1
```

自动启用 WSL2、导入发行版、装客户端、起服务，暴露 `127.0.0.1:1080`。

```powershell
.\UniVPN.ps1 env | Invoke-Expression
curl.exe -k https://10.20.0.10/
```

如果需要**全局直通**，只能用官方 Windows 客户端（分流模式）+ `UniVPNGuard.ps1` 兜底。
细节见 [windows/README.md](windows/README.md)。

---

## 目录结构

```
huawei-univpn-deploy/
├── linux/
│   ├── deploy.sh           ★ 一键部署：准备 → 安装 → 配置 → 启动 → 验证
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
│   │   ├── entry-host.sh       容器 / 原生模式入口
│   │   └── entry-inner.sh      ns 内伪造 CPU 核数后启动驱动
│   └── systemd/            univpn / netguard / 每晚重启 三组单元
├── macos/
│   ├── install-lima.sh     ← 不用 Docker 的路径
│   ├── univpn-macos.sh     ← 用 Docker 的路径
│   └── Dockerfile / entrypoint.sh / socks5.py
├── windows/
│   ├── Install-WSL2.ps1    ← 不用 Docker 的路径
│   ├── UniVPN.ps1          ← 用 Docker 的路径
│   └── UniVPNGuard.ps1     ← 官方客户端场景的路由守卫
└── docs/
    ├── 01-architecture.md      架构与原理
    ├── 02-platform-matrix.md   跨平台能力与取舍
    ├── 03-linux-quickstart.md  Linux 分步部署
    ├── 04-troubleshooting.md   排障手册
    ├── 05-field-notes.md       五个真实现场踩坑
    ├── 06-packaging.md         安装包可行性评估
    ├── 07-macos-client-design.md    macOS 客户端实现方案（设计稿）
    └── 08-windows-client-design.md  Windows 客户端实现方案（设计稿）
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

每个坑都有完整的排查过程，见 [docs/05-field-notes.md](docs/05-field-notes.md)。

---

## 能力边界

- **不管账号开通**。账号、密码、可访问网段由公司 IT 下发，本项目只负责把客户端跑起来。
- **不绕过网关策略**。客户端仍然是官方客户端，握手、认证、加密全部走官方实现。
- **需要官方客户端**。Git 源码不包含官方二进制；macOS Release 的离线依赖包包含运行镜像。其他部署方式按各自说明准备客户端，并遵守第三方许可。
- **一台机器一个账号**。同一账号多机同时在线会被网关互相踢下线。
- **macOS / Windows 的命令行方案使用 SOCKS5**。macOS 图形版另外支持为指定内网网段配置宿主机分流。

## 许可

MIT，见 [LICENSE](LICENSE)。
