# Windows 客户端 · 实现方案（设计稿）

> **状态：设计稿，代码尚未实现。**
> 本文描述目标形态、技术选型、包结构、构建流程与验收标准，供排期与评审使用。
> 现有可用实现是本仓库的 `windows/Install-WSL2.ps1`（命令行，参考实现）。
>
> 姊妹篇：[07-macos-client-design.md](07-macos-client-design.md)。两篇结构一致，可对照排期。

---

## 1. 目标

给不装 Docker、不懂命令行的同事一个 **双击就能用** 的 Windows 客户端：

```
双击 UniVPN-Setup.exe → 安装（一次管理员授权）→ 托盘出现图标
→ 填一次账号 → 点「连接」→ 能用内网
```

硬性要求：

| # | 要求 | 说明 |
|---|---|---|
| R1 | 不要求用户安装 Docker / Python / 任何命令行工具 | 安装包自带完整运行时（WSL2 发行版） |
| R2 | 不改宿主机默认路由和 DNS | 最坏只是代理不通，网络不会坏 |
| R3 | 卸载干净 | 注销发行版、删端口代理、删计划任务，不留残留 |
| R4 | 密码不在磁盘上明文躺着 | DPAPI 加密 + 连接时经 stdin 传入，不在发行版内落盘 |
| R5 | 不被 SmartScreen 拦 | Authenticode 签名（EV 证书可免首次警告） |
| R6 | 装完之后日常操作不需要管理员 | 只有安装/升级要提权 |

非目标：不做全局 VPN。原因见第 3.4 节（**Windows 上这条路比 macOS 更死**）。

---

## 2. 为什么 Windows 是三个平台里最省力的

| 维度 | Windows (x64) | macOS (Apple Silicon) |
|---|---|---|
| 官方 Linux 客户端能否原样跑 | ✅ x86_64 原生 | ❌ 要 qemu 模拟 amd64，或赌 arm64 包 |
| 需要的运行时 | WSL2（系统自带组件） | Lima VM（要随包分发） |
| 安装包体积 | 250~400 MB | 1.0~1.3 GB 或首次下载 300 MB |
| 安装后磁盘占用 | ~1.5 GB（VHDX 动态增长） | ~3 GB |
| 首次连接耗时 | 10~20 秒 | 20~40 秒（模拟）/ 8~15 秒（arm64） |
| 日常操作要不要提权 | ❌ 不要（WSL 以用户身份跑） | ✅ 要（特权辅助进程） |
| 隔离机制 | WSL2 独立 Linux 网络栈 | VM 独立网络栈 |

**结论：Windows 版应该先做。** 用户基数最大、体积最小、逻辑最简单。
`docs/06-packaging.md` 第六节的路线排序也是这个结论。

---

## 3. 技术路线

### 3.1 路线 A：WSL2 + 自建发行版（推荐，也是唯一主线）

WSL2 是 Windows 10 2004+ / Windows 11 的标准组件，本质是 Hyper-V 上的轻量 Linux VM，
但对用户表现为一个命令行发行版。我们要做的是：**预置一个已经装好客户端的发行版，用安装器导进去。**

```
UniVPN-Setup.exe
 ├── 预检：Windows 版本 / 虚拟化 / 磁盘 / 组策略
 ├── 启用 WSL2（wsl --install --no-distribution，可能需要重启）
 ├── wsl --import UniVPN C:\ProgramData\UniVPN\distro univpn-distro.tar
 ├── 发行版内：/opt/univpn 那套脚本 + 官方客户端 + systemd 单元
 ├── 端口：127.0.0.1:10880 → 发行版内 1080（SOCKS5）
 └── 托盘程序 + 开机保活计划任务
```

- 体积：Debian 精简 rootfs（~120 MB 压缩）+ 官方客户端（~90 MB）+ 托盘程序（~60 MB 自包含）
  → 安装包 **250~400 MB**
- 工作量：**4.5~5 人日**（比 06 篇的粗估 3~5 略高，差异在保活与卸载这两块）
- 隔离：WSL2 内是独立 Linux 网络栈，**宿主路由表零改动**

### 3.2 路线 B：Hyper-V 虚拟机

- 需要 Windows 专业版/企业版（家庭版无 Hyper-V）
- 安装包要带完整 VM 镜像，且要用户手动配虚拟交换机
- **体验不如 WSL2，不推荐**，仅作为「WSL 被组策略禁用」时的降级方案

### 3.3 路线 C：官方 Windows 客户端 + 路由守卫（最轻的兜底）

