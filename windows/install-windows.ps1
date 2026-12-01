#Requires -Version 5.1
<#
.SYNOPSIS
    po1fw Windows 一键安装 / 卸载脚本
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install-windows.ps1 -Tokens "ctecsfw_xxx"
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install-windows.ps1 -Uninstall
#>
param(
    [string]$Tokens = "",
    [switch]$Uninstall,
    [string]$RawBase = "https://raw.githubusercontent.com/florianjsun/po1fw/main"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$TaskName = "po1fw"
$InstallDir = "$env:ProgramData\po1fw"
$Ps1Path = Join-Path $InstallDir "po1fw.ps1"
$VbsPath = Join-Path $InstallDir "po1fw-hidden.vbs"
$ConfPath = Join-Path $InstallDir "po1fw.conf"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdmin)) {
    Write-Error "请使用【以管理员身份运行】的 PowerShell 执行此脚本。"
    exit 1
}

if ($Uninstall) {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "[po1fw] 已删除计划任务: $TaskName"
    }
    if (Test-Path $InstallDir) {
        Remove-Item -Path $InstallDir -Recurse -Force
        Write-Host "[po1fw] 已删除目录: $InstallDir"
    }
    Write-Host "[po1fw] 卸载完成。"
    exit 0
}

if (-not $Tokens) { $Tokens = $env:PO1FW_TOKENS }
if (-not $Tokens) {
    Write-Error "用法: powershell -ExecutionPolicy Bypass -File install-windows.ps1 -Tokens `"ctecsfw_你的token`""
    exit 1
}

$normTokens = (($Tokens -replace '[，、;\r\n\t\s\|]+', ',').Trim(','))
$items = $normTokens.Split(',') | Where-Object { $_ -ne "" }
if ($items.Count -eq 0) {
    Write-Error "token 不能为空。"
    exit 1
}

foreach ($item in $items) {
    $parts = $item -split '@', 2
    if ($parts[0] -notmatch '^ctecsfw_[A-Za-z0-9_-]+$') {
        Write-Error "无效 token: `"$item`"（须以 ctecsfw_ 开头，且不能包含中文或占位符）"
        exit 1
    }
    if ($parts.Count -eq 2 -and $parts[1] -notmatch '^\d+$') {
        Write-Error "无效槽位号: `"$item`"（@ 后须为非负整数）"
        exit 1
    }
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

Write-Host "[1/3] 安装脚本文件 -> $InstallDir"
$localDir = if ($PSScriptRoot) { $PSScriptRoot } else { "" }
$localPs1 = if ($localDir) { Join-Path $localDir "po1fw.ps1" } else { "" }
$localVbs = if ($localDir) { Join-Path $localDir "po1fw-hidden.vbs" } else { "" }

if ($localPs1 -and (Test-Path $localPs1) -and $localVbs -and (Test-Path $localVbs)) {
    Copy-Item -Path $localPs1 -Destination $Ps1Path -Force
    Copy-Item -Path $localVbs -Destination $VbsPath -Force
} else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri "$RawBase/windows/po1fw.ps1" -OutFile $Ps1Path
    Invoke-WebRequest -UseBasicParsing -Uri "$RawBase/windows/po1fw-hidden.vbs" -OutFile $VbsPath
}

Write-Host "[2/3] 写入配置 -> $ConfPath"
Set-Content -Path $ConfPath -Value "PO1FW_TOKENS=`"$normTokens`"" -Encoding UTF8

Write-Host "[3/3] 注册静默计划任务（每 10 分钟 + 网络连接事件双触发）"
$action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "`"$VbsPath`" -DelaySeconds 3"

$timeTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes 10) `
    -RepetitionDuration (New-TimeSpan -Days 3650)

$cimClass = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
$eventTrigger = New-CimInstance -CimClass $cimClass -ClientOnly
$eventTrigger.Subscription = "<QueryList><Query Id='0' Path='Microsoft-Windows-NetworkProfile/Operational'><Select Path='Microsoft-Windows-NetworkProfile/Operational'>*[System[(EventID=10000)]]</Select></Query></QueryList>"
$eventTrigger.Enabled = $true

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew `
    -StartWhenAvailable

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger @($timeTrigger, $eventTrigger) `
    -Settings $settings `
    -Principal $principal `
    -Description "咕咕云 po1 防火墙白名单自动维护" `
    -Force | Out-Null

Write-Host "提示: 如使用代理软件并开启了全局 TUN，请将 www.guguyun.com 加入直连规则。"
Write-Host "安装完成，立即执行一次验证:"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Ps1Path
