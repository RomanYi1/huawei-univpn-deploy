# macOS

macOS 没有网络命名空间，所以不做系统级隧道 —— 改成**容器里跑客户端 + 本地 SOCKS5**。
宿主机路由表和 DNS 一个字节都不改，天然不存在「把远程连接弄断」的风险。

这条路径已经实际验证过（成品是一个 `.app`，见「已验证形态」）。

## 原理

```
macOS（路由表 == 原样）
   │
   ├── 127.0.0.1:10880  SOCKS5
   │        │
   │   ┌────▼───────────────────┐
   │   │ linux/amd64 容器        │
   │   │  UniVPNCS + cnem_vnic   │
   │   │  socks5.py              │
   │   └─────────────────────────┘
   │
   └── 需要内网的应用 → 走代理
```

- Apple Silicon 上通过 `--platform linux/amd64` + Docker 的 binfmt 跑 x86_64 客户端
- 容器内客户端建 TUN 网卡、改的是**容器自己的**路由表
- 代理只监听 `127.0.0.1`，不向局域网暴露

## 命令行用法

```bash
cd macos

# 1. 放官方安装包（自备）
mkdir -p pkg && cp ~/Downloads/univpn-linux-amd64-*.deb pkg/

# 2. 构建镜像（在仓库根目录上下文构建）
./univpn-macos.sh build

# 3. 第一次跑会生成配置模板，填好后重跑
./univpn-macos.sh start
vi ~/.config/univpn/.env
./univpn-macos.sh start

# 4. 看状态
./univpn-macos.sh status

# 5. 让某个终端里的命令走代理
eval "$(./univpn-macos.sh env)"
curl -k https://172.16.6.75:38443/
```

`status` 正常长这样：

```
容器     : 运行中
隧道     : 172.20.x.x/24
代理     : socks5h://127.0.0.1:10880
连通测试 : 172.16.6.75:38443 可达 (HTTP 200)
宿主机路由未改动，只有走代理的应用能访问内网
```

## 已验证形态（GUI）

同一套实现做成了「华为 VPN.app」：

- 菜单栏应用，选择连接/断开
- 连接成功后打开一个**专用 Chrome 窗口**走代理，Safari 和普通 Chrome 仍走原网络
- 不设开机自动连接，不改默认路由和 DNS
- 密码存 Keychain，不落配置文件

这套形态的好处是「零心理负担」：最坏情况就是代理不通，网络本身绝不会坏。

## 注意事项

- **Docker 必须在跑**。没装就先用 Docker Desktop 或 `colima start`。
- 容器需要 `--cap-add NET_ADMIN` + `/dev/net/tun`。如果客户端起不来，
  改成 `--privileged` 再试（`univpn-macos.sh` 里改一行）。
- **端口映射只绑 127.0.0.1**，不要改成 `0.0.0.0`，否则同网段的人都能借你的隧道。
- 命令行走代理要用 `socks5h`（让代理解析域名），不要用 `socks5`。
- 一个账号只给一台机器用，和 Mac 客户端同时登录会互相踢。

## 局限

- 不能「全局直通」：终端里每条命令都要显式带代理（或 `eval` 环境变量）
- GUI 应用多数不认 `ALL_PROXY`，需要它自己支持代理设置
- 容器首次启动要等 10~30 秒

如果你的场景必须全局直通（比如跑一个访问内网的守护进程），那就只能在 Linux 上做 ——
见 [../docs/02-platform-matrix.md](../docs/02-platform-matrix.md)。
