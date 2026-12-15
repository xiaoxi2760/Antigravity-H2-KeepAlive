param(
    [int]$Port = 0,
    [switch]$NoAutoLaunch,
    [switch]$OpenPanel,
    [switch]$InstallShortcutsOnly,
    [string]$InstanceSuffix = ''
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

[System.Windows.Forms.Application]::EnableVisualStyles()

$script:BaseDir = Split-Path -Parent $PSScriptRoot
$script:CmdPath = Join-Path $script:BaseDir 'Antigravity_H2_KeepAlive.cmd'
$script:VbsPath = Join-Path $script:BaseDir 'Antigravity_H2_KeepAlive_托盘版.vbs'
$script:RunnerJs = Join-Path $PSScriptRoot 'run-keepalive-node.cjs'
$script:PluginsInspectJs = Join-Path $PSScriptRoot 'plugins-inspect.mjs'
$script:XamlPath = Join-Path $PSScriptRoot 'panel.xaml'

$script:DataDir = if ($env:LOCALAPPDATA) {
    Join-Path $env:LOCALAPPDATA 'AntigravityH2KeepAlive'
} else {
    Join-Path (Join-Path $HOME '.antigravity-h2-keepalive') 'AntigravityH2KeepAlive'
}
$script:CaCertPath = Join-Path (Join-Path $script:DataDir 'certs') 'ca_cert.pem'
$script:LogPath = Join-Path $script:DataDir 'proxy.log'
$script:StatePath = Join-Path $script:DataDir 'telemetry.json'
$script:SettingsPath = Join-Path $script:DataDir 'ui-settings.json'
$script:SessionPath = Join-Path $script:DataDir 'launcher-session.json'
$script:PluginsCachePath = Join-Path $script:DataDir 'plugins-cache.json'

New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null

function Read-JsonFileSafe {
    param([string]$FilePath)
    if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($FilePath, [System.Text.Encoding]::UTF8)
        if ($raw) { $raw = $raw.TrimStart([char]0xFEFF) }
        if (-not $raw -or -not $raw.Trim()) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Write-JsonFileSafe {
    param([string]$FilePath, $Obj)
    try {
        $dir = Split-Path -Parent $FilePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $json = $Obj | ConvertTo-Json -Depth 6
        $tmp = "$FilePath.tmp"
        [System.IO.File]::WriteAllText($tmp, $json, [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmp -Destination $FilePath -Force
        return $true
    } catch {
        return $false
    }
}

function Find-AntigravityExe {
    if ($env:ANTIGRAVITY_EXE -and (Test-Path -LiteralPath $env:ANTIGRAVITY_EXE)) {
        return $env:ANTIGRAVITY_EXE
    }
    try {
        $proc = Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proc -and $proc.Path -and (Test-Path -LiteralPath $proc.Path)) {
            return $proc.Path
        }
    } catch {}
    $agyNodeCmd = Join-Path $env:APPDATA 'Antigravity\bin\agy-node.cmd'
    if ($env:APPDATA -and (Test-Path -LiteralPath $agyNodeCmd)) {
        try {
            $txt = [System.IO.File]::ReadAllText($agyNodeCmd, [System.Text.Encoding]::UTF8)
            if ($txt -match '"([^"\r\n]+Antigravity\.exe)"') {
                if (Test-Path -LiteralPath $matches[1]) { return $matches[1] }
            }
        } catch {}
    }
    foreach ($candidate in @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\Antigravity.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'),
        (Join-Path $env:ProgramFiles 'Antigravity\Antigravity.exe')
    )) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    foreach ($hive in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )) {
        try {
            $item = Get-ItemProperty $hive -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayIcon -match 'Antigravity\.exe' } |
                Select-Object -First 1
            if ($item -and $item.DisplayIcon) {
                $exe = ($item.DisplayIcon -split ',')[0].Trim('"').Trim()
                if ($exe -and (Test-Path -LiteralPath $exe)) { return $exe }
            }
        } catch {}
    }
    return $null
}

function Install-KeepAliveShortcuts {
    param([string]$AgyExe)
    $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
    $iconLoc = if ($AgyExe -and (Test-Path -LiteralPath $AgyExe)) { "$AgyExe,0" } else { "$env:WINDIR\System32\shell32.dll,13" }
    $targets = @(
        (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Antigravity (H2 KeepAlive).lnk'),
        (Join-Path ([Environment]::GetFolderPath('Programs')) 'Antigravity (H2 KeepAlive).lnk')
    )
    $sh = New-Object -ComObject WScript.Shell
    $created = @()
    foreach ($lnkPath in $targets) {
        $parent = Split-Path -Parent $lnkPath
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $sc = $sh.CreateShortcut($lnkPath)
        $sc.TargetPath = $wscript
        $sc.Arguments = "`"$($script:VbsPath)`""
        $sc.WorkingDirectory = $script:BaseDir
        $sc.IconLocation = $iconLoc
        $sc.Description = '启动 Antigravity 并自动开启 HTTP/2 心跳保活（后台系统托盘）'
        $sc.Save()
        $created += $lnkPath
    }
    return $created
}

if ($InstallShortcutsOnly) {
    $exe = Find-AntigravityExe
    $paths = Install-KeepAliveShortcuts -AgyExe $exe
    Write-Output ($paths -join "`n")
    exit 0
}

# Check required files
foreach ($reqFile in @($script:CmdPath, $script:RunnerJs, $script:XamlPath)) {
    if (-not (Test-Path -LiteralPath $reqFile)) {
        [System.Windows.Forms.MessageBox]::Show(
            "缺少必要组件文件：`n$reqFile",
            'Antigravity HTTP/2 保活控制台',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        exit 1
    }
}

if ($InstanceSuffix) {
    $script:LogPath = Join-Path $script:DataDir ("proxy-" + $InstanceSuffix + ".log")
    $script:StatePath = Join-Path $script:DataDir ("telemetry-" + $InstanceSuffix + ".json")
    $script:SettingsPath = Join-Path $script:DataDir ("ui-settings-" + $InstanceSuffix + ".json")
    $script:PluginsCachePath = Join-Path $script:DataDir ("plugins-cache-" + $InstanceSuffix + ".json")
}

# Load persisted settings
$savedSettings = Read-JsonFileSafe -FilePath $script:SettingsPath
$script:Config = [ordered]@{
    port              = 18765
    pingSec           = 10
    upstream          = 'auto'
    theme             = 'light-sky'
    injectUpstreamEnv = $true
}
if ($savedSettings) {
    if ($savedSettings.port -and [int]$savedSettings.port -ge 1024 -and [int]$savedSettings.port -le 65535) {
        $script:Config.port = [int]$savedSettings.port
    }
    if ($savedSettings.pingSec -and [int]$savedSettings.pingSec -ge 5 -and [int]$savedSettings.pingSec -le 120) {
        $script:Config.pingSec = [int]$savedSettings.pingSec
    }
    if ($savedSettings.upstream -and [string]$savedSettings.upstream -ne '') {
        $script:Config.upstream = [string]$savedSettings.upstream
    }
    if ($savedSettings.theme -and [string]$savedSettings.theme -ne '') {
        $script:Config.theme = [string]$savedSettings.theme
    }
    if ($null -ne $savedSettings.PSObject.Properties['injectUpstreamEnv']) {
        $script:Config.injectUpstreamEnv = [bool]$savedSettings.injectUpstreamEnv
    }
}
if ($Port -gt 0) {
    $script:Config.port = $Port
} elseif ($env:H2_PROXY_PORT -and ([int]$env:H2_PROXY_PORT) -gt 0) {
    $script:Config.port = [int]$env:H2_PROXY_PORT
}

# Named IPC events & Mutex for instant zero-dialog shortcut reactivation
$script:MutexName = "Local\AntigravityH2KeepAliveTrayV2$InstanceSuffix"
$script:EvtOpenName = "Local\AntigravityH2KeepAlive_V2_OpenUI$InstanceSuffix"
$script:EvtLaunchName = "Local\AntigravityH2KeepAlive_V2_LaunchAgy$InstanceSuffix"

$createdNew = $false
$script:Mutex = New-Object System.Threading.Mutex($true, $script:MutexName, [ref]$createdNew)
if (-not $createdNew) {
    $existingOpen = $null
    $existingLaunch = $null
    if ($OpenPanel) {
        if ([System.Threading.EventWaitHandle]::TryOpenExisting($script:EvtOpenName, [ref]$existingOpen)) {
            $null = $existingOpen.Set()
            $existingOpen.Dispose()
        }
    } else {
        $runningAgy = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)
        if ($runningAgy.Count -eq 0 -and [System.Threading.EventWaitHandle]::TryOpenExisting($script:EvtLaunchName, [ref]$existingLaunch)) {
            $null = $existingLaunch.Set()
            $existingLaunch.Dispose()
        } elseif ([System.Threading.EventWaitHandle]::TryOpenExisting($script:EvtOpenName, [ref]$existingOpen)) {
            $null = $existingOpen.Set()
            $existingOpen.Dispose()
        }
    }
    exit 0
}

$script:EvtOpenUI = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $script:EvtOpenName)
$script:EvtLaunchAgy = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $script:EvtLaunchName)

function Find-NodeRuntime {
    param([string]$AgyExe)
    $cmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.Source) {
        return @{ Path = $cmd.Source; UseElectron = $false }
    }
    if ($AgyExe -and (Test-Path -LiteralPath $AgyExe)) {
        return @{ Path = $AgyExe; UseElectron = $true }
    }
    return $null
}

