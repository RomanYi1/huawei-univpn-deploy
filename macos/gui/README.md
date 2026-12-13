# Netinfo VPN 1.5 安装说明

适用于 Apple 芯片 Mac 和 macOS 26 或更新版本。

1. 双击核心 DMG，把 Netinfo VPN 拖入「应用程序」。如已连接，先断开并退出旧版，再替换应用。
2. 打开 Netinfo VPN。已安装兼容依赖时可直接使用，首次使用会检查下载条件。缺少下载地址或网络较慢时，点「选择离线包…」，选择同批提供的 Netinfo-Dependencies-1-arm64.zip，无需解压。
3. 依赖校验通过后，应用会准备独立虚拟机并导入镜像。首次准备建议预留至少 6 GB 空间。完成后关闭面板，填写账号和连接信息。

依赖 v1 单独保存在当前用户的 Library/Application Support/Netinfo VPN/Dependencies。后续兼容的核心版本可直接替换应用。旧版 1.4 的依赖内嵌在应用里，升级到 1.5 时须导入一次。当前安装包采用临时签名，尚未公证。

## 构建与分发

用原 1.4 离线版的干净运行组件目录构建依赖 ZIP，内含 bin、share、python、licenses、base.img.gz 和 netinfo-vpn-image.tar.gz。

    NETINFO_OFFLINE_RUNTIME=/path/to/runtime bash macos/gui/script/build-dmg.sh

日常核心升级拿上次发布的 ZIP 和 Dependencies-SHA256.txt 放到 macos/gui/dist，再运行同一脚本，沿用原 ZIP。构建可选配置 NETINFO_DEPENDENCIES_URL，指向该 ZIP 的 HTTPS 直链，下载站须支持 HTTP Range。应用读取前 256 KiB 实测下载速度，达到 512 KiB/s 后自动下载并验证构建时写入的 SHA-256。当前发行配置使用本地导入。
