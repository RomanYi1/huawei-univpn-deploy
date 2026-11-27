# Netinfo VPN 图形版

适用于搭载 Apple 芯片且运行 macOS 14 或更新版本的 Mac。

1. 从仓库 Releases 下载 Apple Silicon DMG 和 `SHA256.txt`，核对 SHA-256 后打开 DMG，把 Netinfo VPN 拖入「应用程序」。
2. 向团队管理员索取兼容的 Linux amd64 运行镜像。将镜像保存为「下载」目录里的 `netinfo-vpn-image.tar.gz`。导入后镜像标签须为 `netinfo-vpn:1`。镜像使用 `/entrypoint.single.sh` 从标准输入接收登录密码，包含 UniVPN Linux 核心、`microsocks` 和宿主机分流所需工具。仓库的 `macos/Dockerfile` 是另一套命令行方案，镜像接口不同。
3. 在 DMG 中双击「准备运行环境.command」，核对脚本显示的镜像 SHA-256 后按提示继续。需要 Homebrew 和网络连接。脚本准备 Colima、Docker CLI、Python 3.13 和 Rosetta，再将镜像导入独立的 `netinfo-vpn` 环境。Docker Desktop 无需安装。
4. 打开 Netinfo VPN，点「配置账号」，填写网关、端口及用户名密码，向管理员核对服务器公钥指纹后保存。密码保存在钥匙串。需要其他 Mac 应用直连时，启用本机分流并填写经管理员确认的私有 IPv4 网段。
5. 点击连接。分流需要本机管理员授权，断开时会清理本次添加的路由。专用浏览器功能需要 Google Chrome。

DMG 提供图形应用和环境准备脚本。实际登录依赖 Colima 中的 Docker 容器和团队提供的镜像。应用采用临时签名，尚未取得 Apple 公证。受管设备可能需要管理员通过组织的分发渠道安装。

## 本地构建

在 Apple 芯片 Mac 上装好 Xcode 命令行工具，从仓库根目录执行：

```bash
bash macos/gui/script/build-dmg.sh
python3 -B -m unittest discover -s macos/gui/tests
```

DMG 和 SHA-256 校验文件生成于 `macos/gui/dist/`。仓库默认配置只提供空白 Netinfo 配置项。面向特定团队分发时，通过内部渠道提供真实连接信息及运行镜像。
