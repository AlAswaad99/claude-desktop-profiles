Set-StrictMode -Version 2.0

$script:ProgId = 'ClaudeLinkRouter.URL'
$script:AppName = 'Claude Link Router'
$script:CapabilitiesKey = 'Software\ClaudeLinkRouter\Capabilities'
$script:UuidPattern = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

function Get-ClaudeLauncher {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\claude-desktop.exe'),
        (Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe')
    )
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    throw 'Claude Desktop was not found. Install it from https://claude.ai/download first.'
}

function Get-ClaudeIconSource {
    $pkg = Get-AppxPackage -Name 'Claude' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($pkg) {
        $ico = Join-Path $pkg.InstallLocation 'app\resources\Tray-Win32.ico'
        if (Test-Path -LiteralPath $ico) { return $ico }
    }
    $exe = Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe'
    if (Test-Path -LiteralPath $exe) { return $exe }
    return $null
}

function ConvertTo-NormalPath([string]$Path) {
    if (-not $Path) { return '' }
    return [IO.Path]::GetFullPath($Path.Trim().Trim('"')).TrimEnd('\').ToLowerInvariant()
}

function Read-ProfileConfig([string]$Root) {
    $file = Join-Path $Root 'profiles.json'
    if (Test-Path -LiteralPath $file) {
        $raw = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        $profiles = @()
        foreach ($p in @($raw.profiles)) {
            if ($p -and $p.name) { $profiles += [pscustomobject]@{ name = [string]$p.name; ssoSignIn = [bool]$p.ssoSignIn } }
        }
        $defaultName = if ($raw.defaultName) { [string]$raw.defaultName } else { 'Personal' }
        return [pscustomobject]@{ defaultName = $defaultName; profiles = $profiles }
    }
    return [pscustomobject]@{ defaultName = 'Personal'; profiles = @() }
}

function Save-ProfileConfig([string]$Root, $Config) {
    $file = Join-Path $Root 'profiles.json'
    $obj = [ordered]@{ defaultName = $Config.defaultName; profiles = @($Config.profiles) }
    $obj | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $file -Encoding UTF8
}

function Get-ProfileDataDir([string]$Root, [string]$Name) { return Join-Path $Root $Name }

function Get-DefaultDataDirs {
    $dirs = @()
    $dirs += Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Claude-Data') -Directory -Filter 'claude_*' -ErrorAction SilentlyContinue | ForEach-Object FullName
    $dirs += Join-Path $env:APPDATA 'Claude'
    $dirs += Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'LocalCache\Roaming\Claude' }
    return @($dirs | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
}

# Running Claude Desktop main processes, each tagged with the profile it runs ('default' when it has no --user-data-dir).
function Get-ClaudeInstances([string]$Root, $Config) {
    $byDir = @{}
    foreach ($p in @($Config.profiles)) { $byDir[(ConvertTo-NormalPath (Get-ProfileDataDir $Root $p.name))] = $p.name }

    $procs = Get-CimInstance Win32_Process -Filter "Name='Claude.exe'" -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -and $_.CommandLine -notmatch '--type=' -and $_.ExecutablePath -and
        ($_.ExecutablePath -like '*\WindowsApps\Claude_*' -or $_.ExecutablePath -like '*\AnthropicClaude\*')
    }
    foreach ($proc in $procs) {
        $name = 'default'
        $m = [regex]::Match($proc.CommandLine, '--user-data-dir=(?:"([^"]+)"|(\S+))')
        if ($m.Success) {
            $dir = ConvertTo-NormalPath ($m.Groups[1].Value + $m.Groups[2].Value)
            $name = if ($byDir.ContainsKey($dir)) { $byDir[$dir] } else { $null }
        }
        if ($name) { [pscustomobject]@{ Name = $name; ProcessId = [int]$proc.ProcessId } }
    }
}

function Test-IdStored([string[]]$DataDirs, [string]$Id) {
    foreach ($root in $DataDirs) {
        foreach ($sub in 'Local Storage', 'IndexedDB') {
            $d = Join-Path $root $sub
            if (-not (Test-Path -LiteralPath $d)) { continue }
            $hit = Get-ChildItem -LiteralPath $d -Recurse -File -Include *.log, *.ldb -ErrorAction SilentlyContinue |
                Where-Object { $_.Length -lt 50MB } |
                Select-String -SimpleMatch $Id -List -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($hit) { return $true }
        }
    }
    return $false
}

# Name of the instance whose window is highest in the z-order, i.e. the Claude window used most recently.
function Get-LastUsedInstance($Instances) {
    if (-not ('ClaudeLinkRouterZOrder' -as [type])) {
        Add-Type @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class ClaudeLinkRouterZOrder {
    delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr p);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    public static List<uint> VisibleTitledWindowPids() {
        var pids = new List<uint>();
        EnumWindows((h, p) => {
            if (IsWindowVisible(h) && GetWindowTextLength(h) > 0) { uint pid; GetWindowThreadProcessId(h, out pid); pids.Add(pid); }
            return true;
        }, IntPtr.Zero);
        return pids;
    }
}
'@
    }
    foreach ($windowPid in [ClaudeLinkRouterZOrder]::VisibleTitledWindowPids()) {
        $hit = @($Instances | Where-Object { $_.ProcessId -eq [int]$windowPid }) | Select-Object -First 1
        if ($hit) { return $hit.Name }
    }
    return $null
}