function Test-LocalPortOpen {
    param([int]$TargetPort, [string]$TargetHost = '127.0.0.1', [int]$TimeoutMs = 220)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $client.BeginConnect($TargetHost, $TargetPort, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            $client.EndConnect($ar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Get-DetectedWindowsProxy {
    param([int]$SelfPort = 0)
    foreach ($envName in @('HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy', 'ALL_PROXY', 'all_proxy')) {
        $ev = [Environment]::GetEnvironmentVariable($envName)
        if ($ev -and $ev.Trim()) {
            $s = $ev.Trim()
            if ($s -notmatch '://') { $s = "http://$s" }
            try {
                $u = [Uri]$s
                if ($u.Host -and $u.Port -gt 0 -and -not (($u.Host -eq '127.0.0.1' -or $u.Host -eq 'localhost') -and $u.Port -eq $SelfPort)) {
                    $scheme = if ($u.Scheme -like 'socks*') { 'socks5' } else { 'http' }
                    return "${scheme}://$($u.Host):$($u.Port)"
                }
            } catch {}
        }
    }
    try {
        $reg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        if ($reg -and $reg.ProxyEnable -eq 1 -and $reg.ProxyServer) {
            $raw = ([string]$reg.ProxyServer).Trim()
            if ($raw) {
                $candidate = ''
                if ($raw.Contains('=') -and -not $raw.Contains('://')) {
                    $map = @{}
                    foreach ($part in ($raw -split ';')) {
                        $idx = $part.IndexOf('=')
                        if ($idx -gt 0) {
                            $k = $part.Substring(0, $idx).Trim().ToLowerInvariant()
                            $v = $part.Substring($idx + 1).Trim()
                            if ($v) { $map[$k] = $v }
                        }
                    }
                    if ($map.ContainsKey('https')) { $candidate = "http://$($map['https'])" }
                    elseif ($map.ContainsKey('http')) { $candidate = "http://$($map['http'])" }
                    elseif ($map.ContainsKey('socks')) { $candidate = "socks5://$($map['socks'])" }
                } elseif ($raw -notmatch '://') {
                    $candidate = "http://$raw"
                } else {
                    $candidate = $raw
                }
                if ($candidate) {
                    try {
                        $u = [Uri]$candidate
                        if ($u.Host -and $u.Port -gt 0 -and -not (($u.Host -eq '127.0.0.1' -or $u.Host -eq 'localhost') -and $u.Port -eq $SelfPort)) {
                            $scheme = if ($u.Scheme -like 'socks*') { 'socks5' } else { 'http' }
                            return "${scheme}://$($u.Host):$($u.Port)"
                        }
                    } catch {}
                }
            }
        }
    } catch {}
    return $null
}

function Find-OpenLocalProxyPort {
    foreach ($p in @(7897, 7890, 10809, 10808, 1080)) {
        if (Test-LocalPortOpen -TargetPort $p -TimeoutMs 80) {
            return $p
        }
    }
    return 0
}

function Resolve-EffectiveUpstreamForIdeEnv {
    param([int]$SelfPort)
    if (-not [bool]$script:Config.injectUpstreamEnv) { return $null }

    $cfgUp = ([string]$script:Config.upstream).Trim()
    $rawUrl = $null
    if ($cfgUp -eq 'direct' -or $cfgUp -eq 'none') {
        return $null
    } elseif (-not $cfgUp -or $cfgUp -eq 'auto') {
        $rawUrl = Get-DetectedWindowsProxy -SelfPort $SelfPort
    } else {
        $s = $cfgUp
        if ($s -notmatch '://') { $s = "http://$s" }
        $rawUrl = $s
    }
    if (-not $rawUrl) { return $null }

    try {
        $u = [Uri]$rawUrl
        if (-not $u.Host -or $u.Port -le 0) { return $null }
        if (($u.Host -eq '127.0.0.1' -or $u.Host -eq 'localhost') -and $u.Port -eq $SelfPort) {
            return $null
        }
        if (-not (Test-LocalPortOpen -TargetHost $u.Host -TargetPort $u.Port -TimeoutMs 250)) {
            return $null
        }
        $scheme = if ($u.Scheme -like 'socks*') { 'socks5' } else { 'http' }
        return [PSCustomObject]@{
            Scheme = $scheme
            Host   = $u.Host
            Port   = $u.Port
            Url    = "${scheme}://$($u.Host):$($u.Port)"
        }
    } catch {
        return $null
    }
}

function Merge-NoProxyBypassList {
    param([string]$ExistingValue)
    $items = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($req in @('localhost', '127.0.0.1', '::1')) {
        if ($seen.Add($req)) { $items.Add($req) }
    }
    if ($ExistingValue) {
        foreach ($part in ($ExistingValue -split '[,;]')) {
            $t = $part.Trim()
            if ($t -and $seen.Add($t)) { $items.Add($t) }
        }
    }
    return ($items -join ',')
}

function Launch-AntigravityWithKeepAlive {
    param(
        [string]$AgyExe,
        [int]$TargetPort,
        [string]$CaCert,
        [switch]$ForceRestart
    )
    if (-not $AgyExe -or -not (Test-Path -LiteralPath $AgyExe)) {
        [System.Windows.Forms.MessageBox]::Show(
            '未自动找到 Antigravity.exe，请检查安装目录或设置 ANTIGRAVITY_EXE 环境变量。',
            'Antigravity HTTP/2 保活控制台',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        return $false
    }

    $running = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        if (-not $ForceRestart) {
            $ans = [System.Windows.Forms.MessageBox]::Show(
                "检测到 Antigravity 已在运行（重新拉起才会注入保活代理环境变量）。`n`n是否立即关闭并重启 Antigravity？",
                'Antigravity HTTP/2 保活控制台',
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question
            )
            if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) {
                return $false
            }
        }
        foreach ($p in $running) {
            try { $p.CloseMainWindow() | Out-Null } catch {}
        }
        $deadline = [DateTime]::UtcNow.AddSeconds(3)
        while ([DateTime]::UtcNow -lt $deadline) {
            if (@(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -eq 0) { break }
            Start-Sleep -Milliseconds 200
        }
        if (@(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -gt 0) {
            & taskkill.exe /F /IM Antigravity.exe /T *> $null
            Start-Sleep -Milliseconds 1200
        }
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $AgyExe
    $psi.Arguments = '--remote-debugging-port=0'
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = Split-Path -Parent $AgyExe
    $psi.EnvironmentVariables['AGY_LLM_GATEWAY_PROXY_URL'] = "http://127.0.0.1:$TargetPort"
    $psi.EnvironmentVariables['AGY_LLM_GATEWAY_CA_CERT'] = $CaCert
    $psi.EnvironmentVariables['AGY_CA_CERT'] = $CaCert

    $upEnv = Resolve-EffectiveUpstreamForIdeEnv -SelfPort $TargetPort
    $injectedUpUrl = ''
    if ($upEnv) {
        $bypass = Merge-NoProxyBypassList -ExistingValue $psi.EnvironmentVariables['NO_PROXY']
        $psi.EnvironmentVariables['NO_PROXY'] = $bypass
        $psi.EnvironmentVariables['no_proxy'] = $bypass
        $psi.EnvironmentVariables['ALL_PROXY'] = $upEnv.Url
        $psi.EnvironmentVariables['all_proxy'] = $upEnv.Url
        if ($upEnv.Scheme -eq 'http') {
            $psi.EnvironmentVariables['HTTP_PROXY'] = $upEnv.Url
            $psi.EnvironmentVariables['HTTPS_PROXY'] = $upEnv.Url
            $psi.EnvironmentVariables['http_proxy'] = $upEnv.Url
            $psi.EnvironmentVariables['https_proxy'] = $upEnv.Url
        }
        $injectedUpUrl = $upEnv.Url
    }

    if ($psi.EnvironmentVariables.ContainsKey('ELECTRON_RUN_AS_NODE')) {
        $psi.EnvironmentVariables.Remove('ELECTRON_RUN_AS_NODE')
    }
    $startedProc = [System.Diagnostics.Process]::Start($psi)
    if ($startedProc) {
        $script:ManagedAgyPid = $startedProc.Id
        $script:ManagedLaunchUtc = [DateTime]::UtcNow
        $script:ManagedUpstreamEnvUrl = $injectedUpUrl
        Write-JsonFileSafe -FilePath $script:SessionPath -Obj @{
            agyPid            = $startedProc.Id
            launchedAtUtc     = $script:ManagedLaunchUtc.ToString('o')
            proxyPort         = $TargetPort
            upstreamEnvUrl    = $injectedUpUrl
        } | Out-Null
    }
    return $true
}

$script:AgyExe = Find-AntigravityExe
$script:NodeRuntime = Find-NodeRuntime -AgyExe $script:AgyExe
if (-not $script:NodeRuntime) {
    [System.Windows.Forms.MessageBox]::Show(
        '未找到 node.exe，也未能自动定位 Antigravity.exe。',
        'Antigravity HTTP/2 保活控制台',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}

$script:ProxyProc = $null
$script:ShuttingDown = $false
$script:ExitNotified = $false
$script:HideTipShown = $false
$script:ManagedAgyPid = 0
$script:ManagedLaunchUtc = $null
$script:ManagedUpstreamEnvUrl = ''
$script:ActiveTab = 'overview'
$script:LogFilter = 'all'
$script:LastLogSize = -1L
$script:LastLogMtime = [DateTime]::MinValue
$script:LogClearOffset = 0L
$script:PluginsData = $null
$script:PluginsScanProc = $null
$script:PluginsScanBusy = $false
$script:CliActionProc = $null
$script:CliActionOutput = ''
$script:CliActionLabel = ''
$script:TickCount = 0

$prevSession = Read-JsonFileSafe -FilePath $script:SessionPath
if ($prevSession -and $prevSession.launchedAtUtc) {
    try {
        $script:ManagedLaunchUtc = [DateTime]::Parse($prevSession.launchedAtUtc).ToUniversalTime()
        $script:ManagedAgyPid = [int]$prevSession.agyPid
        if ($prevSession.upstreamEnvUrl) { $script:ManagedUpstreamEnvUrl = [string]$prevSession.upstreamEnvUrl }
    } catch {}
}

function Stop-ProxyProcess {
    $proc = $script:ProxyProc
    $script:ProxyProc = $null
    if ($proc) {
        try {
            if (-not $proc.HasExited) {
                $proc.Kill()
                $proc.WaitForExit(3000) | Out-Null
            }
        } catch {}
        try { $proc.Dispose() } catch {}
    }
}

function Start-ProxyProcess {
    Stop-ProxyProcess
    $script:ExitNotified = $false
    $script:LogClearOffset = 0L
    $script:LastLogSize = -1L

    $pPort = [int]$script:Config.port
    $pPing = [int]$script:Config.pingSec
    $pUp = [string]$script:Config.upstream
    if (-not $pUp) { $pUp = 'auto' }

    if (Test-LocalPortOpen -TargetPort $pPort) {
        return @{ Ok = $false; Reason = "PortInUse" }
    }

    $argList = "`"$($script:RunnerJs)`" `"$($script:CmdPath)`" --log-file `"$($script:LogPath)`" --state-file `"$($script:StatePath)`" --no-launch --port $pPort --ping $pPing --upstream `"$pUp`""

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:NodeRuntime.Path
    $psi.Arguments = $argList
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $script:BaseDir
    if ($script:NodeRuntime.UseElectron) {
        $psi.EnvironmentVariables['ELECTRON_RUN_AS_NODE'] = '1'
    } else {
        if ($psi.EnvironmentVariables.ContainsKey('ELECTRON_RUN_AS_NODE')) {
            $psi.EnvironmentVariables.Remove('ELECTRON_RUN_AS_NODE')
        }
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()
    $script:ProxyProc = $proc

    $deadline = [DateTime]::UtcNow.AddSeconds(8)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($proc.HasExited) { return @{ Ok = $false; Reason = "Exited" } }
        if (Test-LocalPortOpen -TargetPort $pPort) { return @{ Ok = $true; Reason = "OK" } }
        Start-Sleep -Milliseconds 120
    }
    $ok = Test-LocalPortOpen -TargetPort $pPort
    return @{ Ok = $ok; Reason = $(if ($ok) { "OK" } else { "Timeout" }) }
}

# Build WPF Application + Window
$script:WpfApp = New-Object System.Windows.Application
$script:WpfApp.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

$xamlText = [System.IO.File]::ReadAllText($script:XamlPath, [System.Text.Encoding]::UTF8)
$xmlReader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlText))
$script:Window = [System.Windows.Markup.XamlReader]::Load($xmlReader)

# DWM Dark Border Helper
try {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AgyDwmNative {
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
}
"@ -ErrorAction SilentlyContinue
} catch {}

function Set-DwmThemeMode {
    param([bool]$IsDark)
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:Window)
        if ($helper.Handle -ne [IntPtr]::Zero) {
            $val = if ($IsDark) { 1 } else { 0 }
            [AgyDwmNative]::DwmSetWindowAttribute($helper.Handle, 20, [ref]$val, 4) | Out-Null
        }
    } catch {}
}

$script:Window.add_SourceInitialized({
    $isDark = $false
    if ($script:CurrentTheme) { $isDark = [bool]$script:CurrentTheme.isDark }
    Set-DwmThemeMode -IsDark $isDark
})

# Extract Antigravity icon cleanly for Window + Tray
$script:TrayIconObj = [System.Drawing.SystemIcons]::Shield
if ($script:AgyExe -and (Test-Path -LiteralPath $script:AgyExe)) {
    try {
        $script:TrayIconObj = [System.Drawing.Icon]::ExtractAssociatedIcon($script:AgyExe)
        $bmpSrc = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon(
            $script:TrayIconObj.Handle,
            [System.Windows.Int32Rect]::Empty,
            [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions()
        )
        $script:Window.Icon = $bmpSrc
    } catch {}
}

# Bind XAML elements
$ui = @{}
foreach ($name in @(
    'StatusBadge', 'StatusDot', 'StatusBadgeText', 'BtnMin', 'BtnClose',
    'TabBtnOverview', 'TabBtnPlugins', 'TabBtnLogs', 'HeroToast',
    'BtnThemeSky', 'BtnThemeWarm', 'BtnThemeMint', 'BtnThemeLavender', 'BtnThemeSlate', 'TxtThemeName',
    'PageOverview', 'PagePlugins', 'PageLogs',
    'HeroDot', 'HeroTitle', 'HeroSubTitle', 'HeroAgyStatus',
    'BtnLaunchAgy', 'BtnRestartProxy', 'BtnToggleProxy',
    'StatPingValue', 'StatPingSub', 'SparkCanvas', 'PingSparkline',
    'StatReqValue', 'StatReqSub', 'StatReconnectSub',
    'StatUpstreamDot', 'StatUpstreamValue', 'StatUpstreamSub', 'BtnTestUpstream',
    'StatGatewayValue', 'StatGatewaySub', 'StatOriginSub',
    'InputPort', 'InputPingSec', 'InputUpstream',
    'BtnPing10', 'BtnPing15', 'BtnPing20', 'BtnUpAuto', 'BtnUp7897', 'BtnUpDirect', 'BtnSaveApply',
    'ChkInjectUpstreamEnv', 'ChkAutoStartTray', 'BtnCreateShortcuts', 'BtnOpenDataDir', 'BtnOpenScriptDir',
    'TxtPluginSummary', 'InputPluginSearch', 'BtnRefreshPlugins', 'BtnOpenPluginsDir', 'BtnOpenPluginDataDir',
    'PluginToastBorder', 'PluginToastText', 'PluginsListHost',
    'BtnLogFilterAll', 'BtnLogFilterPing', 'BtnLogFilterReq', 'BtnLogFilterErr',
    'ChkLogAutoScroll', 'BtnClearLogView', 'BtnOpenLogFile', 'TxtLogViewer'
)) {
    $ui[$name] = $script:Window.FindName($name)
}

$script:Themes = @{
    'light-sky' = @{
        label = '晴空浅白'; isDark = $false
        brushes = @{
            BgCanvasBrush = '#F3F6FB'; BgHeaderBrush = '#FFFFFF'; BgCardBrush = '#FFFFFF'; BgCardAltBrush = '#EDF2F8'
            BgInputBrush = '#F8FAFC'; BgLogBrush = '#F8FAFC'; BorderSubtleBrush = '#E2E8F0'; BorderStrongBrush = '#CBD5E1'
            TextPrimaryBrush = '#0F172A'; TextSecondaryBrush = '#475569'; TextMutedBrush = '#64748B'; TextLogBrush = '#1E293B'
            BtnBgBrush = '#EEF2F7'; BtnHoverBrush = '#E2E8F0'; BtnPressedBrush = '#CBD5E1'; BtnTextBrush = '#1E293B'; ChipBgBrush = '#F1F5F9'
            AccentBrush = '#0284C7'; AccentHoverBrush = '#0EA5E9'; AccentPressedBrush = '#0369A1'; AccentBorderBrush = '#0284C7'; AccentTextBrush = '#FFFFFF'
            BadgeH2BgBrush = '#E0F2FE'; BadgeH2TextBrush = '#0369A1'; TabActiveBgBrush = '#FFFFFF'; TabActiveTextBrush = '#0F172A'
            SparkStrokeBrush = '#0284C7'; ScrollThumbBrush = '#CBD5E1'; WinHoverBgBrush = '#F1F5F9'
            CheckboxBgBrush = '#FFFFFF'; CheckboxBorderBrush = '#CBD5E1'
        }
        sem = @{
            okDot = '#10B981'; okBg = '#ECFDF5'; okBd = '#A7F3D0'; okFg = '#047857'
            warnDot = '#F59E0B'; warnBg = '#FFFBEB'; warnBd = '#FDE68A'; warnFg = '#B45309'
            errDot = '#E11D48'; errBg = '#FFF1F2'; errBd = '#FECDD3'; errFg = '#BE123C'
            infoDot = '#0284C7'; infoBg = '#E0F2FE'; infoBd = '#BAE6FD'; infoFg = '#0369A1'
            mcpBg = '#EEF2FF'; mcpBd = '#C7D2FE'; mcpFg = '#4338CA'
            mutedBg = '#F1F5F9'; mutedBd = '#E2E8F0'; mutedFg = '#475569'
        }
    }
    'light-warm' = @{
        label = '晨光暖杏'; isDark = $false
        brushes = @{
            BgCanvasBrush = '#F9F6F2'; BgHeaderBrush = '#FFFFFF'; BgCardBrush = '#FFFFFF'; BgCardAltBrush = '#F3EDE6'
            BgInputBrush = '#FCFBF9'; BgLogBrush = '#FCFBF9'; BorderSubtleBrush = '#E8DFD5'; BorderStrongBrush = '#D6C9BB'
            TextPrimaryBrush = '#1C1917'; TextSecondaryBrush = '#57534E'; TextMutedBrush = '#78716C'; TextLogBrush = '#292524'
            BtnBgBrush = '#F5EFE8'; BtnHoverBrush = '#EAE0D5'; BtnPressedBrush = '#DDD0C1'; BtnTextBrush = '#292524'; ChipBgBrush = '#F7F2EC'
            AccentBrush = '#C94A32'; AccentHoverBrush = '#DF5B42'; AccentPressedBrush = '#A83923'; AccentBorderBrush = '#C94A32'; AccentTextBrush = '#FFFFFF'
            BadgeH2BgBrush = '#FFEDD5'; BadgeH2TextBrush = '#C2410C'; TabActiveBgBrush = '#FFFFFF'; TabActiveTextBrush = '#1C1917'
            SparkStrokeBrush = '#EA580C'; ScrollThumbBrush = '#D6C9BB'; WinHoverBgBrush = '#F5EFE8'
            CheckboxBgBrush = '#FFFFFF'; CheckboxBorderBrush = '#D6C9BB'
        }
        sem = @{
            okDot = '#16A34A'; okBg = '#F0FDF4'; okBd = '#BBF7D0'; okFg = '#15803D'
            warnDot = '#D97706'; warnBg = '#FFFBEB'; warnBd = '#FDE68A'; warnFg = '#B45309'
            errDot = '#DC2626'; errBg = '#FEF2F2'; errBd = '#FECACA'; errFg = '#B91C1C'
            infoDot = '#EA580C'; infoBg = '#FFF7ED'; infoBd = '#FED7AA'; infoFg = '#C2410C'
            mcpBg = '#FEF3C7'; mcpBd = '#FDE68A'; mcpFg = '#92400E'
            mutedBg = '#F5F5F4'; mutedBd = '#E7E5E4'; mutedFg = '#57534E'
        }
    }
    'light-mint' = @{
        label = '浅雾青瓷'; isDark = $false
        brushes = @{
            BgCanvasBrush = '#F1F7F5'; BgHeaderBrush = '#FFFFFF'; BgCardBrush = '#FFFFFF'; BgCardAltBrush = '#E6F1EE'
            BgInputBrush = '#F7FBFA'; BgLogBrush = '#F7FBFA'; BorderSubtleBrush = '#D7E7E2'; BorderStrongBrush = '#BDD5CE'
            TextPrimaryBrush = '#0F2420'; TextSecondaryBrush = '#44635C'; TextMutedBrush = '#64857D'; TextLogBrush = '#16332D'
            BtnBgBrush = '#EAF3F0'; BtnHoverBrush = '#DCEAE5'; BtnPressedBrush = '#CBE0D9'; BtnTextBrush = '#13302A'; ChipBgBrush = '#EFF6F4'
            AccentBrush = '#0D9488'; AccentHoverBrush = '#14B8A6'; AccentPressedBrush = '#0F766E'; AccentBorderBrush = '#0D9488'; AccentTextBrush = '#FFFFFF'
            BadgeH2BgBrush = '#CCFBF1'; BadgeH2TextBrush = '#0F766E'; TabActiveBgBrush = '#FFFFFF'; TabActiveTextBrush = '#0F2420'
            SparkStrokeBrush = '#0D9488'; ScrollThumbBrush = '#BDD5CE'; WinHoverBgBrush = '#EAF3F0'
            CheckboxBgBrush = '#FFFFFF'; CheckboxBorderBrush = '#BDD5CE'
        }
        sem = @{
            okDot = '#10B981'; okBg = '#ECFDF5'; okBd = '#A7F3D0'; okFg = '#047857'
            warnDot = '#F59E0B'; warnBg = '#FFFBEB'; warnBd = '#FDE68A'; warnFg = '#B45309'
            errDot = '#E11D48'; errBg = '#FFF1F2'; errBd = '#FECDD3'; errFg = '#BE123C'
            infoDot = '#0D9488'; infoBg = '#CCFBF1'; infoBd = '#99F6E4'; infoFg = '#0F766E'
            mcpBg = '#E0F2FE'; mcpBd = '#BAE6FD'; mcpFg = '#0369A1'
            mutedBg = '#EFF6F4'; mutedBd = '#D7E7E2'; mutedFg = '#44635C'
        }
    }
    'light-lavender' = @{
        label = '丁香浅紫'; isDark = $false
        brushes = @{
            BgCanvasBrush = '#F5F3FA'; BgHeaderBrush = '#FFFFFF'; BgCardBrush = '#FFFFFF'; BgCardAltBrush = '#EDEAF6'
            BgInputBrush = '#FAF9FD'; BgLogBrush = '#FAF9FD'; BorderSubtleBrush = '#E2DDF0'; BorderStrongBrush = '#CCC4E3'
            TextPrimaryBrush = '#1E1B2E'; TextSecondaryBrush = '#524C6B'; TextMutedBrush = '#756F91'; TextLogBrush = '#2B2640'
            BtnBgBrush = '#EFEBF8'; BtnHoverBrush = '#E3DCF3'; BtnPressedBrush = '#D4C9EC'; BtnTextBrush = '#27223B'; ChipBgBrush = '#F4F1FA'
            AccentBrush = '#7C3AED'; AccentHoverBrush = '#8B5CF6'; AccentPressedBrush = '#6D28D9'; AccentBorderBrush = '#7C3AED'; AccentTextBrush = '#FFFFFF'
            BadgeH2BgBrush = '#EDE9FE'; BadgeH2TextBrush = '#6D28D9'; TabActiveBgBrush = '#FFFFFF'; TabActiveTextBrush = '#1E1B2E'
            SparkStrokeBrush = '#7C3AED'; ScrollThumbBrush = '#CCC4E3'; WinHoverBgBrush = '#F1EEF9'
            CheckboxBgBrush = '#FFFFFF'; CheckboxBorderBrush = '#CCC4E3'
        }
        sem = @{
            okDot = '#10B981'; okBg = '#ECFDF5'; okBd = '#A7F3D0'; okFg = '#047857'
            warnDot = '#F59E0B'; warnBg = '#FFFBEB'; warnBd = '#FDE68A'; warnFg = '#B45309'
            errDot = '#E11D48'; errBg = '#FFF1F2'; errBd = '#FECDD3'; errFg = '#BE123C'
            infoDot = '#7C3AED'; infoBg = '#EDE9FE'; infoBd = '#DDD6FE'; infoFg = '#6D28D9'
            mcpBg = '#E0E7FF'; mcpBd = '#C7D2FE'; mcpFg = '#4338CA'
            mutedBg = '#F4F1FA'; mutedBd = '#E2DDF0'; mutedFg = '#524C6B'
        }
    }
    'dark-slate' = @{
        label = '深夜石板'; isDark = $true
        brushes = @{
            BgCanvasBrush = '#161B22'; BgHeaderBrush = '#1B212A'; BgCardBrush = '#1F2630'; BgCardAltBrush = '#262F3B'
            BgInputBrush = '#131820'; BgLogBrush = '#11161D'; BorderSubtleBrush = '#303947'; BorderStrongBrush = '#3E495B'
            TextPrimaryBrush = '#E6EDF3'; TextSecondaryBrush = '#9AA6B8'; TextMutedBrush = '#768396'; TextLogBrush = '#D2DCE8'
            BtnBgBrush = '#28313E'; BtnHoverBrush = '#323D4D'; BtnPressedBrush = '#202732'; BtnTextBrush = '#E6EDF3'; ChipBgBrush = '#232B37'
            AccentBrush = '#3B82F6'; AccentHoverBrush = '#60A5FA'; AccentPressedBrush = '#2563EB'; AccentBorderBrush = '#3B82F6'; AccentTextBrush = '#FFFFFF'
            BadgeH2BgBrush = '#1E3A5F'; BadgeH2TextBrush = '#93C5FD'; TabActiveBgBrush = '#313B4A'; TabActiveTextBrush = '#F0F6FC'
            SparkStrokeBrush = '#60A5FA'; ScrollThumbBrush = '#445063'; WinHoverBgBrush = '#2B3442'
            CheckboxBgBrush = '#131820'; CheckboxBorderBrush = '#445063'
        }
        sem = @{
            okDot = '#3FB950'; okBg = '#142921'; okBd = '#23533B'; okFg = '#7EE787'
            warnDot = '#D29922'; warnBg = '#2B2214'; warnBd = '#6E4C1B'; warnFg = '#F2CC60'
            errDot = '#F85149'; errBg = '#2D1719'; errBd = '#73262A'; errFg = '#FFA198'
            infoDot = '#58A6FF'; infoBg = '#17283D'; infoBd = '#264F78'; infoFg = '#93C5FD'
            mcpBg = '#1E2544'; mcpBd = '#3B4882'; mcpFg = '#B4C6FC'
            mutedBg = '#242C38'; mutedBd = '#353F4E'; mutedFg = '#9AA6B8'
        }
    }
}

$script:CurrentTheme = $script:Themes['light-sky']
$script:LastToastKind = 'info'

function Update-TabButtonsAppearance {
    $bc = New-Object System.Windows.Media.BrushConverter
    $b = $script:CurrentTheme.brushes
    foreach ($pair in @(
        @('overview', $ui.TabBtnOverview),
        @('plugins', $ui.TabBtnPlugins),
        @('logs', $ui.TabBtnLogs)
    )) {
        $isActive = ($pair[0] -eq $script:ActiveTab)
        $btn = $pair[1]
        if ($isActive) {
            $btn.Background = $bc.ConvertFromString($b.TabActiveBgBrush)
            $btn.Foreground = $bc.ConvertFromString($b.TabActiveTextBrush)
            $btn.FontWeight = [System.Windows.FontWeights]::SemiBold
        } else {
            $btn.Background = [System.Windows.Media.Brushes]::Transparent
            $btn.Foreground = $bc.ConvertFromString($b.TextSecondaryBrush)
            $btn.FontWeight = [System.Windows.FontWeights]::Normal
        }
    }
}

function Update-LogFilterAppearance {
    $bc = New-Object System.Windows.Media.BrushConverter
    $b = $script:CurrentTheme.brushes
    foreach ($pair in @(
        @('all', $ui.BtnLogFilterAll),
        @('ping', $ui.BtnLogFilterPing),
        @('req', $ui.BtnLogFilterReq),
        @('err', $ui.BtnLogFilterErr)
    )) {
        $btn = $pair[1]
        if ($pair[0] -eq $script:LogFilter) {
            $btn.Background = $bc.ConvertFromString($b.AccentBrush)
            $btn.Foreground = $bc.ConvertFromString($b.AccentTextBrush)
        } else {
            $btn.Background = $bc.ConvertFromString($b.ChipBgBrush)
            $btn.Foreground = $bc.ConvertFromString($b.TextSecondaryBrush)
        }
    }
}

function Apply-Theme {
    param([string]$ThemeId, [switch]$Persist, [switch]$Initial)
    if (-not $script:Themes.ContainsKey($ThemeId)) { $ThemeId = 'light-sky' }
    $theme = $script:Themes[$ThemeId]
    $script:CurrentTheme = $theme
    $script:Config.theme = $ThemeId

    $bc = New-Object System.Windows.Media.BrushConverter
    foreach ($entry in $theme.brushes.GetEnumerator()) {
        $script:Window.Resources[$entry.Key] = $bc.ConvertFromString($entry.Value)
    }

    $ringColor = if ($theme.isDark) { '#F8FAFC' } else { '#0F172A' }
    $idleRing = $theme.brushes.BorderStrongBrush
    foreach ($pair in @(
        @('light-sky', $ui.BtnThemeSky),
        @('light-warm', $ui.BtnThemeWarm),
        @('light-mint', $ui.BtnThemeMint),
        @('light-lavender', $ui.BtnThemeLavender),
        @('dark-slate', $ui.BtnThemeSlate)
    )) {
        $btn = $pair[1]
        if ($pair[0] -eq $ThemeId) {
            $btn.BorderBrush = $bc.ConvertFromString($ringColor)
            $btn.BorderThickness = [System.Windows.Thickness]::new(2)
        } else {
            $btn.BorderBrush = $bc.ConvertFromString($idleRing)
            $btn.BorderThickness = [System.Windows.Thickness]::new(1)
        }
    }
    $ui.TxtThemeName.Text = $theme.label
    Set-DwmThemeMode -IsDark ([bool]$theme.isDark)

    Update-TabButtonsAppearance
    Update-LogFilterAppearance
    if ($ui.HeroToast.Text) {
        Show-HeroToast -Message $ui.HeroToast.Text -Kind $script:LastToastKind
    }

    if (-not $Initial) {
        Update-UpstreamProbe
        Refresh-AllStatus
        if ($script:PluginsData) { Render-PluginsList }
    }
    if ($Persist) {
        Write-JsonFileSafe -FilePath $script:SettingsPath -Obj $script:Config | Out-Null
        Show-HeroToast -Message "已切换配色主题：$($theme.label)" -Kind 'ok'
    }
}

function Show-HeroToast {
    param([string]$Message, [string]$Kind = 'info')
    $script:LastToastKind = $Kind
    $sem = $script:CurrentTheme.sem
    $hex = switch ($Kind) {
        'ok'   { $sem.okFg }
        'warn' { $sem.warnFg }
        'err'  { $sem.errFg }
        default { $sem.infoFg }
    }
    $ui.HeroToast.Text = $Message
    $ui.HeroToast.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($hex)
}

function Show-PluginToast {
    param([string]$Message, [switch]$IsError)
    if (-not $Message) {
        $ui.PluginToastBorder.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }
    $sem = $script:CurrentTheme.sem
    $bc = New-Object System.Windows.Media.BrushConverter
    if ($IsError) {
        $ui.PluginToastBorder.Background = $bc.ConvertFromString($sem.errBg)
        $ui.PluginToastBorder.BorderBrush = $bc.ConvertFromString($sem.errBd)
        $ui.PluginToastText.Foreground = $bc.ConvertFromString($sem.errFg)
    } else {
        $ui.PluginToastBorder.Background = $bc.ConvertFromString($sem.infoBg)
        $ui.PluginToastBorder.BorderBrush = $bc.ConvertFromString($sem.infoBd)
        $ui.PluginToastText.Foreground = $bc.ConvertFromString($sem.infoFg)
    }
    $ui.PluginToastText.Text = $Message
    $ui.PluginToastBorder.Visibility = [System.Windows.Visibility]::Visible
}

function Switch-Tab {
    param([string]$TabName)
    $script:ActiveTab = $TabName

    $ui.PageOverview.Visibility = if ($TabName -eq 'overview') { 'Visible' } else { 'Collapsed' }
    $ui.PagePlugins.Visibility = if ($TabName -eq 'plugins') { 'Visible' } else { 'Collapsed' }
    $ui.PageLogs.Visibility = if ($TabName -eq 'logs') { 'Visible' } else { 'Collapsed' }

    Update-TabButtonsAppearance

    if ($TabName -eq 'plugins' -and -not $script:PluginsData -and -not $script:PluginsScanBusy) {
        Start-PluginsScan
    }
    if ($TabName -eq 'logs') {
        Refresh-LogViewer -Force
    }
}

function Show-ControlPanel {
    if (-not $script:Window.IsVisible) {
        $script:Window.Show()
    }
    if ($script:Window.WindowState -eq [System.Windows.WindowState]::Minimized) {
        $script:Window.WindowState = [System.Windows.WindowState]::Normal
    }
    $script:Window.Activate() | Out-Null
    $script:Window.Topmost = $true
    $script:Window.Topmost = $false
    $script:Window.Focus() | Out-Null
    Refresh-AllStatus
    if ($script:ActiveTab -eq 'plugins') {
        Start-PluginsScan
    } elseif ($script:ActiveTab -eq 'logs') {
        Refresh-LogViewer -Force
    }
}

function Test-AutoStartEnabled {
    try {
        $val = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AntigravityH2KeepAlive' -ErrorAction SilentlyContinue).'AntigravityH2KeepAlive'
        return ($null -ne $val -and "$val" -ne '')
    } catch {
        return $false
    }
}

function Set-AutoStartEnabled {
    param([bool]$Enabled)
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if ($Enabled) {
        if (-not (Test-Path -LiteralPath $runKey)) {
            New-Item -Path $runKey -Force | Out-Null
        }
        $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
        $cmdVal = "`"$wscript`" `"$($script:VbsPath)`" --no-launch"
        Set-ItemProperty -Path $runKey -Name 'AntigravityH2KeepAlive' -Value $cmdVal
    } else {
        Remove-ItemProperty -Path $runKey -Name 'AntigravityH2KeepAlive' -ErrorAction SilentlyContinue
    }
}

function Update-UpstreamProbe {
    $pPort = [int]$script:Config.port
    $cfgUp = [string]$script:Config.upstream
    $displayTarget = $cfgUp
    $probeHost = ''
    $probePort = 0
    $openHintPort = 0

    if (-not $cfgUp -or $cfgUp -eq 'auto') {
        $det = Get-DetectedWindowsProxy -SelfPort $pPort
        if ($det) {
            $displayTarget = $det -replace '^https?://', ''
            if ($det -match '://([^:]+):(\d+)') {
                $probeHost = $matches[1]; $probePort = [int]$matches[2]
            }
        } else {
            $displayTarget = '直连 / TUN 自动跟随'
            $openHintPort = Find-OpenLocalProxyPort
        }
    } elseif ($cfgUp -eq 'direct' -or $cfgUp -eq 'none') {
        $displayTarget = '直连模式'
    } elseif ($cfgUp -match '^(?:(?:https?|socks5?)://)?([^:/]+):(\d+)') {
        $displayTarget = "$($matches[1]):$($matches[2])"
        $probeHost = $matches[1]; $probePort = [int]$matches[2]
    }

    $ui.StatUpstreamValue.Text = $displayTarget
    $bc = New-Object System.Windows.Media.BrushConverter
    $sem = $script:CurrentTheme.sem
    if ($probeHost -and $probePort -gt 0) {
        if (Test-LocalPortOpen -TargetHost $probeHost -TargetPort $probePort -TimeoutMs 250) {
            $ui.StatUpstreamDot.Fill = $bc.ConvertFromString($sem.okDot)
            $ui.StatUpstreamSub.Text = "端口 $probePort TCP 可达"
        } else {
            $ui.StatUpstreamDot.Fill = $bc.ConvertFromString($sem.errDot)
            $ui.StatUpstreamSub.Text = "端口 $probePort 不可达，请检查代理"
        }
    } else {
        $ui.StatUpstreamDot.Fill = $bc.ConvertFromString($sem.infoDot)
        $ui.StatUpstreamSub.Text = if ($openHintPort -gt 0) {
            "系统代理未开（检测到本机 :$openHintPort 在线）"
        } else {
            '直接出站 / 自动跟随 TUN 网卡'
        }
    }
}

function Update-Sparkline {
    param($History)
    if (-not $History -or $History.Count -lt 2) {
        $ui.PingSparkline.Points = [System.Windows.Media.PointCollection]::Parse('0,18 160,18')
        return
    }
    $w = $ui.SparkCanvas.ActualWidth
    if ($w -lt 40) { $w = 165 }
    $h = 20.0
    $vals = @($History | ForEach-Object { [double]$_ })
    $min = ($vals | Measure-Object -Minimum).Minimum
    $max = ($vals | Measure-Object -Maximum).Maximum
    if (($max - $min) -lt 20) {
        $max = $min + 20
    }
    $pts = New-Object System.Windows.Media.PointCollection
    $n = $vals.Count
    for ($i = 0; $i -lt $n; $i++) {
        $x = [Math]::Round(($i / [double]($n - 1)) * $w, 1)
        $norm = ($vals[$i] - $min) / ($max - $min)
        $y = [Math]::Round($h - ($norm * ($h - 4)) - 2, 1)
        $pts.Add([System.Windows.Point]::new($x, $y))
    }
    $ui.PingSparkline.Points = $pts
}

function Stop-ExternalLegacyKeepAlive {
    param([int]$TargetPort)
    try {
        $procs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessId -ne $PID -and (
                ($_.Name -match '^(powershell|pwsh)\.exe$' -and $_.CommandLine -match 'keepalive-tray\.ps1') -or
                ($_.Name -eq 'node.exe' -and $_.CommandLine -match 'Antigravity_H2_KeepAlive\.cmd')
            )
        }
        foreach ($p in $procs) {
            try { Stop-Process -Id ([int]$p.ProcessId) -Force -ErrorAction SilentlyContinue } catch {}
        }
    } catch {}
    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (-not (Test-LocalPortOpen -TargetPort $TargetPort -TimeoutMs 150)) { return $true }
        Start-Sleep -Milliseconds 150
    }
    return (-not (Test-LocalPortOpen -TargetPort $TargetPort -TimeoutMs 150))
}

function Read-TelemetryFromProxyLog {
    param([string]$FilePath, [int]$TargetPort)
    if (-not (Test-Path -LiteralPath $FilePath)) { return $null }
    try {
        $fs = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $startPos = [Math]::Max(0L, $fs.Length - 49152L)
            $null = $fs.Seek($startPos, [System.IO.SeekOrigin]::Begin)
            $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
            $raw = $sr.ReadToEnd()
            $sr.Dispose()
        } finally {
            $fs.Dispose()
        }
        $lines = @($raw -split "`r?`n")
        $history = New-Object System.Collections.Generic.List[int]
        $lastPing = $null
        $streams = 0
        $req = 0; $ok = 0; $err = 0; $rec = 0
        $status = 'listening'
        $lastEvent = "已监听 127.0.0.1:$TargetPort（外部托管中）"
        $origin = ''
        $pingSec = [int]$script:Config.pingSec
        foreach ($line in $lines) {
            if ($line -match '心跳间隔\s*:\s*每\s*(\d+)\s*秒') { $pingSec = [int]$matches[1] }
            elseif ($line -match '\[H2\]\s*已连接\s+([^\s(]+)') { $status = 'connected'; $origin = $matches[1] }
            elseif ($line -match '\[H2\]\s*♥?\s*PING ACK\s+([^\s(]+)\s+\((\d+)ms,\s*活跃流=(\d+)\)') {
                $status = 'connected'
                $origin = $matches[1]
                $lastPing = [int]$matches[2]
                $streams = [int]$matches[3]
                $history.Add($lastPing)
                $lastEvent = "PING ACK ${lastPing}ms · 活跃流 $streams"
            } elseif ($line -match '\[REQ\]') {
                $req++
                $lastEvent = ($line -replace '^\[[^\]]+\]\s*', '')
            } elseif ($line -match '\[OK \]') {
                $ok++
                $lastEvent = ($line -replace '^\[[^\]]+\]\s*', '')
            } elseif ($line -match 'PING 超时|PING 失败|\[ERR\]|会话异常') {
                $status = 'warning'
                if ($line -match 'PING 超时|\[ERR\]') { $err++ }
                if ($line -match '销毁死连接|会话异常') { $rec++ }
                $lastEvent = ($line -replace '^\[[^\]]+\]\s*', '')
            }
        }
        $tailHist = if ($history.Count -gt 24) { @($history[($history.Count - 24)..($history.Count - 1)]) } else { @($history) }
        return [PSCustomObject]@{
            pid = 0
            status = $status
            port = $TargetPort
            pingIntervalSec = $pingSec
            activeOrigin = $origin
            lastPingMs = $lastPing
            activeStreams = $streams
            totalRequests = $req
            okRequests = $ok
            errRequests = $err
            reconnectCount = $rec
            lastEvent = $lastEvent
            pingHistory = $tailHist
        }
    } catch {
        return $null
    }
}

