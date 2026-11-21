# Windows

三条路，按需求选一条。

| 路线 | 要装 Docker | 要 VM | 全局直通 | 适用 |
|---|---|---|---|---|
| **A. WSL2 + SOCKS5**（推荐） | ❌ | WSL2（系统自带） | ⚠️ 按应用走代理 | 大多数情况 |
| B. Docker + SOCKS5 | ✅ | — | ⚠️ 按应用走代理 | 已有 Docker |
| C. 官方客户端 + 路由守卫 | ❌ | ❌ | ✅ 但有断连风险 | 必须全局直通 |

---

## 路线 A（推荐）：WSL2 发行版 + SOCKS5

Windows 10 2004+ / Windows 11 自带 WSL2，**不需要 Docker**。
而且 x86_64 的 Windows 上 WSL2 就是 x86_64 Linux，客户端**原生运行**，
不需要 qemu、不需要 x86 rootfs，整个包 250~400 MB。

```powershell
cd windows
.\Install-WSL2.ps1
```

它会：

1. 检查 WSL2，缺失时执行 `wsl --install --no-distribution`（需要重启后重跑）
2. `wsl --import UniVPN` 导入发行版
3. 发行版内安装官方客户端 + 驱动 + SOCKS5，写入配置
4. 开 systemd，启动 `univpn` + `univpn-socks`
5. 验证隧道与代理连通性

之后：

```powershell
.\UniVPN.ps1 env | Invoke-Expression
curl.exe -k https://10.20.0.10/
```

管理：

```powershell
wsl -d UniVPN -u root -- systemctl status univpn
wsl -d UniVPN -u root -- univpn-ctl status
.\Install-WSL2.ps1 -Uninstall
```

### 准备发行版 rootfs

```powershell
# 在任意装了 WSL 的机器上
docker export (docker create --platform linux/amd64 debian:12) -o windows\pkg\univpn-distro.tar
# 或者
wsl --export <干净的 Debian 发行版> windows\pkg\univpn-distro.tar
```

> ⚠️ 参考实现，未在真机端到端验证。
> 已知风险：企业组策略可能禁用 WSL/虚拟化，脚本会检测并提示；
> Docker Desktop 的 `--device /dev/net/tun` 在个别版本上需要改用 `--privileged`。

---

## 路线 B：Docker + SOCKS5

已有 Docker Desktop（WSL2 后端）的话，这条路更快。

```powershell
cd windows

mkdir pkg
copy <你的下载路径>\univpn-linux-amd64-*.deb pkg\

.\UniVPN.ps1 build
.\UniVPN.ps1 start       # 第一次会生成配置模板，填好后重跑
notepad "$env:USERPROFILE\.config\univpn\.env"
.\UniVPN.ps1 start

.\UniVPN.ps1 status
.\UniVPN.ps1 env | Invoke-Expression
curl.exe -k https://10.20.0.10/
```

> ⚠️ 未实测。

---

## 路线 C：官方客户端 + 路由守卫

需要**全局直通**（某些桌面程序不认代理）时只能走这条：
用官方 Windows 客户端，路由表必然要动，风险也就回来了。

```powershell
# 以管理员身份运行

# 1. 官方客户端里开「分流模式」，只把内网网段指向隧道
# 2. 记录当前正确的默认路由
.\UniVPNGuard.ps1 -SaveBaseline

# 3. 注册计划任务：每 10 秒检查一次，发现被改写就恢复
.\UniVPNGuard.ps1 -InstallTask

# 看状态
.\UniVPNGuard.ps1 -Status

# 换网络后要重记基准
.\UniVPNGuard.ps1 -SaveBaseline

# 卸载
.\UniVPNGuard.ps1 -RemoveTask
```

守卫做了什么：

- 基准存在 `%ProgramData%\UniVPNGuard\baseline.json`
- 每次检查对比「当前默认路由」和「基准」，不一致就删掉指向 VPN 网卡的默认路由、按基准重建
- 日志在 `%ProgramData%\UniVPNGuard\guard.log`

### 为什么守卫不如隔离可靠

守卫是**事后补救**：从路由被改写，到下一次检查恢复，中间最多 10 秒窗口。
这 10 秒里如果 SSH 会话刚好在重传，会话就断了（新连接能恢复，老会话回不来）。

Linux 的 netns 是**事前隔离**：路由压根不会被改写，没有窗口。

---

## 想做成双击安装包？

见 [../docs/06-packaging.md](../docs/06-packaging.md)。Windows 侧推荐：
Inno Setup 打包 `Install-WSL2.ps1` + 发行版 rootfs，约 3~5 人日，
主要额外成本是 Authenticode 代码签名证书。
