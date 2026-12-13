# 安装包可行性评估：macOS / Windows

[Netinfo VPN 1.5 图形版](../macos/gui/README.md) 提供核心 DMG 和独立离线依赖 ZIP，适用于 Apple 芯片和 macOS 26+。Colima、Docker、Python 和镜像随依赖 ZIP 交付。下文的内置 Lima、免 Docker 安装器仍是设计方案。

> 目标：用户双击安装包，填账号密码，点连接就能用 —— **不需要自己装 Docker**。
>
> 结论先给：**两条都能做，但代价完全不同。**

## 一、结论速览

| 平台 | 推荐形态 | 是否要 Docker | 是否要 VM | 安装包体积 | 隔离能力 | 工作量 |
|---|---|---|---|---|---|---|
| macOS (Apple Silicon) | `.pkg` + 内置 Lima 虚拟机 | ❌ 不需要 | ✅ 需要 | 1.0~1.3 GB | ✅ 保持 | 5~8 人日 |
| macOS（轻量替代） | `.pkg` 封装官方 macOS 客户端 | ❌ | ❌ | 20~50 MB | ❌ 无隔离 | 1~2 人日 |
| Windows 10/11 x64 | `.exe`/MSI + WSL2 自建发行版 | ❌ 不需要 | ✅ WSL2 | 250~400 MB | ✅ 保持 | 3~5 人日 |
| Linux | 已有 `deploy.sh` 一键脚本 | — | — | — | ✅ | 已完成 |

**关键差异**：Windows 上最轻（WSL2 是 x86_64 原生，客户端直接跑，不用 qemu）；
macOS Apple Silicon 上最重（要模拟 x86_64 客户端）。

> 上面的工作量是粗估。拆到里程碑后的实测口径见两份设计稿：
> macOS **7.5~8.5 人日**（[07](07-macos-client-design.md)）、
> Windows **4.5~5.5 人日**（[08](08-windows-client-design.md)）。
> 规划排期请用设计稿里的数字。

---

## 二、为什么"不用自己装 Docker"是个真问题

现在 macOS/Windows 方案要求用户先装 Docker Desktop，实际推广时有三个硬伤：

1. **许可**：Docker Desktop 对大型企业（>250 员工或 >1000 万美元营收）需付费订阅，
   很多公司 IT 不允许装。
2. **体积与资源**：Docker Desktop 本身 1~2 GB，常驻内存 1~2 GB，为一个 VPN 装它太重。
3. **失败率高**：中文路径、企业安全软件、代理、WSL2 未启用……
   远程指导一个非技术同事装 Docker，成功率大概一半。

所以「自带运行时」是刚需，问题是自带的运行时有多重。

---

## 三、macOS

### 3.1 方案 A：封装官方 macOS 客户端（轻，推荐先做）

华为有 macOS 版 UniVPN 客户端。这条路不需要任何虚拟化：

```
UniVPN.pkg
 ├── UniVPN.app          (菜单栏：连接 / 断开 / 状态)
 ├── 官方客户端           (随包安装或首次运行下载)
 └── 路由守卫 launchd     (每 10 秒检查默认路由)
```

- 体积：20~50 MB
- 工作量：1~2 人日
- **代价：没有隔离**。客户端会改系统路由，只能靠守卫兜底（10 秒窗口）

适合：个人 Mac、开发者自用。你机器上现在那个 app 的思路其实更接近这个，
只是它为了隔离额外套了一层容器。

### 3.2 方案 B：内置 Lima 虚拟机（重，但保留隔离）

Lima 是 macOS 上轻量 Linux 虚拟机管理器（CNCF 项目，Apache-2.0），
可以随安装包分发，用户完全无感。它比 Docker Desktop 轻一个数量级。

```
UniVPN.pkg
 ├── UniVPN.app
 ├── limactl (arm64, ~50 MB)
 ├── lima 镜像 (Debian arm64 rootfs, ~300 MB)
 └── x86_64 rootfs + 官方客户端 (~700 MB，或首次运行下载)
```

虚拟机内部就是本仓库 `linux/` 那套：netns + veth + qemu-x86_64 模拟，
再把 SOCKS5 从 VM 里转发到 `127.0.0.1:10880`。

- 体积：1.0~1.3 GB（全内置）或 400 MB（镜像首次运行下载）
- 工作量：5~8 人日
- 保持隔离：宿主路由表零改动
- 性能：SOCKS5 转发，实测延迟可接受（VPN 本身就有 RTT）

⚠️ **一个值得先验证的捷径**：联软下载中心提供 **arm64** 的 UniVPN Linux 包
（`univpn_10781.9.0.1229_arm64.deb`，面向麒麟/UOS）。如果它能在 Debian arm64 上跑起来，
VM 就不需要 qemu 和 x86 rootfs，体积能从 1.3 GB 降到 350 MB，性能也更好。
**建议先花半天验证这一条**，能省掉一半工作量。

### 3.3 方案 C：维持 Docker（现状）

不改。适合内部技术团队自用，不适合对外分发。

### 3.4 macOS 的坎

| 问题 | 说明 | 解法 |
|---|---|---|
| 代码签名 | 未签名的 app 会被 Gatekeeper 拦 | Apple Developer ID（99 美元/年）+ `codesign` |
| 公证 | macOS 10.15+ 要求 notarization | `notarytool submit` + `stapler` |
| Apple Silicon 只跑 arm64 虚拟机 | Virtualization.framework 不支持 x86 guest | 用 Lima 的 QEMU 后端跑 x86，或走 3.2 的 arm64 捷径 |
| 首次运行要装内核/VM | 需要用户点一次授权 | `SMAppService` 或 launchd 特权辅助进程 |