function Refresh-AllStatus {
    $bc = New-Object System.Windows.Media.BrushConverter
    $pPort = [int]$script:Config.port
    $proxyExited = ($null -ne $script:ProxyProc -and $script:ProxyProc.HasExited)
    $proxyRunning = ($null -ne $script:ProxyProc -and -not $proxyExited)
    $externalListening = $false
    if (-not $proxyRunning) {
        $externalListening = (Test-LocalPortOpen -TargetPort $pPort -TimeoutMs 120)
    }

    $t = $null
    if ($proxyRunning) {
        $t = Read-JsonFileSafe -FilePath $script:StatePath
        if ($t -and $t.pid) {
            $tp = Get-Process -Id ([int]$t.pid) -ErrorAction SilentlyContinue
            if (-not $tp) { $t = $null }
        }
    }
    if (-not $t -and ($proxyRunning -or $externalListening)) {
        $t = Read-TelemetryFromProxyLog -FilePath $script:LogPath -TargetPort $pPort
    }

    if ($proxyExited -and -not $script:ExitNotified -and -not $externalListening) {
        $script:ExitNotified = $true
        $script:NotifyIcon.ShowBalloonTip(
            4000,
            'Antigravity H2 保活已停止',
            '后台代理进程已退出，双击托盘图标可查看实时日志或重启。',
            [System.Windows.Forms.ToolTipIcon]::Warning
        )
    }

    $sem = $script:CurrentTheme.sem
    $tb = $script:CurrentTheme.brushes
    $ui.StatGatewayValue.Text = "127.0.0.1:$pPort"
    if (Test-Path -LiteralPath $script:CaCertPath) {
        $ui.StatGatewaySub.Text = 'CA 证书已就绪'
        $ui.StatGatewaySub.Foreground = $bc.ConvertFromString($sem.okFg)
    } else {
        $ui.StatGatewaySub.Text = '启动代理后自动生成 CA'
        $ui.StatGatewaySub.Foreground = $bc.ConvertFromString($sem.warnFg)
    }

    if ($proxyRunning -or $externalListening) {
        $ui.BtnToggleProxy.Content = if ($proxyRunning) { '停止代理' } else { '接管代理' }
        $modeTag = if ($externalListening) { '（外部/旧版托盘托管中）' } else { '' }
        $statusStr = if ($t -and $t.status) { [string]$t.status } else { 'listening' }
        if ($statusStr -eq 'warning') {
            $dotHex = $sem.warnDot; $bgHex = $sem.warnBg; $bdHex = $sem.warnBd; $fgHex = $sem.warnFg
            $badgeText = "127.0.0.1:$pPort · 出现波动"
            $heroText = "HTTP/2 保活运行中$modeTag（节点有抖动）"
            $trayTip = "Antigravity H2 保活: 连接出现波动"
        } elseif ($statusStr -eq 'connected') {
            $dotHex = $sem.okDot; $bgHex = $sem.okBg; $bdHex = $sem.okBd; $fgHex = $sem.okFg
            $pingTag = if ($t -and $null -ne $t.lastPingMs) { "$($t.lastPingMs)ms" } else { 'H2 已连接' }
            $badgeText = "127.0.0.1:$pPort · $pingTag"
            $heroText = "HTTP/2 保活运行中$modeTag"
            $trayTip = "Antigravity H2 保活 ($pingTag)"
        } else {
            $dotHex = $sem.infoDot; $bgHex = $sem.infoBg; $bdHex = $sem.infoBd; $fgHex = $sem.infoFg
            $badgeText = "127.0.0.1:$pPort · 待命监听"
            $heroText = "HTTP/2 保活代理监听中$modeTag"
            $trayTip = "Antigravity H2 保活 (监听 :$pPort)"
        }
        $ui.StatusDot.Fill = $bc.ConvertFromString($dotHex)
        $ui.HeroDot.Fill = $bc.ConvertFromString($dotHex)
        $ui.StatusBadge.Background = $bc.ConvertFromString($bgHex)
        $ui.StatusBadge.BorderBrush = $bc.ConvertFromString($bdHex)
        $ui.StatusBadgeText.Foreground = $bc.ConvertFromString($fgHex)
        $ui.StatusBadgeText.Text = $badgeText
        $ui.HeroTitle.Text = $heroText
        $ui.HeroSubTitle.Text = if ($externalListening) {
            "当前由旧版托盘/终端代理监听 :$pPort，已开启实时日志监控（点右侧「接管代理」可无缝升级托管）"
        } elseif ($t -and $t.lastEvent) {
            "最近事件：$($t.lastEvent)"
        } else {
            "已监听 127.0.0.1:$pPort，等待 CloudCode 请求"
        }
        Set-TrayStatus -StatusText "状态：$badgeText" -TooltipText $trayTip
    } else {
        $ui.BtnToggleProxy.Content = '启动代理'
        $ui.StatusDot.Fill = $bc.ConvertFromString($sem.errDot)
        $ui.HeroDot.Fill = $bc.ConvertFromString($sem.errDot)
        $ui.StatusBadge.Background = $bc.ConvertFromString($sem.errBg)
        $ui.StatusBadge.BorderBrush = $bc.ConvertFromString($sem.errBd)
        $ui.StatusBadgeText.Foreground = $bc.ConvertFromString($sem.errFg)
        $ui.StatusBadgeText.Text = '保活代理未运行'
        $ui.HeroTitle.Text = 'HTTP/2 保活代理已停止'
        $ui.HeroSubTitle.Text = '点击「启动代理」或在插件运行异常时查看「实时日志」'
        Set-TrayStatus -StatusText '状态：保活代理已停止' -TooltipText 'Antigravity H2 保活：已停止'
    }

    if ($t) {
        $ui.StatPingValue.Text = if ($null -ne $t.lastPingMs) { "$($t.lastPingMs) ms" } else { '-- ms' }
        $ui.StatPingSub.Text = "心跳间隔 $($script:Config.pingSec)s"
        if ($t.pingHistory) { Update-Sparkline -History $t.pingHistory }

        $streams = if ($null -ne $t.activeStreams) { [int]$t.activeStreams } else { 0 }
        $tot = if ($null -ne $t.totalRequests) { [int]$t.totalRequests } else { 0 }
        $okc = if ($null -ne $t.okRequests) { [int]$t.okRequests } else { 0 }
        $errc = if ($null -ne $t.errRequests) { [int]$t.errRequests } else { 0 }
        $rec = if ($null -ne $t.reconnectCount) { [int]$t.reconnectCount } else { 0 }
        $ui.StatReqValue.Text = "$streams 条活跃流"
        $ui.StatReqSub.Text = "请求 $tot · 成功 $okc · 异常 $errc"
        $ui.StatReconnectSub.Text = "死连接重连：$rec 次"
        if ($t.activeOrigin) {
            $ui.StatOriginSub.Text = "目标：$($t.activeOrigin -replace '^https?://','')"
        }
    }

    # Antigravity client status check
    $agyProcs = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)
    if ($agyProcs.Count -eq 0) {
        $ui.HeroAgyStatus.Text = 'Antigravity 客户端：未运行（可随时一键启动）'
        $ui.HeroAgyStatus.Foreground = $bc.ConvertFromString($tb.TextSecondaryBrush)
        $ui.BtnLaunchAgy.Content = '启动 Antigravity'
    } else {
        $firstAgy = $agyProcs[0]
        $managed = $false
        if ($script:ManagedLaunchUtc) {
            try {
                if ($firstAgy.Id -eq $script:ManagedAgyPid) {
                    $managed = $true
                } else {
                    $diff = [Math]::Abs(($firstAgy.StartTime.ToUniversalTime() - $script:ManagedLaunchUtc).TotalSeconds)
                    if ($diff -lt 25) { $managed = $true }
                }
            } catch {}
        }
        if (-not $managed -and ($proxyRunning -or $externalListening) -and $t -and [int]$t.totalRequests -gt 0) {
            $managed = $true
        }
        if ($managed) {
            $envTag = if ($script:ManagedUpstreamEnvUrl) { " + 上游代理 $($script:ManagedUpstreamEnvUrl -replace '^https?://','')" } else { '' }
            $ui.HeroAgyStatus.Text = "Antigravity 客户端：运行中 · 已接入 H2 保活$envTag (PID $($firstAgy.Id))"
            $ui.HeroAgyStatus.Foreground = $bc.ConvertFromString($sem.okFg)
            $ui.BtnLaunchAgy.Content = '重启 Antigravity'
        } else {
            $ui.HeroAgyStatus.Text = "Antigravity 客户端：运行中 · 未检测到由保活启动（建议重启接入）"
            $ui.HeroAgyStatus.Foreground = $bc.ConvertFromString($sem.warnFg)
            $ui.BtnLaunchAgy.Content = '重启接入保活'
        }
    }
}

