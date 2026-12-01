#Requires -Version 5.1
<#
.SYNOPSIS
    po1fw - 咕咕云腾讯大带宽（po1）防火墙自动加白 Windows PowerShell 主脚本
.DESCRIPTION
    通过 GET 请求调用咕咕云白名单端点，将当前公网 IPv4 加入白名单。
    支持多台机器（逗号分隔）与可选 @槽位 号，内置单实例互斥锁与瞬时网络重试。
#>
param(
    [string]$Tokens = "",
    [int]$DelaySeconds = 0,
    [string]$ApiUrl = "https://www.guguyun.com/cany_tencentecs/firewall/whitelist",
    [string]$ConfPath = "$env:ProgramData\po1fw\po1fw.conf",
    [string]$LogPath = "$env:ProgramData\po1fw\po1fw.log"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Log {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[po1fw $ts] $Message"
    Write-Output $line
    try {
        $dir = Split-Path -Parent $LogPath
        if ($dir -and -not (Test-Path $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        Add-Content -Path $LogPath -Value $line -Encoding UTF8
    } catch {}
}

function Read-ConfTokens {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return "" }
    $items = @()
    foreach ($rawLine in (Get-Content -Path $Path -Encoding UTF8)) {
        $line = $rawLine.Trim()
        if (-not $line -or $line.StartsWith("#")) { continue }
        if ($line -match '^PO1FW_TOKENS\s*=\s*(.+)$') {
            $val = $Matches[1].Trim().Trim('"').Trim("'")
            if ($val) { $items += $val }
        } elseif ($line.StartsWith("ctecsfw_")) {
            $items += $line
        }
    }
    return ($items -join ",")
}

function Parse-TokenEntries {
    param([string]$Raw)
    if (-not $Raw) { return @() }
    $norm = $Raw -replace '[，、;\r\n\t\s\|]+', ','
    $parts = $norm.Split(',') | Where-Object { $_ -ne "" }
    $entries = @()
    foreach ($p in $parts) {
        $at = $p.IndexOf('@')
        if ($at -ge 0) {
            $tok = $p.Substring(0, $at)
            $slot = $p.Substring($at + 1)
        } else {
            $tok = $p
            $slot = ""
        }
        $entries += [PSCustomObject]@{
            Raw   = $p
            Token = $tok
            Slot  = $slot
        }
    }
    return $entries
}

function Invoke-WhitelistGet {
    param([string]$Url)

    $curlCmd = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($curlCmd) {
        $out = & $curlCmd.Source -4 -sS --connect-timeout 10 -m 20 -w "`n%{http_code}" $Url 2>&1
        $rc = $LASTEXITCODE
        $lines = @($out)
        $httpCode = if ($lines.Count -ge 1) { [string]$lines[-1] } else { "" }
        $body = if ($lines.Count -gt 1) { ($lines[0..($lines.Count - 2)] -join "`n") } else { "" }
        return [PSCustomObject]@{
            ExitCode = $rc
            HttpCode = $httpCode.Trim()
            Body     = $body
        }
    }

    # 兜底：无 curl.exe 时回退到 Invoke-WebRequest
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $resp = Invoke-WebRequest -UseBasicParsing -Method Get -Uri $Url -TimeoutSec 20
        return [PSCustomObject]@{
            ExitCode = 0
            HttpCode = [string][int]$resp.StatusCode
            Body     = [string]$resp.Content
        }
    } catch {
        return [PSCustomObject]@{
            ExitCode = 1
            HttpCode = "000"
            Body     = $_.Exception.Message
        }
    }
}

# 单实例互斥锁，防止短时间切网事件并发堆积
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Global\po1fw_mutex", [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

try {
    if ($DelaySeconds -gt 0) {
        Start-Sleep -Seconds $DelaySeconds
    }

    $rawTokens = $Tokens
    if (-not $rawTokens) { $rawTokens = $env:PO1FW_TOKENS }
    if (-not $rawTokens) { $rawTokens = Read-ConfTokens -Path $ConfPath }

    $entries = Parse-TokenEntries -Raw $rawTokens
    if ($entries.Count -eq 0) {
        Write-Log "错误: 未配置有效 ctecsfw_ token"
        exit 1
    }

    $failed = 0
    $idx = 0
    foreach ($entry in $entries) {
        $idx++
        if ($entry.Token -notmatch '^ctecsfw_[A-Za-z0-9_-]+$') {
            Write-Log "#$idx 错误: 无效 token 格式 ($($entry.Raw))"
            $failed = 1
            continue
        }
        if ($entry.Slot -ne "" -and $entry.Slot -notmatch '^\d+$') {
            Write-Log "#$idx 错误: 槽位号必须为非负整数 ($($entry.Raw))"
            $failed = 1
            continue
        }

        $url = "$ApiUrl?token=$([Uri]::EscapeDataString($entry.Token))"
        $pinTag = ""
        if ($entry.Slot -ne "") {
            $url += "&slot=$($entry.Slot)"
            $pinTag = " @$($entry.Slot)"
        }

        $ok = $false
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            $res = Invoke-WhitelistGet -Url $url
            if ($res.ExitCode -eq 0 -and $res.HttpCode -eq "200") {
                try {
                    $json = $res.Body | ConvertFrom-Json
                    if ($json.status -eq 200) {
                        $cidr = if ($json.data -and $json.data.cidr) { $json.data.cidr } else { "unknown" }
                        $action = if ($json.data -and $json.data.action) { $json.data.action } else { "ok" }
                        $mode = if ($json.data -and $json.data.mode) { $json.data.mode } else { "fifo" }
                        Write-Log "#$idx$pinTag OK | IP=$cidr action=$action mode=$mode | $($json.msg)"
                        $ok = $true
                        break
                    } else {
                        Write-Log "#$idx$pinTag FAIL (status=$($json.status)): $($json.msg)"
                        break
                    }
                } catch {}
            }
            Write-Log "#$idx$pinTag WARN ($attempt/3) rc=$($res.ExitCode) http=$($res.HttpCode): $($res.Body)"
            if ($attempt -lt 3) { Start-Sleep -Seconds 3 }
        }
        if (-not $ok) { $failed = 1 }
    }

    exit $failed
} finally {
    try { $mutex.ReleaseMutex() } catch {}
    $mutex.Dispose()
}
