<#
.SYNOPSIS
    用 WSL2 部署华为 UniVPN（不需要 Docker），并把内网出口暴露成本地 SOCKS5。

.DESCRIPTION
    这是「Windows 安装包」的核心逻辑：安装器（Inno Setup / MSI）调它即可。

    流程：
      1. 检查并启用 WSL2
      2. 导入自带发行版（windows\pkg\univpn-distro.tar）
      3. 发行版内安装官方客户端 + 驱动 + SOCKS5
      4. 启用 systemd，启动服务
      5. 生成本地 127.0.0.1:1080 代理

    宿主机的路由表和 DNS 都不改，只有显式走代理的应用能访问内网。

.PARAMETER Pkg
    官方 Linux 客户端安装包（.deb）。默认自动找 windows\pkg\*.deb

.PARAMETER DistroTar
    发行版 rootfs。默认 windows\pkg\univpn-distro.tar

.PARAMETER Uninstall
    卸载：停止服务、注销发行版、清理目录

.EXAMPLE
    .\Install-WSL2.ps1
    .\Install-WSL2.ps1 -Uninstall

.NOTES
    ⚠️ 参考实现，未在真机端到端验证。
    生产使用前请按 docs/06-packaging.md 补齐签名、镜像分发与凭据存储。
#>
[CmdletBinding()]
param(
    [string]$Pkg,
    [string]$DistroTar,
    [string]$DistroName = 'UniVPN',
    [int]$SocksPort = 1080,
    [switch]$Uninstall,
    [switch]$SkipSystemd
)

$ErrorActionPreference = 'Stop'

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $Here
$PkgDir = Join-Path $Here 'pkg'
$ConfDir = Join-Path $env:USERPROFILE '.config\univpn'
$EnvFile = Join-Path $ConfDir '.env'
$InstallRoot = Join-Path $env:ProgramData 'UniVPN'

function Write-Step { param($m) Write-Host ""; Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok   { param($m) Write-Host "    [OK] $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "    [!]  $m" -ForegroundColor Yellow }
function Write-Bad  { param($m) Write-Host "    [X]  $m" -ForegroundColor Red }

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "需要管理员权限。请右键「以管理员身份运行」。"
    }
}

# ---------------------------------------------------------------- 卸载
function Invoke-Uninstall {
    Write-Step "卸载 UniVPN (WSL2)"

    if ((wsl -l -q) -contains $DistroName) {
        Write-Host "    注销发行版 $DistroName ..."
        wsl --terminate $DistroName 2>$null | Out-Null
        wsl --unregister $DistroName | Out-Null
        Write-Ok "已注销发行版"
    } else {
        Write-Warn "发行版 $DistroName 不存在，跳过"
    }

    if (Test-Path $InstallRoot) {
        Remove-Item -Recurse -Force $InstallRoot
        Write-Ok "已删除 $InstallRoot"
    }
    Write-Host ""
    Write-Ok "卸载完成（配置文件保留在 $EnvFile）"
}