---

## 四、Windows

### 4.1 方案 A：WSL2 + 自建发行版（推荐）

Windows 10 2004+ / Windows 11 都自带 WSL2，**不需要 Docker**。

```
UniVPN-Setup.exe  (Inno Setup 或 WiX MSI)
 ├── 检查并启用 WSL2（缺失则 wsl --install）
 ├── wsl --import UniVPN <dir> univpn-distro.tar
 ├── 发行版内：装官方客户端 + socks5.py + 配置
 ├── 端口转发 127.0.0.1:10880 → WSL 内 1080
 └── 开始菜单快捷方式：连接 / 断开 / 状态
```

**优势**：x86_64 的 Windows 上，WSL2 就是 x86_64 Linux，客户端**原生运行**，
不需要 qemu、不需要 x86 rootfs。整个安装包 250~400 MB。

- 工作量：3~5 人日
- 保持隔离：WSL2 内是独立 Linux 网络栈，宿主路由表不动
- 访问方式：SOCKS5（`127.0.0.1:10880`），WSL2 的 localhost 转发是自动的

⚠️ **实验性彩蛋**：Windows 11 22H2+ 的 WSL2 **mirrored networking 模式**下，
WSL 的网络接口会镜像到 Windows。理论上可以让"WSL 里连上 VPN，Windows 全局可用"，
从而做到真正的全局直通。**但这属于未验证路径**，稳定性未知，不建议作为首个版本。

> **后续修正**（详见 [08-windows-client-design.md](08-windows-client-design.md) 第 3.4 节）：
> mirrored 模式的镜像方向是 **Windows → Linux**，不会把 Linux 里新建的 tun 反向暴露给 Windows，
> 也不会改宿主路由表。**这条路实际走不通**，「全局直通」在 Windows 上不成立，
> 产品文案不要承诺。本节其余内容（体积、工作量、签名成本）仍然有效。

### 4.2 方案 B：Hyper-V 虚拟机

- 需要 Windows 专业版/企业版（家庭版没有 Hyper-V）
- 安装包要带完整 VM 镜像
- 体验不如 WSL2，不推荐

### 4.3 方案 C：官方 Windows 客户端 + 路由守卫（最轻）

- 安装包 10 MB
- 1 人日
- **无隔离**，只能靠 `UniVPNGuard.ps1` 事后补救
- 适合：只需要"能上 VPN"，且用分流模式

### 4.4 Windows 的坎

| 问题 | 说明 | 解法 |
|---|---|---|
| WSL2 可能未启用 | 需要管理员 + 可能重启 | 安装器里 `wsl --install --no-distribution`，提示重启 |
| 企业策略禁用 WSL | 部分公司组策略禁用虚拟化 | 安装器检测后给出明确提示，降级到方案 C |
| 代码签名 | SmartScreen 会拦未签名 exe | Authenticode 证书（OV 约 300 美元/年，EV 更贵但免 SmartScreen 警告） |
| 卸载要干净 | 发行版、端口代理、计划任务 | `wsl --unregister` + 删除 `netsh interface portproxy` 规则 |
| 服务在无登录时运行 | 用户没登录时 WSL 不启动 | 用计划任务（SYSTEM）+ `wsl --manage` 保活 |

---

## 五、两条路共有的问题

1. **首次运行要管理员权限**（装服务、创建网络规则），必须在安装器里一次拿全。
2. **镜像分发**：全内置 = 安装包大；首次下载 = 依赖网络，且要防中间人（需校验哈希）。
   建议：内置最小运行时，大镜像首次下载 + SHA256 校验 + 国内镜像加速。
3. **凭据存储**：密码不能明文落盘。macOS 用 Keychain，Windows 用 DPAPI/Credential Manager，
   安装器里做一次性写入。
4. **升级**：客户端升级要能自动换 rootfs 里的客户端，不能要求用户重装整个包。

---

## 六、建议路线

按投入产出排序：

| 阶段 | 内容 | 工作量 | 产出 |
|---|---|---|---|
| 0 | Linux 一键部署（**已完成**） | — | `linux/deploy.sh` |
| 1 | 验证 arm64 Linux 客户端能否直接跑 | 0.5 人日 | 决定 macOS 走轻还是重 |
| 2 | Windows WSL2 安装器（Inno Setup） | 3~5 人日 | `UniVPN-Setup.exe` |
| 3 | macOS `.pkg` + Lima | 5~8 人日 | `UniVPN.pkg` |
| 4 | 签名 / 公证 / 自动更新 | 2~3 人日 | 可对外分发 |

**如果只是团队内部几个人用**，做到阶段 2 就够了（Windows 用户最多，且最轻）。
**如果要对外分发**，签名和公证是绕不过去的成本，得先准备好证书预算。

---

## 七、本仓库现在提供什么

| 文件 | 状态 |
|---|---|
| `linux/deploy.sh` | ✅ 可直接用 |
| `macos/univpn-macos.sh`（Docker 版） | ✅ 已验证思路 |
| `macos/install-lima.sh` | ⚠️ 参考实现，未端到端验证 |
| `windows/UniVPN.ps1`（Docker 版） | ⚠️ 未实测 |
| `windows/Install-WSL2.ps1` | ⚠️ 参考实现，未端到端验证 |
| `windows/UniVPNGuard.ps1` | ⚠️ 参考实现，未在真机验证 |

标 ⚠️ 的部分是可运行的骨架，逻辑完整但缺少真机打磨（尤其是企业环境下的边界情况）。
要做成对外分发的安装包，还需要按上面第 5 节补齐签名、镜像分发、凭据存储。
