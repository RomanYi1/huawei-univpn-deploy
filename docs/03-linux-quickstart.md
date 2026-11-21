# Linux 快速开始

## 0. 前提

- 一台能出公网的 Linux 服务器（x86_64 或 aarch64）
- 华为 UniVPN 的官方 Linux 客户端包（`.deb` / `.run` / 已解包的 rootfs）
- VPN 账号、密码、网关地址与端口（从公司 IT 或已有的 Mac/Windows 客户端里取）

> 仓库不包含任何官方二进制。请自备安装包，并遵守其许可。

## 1. 准备运行环境

```bash
sudo ./bootstrap.sh --pkg /path/to/univpn_xxx_arm64.deb
```

脚本会：

- 建 `/opt/univpn-x86` 并展开客户端
- aarch64 上额外安装 `qemu-x86_64-static`
- 修正 `ld-linux-x86-64.so.2` 的绝对软链（容器里导出 rootfs 的常见坑）
- 校验客户端主程序是否可执行

其他来源：

```bash
sudo ./bootstrap.sh --from-rootfs /path/to/rootfs.tar.gz   # 从 docker export 的 rootfs
sudo ./bootstrap.sh --from-rootfs /tmp/x86root --copy      # 从已解开的目录
```

如果机器上没有 `docker`，建议在**任意一台 x86_64 机器**上准备 rootfs 再拷过来：

```bash
docker create --platform linux/amd64 debian:12 > /tmp/cid
docker export $(cat /tmp/cid) -o rootfs.tar
```

## 2. 安装服务

```bash
sudo ./install.sh
```

安装内容：

| 路径 | 说明 |
|---|---|
| `/opt/univpn/bin/` | 全部脚本 |
| `/etc/univpn/.env` | 配置（首次从 `env.example` 复制） |
| `/etc/systemd/system/univpn.service` | 主服务 |
| `/etc/systemd/system/netguard.{service,timer}` | 路由守卫（10 秒一次） |
| `/etc/systemd/system/univpn-restart.{service,timer}` | 每晚 00:00 重启 |

## 3. 填配置

```bash
sudo vi /etc/univpn/.env
```

必填项：

```ini
VPN_GATEWAY=literal:203.0.113.10
VPN_PORT=1445
VPN_USERNAME=your-account
VPN_PASSWORD=your-password
EXTRA_ROUTES=172.16.6.0/24
HEALTH_TARGET=172.16.6.75:38443
```

`EXTRA_ROUTES` 填「网关没下发、但你要访问」的网段。不确定就填你要访问的那台机器所在网段。

```bash
sudo chmod 600 /etc/univpn/.env
sudo systemctl restart univpn
```

## 4. 验证

```bash
univpn-ctl status
```

正常输出应当包含：

```
 服务进程 : 运行中
 连接状态 : 已连接
 隧道接口 : cnem_vnic  地址 172.20.x.x/24
 连通测试 : 172.16.6.75:38443 可达
 运行模式 : 网络命名空间 (vpn) — 宿主机路由不受影响
```

再确认两件事：

```bash
# 1) 宿主机默认路由还是原来那条（最关键）
ip route show default

# 2) 宿主机能直接访问内网
curl -k -o /dev/null -w '%{http_code}\n' https://172.16.6.75:38443/
```

## 5. 常用命令

```bash
univpn-ctl status          # 完整状态
univpn-ctl check           # 只输出 OK / FAIL（退出码 0/1，适合监控脚本）
univpn-ctl start|stop|restart
univpn-ctl logs 50
```

## 6. 开机自启与定时重启

`install.sh` 已 `enable` 下面两个：

```bash
systemctl is-enabled univpn
systemctl is-enabled univpn-restart.timer   # 每晚 00:00 restart
systemctl is-enabled netguard.timer         # 每 10 秒路由守卫
```

网关通常每 24 小时强制断一次，客户端的自动重连已能处理；
定时重启是为了让「重连不上」这种残留状态每天清零一次。

## 7. 精简掉不需要的部分

- 不需要每晚重启：`systemctl disable --now univpn-restart.timer`
- 不需要路由守卫：`systemctl disable --now netguard.timer`
  （netns 隔离本身已经够了，守卫只是兜底）