# --- Plugins Async Scan & Card Renderer ---
function Start-PluginsScan {
    if ($script:PluginsScanBusy) { return }
    if (-not (Test-Path -LiteralPath $script:PluginsInspectJs)) { return }
    $script:PluginsScanBusy = $true
    $ui.TxtPluginSummary.Text = '正在扫描插件与 Sidecar 状态...'

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:NodeRuntime.Path
    $psi.Arguments = "`"$($script:PluginsInspectJs)`" --out `"$($script:PluginsCachePath)`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $PSScriptRoot
    if ($script:NodeRuntime.UseElectron) {
        $psi.EnvironmentVariables['ELECTRON_RUN_AS_NODE'] = '1'
    } elseif ($psi.EnvironmentVariables.ContainsKey('ELECTRON_RUN_AS_NODE')) {
        $psi.EnvironmentVariables.Remove('ELECTRON_RUN_AS_NODE')
    }
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()
    $script:PluginsScanProc = $proc
}

function Start-PrismCliAction {
    param([string]$CliPath, [string]$ActionName, [string]$Label)
    if ($script:CliActionProc -and -not $script:CliActionProc.HasExited) {
        Show-PluginToast -Message '已有维护任务正在执行，请稍候...'
        return
    }
    $script:CliActionLabel = $Label
    $outTxt = Join-Path $script:DataDir 'prism-cli-out.txt'
    Remove-Item -LiteralPath $outTxt -Force -ErrorAction SilentlyContinue
    Show-PluginToast -Message "正在执行：$Label ..."

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = "/s /c `"`"$($script:NodeRuntime.Path)`" `"$CliPath`" $ActionName > `"$outTxt`" 2>&1`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($script:NodeRuntime.UseElectron) {
        $psi.EnvironmentVariables['ELECTRON_RUN_AS_NODE'] = '1'
    }
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $null = $proc.Start()
    $script:CliActionProc = $proc
    $script:CliActionOutput = $outTxt
}

function New-BadgeBorder {
    param([string]$Text, [string]$BgHex, [string]$BdHex, [string]$FgHex)
    $bc = New-Object System.Windows.Media.BrushConverter
    $b = New-Object System.Windows.Controls.Border
    $b.Background = $bc.ConvertFromString($BgHex)
    $b.BorderBrush = $bc.ConvertFromString($BdHex)
    $b.BorderThickness = [System.Windows.Thickness]::new(1)
    $b.CornerRadius = [System.Windows.CornerRadius]::new(9)
    $b.Padding = [System.Windows.Thickness]::new(8, 2, 8, 2)
    $b.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text
    $tb.FontSize = 11
    $tb.Foreground = $bc.ConvertFromString($FgHex)
    $b.Child = $tb
    return $b
}

function New-ActionButton {
    param([string]$Text, [hashtable]$TagObj, [bool]$IsPrimary = $false)
    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = $Text
    $btn.Tag = $TagObj
    if ($IsPrimary) {
        $btn.Style = $script:Window.FindResource('PrimaryBtn')
        $btn.Padding = [System.Windows.Thickness]::new(10, 4, 10, 4)
        $btn.FontSize = 11.5
    } else {
        $btn.Style = $script:Window.FindResource('ChipBtn')
    }
    $btn.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $btn.add_Click({
        param($sender, $e)
        $act = $sender.Tag
        if (-not $act) { return }
        switch ($act.type) {
            'open-url' {
                try { Start-Process $act.target } catch {}
            }
            'open-dir' {
                try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$($act.target)`"" } catch {}
            }
            'open-log' {
                try { Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($act.target)`"" } catch {}
            }
            'prism-cli' {
                Start-PrismCliAction -CliPath $act.cliPath -ActionName $act.action -Label $act.label
            }
        }
    })
    return $btn
}

function Render-PluginsList {
    $ui.PluginsListHost.Children.Clear()
    $data = $script:PluginsData
    $tb = $script:CurrentTheme.brushes
    $sem = $script:CurrentTheme.sem
    $bc = New-Object System.Windows.Media.BrushConverter
    $allPlugins = if ($data -and $null -ne $data.plugins) { @($data.plugins) } else { @() }
    if (-not $data -or $allPlugins.Count -eq 0) {
        $ui.TxtPluginSummary.Text = if ($data) {
            "共 $([int]$data.totalCount) 个插件 · Sidecar 在线 $([int]$data.onlineSidecarCount) 个"
        } else {
            '未检测到插件数据'
        }
        $emptyTb = New-Object System.Windows.Controls.TextBlock
        $emptyTb.Text = '当前 ~/.gemini/config/plugins 目录下暂未安装任何插件。'
        $emptyTb.Foreground = $bc.ConvertFromString($tb.TextSecondaryBrush)
        $ui.PluginsListHost.Children.Add($emptyTb) | Out-Null
        return
    }

    $q = ([string]$ui.InputPluginSearch.Text).Trim().ToLowerInvariant()
    $filtered = @($allPlugins | Where-Object {
        if (-not $q) { return $true }
        $hay = ("$($_.displayName) $($_.dirName) $($_.version) $($_.description)").ToLowerInvariant()
        return $hay.Contains($q)
    })

    $ui.TxtPluginSummary.Text = "共 $($data.totalCount) 个插件 · Sidecar 在线 $($data.onlineSidecarCount) 个"
    if ($filtered.Count -eq 0) {
        $noMatchTb = New-Object System.Windows.Controls.TextBlock
        $noMatchTb.Text = "没有匹配 `"$($ui.InputPluginSearch.Text.Trim())`" 的插件。"
        $noMatchTb.Foreground = $bc.ConvertFromString($tb.TextSecondaryBrush)
        $ui.PluginsListHost.Children.Add($noMatchTb) | Out-Null
        return
    }

    foreach ($p in $filtered) {
        $card = New-Object System.Windows.Controls.Border
        $card.Background = $bc.ConvertFromString($tb.BgCardBrush)
        $card.BorderBrush = $bc.ConvertFromString($tb.BorderSubtleBrush)
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        $card.CornerRadius = [System.Windows.CornerRadius]::new(10)
        $card.Padding = [System.Windows.Thickness]::new(14, 12, 14, 12)
        $card.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)

        $rootStack = New-Object System.Windows.Controls.StackPanel

        # Header Row
        $headGrid = New-Object System.Windows.Controls.Grid
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = '*'
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'
        $headGrid.ColumnDefinitions.Add($c1)
        $headGrid.ColumnDefinitions.Add($c2)

        $titlePanel = New-Object System.Windows.Controls.WrapPanel
        $titlePanel.Orientation = [System.Windows.Controls.Orientation]::Horizontal
        $titleTb = New-Object System.Windows.Controls.TextBlock
        $titleTb.Text = $p.displayName
        $titleTb.FontSize = 14
        $titleTb.FontWeight = [System.Windows.FontWeights]::SemiBold
        $titleTb.Foreground = $bc.ConvertFromString($tb.TextPrimaryBrush)
        $titleTb.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
        $titleTb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $titlePanel.Children.Add($titleTb) | Out-Null

        if ($p.version) {
            $verTb = New-Object System.Windows.Controls.TextBlock
            $verTb.Text = "v$($p.version)"
            $verTb.FontSize = 11.5
            $verTb.Foreground = $bc.ConvertFromString($tb.TextMutedBrush)
            $verTb.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
            $verTb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $titlePanel.Children.Add($verTb) | Out-Null
        }

        if ($p.statusKind -eq 'enabled') {
            $titlePanel.Children.Add((New-BadgeBorder -Text '已启用' -BgHex $sem.okBg -BdHex $sem.okBd -FgHex $sem.okFg)) | Out-Null
        } elseif ($p.statusKind -eq 'disabled') {
            $titlePanel.Children.Add((New-BadgeBorder -Text '已禁用' -BgHex $sem.mutedBg -BdHex $sem.mutedBd -FgHex $sem.mutedFg)) | Out-Null
        } else {
            $titlePanel.Children.Add((New-BadgeBorder -Text '残余目录' -BgHex $sem.warnBg -BdHex $sem.warnBd -FgHex $sem.warnFg)) | Out-Null
        }

        if ($p.skillsCount -gt 0) {
            $titlePanel.Children.Add((New-BadgeBorder -Text "$($p.skillsCount) Skills" -BgHex $sem.infoBg -BdHex $sem.infoBd -FgHex $sem.infoFg)) | Out-Null
        }
        if ($p.hasMcp) {
            $titlePanel.Children.Add((New-BadgeBorder -Text 'MCP' -BgHex $sem.mcpBg -BdHex $sem.mcpBd -FgHex $sem.mcpFg)) | Out-Null
        }
        if ($p.hasRules) {
            $titlePanel.Children.Add((New-BadgeBorder -Text 'Rules' -BgHex $sem.mutedBg -BdHex $sem.mutedBd -FgHex $sem.mutedFg)) | Out-Null
        }
        if ($p.sidecar -and $p.sidecar.online) {
            $scLabel = if ($p.sidecar.runtimeNote) { $p.sidecar.runtimeNote } else { 'Sidecar 在线' }
            $titlePanel.Children.Add((New-BadgeBorder -Text $scLabel -BgHex $sem.okBg -BdHex $sem.okBd -FgHex $sem.okFg)) | Out-Null
        } elseif ($p.sidecarCount -gt 0) {
            $titlePanel.Children.Add((New-BadgeBorder -Text 'Sidecar 离线' -BgHex $sem.mutedBg -BdHex $sem.mutedBd -FgHex $sem.mutedFg)) | Out-Null
        }

        [System.Windows.Controls.Grid]::SetColumn($titlePanel, 0)
        $headGrid.Children.Add($titlePanel) | Out-Null
        $rootStack.Children.Add($headGrid) | Out-Null

        # Description
        if ($p.description) {
            $descTb = New-Object System.Windows.Controls.TextBlock
            $descTb.Text = $p.description
            $descTb.FontSize = 12
            $descTb.Foreground = $bc.ConvertFromString($tb.TextSecondaryBrush)
            $descTb.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $descTb.Margin = [System.Windows.Thickness]::new(0, 6, 0, 0)
            $rootStack.Children.Add($descTb) | Out-Null
        }

        # Warning or Extra Health Line
        if ($p.warningNote) {
            $warnTb = New-Object System.Windows.Controls.TextBlock
            $warnTb.Text = "⚠ $($p.warningNote)"
            $warnTb.FontSize = 11.5
            $warnTb.Foreground = $bc.ConvertFromString($sem.warnFg)
            $warnTb.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $warnTb.Margin = [System.Windows.Thickness]::new(0, 5, 0, 0)
            $rootStack.Children.Add($warnTb) | Out-Null
        } elseif ($p.extraNote) {
            $noteTb = New-Object System.Windows.Controls.TextBlock
            $noteTb.Text = $p.extraNote
            $noteTb.FontSize = 11.5
            $noteTb.Foreground = $bc.ConvertFromString($sem.okFg)
            $noteTb.Margin = [System.Windows.Thickness]::new(0, 5, 0, 0)
            $rootStack.Children.Add($noteTb) | Out-Null
        }

        # Actions Row
        $actPanel = New-Object System.Windows.Controls.WrapPanel
        $actPanel.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)

        if ($p.sidecar -and $p.sidecar.webUrl) {
            $actPanel.Children.Add((New-ActionButton -Text '打开 Web 面板' -IsPrimary $true -TagObj @{
                type = 'open-url'; target = $p.sidecar.webUrl
            })) | Out-Null
        }
        if ($p.prismInfo -and $p.prismInfo.cliPath) {
            $isTripped = ($p.prismInfo.canaryState -eq 'tripped')
            $actPanel.Children.Add((New-ActionButton -Text '修复皮肤 (Reset Canary)' -IsPrimary $isTripped -TagObj @{
                type = 'prism-cli'; cliPath = $p.prismInfo.cliPath; action = 'reset-canary'; label = 'Wallpaper Prism Canary 重置'
            })) | Out-Null
            $actPanel.Children.Add((New-ActionButton -Text '唤醒皮肤' -TagObj @{
                type = 'prism-cli'; cliPath = $p.prismInfo.cliPath; action = 'wake'; label = '唤醒 Wallpaper Prism 皮肤'
            })) | Out-Null
        }
        if ($p.sidecar -and $p.sidecar.logPath) {
            $actPanel.Children.Add((New-ActionButton -Text 'Sidecar 日志' -TagObj @{
                type = 'open-log'; target = $p.sidecar.logPath
            })) | Out-Null
        }
        $actPanel.Children.Add((New-ActionButton -Text '打开插件目录' -TagObj @{
            type = 'open-dir'; target = $p.path
        })) | Out-Null
        if ($p.sidecar -and $p.sidecar.pluginDataDir) {
            $actPanel.Children.Add((New-ActionButton -Text 'plugin_data' -TagObj @{
                type = 'open-dir'; target = $p.sidecar.pluginDataDir
            })) | Out-Null
        }
        if ($p.sidecar -and $p.sidecar.sidecarDataDir) {
            $actPanel.Children.Add((New-ActionButton -Text 'sidecar_data' -TagObj @{
                type = 'open-dir'; target = $p.sidecar.sidecarDataDir
            })) | Out-Null
        }

        $rootStack.Children.Add($actPanel) | Out-Null
        $card.Child = $rootStack
        $ui.PluginsListHost.Children.Add($card) | Out-Null
    }
}