```
UniVPN-Setup.exe（10 MB）
 ├── 官方 Windows 客户端（静默安装）
 ├── UniVPNGuard.ps1  → 计划任务每 10 秒比对默认路由
 └── 托盘：连接 / 断开 / 状态
```

- 工作量：**1 人日**
- 体积：10 MB
- **无隔离**：客户端会改系统路由，守卫只能事后补救，最坏有 10 秒窗口断网
- 适用：只需要「能上 VPN」、且用分流模式（只下发特定网段）的场景

**产品建议**：安装器里做三选一——默认 A；检测到 WSL2 被禁用时提示降级到 C；B 不实现。

### 3.4 ⚠️ 关于「WSL2 mirrored 模式能全局直通」——这个期望要修正

`docs/06-packaging.md` 4.1 节把它写成「实验性彩蛋」。设计阶段把它彻底说清楚：

- `networkingMode=mirrored`（Win11 22H2 + WSL 2.0+）的镜像方向是 **Windows 的接口 → Linux**，
  目的是让 WSL 里能用 `127.0.0.1` 访问宿主服务、支持 IPv6 和 VLAN。
- **它不会把 Linux 里新建的 tun 设备反向暴露给 Windows，更不会改 Windows 的路由表。**
- 所以「WSL 里连上 VPN，Windows 全局就能访问内网」**在当前 WSL 架构下不成立**。
- 要真全局，只有 Hyper-V 外接虚拟交换机（宿主路由指向 VM 网关）或装回官方客户端 ——
  前者脆弱（VM 重启换 MAC/IP 就断），后者回到路线 C 的无隔离困境。

**结论：Windows 版定位为 SOCKS5 按应用代理，不要在产品文案里承诺全局。**
这一条和 `docs/02-platform-matrix.md` 的结论一致：只有 Linux 服务器能做到系统级直通。

---

## 4. 用户流程

### 4.1 首次安装

```
1. 双击 UniVPN-Setup.exe（UAC 提权一次）
2. 安装器预检：
   - Windows 版本 ≥ 10 2004
   - CPU 虚拟化已开启（systeminfo / Get-ComputerInfo）
   - 磁盘剩余 ≥ 5 GB
   - 组策略是否禁用 WSL（注册表 VirtualizationBasedSecurity / WSL 策略项）
3. 若 WSL2 未启用：勾选「立即启用并重启」→ 重启后安装器自动续跑（RunOnce）
4. 导入发行版（1~3 分钟，显示进度条）
5. 写入配置：网关 / 端口 / 账号（密码暂不收集）
6. 完成 → 托盘图标出现 → 首次引导填密码 → 存 DPAPI
7. 点「连接」→ 状态绿 → 托盘菜单可「打开内网首页」
```

### 4.2 日常

| 操作 | 行为 |
|---|---|
| 点「连接」 | 确保发行版在跑 → 起 `univpn.service` → 起 SOCKS5 |
| 点「断开」 | 停服务；发行版保留（可配置：断开即 `wsl --terminate`，省内存） |
| 点「打开内网」 | 用 `--proxy-server=socks5://127.0.0.1:10880` 启一个 Edge 独立 profile |
| 看状态 | 隧道 IP、连接时长、代理端口、最近一次错误、重连次数 |
| 开机自启 | 默认开（VPN 类工具默认开机可用更符合预期） |
| 系统代理 | 默认**不改**；设置里提供「设为系统代理（PAC 仅内网网段）」开关 |

### 4.3 卸载

控制面板卸载 → Inno Setup 的 `[UninstRun]`：

```
停止并删除计划任务 UniVPN-KeepAlive
停止 uni-vpn / socks5 → wsl --terminate UniVPN → wsl --unregister UniVPN
删除 netsh portproxy 规则（若用过）
删除 C:\ProgramData\UniVPN（VHDX 在这里）
删除 %APPDATA%\UniVPN（DPAPI 凭据、日志）
删除托盘自启项
```

⚠️ `wsl --unregister` 会删掉整个 VHDX，卸载前给用户一次确认。

---

## 5. 架构

```
┌────────────────────────────────────────────────┐
│ UniVPN.exe  (.NET 8 WinForms 托盘, 自包含)      │
│  ├─ ConnectionController   状态机              │
│  ├─ WslController          wsl.exe 调用封装    │
│  ├─ ProxyController        端口探测/转发       │
│  ├─ CredentialStore        DPAPI 加解密        │
│  ├─ SettingsWindow         配置 / 诊断 / 日志  │
│  └─ TrayMenu               连接/断开/打开内网  │
└───────────────┬────────────────────────────────┘
                │ 直接调用 wsl.exe（无需提权）
┌───────────────▼────────────────────────────────┐
│ WSL2 发行版 "UniVPN" (Debian 12, systemd 开启)  │
│  ├─ /opt/univpn/bin/*        复用 linux/ 那套   │
│  ├─ univpn.service           官方客户端 + netns │
│  ├─ univpn-socks.service     socks5.py          │
│  └─ /root/.config/univpn/    非敏感配置         │
└───────────────┬────────────────────────────────┘
                │ localhostForwarding / portproxy
┌───────────────▼────────────────────────────────┐
│ 127.0.0.1:10880  → 浏览器 / 工具按应用走代理    │
└────────────────────────────────────────────────┘
```

