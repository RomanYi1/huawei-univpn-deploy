# 开发交接与恢复指南

## 项目背景与现状

原 macOS 官方客户端出现连接成功后退出、遗留 DNS 影响普通网络的问题，因此先尝试替代客户端，再采用官方 Linux 核心隔离运行。UniVPN Connect 路线没有稳定解决连接问题，已弃用。自研“华为 VPN”是早期个人多连接版本；当前可分享产品为 Netinfo VPN。不要把官方客户端、其他厂商 VPN 与本项目混为一谈。

当前交付为 netinfo-v1.5.0：Apple 芯片、macOS 26+，SwiftUI 界面，Python 控制器，Colima/Lima VZ 虚拟机内运行 Docker 和官方 Linux x86_64 VPN 核心，使用 QEMU 用户态模拟。不是纯原生 macOS VPN 协议实现。Linux 服务端方案保留在 linux/，Windows 与 Lima 命令行内容为独立参考方案，不能视作已验收的图形安装包。

## 无需原开发电脑恢复安装

从 GitHub 的 netinfo-v1.5.0 Release 下载核心 DMG、Dependencies ZIP 以及两个 SHA256 文件。安装应用后在运行环境界面导入 ZIP；不需要自行构建或从第三方另下运行依赖。连接网关、证书指纹、账号密码和网段需要用户自行配置；公开包故意不包含个人配置或凭据。

核心包约 672 KiB，依赖 ZIP 约 399 MiB。依赖包含 CLI、Python、Linux 基础镜像和 VPN 容器镜像。安装预留至少 6 GB；虚拟磁盘上限不等于实际占用。当前为预发布、临时签名，未做 Developer ID 公证。

## 从 GitHub 恢复开发和构建

开发需要 Apple 芯片 Mac、macOS 26+、可用的 Swift/macOS SDK 开发工具和 Python 3。这些属于开发工具，不是终端用户安装依赖。

```bash
git clone https://github.com/RomanYi1/huawei-univpn-deploy.git
cd huawei-univpn-deploy
mkdir -p macos/gui/dist
# 有 gh 时下载；也可从 Release 页面手动下载到该目录。
gh release download netinfo-v1.5.0 --repo RomanYi1/huawei-univpn-deploy \
  --pattern 'Netinfo-Dependencies-1-arm64.zip' \
  --pattern 'Dependencies-SHA256.txt' --dir macos/gui/dist
(cd macos/gui/dist && shasum -a 256 -c Dependencies-SHA256.txt)
python3 -m unittest discover -s macos/gui/tests
bash macos/gui/script/build-dmg.sh
```

兼容的核心升级沿用已发布依赖 ZIP 和校验文件，不要每次重新压缩依赖。需要重新组装依赖包时，可将该 ZIP 用 ditto 解压到工作目录，把 NETINFO_OFFLINE_RUNTIME 指向其中 runtime-1 目录，再执行 build-dependencies.sh。已发布 ZIP 是恢复底层二进制资产的基线；仓库没有从上游源码完整重建全部第三方依赖的流水线，也不保证字节级可复现构建。不要依赖原开发电脑的 Homebrew 缓存或虚拟机磁盘。

## 代码入口与运行目录

- macos/gui/Sources/HuaweiVPN：界面、配置编辑、运行环境引导与后台调用。
- macos/gui/backend.py：账号配置、容器控制、连接状态；启动和状态查询不能偷偷连接。
- macos/gui/host_network.py：指定私有 IPv4 网段分流、冲突检查、带租约的特权路由清理。
- macos/gui/script/dependencies.sh：依赖版本检查、在线探测、校验和本地 ZIP 导入。
- macos/gui/script/runtime.sh：创建专用虚拟机、导入镜像和无网络自检。
- macos/gui/script/build-*.sh：依赖包和核心包构建。
- macos/gui/tests：配置、凭据缺失、分发与路由行为测试。

当前运行数据在 ~/Library/Application Support/Netinfo VPN；依赖在 Dependencies/runtime-1。虚拟机名 netinfo-offline，Docker context 为 colima-netinfo-offline，容器镜像 netinfo-vpn:1。早期个人版使用 Huawei VPN 目录及 vpn-test 虚拟机。不要复用或删除用户其他 default、yourssh-test 等环境。

## 安装分流与已知限制

依赖齐全直接使用；依赖缺失时，若构建配置了 HTTPS 下载地址，则请求前 256 KiB，要求 HTTP Range 和至少 512 KiB/s，下载后验证内置 SHA256 再安装。慢网、离线或没有地址时引导导入本地 ZIP。目前没有配置在线下载地址，发行版采用本地导入。检测发生在应用首次运行，不是拖拽复制 DMG 之前。

依赖 v1 使用本地基础镜像、Docker 镜像和 Python，不依赖 Rosetta 在线安装。QEMU binfmt 必须使用 FP 标志；仅 F 曾导致 shell 参数错误。可迁移 Python 使用内部实际解释器及相对动态库路径，不能直接复制原安装的启动包装器。依赖更新需重新验证文件清单、签名、镜像和兼容性。

## 不可破坏的开发约束

1. 不修改宿主机默认路由；只添加用户明确配置的私有 IPv4 分流，并检查与局域网和其他 VPN 的冲突。
2. 路由退出清理只删除本次创建且网关仍一致的条目；保留租约失效自动清理，不覆盖全局 DNS。
3. 一个账号多机在线可能互踢。未经用户明确安排不要做实际登录或连接测试；优先独立临时虚拟机和无网络容器自检。
4. 密码只放本机钥匙串，不放日志、命令行、仓库、镜像或发行附件；没有账号密码时提示配置。共享默认配置不得包含真实网关、用户名、证书指纹或个人钥匙串标识。
5. 证书信任变更需用户确认；不要通过关闭验证掩盖连接错误。使用官方核心及既有加密库，保持身份验证。
6. 删除或升级仅操作项目专用资源。不得停止其他 VPN、清空 Docker 全部镜像或卸载其他软件共享的 Homebrew/Colima/Python。
7. 第三方运行二进制和官方客户端受各自许可约束；本项目 MIT 不覆盖这些组件。扩大分发前核对许可及通知文件。

## 验证记录与下一步

1.5 发布前通过 24 项 Python 测试、arm64 构建、临时签名校验、DMG 校验和 Release 附件 SHA256 对比。在线分流使用模拟下载验证；另用隔离临时虚拟机导入真实依赖、准备环境和执行无网络容器自检，随后删除临时虚拟机。

尚未完成全新 Mac 完整验收、真实 CDN 下载验收、正式签名公证；本轮打包未进行真实 VPN 登录测试。官方 macOS 客户端最近一次闪退日志也没有得到最终根因结论。后续优先补齐干净机器验收、正式签名、下载源与依赖完整性检查；更轻量原生方案仍需单独研究，不能据探索结果承诺已可用。

## 卸载范围

先退出自研应用，断开其连接并等待路由清理；确认专用 VM 停止后删除 netinfo-offline、offline-smoke、vpn-test 以及对应磁盘。删除自研应用、上述应用数据目录、匹配的偏好/缓存、仅这些配置引用的钥匙串项，再删除本地项目工作目录与构建产物。保留官方 UniVPN、其他 VPN、无关 VM 和共享工具。恢复开发以 GitHub 仓库与 Release 为准，不依赖聊天历史或本机过程文件。