# ---------------------------------------------------------------- WSL2
function Test-Wsl2 {
    try {
        $null = wsl --status 2>&1
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Enable-Wsl2 {
    Write-Step "检查 WSL2"

    if (-not (Test-Wsl2)) {
        Write-Warn "未检测到 WSL，尝试安装"
        Write-Host "    执行: wsl --install --no-distribution"
        wsl --install --no-distribution
        if ($LASTEXITCODE -ne 0) {
            throw "WSL 安装失败。可能是企业策略禁用了虚拟化，请让 IT 放行后再试。"
        }
        Write-Warn "WSL 已安装，需要重启电脑后再运行本脚本"
        throw "请重启后重新运行"
    }
    Write-Ok "WSL2 可用"

    # 确认默认版本是 2
    $ver = (wsl --list --verbose 2>&1 | Out-String)
    if ($ver -notmatch 'VERSION') {
        Write-Warn "无法解析 wsl --list --verbose 输出，跳过版本检查"
    }
}

# ---------------------------------------------------------------- 发行版
function Import-Distro {
    Write-Step "导入发行版"

    if (-not $DistroTar) {
        $DistroTar = Join-Path $PkgDir 'univpn-distro.tar'
    }
    if (-not (Test-Path $DistroTar)) {
        throw @"
找不到发行版 rootfs: $DistroTar

自己做一个（在任意装了 WSL 的机器上）：
    docker export `$(docker create --platform linux/amd64 debian:12) -o univpn-distro.tar
或：
    wsl --export <某个干净的 Debian 发行版> univpn-distro.tar
"@
    }

    if ((wsl -l -q) -contains $DistroName) {
        Write-Warn "发行版 $DistroName 已存在，先注销再导入"
        wsl --terminate $DistroName 2>$null | Out-Null
        wsl --unregister $DistroName | Out-Null
    }

    New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
    Write-Host "    导入 $DistroTar → $InstallRoot"
    wsl --import $DistroName $InstallRoot $DistroTar --version 2
    if ($LASTEXITCODE -ne 0) { throw "wsl --import 失败" }
    Write-Ok "发行版已导入"
}

# ---------------------------------------------------------------- 配置
function Ensure-Config {
    Write-Step "检查配置"

    New-Item -ItemType Directory -Force -Path $ConfDir | Out-Null
    if (-not (Test-Path $EnvFile)) {
        Copy-Item (Join-Path $Root 'linux\env.example') $EnvFile
        Write-Warn "已生成配置模板: $EnvFile"
        Write-Warn "填好网关/账号/密码后重新运行本脚本"
        exit 1
    }
    Write-Ok "配置: $EnvFile"
}

# ---------------------------------------------------------------- 部署
function Invoke-Provision {
    Write-Step "在发行版内安装客户端"

    if (-not $Pkg) {
        $found = Get-ChildItem $PkgDir -Filter *.deb -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $found) {
            throw "找不到客户端安装包。请把 .deb 放到 $PkgDir，或用 -Pkg 指定。"
        }
        $Pkg = $found.FullName
    }
    if (-not (Test-Path $Pkg)) { throw "找不到 $Pkg" }
    Write-Ok "客户端包: $(Split-Path $Pkg -Leaf)"

    # Windows 路径 → WSL 路径
    $pkgWsl   = (wsl -d $DistroName -u root -- wslpath -a "$Pkg").Trim()
    $envWsl   = (wsl -d $DistroName -u root -- wslpath -a "$EnvFile").Trim()
    $linuxWsl = (wsl -d $DistroName -u root -- wslpath -a (Join-Path $Root 'linux')).Trim()

    $script = @"
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
    ca-certificates iproute2 iptables procps psmisc python3 libssl3 libxml2 zlib1g curl >/dev/null

dpkg -i "$pkgWsl" || apt-get -y -f install >/dev/null
test -x /usr/local/UniVPN/serviceclient/UniVPNCS

mkdir -p /opt/univpn/bin /etc/univpn /var/log/univpn /run/univpn
cp "$linuxWsl"/bin/univpn-driver.py /opt/univpn/bin/
cp "$linuxWsl"/bin/entry-inner.sh   /opt/univpn/bin/
cp "$linuxWsl"/bin/entry-host.sh    /opt/univpn/bin/
cp "$linuxWsl"/bin/univpn-ctl.sh    /opt/univpn/bin/
cp "$linuxWsl"/bin/netguard.sh      /opt/univpn/bin/
chmod +x /opt/univpn/bin/*.sh

install -m 600 "$envWsl" /etc/univpn/.env
echo "provision-ok"
"@

    $tmp = Join-Path $env:TEMP 'univpn-provision.sh'
    # 用 LF 换行，避免 bash 报 $'\r' 错误
    ($script -replace "`r`n", "`n") | Set-Content -Path $tmp -Encoding ascii -NoNewline
    $tmpWsl = (wsl -d $DistroName -u root -- wslpath -a "$tmp").Trim()

    wsl -d $DistroName -u root -- bash "$tmpWsl"
    if ($LASTEXITCODE -ne 0) { throw "发行版内部署失败" }
    Write-Ok "客户端安装完成"
}

# ---------------------------------------------------------------- systemd + 服务
function Enable-Systemd {
    if ($SkipSystemd) { Write-Warn "跳过 systemd（-SkipSystemd）"; return }

    Write-Step "启用 systemd"

    $conf = @"
[boot]
systemd=true

[interop]
enabled=true
appendWindowsPath=false
"@
    $tmp = Join-Path $env:TEMP 'wsl.conf'
    ($conf -replace "`r`n", "`n") | Set-Content -Path $tmp -Encoding ascii -NoNewline
    $tmpWsl = (wsl -d $DistroName -u root -- wslpath -a "$tmp").Trim()
    wsl -d $DistroName -u root -- bash -c "cp '$tmpWsl' /etc/wsl.conf"

    wsl --terminate $DistroName | Out-Null
    Start-Sleep -Seconds 3

    $hasSystemd = (wsl -d $DistroName -u root -- bash -c "pidof systemd >/dev/null 2>&1 && echo yes || echo no").Trim()
    if ($hasSystemd -ne 'yes') {
        throw "systemd 未启动。请确认 WSL 版本 >= 0.67.16（wsl --update），或用 -SkipSystemd 手动管理进程。"
    }
    Write-Ok "systemd 已启动"
}

function Install-Units {
    Write-Step "安装并启动服务"

    $units = @"
# /etc/systemd/system/univpn.service
[Unit]
Description=Huawei UniVPN client (WSL2, container-like)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment=UNIVPN_ROOTFS=/
Environment=UNIVPN_QEMU=
ExecStart=/opt/univpn/bin/entry-host.sh
ExecStop=/bin/bash -c 'pkill -f UniVPNCS; pkill -f UniVPNPromoteService; true'
Restart=always
RestartSec=10
KillMode=mixed

[Install]
WantedBy=multi-user.target
"@

    $units2 = @"
# /etc/systemd/system/univpn-socks.service
[Unit]
Description=SOCKS5 proxy for UniVPN
After=univpn.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 /opt/univpn/bin/socks5.py --listen 0.0.0.0 --port $SocksPort
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
"@

    $dir = Join-Path $env:TEMP 'univpn-units'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    ($units  -replace "`r`n", "`n") | Set-Content (Join-Path $dir 'univpn.service') -Encoding ascii -NoNewline
    ($units2 -replace "`r`n", "`n") | Set-Content (Join-Path $dir 'univpn-socks.service') -Encoding ascii -NoNewline

    # 拷贝 socks5.py（属于 macos 目录，逻辑通用）
    $socks = Join-Path $Root 'macos\socks5.py'
    $socksWsl = (wsl -d $DistroName -u root -- wslpath -a "$socks").Trim()
    $dirWsl = (wsl -d $DistroName -u root -- wslpath -a "$dir").Trim()

    wsl -d $DistroName -u root -- bash -c "cp '$socksWsl' /opt/univpn/bin/socks5.py && cp '$dirWsl'/*.service /etc/systemd/system/ && systemctl daemon-reload && systemctl enable --now univpn univpn-socks"
    if ($LASTEXITCODE -ne 0) { throw "服务启动失败" }
    Write-Ok "已启用 univpn + univpn-socks"
}

# ---------------------------------------------------------------- 验证
function Show-Result {
    Write-Step "验证"

    $ip = (wsl -d $DistroName -u root -- bash -c "ip netns exec vpn ip -4 -o addr show cnem_vnic 2>/dev/null | awk '{print `$4}'").Trim()
    if ($ip) { Write-Ok "隧道已建立 $ip" } else { Write-Warn "隧道还没起来，看日志：wsl -d $DistroName -u root -- tail -30 /var/log/univpn/vpn.log" }

    Start-Sleep -Seconds 2
    $target = (Select-String -Path $EnvFile -Pattern '^HEALTH_TARGET=' | Select-Object -First 1)
    if ($target) {
        $t = ($target.Line -replace '^HEALTH_TARGET=', '').Trim()
        if ($t -match ':') {
            $code = & curl.exe -s -o NUL -w '%{http_code}' -k --max-time 15 `
                        --socks5-hostname "127.0.0.1:$SocksPort" "https://$t/" 2>$null
            if ($code -and $code -ne '000') { Write-Ok "经代理访问 $t → HTTP $code" }
            else { Write-Warn "经代理访问 $t 失败" }
        }
    }

    Write-Host ""
    Write-Host "代理地址: socks5h://127.0.0.1:$SocksPort" -ForegroundColor Green
    Write-Host "让当前 PowerShell 走代理：" -ForegroundColor DarkGray
    Write-Host "  `$env:ALL_PROXY='socks5h://127.0.0.1:$SocksPort'" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------- 主流程
Assert-Admin

if ($Uninstall) { Invoke-Uninstall; exit 0 }

Enable-Wsl2
Ensure-Config
Import-Distro
Invoke-Provision
Enable-Systemd
Install-Units
Show-Result