# --- Log Viewer ---
function Refresh-LogViewer {
    param([switch]$Force)
    if (-not (Test-Path -LiteralPath $script:LogPath)) {
        if ($Force) { $ui.TxtLogViewer.Text = '暂无日志文件。' }
        return
    }
    try {
        $fi = Get-Item -LiteralPath $script:LogPath
        if (-not $Force -and $fi.Length -eq $script:LastLogSize -and $fi.LastWriteTimeUtc -eq $script:LastLogMtime) {
            return
        }
        $script:LastLogSize = $fi.Length
        $script:LastLogMtime = $fi.LastWriteTimeUtc

        $fs = New-Object System.IO.FileStream($script:LogPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $startPos = [Math]::Max($script:LogClearOffset, [Math]::Max(0L, $fs.Length - 65536L))
            if ($startPos -gt $fs.Length) { $startPos = 0L; $script:LogClearOffset = 0L }
            $null = $fs.Seek($startPos, [System.IO.SeekOrigin]::Begin)
            $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
            $rawText = $sr.ReadToEnd()
            $sr.Dispose()
        } finally {
            $fs.Dispose()
        }

        $lines = @($rawText -split "`r?`n")
        if ($startPos -gt 0 -and $lines.Count -gt 1) {
            $lines = $lines[1..($lines.Count - 1)]
        }
        if ($script:LogFilter -eq 'ping') {
            $lines = @($lines | Where-Object { $_ -match 'PING|已连接|心跳间隔' })
        } elseif ($script:LogFilter -eq 'req') {
            $lines = @($lines | Where-Object { $_ -match '\[REQ\]|\[OK \]|\[ERR\]' })
        } elseif ($script:LogFilter -eq 'err') {
            $lines = @($lines | Where-Object { $_ -match '\[ERR\]|超时|失败|异常|\[FATAL\]|503|502' })
        }
        if ($lines.Count -gt 280) {
            $lines = $lines[($lines.Count - 280)..($lines.Count - 1)]
        }
        $ui.TxtLogViewer.Text = ($lines -join [Environment]::NewLine)
        if ($ui.ChkLogAutoScroll.IsChecked) {
            $ui.TxtLogViewer.ScrollToEnd()
        }
    } catch {}
}

