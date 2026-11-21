# 现场复盘：五个真实踩过的坑

这些都是真机调试过程中实际卡住过的问题，按「症状 → 排查 → 根因 → 解决」记录。

---

## 坑 1：一连 VPN，SSH 就断，只能等人到现场

**症状**：`systemctl start univpn` 之后十几秒，SSH 会话全部失效，`ping` 也不通。
重启机器才恢复，或者等客户端自己退出。

**排查**：

```bash
# 事后看，默认路由已经变成走隧道了
ip route show default
# default dev cnem_vnic scope link   ← 就是这个
```

**根因**：官方客户端在某些账号/策略下会把默认路由改成走 `cnem_vnic`。
SSH 的回程包进入隧道，隧道里又到不了你的跳板机 → 回程丢失。

**解决**：把客户端关进网络命名空间（netns）。它再也改不到宿主机的路由表。

**关键验证点**：起服务前后都打印一次 `ip route show default`，必须一模一样。

---

## 坑 2：netns 里连不上 VPN 网关（firewalld 的 NAT 分派方式）

**症状**：netns 建好了，`ip netns exec vpn ping <网关>` 100% 丢包。

**排查**：

```bash
# 抓包：包确实被转发出去，但源地址没被 NAT
tcpdump -ni bond4 -nn icmp
# IP 10.200.0.2 > literal:203.0.113.10: ICMP echo request   ← 源地址还是 ns 的
```

**根因**：firewalld 的 NAT **按出口网卡分派**。它的 `nat_POSTROUTING_ZONES` 大致是：

```
oifname "bond4" goto nat_POST_drop
oifname "vpn0"  goto nat_POST_univpn
```

写在 zone 上的 `masquerade` 只对这个 zone 的**出口**生效。
我们的流量是 `从 vpn0 进来、从 bond4 出去`，永远走不到 `nat_POST_univpn`。
更早直接 `iptables -A POSTROUTING ... MASQUERADE` 也会被 firewalld 的 reload 清空。

**解决**：用 firewalld 的 **direct 规则**，它会落盘到 `/etc/firewalld/direct.xml`，
由 firewalld 自己在 reload / 重启时重新下发：

```bash
firewall-cmd --permanent --direct --add-rule ipv4 nat POSTROUTING 0 \
    -s 198.18.13.0/30 -o bond0 -j MASQUERADE
firewall-cmd --permanent --direct --add-rule ipv4 filter FORWARD 0 \
    -i vpn0 -o bond0 -j ACCEPT
firewall-cmd --reload
```

**验证**：

```bash
iptables-legacy -t nat -S POSTROUTING | grep MASQ
systemctl restart firewalld && iptables-legacy -t nat -S POSTROUTING | grep MASQ
```

第二条命令是关键：重启完 firewalld 规则**还得在**，才算持久。

> 没有 firewalld 的机器（如纯 systemd + iptables）直接用 iptables 即可，
> `netns-setup.sh` 会自动选择路径。

---

## 坑 3：连上了，但宿主机访问不了内网（veth 网段被覆盖）

**症状**：ns 里 `curl` 内网门户 200，宿主机 `curl` 超时。宿主机路由看起来也对。

**排查**：

```bash
ip netns exec vpn ip route
# default via 10.200.0.1 dev vpn1
# 10.0.0.0/8 via 172.20.2.160 dev cnem_vnic scope link
# 10.200.0.0/30 via 172.20.2.160 dev cnem_vnic scope link   ← 出问题了
```

**根因**：公司 VPN 会下发 `10.0.0.0/8`、`172.16.0.0/16` 这类大段路由。
veth 当时用的是 `10.200.0.0/30`，正好被覆盖 —— ns 回宿主机方向的包进了隧道，
`ping 网关` 却是通的，所以看起来「网络没问题」。

**解决**：veth 换到 `198.18.13.0/30`（RFC 2544 基准测试段，公网和企业内网都不会用），
并在 ns 内显式钉住这几条：

```bash
ip route replace 198.18.13.0/30 dev vpn1 src 198.18.13.2 scope link
ip route replace 198.18.13.1/32 dev vpn1 scope link
ip route replace default via 198.18.13.1 dev vpn1
```

**教训**：veth 网段不要用 `10/8`、`172.16/12`、`192.168/16` 里的任何一段。

---

## 坑 4：隧道周期性闪断（健康检查误判）

**症状**：日志里每隔几分钟就「连接断开 → 重连」，但隧道其实是好的。

**排查**：

```bash
tail -20 /var/log/univpn/vpn.log
# 健康检查失败 (172.16.0.84)，判定隧道异常
```

**根因**：内网设备普遍禁 ICMP。用 `ping` 做存活判断，一次超时就判死，
于是把好好的隧道拆了重连。

**解决**：

1. `HEALTH_TARGET` 支持 `host:port`，改用 **TCP connect** 探测
   （例如 `172.16.6.75:38443`，只要端口开着就说明隧道通）
2. 加 `HEALTH_FAIL_MAX=3`，连续失败 3 次才判定异常
3. 隧道接口消失 / 进程退出仍然**立即**重连，不依赖探测

---

## 坑 5：两台机器轮流掉线（同账号互踢）

**症状**：A 机刚连上，B 机在 10 秒后掉线；B 机重连，A 机又掉。日志里都是「连接断开」。

**排查**（两台的日志放一起看）：

```
A: [16:56:00] 连接就绪，开始监控
B: [16:56:10] 连接断开（存活 76 秒），准备重连
```

时间点完全咬合。

**根因**：华为 UniVPN 的同一账号通常只允许一个在线会话，后登录的把前一个踢掉。

**解决**：一个账号只给一台机器用。多机需求要申请多个账号。

---

## 附：大核数机器上的段错误

**症状**：客户端启动即 SIGSEGV，`-strace` 显示读完
`/sys/devices/system/cpu/online` 就崩。

**根因**：客户端把这个文件的内容当定长缓冲区解析，640 核时字符串超长越界。

**解决**：在挂载命名空间里伪造该文件：

```bash
printf '0-63\n' > /run/univpn/cpu_online
unshare -m --propagation private bash -c '
    mount --bind /run/univpn/cpu_online /sys/devices/system/cpu/online
    exec python3 /opt/univpn/bin/univpn-driver.py
'
```

`entry-inner.sh` 已内置这一步。
