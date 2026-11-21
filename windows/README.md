# Windows

两条路，按你的需求选一条。

## 路线 A（推荐）：容器 + SOCKS5 —— 宿主机路由一个字节都不改

和 macOS 完全一样的思路：客户端跑在 `linux/amd64` 容器里（Docker Desktop，WSL2 后端），
容器内开 SOCKS5，映射到 `127.0.0.1:10880`。宿主机路由表、DNS 都不动。

```powershell
cd windows

# 1. 放官方 Linux 客户端安装包（自备）
mkdir pkg
copy <你的下载路径>\univpn-linux-amd64-*.deb pkg\

# 2. 构建（构建上下文是仓库根目录）
.\UniVPN.ps1 build

# 3. 启动；第一次会生成配置模板，填好后重跑
.\UniVPN.ps1 start
notepad "$env:USERPROFILE\.config\univpn\.env"
.\UniVPN.ps1 start

# 4. 状态
.\UniVPN.ps1 status

# 5. 让当前 PowerShell 会话走代理
.\UniVPN.ps1 env | Invoke-Expression
curl.exe -k https://172.16.6.75:38443/
```

前置条件：

- Windows 10 21H2+ / Windows 11，开启 WSL2
- Docker Desktop（WSL2 后端）
- 客户端安装包放到 `windows\pkg\`

> ⚠️ 本节未在真机端到端验证。已知风险：部分企业安全软件会拦截容器创建 TUN 网卡；
> Docker Desktop 的 `--device /dev/net/tun` 在个别版本上需要改用 `--privileged`。

## 路线 B：官方 Windows 客户端 + 路由守卫

如果你需要**全局直通**（某些桌面程序不认代理），那只能用官方 Windows 客户端，
也就必然要让 Windows 自己的路由表走隧道 —— 这就回到了「可能把自己踢下线」的风险。

这种情况下：

1. 用官方客户端，**开分流模式**（只把内网网段指向隧道），不要用全局模式
2. 装上路由守卫兜底：

```powershell
# 以管理员身份运行

# 记录当前正确的默认路由
.\UniVPNGuard.ps1 -SaveBaseline

# 注册计划任务：每 10 秒检查一次，发现被改写就恢复
.\UniVPNGuard.ps1 -InstallTask

# 看状态
.\UniVPNGuard.ps1 -Status

# 临时跑一次检查
.\UniVPNGuard.ps1

# 换网络后要重记基准
.\UniVPNGuard.ps1 -SaveBaseline
```

守卫做了什么：

- 基准存在 `%ProgramData%\UniVPNGuard\baseline.json`
- 每次检查对比「当前默认路由」和「基准」，不一致就删掉指向 VPN 网卡的默认路由、
  按基准重建
- 日志在 `%ProgramData%\UniVPNGuard\guard.log`

### 为什么守卫不如隔离可靠

守卫是**事后补救**：从路由被改写，到下一次检查恢复，中间最多有 10 秒的窗口。
如果这 10 秒里你的 SSH 会话刚好重传，会话就断了（新连接能恢复，老会话回不来）。

Linux 的 netns 是**事前隔离**：路由压根不会被改写，没有窗口。

## 卸载

```powershell
.\UniVPN.ps1 stop                                   # 路线 A
.\UniVPNGuard.ps1 -RemoveTask                       # 路线 B
```