要点：

- **日常零提权**：`wsl.exe` 以当前用户身份运行，托盘程序不需要管理员。
  这是 Windows 版相对 macOS 版（要有 root 辅助进程做端口转发）的最大简化。
- **托盘程序不碰网络**：所有 VPN/网络逻辑都在 Linux 里，宿主侧只有「启停 + 端口 + UI」。
  这样出问题时可预期：要么是 WSL 的问题，要么是 VPN 的问题，不会掺在一起。
- **复用 `linux/` 全部脚本**，靠环境变量区分（`UNIVPN_ROOTFS=/`、`UNIVPN_QEMU=` 为空），
  与 `linux/bin/entry-host.sh` 一致，零改动。

### 5.1 端口转发：两条路，按需切换

| 方式 | 条件 | 稳定性 |
|---|---|---|
| WSL 自动 localhost 转发 | 默认开启（`.wslconfig` 的 `localhostForwarding=true`） | 好；但休眠唤醒/网络切换后偶发失效 |
| `netsh interface portproxy` | 需要管理员；目标是发行版的 IP | IP 每次重启会变，需重设 |

**策略**：默认用自动转发；连接后自检 `Test-NetConnection 127.0.0.1 -Port 10880`，
失败则回退到 portproxy（此时才弹 UAC，或用安装时预置的常驻规则）。
在 Win11 22H2+ 可选 `mirrored` 模式，localhost 语义更稳，作为可选项开放。

### 5.2 保活：WSL 发行版会「自己关掉」

WSL2 在最后一个 `wsl.exe` 进程退出后约 8 秒会回收整个 VM（默认 `vmIdleTimeout`）。
VPN 是长时间在线的服务，必须挂一个保活进程：

```
计划任务 UniVPN-KeepAlive
  触发器：用户登录时 / 开机后 1 分钟
  执行：wsl.exe -d UniVPN -u root --exec /bin/sh -c "exec sleep infinity"
  设置：隐藏窗口，失败重试 3 次，间隔 1 分钟
```

⚠️ 两个坑要提前记下：

1. **以 SYSTEM 运行 wsl.exe 在部分 Windows 版本上会失败**（找不到用户会话）。
   稳妥做法是「以安装用户身份运行 + 勾选『不管用户是否登录都运行』」（会存一次该用户密码）。
   如果目标场景要求「无登录也常连」，那 Windows 版能力就到此为止，需回到服务器方案。
2. 保活进程挂了 → VM 被回收 → 托盘显示「已断开」，要能自动重启保活，不能只显示错误。

---

## 6. 包结构与构建流程

### 6.1 安装包构成

```
UniVPN-Setup.exe  (Inno Setup 6, 单文件)
├── payload\
│   ├── UniVPN.exe           托盘程序（.NET 8 self-contained, single-file）
│   ├── univpn-distro.tar    Debian 12 + 官方客户端 + /opt/univpn（约 250~350 MB）
│   └── tools\
│       ├── portproxy.ps1    端口转发兜底
│       └── diag.ps1         一键收集诊断信息
├── install.ps1              主安装逻辑（本仓库 Install-WSL2.ps1 的改造版）
└── uninstall.ps1            卸载逻辑
```

`univpn-distro.tar` 的构建（在 Linux CI 或本机 WSL 里做）：

```bash
# 1. 造 rootfs：从官方镜像导出，不手工 debootstrap，保证可复现
docker create --name u univpn-base:bookworm
docker export u | tar -xf - -C ./rootfs
# 2. 塞入 systemd + wsl.conf + 官方客户端 + /opt/univpn
install -m0644 etc/wsl.conf ./rootfs/etc/wsl.conf       # systemd=true
tar -xf univpn_*.deb -C ./rootfs --strip-components=0    # 或 chroot 里 dpkg -i
cp -a ../linux/bin ./rootfs/opt/univpn/bin
# 3. 打包（必须保留属主与设备号，否则 WSL 导入后 sudo/systemd 会坏）
tar -C ./rootfs -c --numeric-owner -f univpn-distro.tar .
```

