# macOS

macOS 没有网络命名空间，所以不做系统级隧道 —— 改成**虚拟机里跑客户端 + 本地 SOCKS5**。
宿主机路由表和 DNS 一个字节都不改，天然不存在「把远程连接弄断」的风险。

这条路径已经实际验证过（成品是一个 `.app`，见「已验证形态」）。

## 两种运行时

| 运行时 | 脚本 | 要装 Docker | 说明 |
|---|---|---|---|
| **Lima 虚拟机**（推荐分发） | `install-lima.sh` | ❌ | 轻量 VM，用户完全无感；这是做成安装包的基础 |
| Docker | `univpn-macos.sh` | ✅ | 已有 Docker 环境时最快 |

两者内部做的事一样：Linux 里跑官方客户端 + netns 隔离，再把 SOCKS5 转发到宿主。

---

## 方式一：Lima（不需要 Docker）

```bash
cd macos
mkdir -p pkg && cp ~/Downloads/univpn-*.deb pkg/

./install-lima.sh --pkg pkg/univpn-arm64.deb
```

做了什么：

1. 确保 `limactl` 可用（没有就用 brew 装）
2. 用 Debian cloud image 建一台 2C/3G 的虚拟机，端口转发 `10880 → 1080`
3. 把客户端包和本仓库的 `linux/` 推进 VM
4. VM 内执行 `bootstrap.sh` + `install.sh`（和 Linux 服务器完全一样的部署）
5. 启动服务，等隧道建立，验证代理连通

之后：

```bash
export ALL_PROXY=socks5h://127.0.0.1:10880
curl -k https://10.20.0.10/

limactl shell univpn -- sudo univpn-ctl status
limactl stop univpn
```

参数：

| 参数 | 说明 |
|---|---|
| `--pkg` | 官方客户端安装包（必填） |
| `--arch` | 虚拟机架构。默认 `aarch64`（原生）；`x86_64` 需要 QEMU 全系统模拟，慢很多 |
| `--name` | 虚拟机名，默认 `univpn` |

> ⚠️ 参考实现，未在真机端到端验证。
> Apple Silicon 上如果只有 x86_64 客户端，建议先验证一下 ARM64 的 Linux 包能不能用
> （联软下载中心有 `univpn_*_arm64.deb`），能省掉模拟的开销。见
> [../docs/06-packaging.md](../docs/06-packaging.md)。

---

## 方式二：Docker

```bash
cd macos

# 1. 放官方安装包
mkdir -p pkg && cp ~/Downloads/univpn-linux-amd64-*.deb pkg/

# 2. 构建镜像（构建上下文是仓库根目录）
./univpn-macos.sh build

# 3. 启动；第一次会生成配置模板，填好后重跑
./univpn-macos.sh start
vi ~/.config/univpn/.env
./univpn-macos.sh start

# 4. 状态
./univpn-macos.sh status

# 5. 让当前终端走代理
eval "$(./univpn-macos.sh env)"
curl -k https://10.20.0.10/
```

`status` 正常长这样：

```
容器     : 运行中
隧道     : 172.30.x.x/24
代理     : socks5h://127.0.0.1:10880
连通测试 : 10.20.0.10:443 可达 (HTTP 200)
宿主机路由未改动，只有走代理的应用能访问内网
```

---

## 原理

```
macOS（路由表 == 原样）
   │
   ├── 127.0.0.1:10880  SOCKS5
   │        │
   │   ┌────▼───────────────────┐
   │   │ Linux VM / 容器         │
   │   │  UniVPNCS + cnem_vnic   │
   │   │  socks5.py              │
   │   └─────────────────────────┘
   │
   └── 需要内网的应用 → 走代理
```

- 客户端在 Linux 里建 TUN 网卡、改的是**那个 Linux 的**路由表
- 代理只监听 `127.0.0.1`，不向局域网暴露
- Apple Silicon 上跑 x86_64 客户端时，VM 内用 `qemu-x86_64-static` 用户态模拟

---

## 已验证形态（GUI）

同一套实现做成过「华为 VPN.app」：

- 菜单栏应用，选择连接/断开
- 连接成功后打开一个**专用 Chrome 窗口**走代理，Safari 和普通 Chrome 仍走原网络
- 不设开机自动连接，不改默认路由和 DNS
- 密码存 Keychain，不落配置文件

这套形态的好处是「零心理负担」：最坏情况就是代理不通，网络本身绝不会坏。
如果要把它做成双击安装包，见 [../docs/06-packaging.md](../docs/06-packaging.md)。

---

## 注意事项

- **Docker 版**：Docker 必须在跑；容器需要 `--cap-add NET_ADMIN` + `/dev/net/tun`，
  起不来就改 `--privileged`。
- **Lima 版**：首次建 VM 要下载 Debian 镜像（约 300MB），后续启动很快。
- **端口只绑 127.0.0.1**，不要改成 `0.0.0.0`，否则同网段的人都能借你的隧道。
- 命令行走代理要用 `socks5h`（让代理解析域名），不要用 `socks5`。
- 一个账号只给一台机器用，和 Mac 官方客户端同时登录会互相踢。

## 局限

- 不能「全局直通」：终端里每条命令都要显式带代理（或 `export ALL_PROXY`）
- GUI 应用多数不认 `ALL_PROXY`，需要它自己支持代理设置
- 首次启动要等 10~30 秒

如果必须全局直通，那就只能在 Linux 上做 ——
见 [../docs/02-platform-matrix.md](../docs/02-platform-matrix.md)。
