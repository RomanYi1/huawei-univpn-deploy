# macOS 客户端 · 实现方案（设计稿）

本文记录免 Docker 图形客户端设计。当前可构建的 [Netinfo VPN DMG](../macos/gui/README.md) 使用 Colima 和 Docker CLI。

> **状态：设计稿，代码尚未实现。**
> 本文描述目标形态、技术选型、包结构、构建流程与验收标准，供排期与评审使用。
> 现有可用实现是本仓库的 `macos/install-lima.sh` 与 `macos/univpn-macos.sh`（命令行）。

---

## 1. 目标

给不装 Docker、不懂命令行的同事一个 **双击就能用** 的 macOS 客户端：

```
双击 UniVPN.pkg → 安装 → 菜单栏出现图标 → 填一次账号 → 点「连接」→ 能用内网
```

硬性要求：

| # | 要求 | 说明 |
|---|---|---|
| R1 | 不要求用户安装 Docker / Homebrew / 任何命令行工具 | 安装包自带运行时 |
| R2 | 不改宿主机默认路由和 DNS | 最坏情况只是代理不通，网络不会坏 |
| R3 | 卸载干净 | 删 app、删 VM、删网络规则，不留残留 |
| R4 | 密码不落明文 | Keychain |
| R5 | 通过 Gatekeeper | 签名 + 公证，否则用户双击会被拦 |

非目标：不做全局 VPN（那需要在系统路由层动刀，见 [02-platform-matrix.md](02-platform-matrix.md)）。

---

## 2. 技术路线

有两条，**先做哪条取决于一个半天的验证结果**。

### 路线 A：官方 macOS 客户端 + 路由守卫（轻）

```
UniVPN.app
 ├── 菜单栏 UI（SwiftUI）
 ├── 调用官方 macOS 客户端的 CLI / 守护进程
 └── RouteGuard（launchd 每 10 秒检查默认路由）
```

- 体积：20~50 MB
- 工作量：1~2 人日
- 优点：最轻，安装秒完成
- **缺点：没有隔离**。客户端会改系统路由，只能靠守卫兜底（最多 10 秒窗口）

适用：个人 Mac 自用，能接受偶发的连接抖动。

### 路线 B：内置 Lima 虚拟机（重，但保留隔离）

```
UniVPN.app
 ├── 菜单栏 UI（SwiftUI）
 ├── limactl（arm64 二进制，随包分发）
 ├── lima 配置模板
 └── 首次运行拉取 Debian rootfs + 官方 Linux 客户端
        ↓
    VM 内：官方客户端 + netns + veth（和 linux/ 那套完全一致）
        ↓
    端口转发 10880 → VM 内 SOCKS5
```

- 体积：安装包 40 MB + 首次下载 300 MB（rootfs 与客户端）
- 工作量：5~8 人日
- 优点：宿主网络零改动，隔离能力和 Linux 服务器一致
- 缺点：首次启动慢（10~30 秒），占 3GB 磁盘

### 决策依据：先验证 arm64 客户端

联软下载中心提供 arm64 的 Linux 包（`univpn_*_arm64.deb`，面向麒麟/UOS）。
**如果能直接在 Debian arm64 上跑起来**，路线 B 就不需要 qemu 与 x86 rootfs：

| | 需要模拟 x86 | 原生 arm64 |
|---|---|---|
| 下载体积 | ~900 MB | ~300 MB |
| 内存占用 | 3 GB | 1.5 GB |
| 连接耗时 | 20~40 秒 | 8~15 秒 |

**建议第一步就是这个验证，半天时间，能砍掉一半工作量。**

### 推荐

| 用户类型 | 推荐 |
|---|---|
| 个人开发机 | 路线 A |
| 团队共享 / 安全要求高 / 要长期挂着 | 路线 B |

产品上可以做成一个 app 内置两套：默认 A，设置里可切到「隔离模式」（B）。

---

## 3. 用户流程

### 3.1 首次安装

```
1. 双击 UniVPN.pkg
2. 系统提示「无法验证开发者」→ 已公证则不会出现
3. 安装器请求管理员密码（装特权辅助进程 / VM）
4. 安装完成，自动启动 app，菜单栏出现图标
5. 首次引导：填写 网关 / 端口 / 账号 / 密码
   - 密码写入 Keychain
   - 其余写入 ~/Library/Application Support/UniVPN/config.json
6. 点「连接」→ 状态灯变绿 → 自动打开专用浏览器到内网首页
```