### 6.2 构建流程

```powershell
# 一次性准备：Inno Setup 6、.NET 8 SDK、signtool.exe（Windows SDK）
cd clients\windows
.\build.ps1
#  1. dotnet publish -c Release -r win-x64 --self-contained /p:PublishSingleFile=true
#  2. 组装 payload（下载/校验 univpn-distro.tar 的 SHA256）
#  3. iscc setup.iss                        → dist\UniVPN-Setup.exe
#  4. signtool sign /fd sha256 /tr <RFC3161> UniVPN-Setup.exe 与内部的 UniVPN.exe
```

产物：

| 文件 | 用途 |
|---|---|
| `UniVPN-Setup.exe` | 唯一分发物（已签名） |
| `univpn-distro.tar` | 单独发布（体积大，便于增量更新） |

### 6.3 体积优化：全内置 vs 首次下载

| 策略 | 安装包 | 首次安装耗时 | 适用 |
|---|---|---|---|
| 全内置 | 250~400 MB | 1~3 分钟 | 内网分发、U 盘拷贝、**推荐** |
| 最小安装包 + 首次下载 | 60 MB | 依赖网速，3~10 分钟 | 外部下载站 |

**推荐全内置**：VPN 工具的用户往往正处在「连不上网/上不了内网」的窘境，
首次下载依赖公网是个脆弱假设。下载走 06 篇第 5 节的原则（SHA256 校验 + 国内镜像）。

---

## 7. 签名

| 项 | 要求 |
|---|---|
| 证书 | Authenticode 代码签名证书。**OV 约 300 美元/年**（前几千次下载仍会 SmartScreen 警告）；**EV 约 500+ 美元/年**，需硬件 token，**立即获得 SmartScreen 信誉** |
| 算法 | SHA-256 + RFC3161 时间戳（`signtool /fd sha256 /tr http://timestamp.digicert.com /td sha256`） |
| 签名对象 | `UniVPN-Setup.exe`、内部的 `UniVPN.exe`、`install.ps1`（可选） |
| 触发条件 | 无签名 → 「Windows 已保护你的电脑」蓝屏提示，普通用户基本会放弃 |

**建议**：如果只给公司内部几十个人用，OV 证书 + 内网分发就够了（内网下载不带 Mark-of-the-Web，
不会触发 SmartScreen）。如果要放到官网对外，直接上 EV 省掉攒信誉的几个月。

---

## 8. 凭据存储

Windows 上有两个选择，选 **DPAPI（CurrentUser）+ 连接时注入**：

```
%APPDATA%\UniVPN\credentials.dat
  └─ ProtectedData.Protect(UTF8("账号\n密码"), entropy, CurrentUser)
```

连接时：

```
密码只存在于内存 → 通过 wsl.exe 的 stdin 传入 → deploy.sh --password-stdin
                                                  → 驱动进程环境变量 → 用完即弃
```

这样做的好处：**密码不落在 VHDX 里**（VHDX 是普通文件，任何能读该文件的人都能 grep 明文）。
代价：

- `linux/bin/univpn-ctl.sh start` 目前只从 `.env` 读密码，**需要新增 `--password-stdin`**
  （约 0.5 人日，`deploy.sh` 已有同款实现可抄）。
- 断开后 `.env` 里的密码字段要清空，避免托盘重启后读到旧值。

如果嫌麻烦的降级方案：Credential Manager（`cmdkey /generic:UniVPN /user:... /pass:...`），
但它同样会被同用户的任意进程读出来，安全性并不比 DPAPI 高，且管理更繁琐。

---

## 9. 里程碑

| 阶段 | 内容 | 产出 | 人日 |
|---|---|---|---|
| M0 | 手工验证：WSL2 + 官方客户端 + netns + SOCKS5 全链路 | 结论报告（能连上内网首页） | 0.5 |
| M1 | `univpn-distro.tar` 可复现构建 + `wsl --import` 一键脚本 | 一条命令装出可用发行版 | 1 |
| M2 | 托盘程序骨架：配置界面、DPAPI、状态显示、启停 | 能用图形界面连上 | 1.5 |
| M3 | 端口转发自检 + 保活计划任务 + 断线重连 | 休眠唤醒后能自愈 | 1 |
| M4 | Inno Setup 打包 + 预检 + 卸载 + 签名 | 双击可装，双击可卸 | 1 |
| M5 | 诊断包（日志/路由/版本一键导出） | 可交付 | 0.5 |

合计 **4.5~5.5 人日**（不含证书采购与 Windows 版本兼容性回归）。

### 9.1 建议先做 M0 的原因