function Set-LogFilter {
    param([string]$Filter)
    $script:LogFilter = $Filter
    Update-LogFilterAppearance
    Refresh-LogViewer -Force
}

# --- Tray Icon & Context Menu ---
$script:NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
$script:NotifyIcon.Icon = $script:TrayIconObj
$script:NotifyIcon.Text = "Antigravity H2 保活 (127.0.0.1:$($script:Config.port))"
$script:NotifyIcon.Visible = $true

$script:Menu = New-Object System.Windows.Forms.ContextMenuStrip
$script:ItemStatus = New-Object System.Windows.Forms.ToolStripMenuItem "状态：正在初始化..."
$script:ItemStatus.Enabled = $false
$script:ItemOpenUI = New-Object System.Windows.Forms.ToolStripMenuItem '打开控制台面板'
$script:ItemOpenUI.Font = New-Object System.Drawing.Font($script:ItemOpenUI.Font, [System.Drawing.FontStyle]::Bold)
$script:ItemLaunch = New-Object System.Windows.Forms.ToolStripMenuItem '启动 / 重启 Antigravity'
$script:ItemOpenLog = New-Object System.Windows.Forms.ToolStripMenuItem '查看运行日志 (proxy.log)'
$script:ItemRestartProxy = New-Object System.Windows.Forms.ToolStripMenuItem '重启保活代理'
$script:ItemExit = New-Object System.Windows.Forms.ToolStripMenuItem '退出保活代理'

