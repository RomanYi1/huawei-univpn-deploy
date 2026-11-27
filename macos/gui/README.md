# Netinfo VPN 图形版

适用于搭载 Apple 芯片且运行 macOS 14 或更新版本的 Mac。

1. 从仓库 Releases 下载 Apple Silicon DMG 和 `SHA256.txt`，核对 SHA-256 后打开 DMG，把 Netinfo VPN 拖入「应用程序」。
2. 打开 Netinfo VPN，在工具栏进入「运行环境」。应用会检查 Homebrew、Colima、Docker CLI、Python 3.13、Rosetta、虚拟机和运行镜像。缺少 Homebrew 时，从面板打开官网安装，完成后点「重新检查」。
3. 在面板点「安装命令行依赖」及「安装 Rosetta」，再启动 Netinfo 虚拟机。向管理员索取兼容镜像，核对来源和 SHA-256 后点击「选择并导入镜像」。需要联网，运行日志显示在面板内。镜像须为 Linux amd64，标签为 `netinfo-vpn:1`，并包含 `/entrypoint.single.sh`、`microsocks` 及本机分流用的工具。仓库的 `macos/Dockerfile` 用于命令行版，镜像接口不同。
4. 环境就绪后点「配置账号」，填写网关、端口和账号密码，向管理员核对服务器公钥指纹后保存。密码保存在钥匙串。若需要其他 Mac 应用直连，启用本机分流并填写相应的私有 IPv4 网段。
5. 点击连接。分流需要本机管理员授权，断开时会清理本次添加的路由。专用浏览器功能需要 Google Chrome。

DMG 提供图形应用，盘内的环境准备脚本可用于从终端排查。实际登录依赖 Colima 中的 Docker 容器和团队提供的镜像。应用采用临时签名，尚未取得 Apple 公证。受管设备可能需要管理员通过组织的分发渠道安装。

## 本地构建

在 Apple 芯片 Mac 上装好 Xcode 命令行工具，从仓库根目录执行：

```bash
bash macos/gui/script/build-dmg.sh
python3 -B -m unittest discover -s macos/gui/tests
```

DMG 和 SHA-256 校验文件生成于 `macos/gui/dist/`。仓库默认配置只提供空白 Netinfo 配置项。面向特定团队分发时，通过内部渠道提供真实连接信息及运行镜像。