M0 只有半天，但能一次性否掉三个主要风险：WSL2 在企业镜像上是否可用、
官方 Linux 客户端在 WSL 的 netns 里能否起隧道、socks5.py 的 localhost 转发是否稳。
**这三个里任何一个不通，后面的 4 人日就是空转。**

---

## 10. 验收标准

- [ ] 在**全新 Windows 11**（未装 Docker / Python / WSL 发行版）上双击能装完
- [ ] 在 **Windows 10 2004** 上同样通过（这是最低支持版本）
- [ ] 安装全过程只提权一次（UAC 弹一次）
- [ ] 装完后 `Get-NetRoute -DestinationPrefix 0.0.0.0/0` 与安装前一致
- [ ] 连接后 `127.0.0.1:10880` 可用：`curl -x socks5h://127.0.0.1:10880 <内网地址>` 返回 200
- [ ] 代理只监听 127.0.0.1（`Get-NetTCPConnection -LocalPort 10880` 的 LocalAddress 唯一）
- [ ] 合盖休眠 30 分钟 → 唤醒 → 60 秒内代理自动恢复
- [ ] 拔网线/切 WiFi → 恢复后 60 秒内自动重连成功
- [ ] 卸载后：`wsl -l -v` 里没有 UniVPN、`C:\ProgramData\UniVPN` 消失、计划任务消失
- [ ] `Get-AuthenticodeSignature UniVPN-Setup.exe` 为 `Valid`
- [ ] 安装日志完整（`C:\ProgramData\UniVPN\install.log`），失败时能定位到具体步骤

---

## 11. 风险

| 风险 | 影响 | 对策 |
|---|---|---|
| 企业组策略禁用 WSL / 关闭虚拟化 | 装不上 | 预检阶段明确提示（给出组策略名），降级到路线 C |
| 家用宽带/公司网络下 WSL2 需要 Hyper-V 平台 | 部分老机器 BIOS 未开 VT-x | 预检 `Get-ComputerInfo`，给图文开启指引 |
| SYSTEM 身份跑 wsl.exe 失败 | 无登录时不保活 | 以安装用户身份运行计划任务；文档写明限制 |
| 休眠唤醒后 localhost 转发失效 | 代理不通但显示已连接 | 定时（60s）探活，失败自动重试 + 必要时 portproxy 兜底 |
| WSL2 时钟漂移导致认证失败 | 连不上，报认证错误 | 连接前 `hwclock -s` 或 `wsl --shutdown` 后重启 VM |
| 中文用户名 / 路径带空格 | 脚本解析出错 | 所有路径走 ProgramData，PowerShell 里全程引号 + `-LiteralPath` |
| VHDX 无限增长 | 吃满磁盘 | 迁移到 ProgramData 并设 `sparse`，超 8 GB 提示压缩 |
| 官方客户端升级破坏脚本 | 连不上 | 固定版本，升级走灰度，保留上一版 tar |
| 证书过期 | 新装用户被拦 | CI 加证书到期检查（提前 60 天告警） |

---

## 12. 与现有代码的关系

| 现有资产 | 在新客户端里的角色 |
|---|---|
| `windows/Install-WSL2.ps1` | **M1/M2 的主体**，改造成 `install.ps1`（加预检、进度、静默参数） |
| `windows/UniVPN.ps1` | 参考：Docker 版 CLI，接口设计可沿用 |
| `windows/UniVPNGuard.ps1` | 路线 C 的实现，保留作为降级方案 |
| `linux/bin/*` | 直接塞进发行版，零改动 |
| `linux/deploy.sh` | 发行版内首次配置时调用（`--yes --password-stdin`） |
| `macos/socks5.py` | 发行版内的 SOCKS5 服务（同一份代码） |
| `docs/06-packaging.md` | 本节体积/成本数据的来源 |

和 macOS 篇一样：**不需要重写 VPN 逻辑，只需要写一个「WSL 发行版管理器 + 托盘 UI + 安装器」。**

真正的工作量分布：

```
托盘 UI + 配置      ████████            1.5 人日
发行版构建/导入     ██████████          2.0 人日
保活 + 自愈         █████               1.0 人日
安装器 + 卸载       █████               1.0 人日
-------------------- 合计 5 人日上下 ----
```

---

## 13. 下一步

1. **M0 验证**（0.5 人日）：一台干净的 Win11，手工跑通
   `wsl --import` → 装客户端 → netns → `curl -x socks5h://127.0.0.1:10880 <内网>`。
2. M0 通过后再决定要不要投 M1~M5。
3. 若要对外分发，先启动 EV 证书采购（审批周期常比开发更长）。