$null = $script:Menu.Items.Add($script:ItemStatus)
$null = $script:Menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$null = $script:Menu.Items.Add($script:ItemOpenUI)
$null = $script:Menu.Items.Add($script:ItemLaunch)
$null = $script:Menu.Items.Add($script:ItemOpenLog)
$null = $script:Menu.Items.Add($script:ItemRestartProxy)
$null = $script:Menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$null = $script:Menu.Items.Add($script:ItemExit)

$script:NotifyIcon.ContextMenuStrip = $script:Menu

function Set-TrayStatus {
    param([string]$StatusText, [string]$TooltipText)
    if ($StatusText) { $script:ItemStatus.Text = $StatusText }
    if ($TooltipText) {
        $safeTip = if ($TooltipText.Length -gt 60) { $TooltipText.Substring(0, 60) } else { $TooltipText }
        $script:NotifyIcon.Text = $safeTip
    }
}

# --- Event Wiring ---
$script:UiReady = $false
$ui.InputPort.Text = [string]$script:Config.port
$ui.InputPingSec.Text = [string]$script:Config.pingSec
$ui.InputUpstream.Text = [string]$script:Config.upstream
$ui.ChkInjectUpstreamEnv.IsChecked = [bool]$script:Config.injectUpstreamEnv
$ui.ChkAutoStartTray.IsChecked = (Test-AutoStartEnabled)
$script:UiReady = $true

$ui.BtnMin.add_Click({ $script:Window.WindowState = [System.Windows.WindowState]::Minimized })
$ui.BtnClose.add_Click({ $script:Window.Close() })
$script:Window.add_Closing({
    param($sender, $e)
    if (-not $script:ShuttingDown) {
        $e.Cancel = $true
        $script:Window.Hide()
        if (-not $script:HideTipShown) {
            $script:HideTipShown = $true
            $script:NotifyIcon.ShowBalloonTip(
                2200,
                'Antigravity H2 保活仍在后台运行',
                '窗口已隐藏到系统托盘，双击托盘图标可随时打开控制面板。',
                [System.Windows.Forms.ToolTipIcon]::Info
            )
        }
    }
})

$ui.TabBtnOverview.add_Click({ Switch-Tab -TabName 'overview' })
$ui.TabBtnPlugins.add_Click({ Switch-Tab -TabName 'plugins' })
$ui.TabBtnLogs.add_Click({ Switch-Tab -TabName 'logs' })

$ui.BtnThemeSky.add_Click({ Apply-Theme -ThemeId 'light-sky' -Persist })
$ui.BtnThemeWarm.add_Click({ Apply-Theme -ThemeId 'light-warm' -Persist })
$ui.BtnThemeMint.add_Click({ Apply-Theme -ThemeId 'light-mint' -Persist })
$ui.BtnThemeLavender.add_Click({ Apply-Theme -ThemeId 'light-lavender' -Persist })
$ui.BtnThemeSlate.add_Click({ Apply-Theme -ThemeId 'dark-slate' -Persist })

$ui.BtnLaunchAgy.add_Click({
    $exe = if ($script:AgyExe) { $script:AgyExe } else { Find-AntigravityExe }
    $ok = Launch-AntigravityWithKeepAlive -AgyExe $exe -TargetPort ([int]$script:Config.port) -CaCert $script:CaCertPath
    if ($ok) {
        if ($script:ManagedUpstreamEnvUrl) {
            Show-HeroToast -Message "已拉起 Antigravity（H2 保活 + 已同步上游环境代理 $($script:ManagedUpstreamEnvUrl)）" -Kind 'ok'
        } else {
            Show-HeroToast -Message '已拉起 Antigravity 并注入 HTTP/2 保活网关' -Kind 'ok'
        }
    }
    Refresh-AllStatus
})

function Invoke-StartOrTakeoverProxy {
    $pPort = [int]$script:Config.port
    $isOwnRunning = ($null -ne $script:ProxyProc -and -not $script:ProxyProc.HasExited)
    if (-not $isOwnRunning -and (Test-LocalPortOpen -TargetPort $pPort -TimeoutMs 150)) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "端口 127.0.0.1:$pPort 当前正由旧版托盘或命令行窗口托管。`n`n接管会重启后台代理（正在生成中的长流会中断），是否立即由新版控制台接管？",
            'Antigravity HTTP/2 保活控制台',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )
        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return $null }
        $freed = Stop-ExternalLegacyKeepAlive -TargetPort $pPort
        if (-not $freed) { return @{ Ok = $false; Reason = 'PortStillBusy' } }
    }
    Stop-ProxyProcess
    return (Start-ProxyProcess)
}

$ui.BtnRestartProxy.add_Click({
    $res = Invoke-StartOrTakeoverProxy
    if ($null -eq $res) { return }
    if ($res.Ok) {
        Show-HeroToast -Message "保活代理已重启，监听 127.0.0.1:$($script:Config.port)" -Kind 'ok'
    } else {
        Show-HeroToast -Message "代理重启失败 ($($res.Reason))，请查看日志" -Kind 'err'
    }
    Refresh-AllStatus
    Update-UpstreamProbe
})

$ui.BtnToggleProxy.add_Click({
    $isRunning = ($null -ne $script:ProxyProc -and -not $script:ProxyProc.HasExited)
    $pPort = [int]$script:Config.port
    if ($isRunning) {
        Stop-ProxyProcess
        Show-HeroToast -Message '后台保活代理已停止' -Kind 'warn'
    } else {
        $res = Invoke-StartOrTakeoverProxy
        if ($null -eq $res) { return }
        if ($res.Ok) {
            Show-HeroToast -Message "保活代理已运行，监听 127.0.0.1:$pPort" -Kind 'ok'
        } else {
            Show-HeroToast -Message "代理启动失败 ($($res.Reason))" -Kind 'err'
        }
    }
    Refresh-AllStatus
})

$ui.BtnTestUpstream.add_Click({
    Update-UpstreamProbe
    Show-HeroToast -Message '已刷新上游代理连通性检测' -Kind 'info'
})

$ui.BtnPing10.add_Click({ $ui.InputPingSec.Text = '10' })
$ui.BtnPing15.add_Click({ $ui.InputPingSec.Text = '15' })
$ui.BtnPing20.add_Click({ $ui.InputPingSec.Text = '20' })
$ui.BtnUpAuto.add_Click({ $ui.InputUpstream.Text = 'auto' })
$ui.BtnUp7897.add_Click({ $ui.InputUpstream.Text = 'http://127.0.0.1:7897' })
$ui.BtnUpDirect.add_Click({ $ui.InputUpstream.Text = 'direct' })