### 3.2 日常

| 操作 | 行为 |
|---|---|
| 点「连接」 | 启动 VM（若未运行）→ 连 VPN → 起代理 |
| 点「断开」 | 停 VPN → 停代理 → 关 VM（可配置保留） |
| 点「打开内网」 | 用独立 profile 的浏览器打开代理窗口 |
| 看状态 | 隧道 IP、连接时长、代理端口、最近一次错误 |
| 开机自启 | 默认关闭，设置里可开 |

### 3.3 卸载

`UniVPN.app` 里提供「卸载」菜单，或提供 `Uninstall.command`：

```
停止 VM → limactl delete univpn → 删除 ~/Library/Application Support/UniVPN
→ 删除 launchd 项 → 移除 Keychain 条目 → 移除特权辅助进程
```

---

## 4. 架构

```
┌──────────────────────────────────────────────┐
│ UniVPN.app (SwiftUI, 菜单栏)                  │
│  ├─ ConnectionController   连接状态机          │
│  ├─ VMController           limactl 生命周期    │
│  ├─ ProxyController        SOCKS5 端口管理     │
│  ├─ KeychainStore          凭据读写            │
│  └─ Diagnostics            日志与自检          │
└───────────────┬──────────────────────────────┘
                │ XPC / launchd
┌───────────────▼──────────────────────────────┐
│ 特权辅助进程 com.example.univpn.helper        │
│  ├─ 安装 / 升级 VM 镜像                       │
│  └─ 端口转发（127.0.0.1:10880 → VM:1080）     │
└───────────────┬──────────────────────────────┘
                │
┌───────────────▼──────────────────────────────┐
│ Lima VM "univpn" (Debian arm64)              │
│  ├─ /opt/univpn/bin/*   复用 linux/ 那套脚本   │
│  ├─ systemd: univpn.service                  │
│  ├─ systemd: univpn-socks.service            │
│  └─ netns vpn: 官方客户端 + cnem_vnic         │
└──────────────────────────────────────────────┘
```

要点：

- **特权辅助进程**用 `SMAppService.daemon` 注册（macOS 13+），安装时一次性授权
- app 与辅助进程通过 XPC 通信，app 本身不需要 root
- VM 内完全是 `linux/` 那套（netns + veth），代码零改动，靠 environment 区分

---

## 5. 包结构

### 5.1 `.pkg` payload

```
UniVPN.pkg
├─ Distribution.xml                 安装器界面与条件
├─ Resources/
│  ├─ welcome.html  readme.html  license.html
│  └─ background.png
└─ Payload/
   ├─ Applications/UniVPN.app/
   │   └─ Contents/
   │       ├─ MacOS/UniVPN
   │       ├─ Resources/
   │       │  ├─ limactl                     (universal 或 arm64)
   │       │  ├─ lima-univpn.yaml.tpl
   │       │  └─ provision.sh                (VM 内引导脚本)
   │       ├─ Library/LaunchDaemons/
   │       │  └─ com.example.univpn.helper.plist
   │       └─ _CodeSignature/
   └─ usr/local/bin/univpn                     命令行入口（可选）
```

### 5.2 运行时目录

```
~/Library/Application Support/UniVPN/
├── config.json          网关/端口/账号/网段
├── logs/
│   ├── app.log
│   ├── vpn.log          从 VM 里同步出来
│   └── proxy.log
└── vm/                  lima 虚拟机数据（约 3GB）

~/Library/Caches/UniVPN/
└── images/              下载的 rootfs（可清理，重下）
```

---

## 6. 构建流程

```bash
# 一次性准备
brew install lima create-dmg
xcode-select --install

# 构建
cd clients/macos
./build.sh
#  1. swift build -c release            → UniVPN.app
#  2. codesign --deep --options runtime → 签名
#  3. pkgbuild --root Payload           → component.pkg
#  4. productbuild --distribution ...   → UniVPN.pkg
#  5. productsign                       → 签名安装包
#  6. xcrun notarytool submit --wait    → 公证
#  7. xcrun stapler staple              → 钉票据
#  8. create-dmg                        → 出 .dmg（可选）
```

