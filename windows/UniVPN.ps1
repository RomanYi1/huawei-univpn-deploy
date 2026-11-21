<#
.SYNOPSIS
    Windows 上以容器方式跑华为 UniVPN，并把内网出口暴露成 SOCKS5。

.DESCRIPTION
    宿主机的路由表、DNS 全都不改。只有显式走代理的应用才能访问内网。
    客户端跑在 linux/amd64 容器里（Docker Desktop，WSL2 后端）。

.EXAMPLE
    .\UniVPN.ps1 build
    .\UniVPN.ps1 start
    .\UniVPN.ps1 status
    .\UniVPN.ps1 env
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('build', 'start', 'stop', 'restart', 'status', 'env', 'logs')]
    [string]$Action = 'status',

    [string]$Image = 'huawei-univpn:local',
    [string]$Name = 'huawei-univpn',
    [int]$HostPort = 10880,
    [int]$ContainerPort = 1080
)

$ErrorActionPreference = 'Stop'

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $Here
$ConfDir = Join-Path $env:USERPROFILE '.config\univpn'
$EnvFile = Join-Path $ConfDir '.env'
$LogDir = Join-Path $ConfDir 'logs'

function Write-Ok   { param($m) Write-Host $m -ForegroundColor Green }
function Write-Warn { param($m) Write-Host $m -ForegroundColor Yellow }
function Write-Err  { param($m) Write-Host $m -ForegroundColor Red }

function Assert-Docker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw "未找到 docker。请先安装并启动 Docker Desktop（WSL2 后端）。"
    }
    docker info *> $null
    if ($LASTEXITCODE -ne 0) { throw "docker 守护进程没起来，请启动 Docker Desktop。" }
}

function Get-HealthTarget {
    if (-not (Test-Path $EnvFile)) { return '' }
    $line = Select-String -Path $EnvFile -Pattern '^HEALTH_TARGET=' | Select-Object -First 1
    if (-not $line) { return '' }
    return ($line.Line -replace '^HEALTH_TARGET=', '').Trim()
}

function Initialize-Config {
    New-Item -ItemType Directory -Force -Path $ConfDir, $LogDir | Out-Null
    if (-not (Test-Path $EnvFile)) {
        Copy-Item (Join-Path $Root 'linux\env.example') $EnvFile
        Write-Warn "已生成配置模板: $EnvFile"
        Write-Warn "填好网关/账号/密码后重新执行 start"
        exit 1
    }
}

function Invoke-Build {
    Assert-Docker
    $pkgDir = Join-Path $Here 'pkg'
    $pkg = @()
    if (Test-Path $pkgDir) {
        $pkg = Get-ChildItem $pkgDir -Include *.deb, *.run -File -Recurse -ErrorAction SilentlyContinue
    }
    if ($pkg.Count -eq 0) {
        throw "请先把官方 Linux 客户端安装包放到 $pkgDir（支持 .deb / .run）"
    }
    Write-Host "构建镜像 $Image (linux/amd64)..."
    docker build --platform linux/amd64 -f (Join-Path $Here 'Dockerfile') -t $Image $Root
    if ($LASTEXITCODE -ne 0) { throw "构建失败" }
    Write-Ok "构建完成"
}

function Invoke-Start {
    Assert-Docker
    Initialize-Config

    docker image inspect $Image *> $null
    if ($LASTEXITCODE -ne 0) { throw "镜像 $Image 不存在，先执行 .\UniVPN.ps1 build" }

    docker rm -f $Name *> $null

    Write-Host "启动容器 $Name ..."
    docker run -d --name $Name `
        --platform linux/amd64 `
        --cap-add NET_ADMIN `
        --device /dev/net/tun `
        --sysctl net.ipv4.ip_forward=1 `
        -e SOCKS_PORT=$ContainerPort `
        -v "${EnvFile}:/etc/univpn/.env:ro" `
        -v "${LogDir}:/var/log/univpn" `
        -p "127.0.0.1:${HostPort}:${ContainerPort}" `
        --restart unless-stopped `
        $Image | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "容器启动失败" }

    Write-Host -NoNewline "等待隧道建立"
    for ($i = 0; $i -lt 90; $i++) {
        $ip = (docker exec $Name ip -4 -o addr show cnem_vnic 2>$null)
        if ($LASTEXITCODE -eq 0 -and $ip) {
            Write-Host ""
            Write-Ok "隧道已建立"
            Show-Status
            return
        }
        Write-Host -NoNewline "."
        Start-Sleep -Seconds 1
    }
    Write-Host ""
    Write-Err "90 秒内没等到隧道，日志："
    docker logs --tail 30 $Name
}

function Invoke-Stop {
    Assert-Docker
    docker rm -f $Name *> $null
    Write-Host "已停止并移除容器 $Name"
}

function Show-Status {
    Assert-Docker
    $running = docker ps --format '{{.Names}}' | Where-Object { $_ -eq $Name }
    if (-not $running) {
        Write-Host "容器未运行" -ForegroundColor DarkGray
        return
    }

    $raw = docker exec $Name ip -4 -o addr show cnem_vnic 2>$null
    $tun = if ($raw) { ($raw -split '\s+')[3] } else { '未建立' }

    Write-Host "容器     : 运行中"
    Write-Host "隧道     : $tun"
    Write-Host "代理     : socks5h://127.0.0.1:$HostPort"

    $target = Get-HealthTarget
    if ($target) {
        $url = if ($target -match ':') { "https://$target/" } else { "http://$target/" }
        $code = & curl.exe -s -o NUL -w '%{http_code}' -k --max-time 12 `
                    --socks5-hostname "127.0.0.1:$HostPort" $url 2>$null
        if ($code -and $code -ne '000') {
            Write-Ok "连通测试 : $target 可达 (HTTP $code)"
        } else {
            Write-Err "连通测试 : $target 不可达"
        }
    }
    Write-Host "宿主机路由未改动，只有走代理的应用能访问内网" -ForegroundColor DarkGray
}

function Show-Env {
    Write-Output "`$env:ALL_PROXY='socks5h://127.0.0.1:$HostPort'"
    Write-Output "`$env:HTTPS_PROXY='socks5h://127.0.0.1:$HostPort'"
    Write-Output "`$env:HTTP_PROXY='socks5h://127.0.0.1:$HostPort'"
    Write-Output "`$env:NO_PROXY='localhost,127.0.0.1'"
}

switch ($Action) {
    'build'   { Invoke-Build }
    'start'   { Invoke-Start }
    'stop'    { Invoke-Stop }
    'restart' { Invoke-Stop; Invoke-Start }
    'status'  { Show-Status }
    'env'     { Show-Env }
    'logs'    { Assert-Docker; docker logs -f --tail 50 $Name }
}
