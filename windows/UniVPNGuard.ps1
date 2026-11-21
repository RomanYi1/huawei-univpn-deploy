<#
.SYNOPSIS
    Windows 默认路由守卫 —— 万一 VPN 客户端改写了默认路由，10 秒内自动恢复。

.DESCRIPTION
    这是「事后补救」，不是隔离。Windows 没有网络命名空间，没法像 Linux 那样
    把客户端关起来，所以只能盯着路由表。

    推荐用法（配合官方 Windows 客户端的「分流模式」）：
        1. 先跑一次 -SaveBaseline，把当前正确的默认路由记下来
        2. 注册计划任务，每 10 秒跑一次（脚本自带 -InstallTask）

.PARAMETER SaveBaseline
    把当前默认路由记成基准（换成网络后需要重记）。

.PARAMETER InstallTask
    注册计划任务：每 10 秒检查一次，开机自启。

.PARAMETER RemoveTask
    删除计划任务。

.PARAMETER Loop
    前台常驻循环（调试用）。

.EXAMPLE
    .\UniVPNGuard.ps1 -SaveBaseline
    .\UniVPNGuard.ps1 -InstallTask
    .\UniVPNGuard.ps1 -Status
#>
[CmdletBinding()]
param(
    [switch]$SaveBaseline,
    [switch]$InstallTask,
    [switch]$RemoveTask,
    [switch]$Status,
    [switch]$Loop,
    [int]$IntervalSeconds = 10,
    [string]$VpnAdapterPattern = 'CNEM|Huawei|UniVPN'
)

$ErrorActionPreference = 'Continue'

$WorkDir = Join-Path $env:ProgramData 'UniVPNGuard'
$BaseFile = Join-Path $WorkDir 'baseline.json'
$LogFile = Join-Path $WorkDir 'guard.log'
$TaskName = 'UniVPNGuard'

function Initialize-WorkDir {
    if (-not (Test-Path $WorkDir)) {
        New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    }
}

function Write-Log {
    param([string]$Message)
    Initialize-WorkDir
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    if ($Loop -or $Status) { Write-Host $line }
    # 日志超过 1MB 截断
    if ((Get-Item $LogFile -ErrorAction SilentlyContinue).Length -gt 1MB) {
        Get-Content $LogFile -Tail 500 | Set-Content "$LogFile.tmp" -Encoding UTF8
        Move-Item "$LogFile.tmp" $LogFile -Force
    }
}

function Get-DefaultRoute {
    Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Sort-Object RouteMetric, ifIndex |
        Select-Object -First 1
}

function Get-Baseline {
    if (-not (Test-Path $BaseFile)) { return $null }
    try { return Get-Content $BaseFile -Raw | ConvertFrom-Json } catch { return $null }
}

function Save-RouteBaseline {
    Initialize-WorkDir
    $r = Get-DefaultRoute
    if (-not $r) { throw "当前没有默认路由，无法记录基准" }

    $alias = (Get-NetAdapter -InterfaceIndex $r.ifIndex -ErrorAction SilentlyContinue).Name
    $base = [pscustomobject]@{
        InterfaceAlias  = $alias
        InterfaceIndex  = $r.ifIndex
        NextHop         = $r.NextHop
        RouteMetric     = $r.RouteMetric
        SavedAt         = (Get-Date -Format 's')
    }
    $base | ConvertTo-Json | Set-Content $BaseFile -Encoding UTF8
    Write-Log "已记录基准: via $($r.NextHop) dev $alias (ifIndex=$($r.ifIndex))"
}