产物：

| 文件 | 用途 |
|---|---|
| `UniVPN.pkg` | 主分发物（已签名 + 已公证） |
| `UniVPN.dmg` | 可选，包 pkg + 使用说明 |

---

## 7. 签名与公证

| 项 | 要求 |
|---|---|
| 证书 | Apple Developer Program（99 美元/年），Developer ID Application + Developer ID Installer |
| Hardened Runtime | 必须开启 `--options runtime` |
| Entitlements | 网络客户端；如果调 limactl 需要 `com.apple.security.virtualization` 或允许执行子进程 |
| 公证 | `notarytool` 提交，通常 2~15 分钟 |
| 钉票据 | `xcrun stapler staple UniVPN.pkg`，否则离线安装会失败 |

**没有这一步，用户双击会看到「无法打开，因为无法验证开发者」，产品等于废掉。**

---

## 8. 凭据存储

```
Keychain（kSecClassGenericPassword）
  service: "com.example.univpn"
  account: "<网关>|<账号>"
  value:   密码
```

- 只存密码，其余配置进 `config.json`
- 支持多个连接配置（不同网关/账号），切换时不需要重输
- 卸载时显式删除对应条目

---

## 9. 里程碑

| 阶段 | 内容 | 产出 | 人日 |
|---|---|---|---|
| M0 | 验证 arm64 Linux 客户端可用性 | 结论报告 | 0.5 |
| M1 | 菜单栏 app 骨架 + 配置界面 + Keychain | 能存配置、能显示状态 | 2 |
| M2 | Lima VM 生命周期（装/启/停/删） | 能连上 VPN，SOCKS5 可用 | 2 |
| M3 | 打包 + 本地签名 | 本机可双击安装 | 1 |
| M4 | 公证 + DMG + 自动更新 | 可对外分发 | 1~2 |
| M5 | 卸载、诊断、日志上报 | 可交付 | 1 |

合计 7.5~8.5 人日（不含证书申请等待时间）。

---

## 10. 验收标准

- [ ] 在**没有装 Docker / Homebrew** 的全新 Mac 上，双击 pkg 能装完
- [ ] 首次启动到「连接成功」不超过 60 秒（首次需下载镜像可放宽到 5 分钟）
- [ ] 连接期间 `netstat -rn | grep default` 输出**与连接前完全一致**
- [ ] 代理端口只监听 `127.0.0.1`
- [ ] 断网重连后 30 秒内恢复
- [ ] 卸载后 `~/Library/Application Support/UniVPN` 与 VM 数据全部消失
- [ ] Gatekeeper 检查通过：`spctl -a -vvv UniVPN.pkg`
- [ ] 公证通过：`xcrun stapler validate UniVPN.pkg`

---

## 11. 风险

| 风险 | 影响 | 对策 |
|---|---|---|
| arm64 客户端不可用 | 体积翻 3 倍，性能下降 | 尽早做 M0 验证；不可用则接受模拟 |
| 用户 Mac 空间不足 | 装不上 | 安装器预检磁盘，提示需要 5GB |
| 企业 MDM 禁止安装内核扩展/VM | 无法运行 | 纯用户态（Lima + QEMU）不涉及 kext，风险较低；仍建议在目标机型试点 |
| 证书过期 | 新装用户被拦 | CI 里加证书到期检查（提前 60 天告警） |
| 官方客户端升级破坏脚本 | 连不上 | 固定客户端版本，升级走灰度 |

---

## 12. 与现有代码的关系

| 现有资产 | 在新客户端里的角色 |
|---|---|
| `linux/bin/*` | 直接复用到 VM 内，零改动 |
| `linux/deploy.sh` | 被 `provision.sh` 调用（非交互模式） |
| `macos/socks5.py` | VM 内的 SOCKS5 服务 |
| `macos/install-lima.sh` | M2 的雏形，改造成 app 内部调用 |
| `docs/02-platform-matrix.md` | 技术选型依据 |

换句话说：**这个客户端不需要重写 VPN 逻辑，只是给已有脚本套一层原生外壳。**
真正的工作量在打包、签名、VM 生命周期和错误处理上。
