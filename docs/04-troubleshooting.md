# 排障手册

按顺序查，一般三步内能定位。

## 一条命令看全局

```bash
univpn-ctl status
```

正常长这样：

```
 服务进程 : 运行中  (pid 12345)
 连接状态 : 已连接
 建立时间 : 2026-11-21 16:58:46
 隧道接口 : cnem_vnic  地址 172.20.2.147/24
 内网路由 : 6 条
 连通测试 : 172.16.6.75:38443 可达
 运行模式 : 网络命名空间 (vpn) — 宿主机路由不受影响
```

哪一行不对，就查对应的小节。

---

## 1. 服务起不来

```bash
systemctl status univpn
journalctl -u univpn -n 50 --no-pager
tail -50 /var/log/univpn/vpn.log
```

| 日志关键字 | 原因 | 处理 |
|---|---|---|
| `客户端不存在` / `No such file` | `/opt/univpn-x86` 没准备好 | 重跑 `bootstrap.sh` |
| `特权守护启动失败` | `UniVPNPromoteService` 起不来 | 见下方「qemu 相关」 |
| `Could not open '/lib64/ld-linux-x86-64.so.2'` | rootfs 里是绝对软链 | `bootstrap.sh` 会修；手工见下 |
| 段错误 / SIGSEGV | 大核数机器 CPU 越界 | 确认 `entry-inner.sh` 的 CPU 伪装生效 |

`ld-linux` 手工修法：

```bash
LD=/opt/univpn-x86/lib64/ld-linux-x86-64.so.2
if [ -L "$LD" ]; then
    TARGET=$(readlink -f "$LD")
    rm -f "$LD" && cp "$TARGET" "$LD"
fi
```

---

## 2. netns 出不了公网（连不上 VPN 网关）

这是最常见的一类，99% 是 NAT 问题。

```bash
# a) ns 本身通不通
ip netns exec vpn ping -c 2 223.5.5.5

# b) 网关通不通
ip netns exec vpn ping -c 2 literal:203.0.113.10

# c) 端口通不通
ip netns exec vpn timeout 5 bash -c 'exec 3<>/dev/tcp/literal:203.0.113.10/1445 && echo OK'
```

如果 (a) 不通：

```bash
# firewalld 机器
firewall-cmd --direct --get-all-rules
iptables-legacy -t nat -S POSTROUTING | grep MASQ

# 非 firewalld 机器
iptables -t nat -S POSTROUTING | grep MASQ
```

看到 `-s 198.18.13.0/30 ... -j MASQUERADE` 就对了。没有就重跑：

```bash
sudo /opt/univpn/bin/netns-setup.sh
```

**持久性自检**（很重要）：

```bash
systemctl restart firewalld
iptables-legacy -t nat -S POSTROUTING | grep MASQ   # 还得在
ip netns exec vpn ping -c 2 223.5.5.5
```

如果重启 firewalld 后规则没了，说明规则是用 `iptables` 直接加的、
不是 firewalld direct 规则 —— 见 `docs/05-field-notes.md` 坑 2。

---

## 3. 隧道建不起来

```bash
tail -50 /var/log/univpn/vpn.log
```

| 日志 | 含义 | 处理 |
|---|---|---|
| `未出现账号输入提示` | 客户端菜单结构变了，或连网关超时 | 先确认 ns 能到网关端口 |
| `已提交密码，等待隧道建立` 后无下文 | 认证被拒 / 账号被踢 | 换账号或确认别处没登录同一账号 |
| 反复 `连接失败，N 秒后重试` | 网关不可达 | 检查出口 IP 是否需要白名单 |

**账号互踢的识别方法**：把两台机器的日志时间对齐看，
A 连上的那一刻 B 掉线，就是互踢。

---

## 4. 隧道通了但访问不了内网

### 4.1 ns 内不通

```bash
ip netns exec vpn ip route get 172.16.6.75
ip netns exec vpn curl -k -o /dev/null -w '%{http_code}\n' https://172.16.6.75:38443/
```

路由如果落到 `default via 198.18.13.1`（走 veth 出去了），说明隧道内缺路由：

```bash
ip netns exec vpn ip route replace 172.16.6.0/24 via <隧道IP> dev cnem_vnic
```

持久做法：把网段加到 `EXTRA_ROUTES`，驱动建连后会自动补，并有守卫定时检查。

### 4.2 ns 内通、宿主机不通

```bash
ip route show 172.16.6.0/24
# 期望: 172.16.6.0/24 via 198.18.13.2 dev vpn0
```

没有就补：

```bash
sudo /opt/univpn/bin/netns-route.sh add
sudo journalctl -u netguard.timer -n 20 --no-pager   # 看守卫有没有在补
```

补了还是不通，检查 ns 内的 SNAT：

```bash
ip netns exec vpn iptables -t nat -S POSTROUTING | grep cnem_vnic
```

---

## 5. 频繁重连

```bash
grep -E "健康检查|连接断开" /var/log/univpn/vpn.log | tail -20
```

- 出现 `健康检查失败`：探测目标不对。换成内网一个**开着 TCP 端口**的地址，
  写成 `host:port`。不要用 `ping` 探内网设备。
- 没有健康检查记录、直接 `连接断开`：客户端进程自己退了，看它之前的输出。
- 固定时间点断（比如每天同一时刻）：网关强制下线，属正常。
  自动重连会在十几秒内恢复；也可以配 `univpn-restart.timer` 每天主动重启一次。

---

## 6. SSH 断了怎么救

先别慌，按顺序：

```bash
# 1) 手动跑守卫：它按 /etc/univpn/netguard.base 的基准恢复默认路由
sudo /opt/univpn/bin/netguard.sh
ip route show default

# 2) 还不行就把 VPN 彻底停掉
sudo systemctl stop univpn
sudo systemctl disable univpn
sudo pkill -f UniVPNCS
sudo ip netns exec vpn ip link del cnem_vnic 2>/dev/null

# 3) 最后兜底：直接写回默认路由
sudo ip route replace default via <真实网关> dev <出口网卡>
```

`/etc/univpn/netguard.base` 内容格式是 `<网关> <网卡>`，比如 `10.1.3.254 bond0`。
这个文件在首次运行时自动学习，是恢复路由的唯一依据，**别删**。

---

## 7. 收集诊断信息

给别人看的时候，这几条最有用：

```bash
univpn-ctl status
ip route show default
ip netns exec vpn ip -4 -o addr show cnem_vnic
ip netns exec vpn ip route
ip route show 172.16.6.0/24
tail -50 /var/log/univpn/vpn.log
tail -20 /var/log/univpn/netguard.log
firewall-cmd --direct --get-all-rules 2>/dev/null || iptables -t nat -S POSTROUTING
```