function Restore-Route {
    param($Base)

    # 1) 干掉指向 VPN 网卡的默认路由
    $vpnRoutes = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Where-Object {
            $n = (Get-NetAdapter -InterfaceIndex $_.ifIndex -ErrorAction SilentlyContinue).Name
            $n -and $n -match $VpnAdapterPattern
        }
    foreach ($vr in $vpnRoutes) {
        Write-Log "删除 VPN 默认路由: ifIndex=$($vr.ifIndex) via $($vr.NextHop)"
        Remove-NetRoute -DestinationPrefix '0.0.0.0/0' -InterfaceIndex $vr.ifIndex -Confirm:$false -ErrorAction SilentlyContinue
    }

    # 2) 按基准恢复
    $adapter = Get-NetAdapter -InterfaceIndex $Base.InterfaceIndex -ErrorAction SilentlyContinue
    if (-not $adapter) {
        Write-Log "基准网卡已不存在（ifIndex=$($Base.InterfaceIndex)），请重新 -SaveBaseline"
        return $false
    }

    Remove-NetRoute -DestinationPrefix '0.0.0.0/0' -InterfaceIndex $Base.InterfaceIndex -Confirm:$false -ErrorAction SilentlyContinue
    New-NetRoute -DestinationPrefix '0.0.0.0/0' -InterfaceIndex $Base.InterfaceIndex `
        -NextHop $Base.NextHop -RouteMetric $Base.RouteMetric -ErrorAction SilentlyContinue | Out-Null

    $now = Get-DefaultRoute
    if ($now -and $now.ifIndex -eq $Base.InterfaceIndex) {
        Write-Log "默认路由已恢复: via $($Base.NextHop) dev $($adapter.Name)"
        return $true
    }
    Write-Log "恢复失败，请人工介入"
    return $false
}

function Test-Once {
    $base = Get-Baseline
    if (-not $base) {
        Write-Log "没有基准，请先执行 -SaveBaseline"
        return
    }

    $cur = Get-DefaultRoute
    if (-not $cur) {
        Write-Log "默认路由丢失 → 恢复"
        Restore-Route -Base $base | Out-Null
        return
    }

    if ($cur.ifIndex -eq $base.InterfaceIndex -and $cur.NextHop -eq $base.NextHop) {
        return   # 正常
    }

    $curAlias = (Get-NetAdapter -InterfaceIndex $cur.ifIndex -ErrorAction SilentlyContinue).Name
    Write-Log "默认路由异常: via $($cur.NextHop) dev $curAlias → 恢复为 $($base.NextHop)"
    Restore-Route -Base $base | Out-Null
}

function Show-Status {
    Initialize-WorkDir
    $base = Get-Baseline
    $cur = Get-DefaultRoute
    $curAlias = if ($cur) { (Get-NetAdapter -InterfaceIndex $cur.ifIndex -ErrorAction SilentlyContinue).Name } else { '<无>' }

    Write-Host "基准路由 : $(if ($base) { "via $($base.NextHop) dev $($base.InterfaceAlias)" } else { '<未设置>' })"
    Write-Host "当前路由 : $(if ($cur) { "via $($cur.NextHop) dev $curAlias" } else { '<无>' })"
    $ok = $base -and $cur -and $cur.ifIndex -eq $base.InterfaceIndex -and $cur.NextHop -eq $base.NextHop
    if ($ok) { Write-Host "状态     : 正常" -ForegroundColor Green }
    else     { Write-Host "状态     : 异常（执行 .\UniVPNGuard.ps1 触发一次恢复）" -ForegroundColor Red }

    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Write-Host "计划任务 : $(if ($task) { $task.State } else { '<未安装>' })"
}

# ---------------------------------------------------------------- 入口
function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "需要管理员权限。请用「以管理员身份运行」打开 PowerShell。"
    }
}

if ($SaveBaseline) { Assert-Admin; Save-RouteBaseline; exit 0 }

if ($InstallTask) {
    Initialize-WorkDir
    Assert-Admin
    $self = $MyInvocation.MyCommand.Path
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$self`""
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $repetition = New-ScheduledTaskTrigger -Once -At (Get-Date) `
        -RepetitionInterval (New-TimeSpan -Seconds $IntervalSeconds)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

    Register-ScheduledTask -TaskName $TaskName -Action $action `
        -Trigger @($trigger, $repetition) -Principal $principal -Settings $settings -Force | Out-Null
    Write-Log "已安装计划任务 $TaskName（每 $IntervalSeconds 秒）"
    exit 0
}

if ($RemoveTask) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log "已删除计划任务 $TaskName"
    exit 0
}

if ($Status) { Show-Status; exit 0 }

if ($Loop) {
    Assert-Admin
    Write-Log "进入常驻模式，每 $IntervalSeconds 秒检查一次（Ctrl+C 退出）"
    while ($true) {
        Test-Once
        Start-Sleep -Seconds $IntervalSeconds
    }
}

# 默认行为：跑一次检查
Assert-Admin
Test-Once