# Decides which instance gets a claude:// link. Pure apart from the two script blocks, so it can be tested.
function Get-LinkTarget {
    param(
        [string]$Link,
        [string[]]$Running,
        [string[]]$SsoProfiles,
        [scriptblock]$StoredIn,
        [scriptblock]$LastUsed
    )
    $alive = @($Running | Where-Object { $_ } | Select-Object -Unique)
    $profilesRunning = @($alive | Where-Object { $_ -ne 'default' })
    if ($profilesRunning.Count -eq 0) { return [pscustomobject]@{ Target = 'default'; Reason = 'no profile running' } }

    if ($Link -match '^claude://claude\.ai/sso-callback(?:[?#/]|$)') {
        $sso = @($profilesRunning | Where-Object { $SsoProfiles -contains $_ })
        if ($sso.Count -eq 1) { return [pscustomobject]@{ Target = $sso[0]; Reason = 'sso sign-in' } }
        if ($sso.Count -gt 1) {
            $last = & $LastUsed $sso
            if ($last) { return [pscustomobject]@{ Target = $last; Reason = 'sso sign-in, last used' } }
        }
    }

    $id = [regex]::Match($Link, $script:UuidPattern).Value
    if ($id) {
        $holders = @($alive | Where-Object { & $StoredIn $_ $id })
        if ($holders.Count -eq 1) { return [pscustomobject]@{ Target = $holders[0]; Reason = 'id stored there' } }
    }

    $recent = & $LastUsed $alive
    if ($recent) { return [pscustomobject]@{ Target = $recent; Reason = 'last used window' } }
    return [pscustomobject]@{ Target = 'default'; Reason = 'fallback' }
}

function Open-ClaudeLink([string]$Launcher, [string]$DataDir, [string]$Link) {
    $argList = @()
    if ($DataDir) { $argList += "--user-data-dir=`"$DataDir`"" }
    $argList += '--', "`"$Link`""
    Start-Process -FilePath $Launcher -ArgumentList $argList
}

function Register-LinkRouter([string]$RouterScript, [string]$IconPath) {
    $progKey = "HKCU:\Software\Classes\$script:ProgId"
    $cmd = "`"$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$RouterScript`" `"%1`""

    foreach ($k in "$progKey\shell\open\command", "$progKey\Application", "$progKey\DefaultIcon", "HKCU:\$script:CapabilitiesKey\URLAssociations") {
        New-Item -Path $k -Force | Out-Null
    }
    Set-ItemProperty -LiteralPath $progKey -Name '(default)' -Value 'URL:claude'
    Set-ItemProperty -LiteralPath $progKey -Name 'URL Protocol' -Value ''
    Set-ItemProperty -LiteralPath $progKey -Name 'FriendlyTypeName' -Value 'Claude link'
    Set-ItemProperty -LiteralPath "$progKey\Application" -Name 'ApplicationName' -Value $script:AppName
    Set-ItemProperty -LiteralPath "$progKey\shell\open\command" -Name '(default)' -Value $cmd
    if ($IconPath) {
        Set-ItemProperty -LiteralPath "$progKey\Application" -Name 'ApplicationIcon' -Value "$IconPath,0"
        Set-ItemProperty -LiteralPath "$progKey\DefaultIcon" -Name '(default)' -Value "$IconPath,0"
    }

    $cap = "HKCU:\$script:CapabilitiesKey"
    Set-ItemProperty -LiteralPath $cap -Name 'ApplicationName' -Value $script:AppName
    Set-ItemProperty -LiteralPath $cap -Name 'ApplicationDescription' -Value 'Opens each claude:// link in the Claude Desktop profile it belongs to.'
    Set-ItemProperty -LiteralPath "$cap\URLAssociations" -Name 'claude' -Value $script:ProgId

    $regApps = 'HKCU:\Software\RegisteredApplications'
    if (-not (Test-Path $regApps)) { New-Item -Path $regApps -Force | Out-Null }
    Set-ItemProperty -LiteralPath $regApps -Name $script:AppName -Value $script:CapabilitiesKey
}

function Unregister-LinkRouter {
    Remove-Item -LiteralPath "HKCU:\Software\Classes\$script:ProgId" -Recurse -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath 'HKCU:\Software\ClaudeLinkRouter' -Recurse -ErrorAction SilentlyContinue
    Remove-ItemProperty -LiteralPath 'HKCU:\Software\RegisteredApplications' -Name $script:AppName -ErrorAction SilentlyContinue
}

function Open-DefaultAppsPage {
    Start-Process "ms-settings:defaultapps?registeredAppUser=$script:AppName"
}

Export-ModuleMember -Function Get-ClaudeLauncher, Get-ClaudeIconSource, Read-ProfileConfig, Save-ProfileConfig,
    Get-ProfileDataDir, Get-DefaultDataDirs, Get-ClaudeInstances, Test-IdStored, Get-LastUsedInstance, Get-LinkTarget,
    Open-ClaudeLink, Register-LinkRouter, Unregister-LinkRouter, Open-DefaultAppsPage