$ui.BtnSaveApply.add_Click({
    $newPort = 0
    $newPing = 0
    if (-not [int]::TryParse($ui.InputPort.Text.Trim(), [ref]$newPort) -or $newPort -lt 1024 -or $newPort -gt 65535) {
        Show-HeroToast -Message '端口号无效，请输入 1024~65535' -Kind 'err'
        return
    }
    if (-not [int]::TryParse($ui.InputPingSec.Text.Trim(), [ref]$newPing) -or $newPing -lt 5 -or $newPing -gt 120) {
        Show-HeroToast -Message '心跳间隔需为 5~120 秒' -Kind 'err'
        return
    }
    $newUp = $ui.InputUpstream.Text.Trim()
    if (-not $newUp) { $newUp = 'auto' }

    $t = Read-JsonFileSafe -FilePath $script:StatePath
    if ($t -and [int]$t.activeStreams -gt 0 -and $null -ne $script:ProxyProc -and -not $script:ProxyProc.HasExited) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "当前有 $($t.activeStreams) 条 AI 流正在输出，重启代理将中断该流。确认立即应用设置并重启代理？",
            'Antigravity HTTP/2 保活控制台',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    }

    $portChanged = ($newPort -ne [int]$script:Config.port)
    $script:Config.port = $newPort
    $script:Config.pingSec = $newPing
    $script:Config.upstream = $newUp
    Write-JsonFileSafe -FilePath $script:SettingsPath -Obj $script:Config | Out-Null

    $res = Invoke-StartOrTakeoverProxy
    Update-UpstreamProbe
    Refresh-AllStatus
    if ($null -eq $res) {
        Show-HeroToast -Message '设置已保存（未立即重启外部代理）' -Kind 'info'
    } elseif ($res.Ok) {
        if ($portChanged) {
            Show-HeroToast -Message "设置已应用，端口已切换为 $newPort（请重启 Antigravity 生效）" -Kind 'warn'
        } else {
            Show-HeroToast -Message "设置已保存并重启代理生效（心跳 ${newPing}s）" -Kind 'ok'
        }
    } else {
        Show-HeroToast -Message "设置已保存但代理启动失败 ($($res.Reason))" -Kind 'err'
    }
})

$onToggleInjectUpstreamEnv = {
    if (-not $script:UiReady) { return }
    $checked = [bool]$ui.ChkInjectUpstreamEnv.IsChecked
    $script:Config.injectUpstreamEnv = $checked
    Write-JsonFileSafe -FilePath $script:SettingsPath -Obj $script:Config | Out-Null
    if ($checked) {
        Show-HeroToast -Message '已开启：下次拉起 Antigravity 时同步注入连通的上游代理环境变量（重启 IDE 后生效）' -Kind 'ok'
    } else {
        Show-HeroToast -Message '已关闭：启动 Antigravity 时仅注入 H2 保活网关（重启 IDE 后生效）' -Kind 'info'
    }
}
$ui.ChkInjectUpstreamEnv.add_Checked($onToggleInjectUpstreamEnv)
$ui.ChkInjectUpstreamEnv.add_Unchecked($onToggleInjectUpstreamEnv)

$onToggleAutoStart = {
    if (-not $script:UiReady) { return }
    $checked = [bool]$ui.ChkAutoStartTray.IsChecked
    Set-AutoStartEnabled -Enabled $checked
    if ($checked) {
        Show-HeroToast -Message '已开启：Windows 登录后静默驻留托盘保活' -Kind 'ok'
    } else {
        Show-HeroToast -Message '已关闭开机自启' -Kind 'info'
    }
}
$ui.ChkAutoStartTray.add_Checked($onToggleAutoStart)
$ui.ChkAutoStartTray.add_Unchecked($onToggleAutoStart)

$ui.BtnCreateShortcuts.add_Click({
    $exe = if ($script:AgyExe) { $script:AgyExe } else { Find-AntigravityExe }
    $paths = Install-KeepAliveShortcuts -AgyExe $exe
    Show-HeroToast -Message "已创建/更新桌面与开始菜单快捷方式 ($($paths.Count) 个)" -Kind 'ok'
})

$ui.BtnOpenDataDir.add_Click({
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$($script:DataDir)`"" } catch {}
})
$ui.BtnOpenScriptDir.add_Click({
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$($script:BaseDir)`"" } catch {}
})

# Plugins events
$ui.BtnRefreshPlugins.add_Click({ Start-PluginsScan })
$ui.InputPluginSearch.add_TextChanged({ Render-PluginsList })
$ui.BtnOpenPluginsDir.add_Click({
    $p = Join-Path $HOME '.gemini\config\plugins'
    if (Test-Path -LiteralPath $p) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$p`""
    } else {
        Show-PluginToast -Message "目录尚未创建：$p"
    }
})
$ui.BtnOpenPluginDataDir.add_Click({
    $p = Join-Path $HOME '.gemini\antigravity\plugin_data'
    if (Test-Path -LiteralPath $p) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$p`""
    } else {
        Show-PluginToast -Message "目录尚未创建：$p"
    }
})

# Logs events
$ui.BtnLogFilterAll.add_Click({ Set-LogFilter -Filter 'all' })
$ui.BtnLogFilterPing.add_Click({ Set-LogFilter -Filter 'ping' })
$ui.BtnLogFilterReq.add_Click({ Set-LogFilter -Filter 'req' })
$ui.BtnLogFilterErr.add_Click({ Set-LogFilter -Filter 'err' })
$ui.BtnClearLogView.add_Click({
    if (Test-Path -LiteralPath $script:LogPath) {
        $script:LogClearOffset = (Get-Item -LiteralPath $script:LogPath).Length
    }
    $ui.TxtLogViewer.Text = ''
})
$ui.BtnOpenLogFile.add_Click({
    if (-not (Test-Path -LiteralPath $script:LogPath)) { '' | Out-File -LiteralPath $script:LogPath -Encoding UTF8 }
    Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($script:LogPath)`""
})

# Tray clicks
$script:NotifyIcon.add_DoubleClick({ Show-ControlPanel })
$script:ItemOpenUI.add_Click({ Show-ControlPanel })
$script:ItemLaunch.add_Click({
    $exe = if ($script:AgyExe) { $script:AgyExe } else { Find-AntigravityExe }
    Launch-AntigravityWithKeepAlive -AgyExe $exe -TargetPort ([int]$script:Config.port) -CaCert $script:CaCertPath | Out-Null
    Refresh-AllStatus
})
$script:ItemOpenLog.add_Click({
    if (-not (Test-Path -LiteralPath $script:LogPath)) { '' | Out-File -LiteralPath $script:LogPath -Encoding UTF8 }
    Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($script:LogPath)`""
})
$script:ItemRestartProxy.add_Click({
    $res = Start-ProxyProcess
    Refresh-AllStatus
    if ($res.Ok) {
        $script:NotifyIcon.ShowBalloonTip(2000, 'Antigravity H2 保活', "代理已重启监听 127.0.0.1:$($script:Config.port)", [System.Windows.Forms.ToolTipIcon]::Info)
    } else {
        $script:NotifyIcon.ShowBalloonTip(3000, 'Antigravity H2 保活', '代理重启失败，请打开控制台查看日志。', [System.Windows.Forms.ToolTipIcon]::Error)
    }
})
$script:ItemExit.add_Click({
    $script:ShuttingDown = $true
    if ($script:Timer) { $script:Timer.Stop() }
    Stop-ProxyProcess
    $script:NotifyIcon.Visible = $false
    $script:Window.Close()
    $script:WpfApp.Shutdown()
})

# Main UI DispatcherTimer (350ms fast IPC + async child polling, ~1s status/log update)
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(350)
$script:Timer.add_Tick({
    if ($script:ShuttingDown) { return }
    $script:TickCount++

    # 1. Instant IPC wakeups from second shortcut launches
    if ($script:EvtOpenUI.WaitOne(0)) {
        Show-ControlPanel
    }
    if ($script:EvtLaunchAgy.WaitOne(0)) {
        $exe = if ($script:AgyExe) { $script:AgyExe } else { Find-AntigravityExe }
        Launch-AntigravityWithKeepAlive -AgyExe $exe -TargetPort ([int]$script:Config.port) -CaCert $script:CaCertPath | Out-Null
        Refresh-AllStatus
    }

    # 2. Poll background plugins scanner completion
    if ($script:PluginsScanBusy -and $script:PluginsScanProc -and $script:PluginsScanProc.HasExited) {
        $script:PluginsScanBusy = $false
        try { $script:PluginsScanProc.Dispose() } catch {}
        $script:PluginsScanProc = $null
        $parsed = Read-JsonFileSafe -FilePath $script:PluginsCachePath
        if ($parsed) {
            $script:PluginsData = $parsed
            Render-PluginsList
        } else {
            $ui.TxtPluginSummary.Text = '插件扫描失败，请点击刷新重试'
        }
    }

    # 3. Poll Prism CLI action completion
    if ($script:CliActionProc -and $script:CliActionProc.HasExited) {
        $code = $script:CliActionProc.ExitCode
        try { $script:CliActionProc.Dispose() } catch {}
        $script:CliActionProc = $null
        $outMsg = ''
        if ($script:CliActionOutput -and (Test-Path -LiteralPath $script:CliActionOutput)) {
            $outMsg = ([System.IO.File]::ReadAllText($script:CliActionOutput, [System.Text.Encoding]::UTF8)).Trim()
        }
        if ($code -eq 0) {
            Show-PluginToast -Message "完成：$($script:CliActionLabel)`n$outMsg"
        } else {
            Show-PluginToast -Message "执行失败 ($code)：$outMsg" -IsError
        }
        Start-PluginsScan
    }

    # 4. Periodic UI status / logs update
    $shouldPollStatus = if ($script:Window.IsVisible) { ($script:TickCount % 3 -eq 0) } else { ($script:TickCount % 6 -eq 0) }
    if ($shouldPollStatus) {
        Refresh-AllStatus
        if ($script:Window.IsVisible -and $script:ActiveTab -eq 'logs') {
            Refresh-LogViewer
        }
    }
})

# Startup sequence
Apply-Theme -ThemeId ([string]$script:Config.theme) -Initial
$startRes = Start-ProxyProcess
Update-UpstreamProbe
Refresh-AllStatus
$script:Timer.Start()

if (-not $startRes.Ok) {
    if ($startRes.Reason -eq 'PortInUse') {
        if ($OpenPanel -or -not $NoAutoLaunch) {
            Show-ControlPanel
        }
        Show-HeroToast -Message "检测到 127.0.0.1:$($script:Config.port) 已有保活代理运行，已切换至实时监控模式" -Kind 'info'
    } else {
        Show-ControlPanel
        Show-HeroToast -Message "后台代理启动失败 ($($startRes.Reason))，请切换到「实时日志」查看" -Kind 'err'
    }
} else {
    if ($OpenPanel) {
        Show-ControlPanel
    } elseif (-not $NoAutoLaunch) {
        $launched = Launch-AntigravityWithKeepAlive -AgyExe $script:AgyExe -TargetPort ([int]$script:Config.port) -CaCert $script:CaCertPath
        if ($launched) {
            $script:NotifyIcon.ShowBalloonTip(
                2600,
                'Antigravity H2 保活已开启',
                "正在托盘监听 127.0.0.1:$($script:Config.port)，双击图标可打开控制面板。",
                [System.Windows.Forms.ToolTipIcon]::Info
            )
        }
        Refresh-AllStatus
    }
}

try {
    $null = $script:WpfApp.Run()
} finally {
    $script:ShuttingDown = $true
    if ($script:Timer) {
        try { $script:Timer.Stop() } catch {}
    }
    Stop-ProxyProcess
    if ($script:NotifyIcon) {
        $script:NotifyIcon.Visible = $false
        $script:NotifyIcon.Dispose()
    }
    foreach ($h in @($script:EvtOpenUI, $script:EvtLaunchAgy, $script:Mutex)) {
        if ($h) {
            try { $h.Dispose() } catch {}
        }
    }
}
