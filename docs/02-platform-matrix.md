# 跨平台能力矩阵与取舍

## 结论先说

| 平台 | 能否做到「装 VPN 不断远程」 | 能否「宿主机全局直通内网」 | 推荐场景 |
|---|---|---|---|
| Linux | ✅ 能，靠 netns | ✅ 能 | 无头服务器、跳板机、CI runner |
| macOS 命令行 | 容器或 Lima + SOCKS5 | 按应用使用代理 | 个人工作站、开发机 |
| macOS 图形版 | Colima + Docker CLI | 支持指定私有 IPv4 网段分流 | Apple 芯片 Mac |
| Windows | ✅ 能，靠容器/WSL2 + SOCKS5 | ⚠️ 只能按应用走代理 | 办公机、需要内网访问的桌面 |

一句话：**「不断远程」三平台都做到了；「全局直通」只有 Linux 有。**

## 为什么会有这个差异

「全局直通」需要把 VPN 的 TUN 网卡接到系统主路由上，而这正是会改默认路由的动作。
Linux 之所以能两者兼得，是因为它能把 TUN 网卡和客户端一起关进**网络命名空间**，
再用 veth 做一条受控的进出通道。

macOS 和 Windows 没有网络命名空间：

- macOS 的 `sandbox`/`network extension` 是给 App Store 应用和系统扩展用的，
  命令行程序拿不到等价的隔离能力
- Windows 的 network compartment 只在 AppContainer 里对 UWP 生效，
  普通 Win32 进程用不了

所以在桌面系统上，正确做法不是「想办法隔离系统级隧道」，而是**不做系统级隧道**，
改成「容器里的客户端 + 本地代理」。宿主机路由表一个字节都不动，风险归零。

## 各平台细节

### Linux x86_64

- 官方 x86_64 客户端直接跑，不需要 qemu
- netns + veth + SNAT，宿主机可 `curl` 内网
- 唯一注意：发行版防火墙（firewalld / ufw）要正确放行 ns 的转发与 NAT

### Linux aarch64

- 需要 `qemu-x86_64-static` + 一个 x86_64 rootfs（约 700MB）
- 需要在挂载命名空间里伪造 `/sys/devices/system/cpu/online`，否则大核数机器段错误
- 其余与 x86_64 相同

### macOS

已验证形态：

- 客户端跑在 Docker/Colima 容器里
- 容器在宿主上暴露 `127.0.0.1:10880` 的 SOCKS5
- 只有专用浏览器走这个代理，Safari / 普通 Chrome / 其他 App 仍然走原网络
- 不设置开机自动连接，不改宿主默认路由和 DNS

优点：绝对安全，出问题最多是代理不通。
限制：命令行工具要访问内网，得显式指定代理（`curl --socks5-hostname 127.0.0.1:10880 ...`）。

### Windows

设计同 macOS，两种承载方式：

1. **Docker Desktop**（推荐）：wsl2 后端，容器里跑 Linux 客户端，端口映射到 `127.0.0.1:10880`
2. **WSL2 手工**：在发行版里跑客户端，用 `socat` 把 SOCKS5 转出来

未实测。已知风险点：

- Docker Desktop 的 `host.docker.internal` 与端口映射在部分版本上行为不一致
- 企业安全软件可能拦截容器创建 TUN 网卡

## 如果你只有 Windows，但需要「全局直通」

那就必须让 Windows 自己的路由表走隧道，也就必然要动默认路由。
这种情况下建议：

- 用官方 Windows 客户端（有 GUI），开**分流模式**（只把内网网段指向隧道），
  不要用全局模式
- 用计划任务做路由守卫：定时检查 `route print 0.0.0.0`，发现默认路由被改就恢复

`windows/UniVPNGuard.ps1` 提供了这个守卫的参考实现。
但它只是**事后补救**（最多 10 秒窗口），不如 Linux 的事前隔离可靠。
