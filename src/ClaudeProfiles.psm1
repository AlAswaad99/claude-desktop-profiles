Set-StrictMode -Version 2.0

$script:ProgId = 'ClaudeLinkRouter.URL'
$script:AppName = 'Claude Link Router'
$script:CapabilitiesKey = 'Software\ClaudeLinkRouter\Capabilities'
$script:RouterFolder = 'router'
$script:UuidPattern = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
$script:DeviceNames = @('CON', 'PRN', 'AUX', 'NUL') + (1..9 | ForEach-Object { "COM$_"; "LPT$_" })
$script:ZOrderSource = @'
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
    try { return [IO.Path]::GetFullPath($Path.Trim().Trim('"')).TrimEnd('\').ToLowerInvariant() }
    catch { return '' }
}

# Why a profile name or shortcut label can't be used, or $null when it can. -Label checks only what a file name needs.
function Get-NameProblem([string]$Name, [switch]$Label) {
    if (-not $Name -or -not $Name.Trim()) { return 'is empty.' }
    if ($Name.Length -gt 64) { return 'is longer than 64 characters.' }
    if ($Name -notmatch '^[A-Za-z0-9 _.-]+$') { return "has characters that aren't allowed: use letters, digits, space, '_', '-' or '.'." }
    if ($Name -match '^[ .]|[ .]$') { return "can't start or end with a space or a dot." }
    if ($script:DeviceNames -contains ($Name -split '\.')[0].Trim()) { return 'is a name Windows reserves for devices.' }
    if (-not $Label -and @('default', $script:RouterFolder) -contains $Name) { return "is reserved by this tool ('default', '$script:RouterFolder')." }
    return $null
}

function Get-JsonValue($Object, [string]$Name) {
    if ($null -eq $Object -or $Object -is [string]) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

function Read-ProfileConfig([string]$Root) {
    $config = [pscustomobject]@{ defaultName = 'Personal'; profiles = @() }
    $file = Join-Path $Root 'profiles.json'
    if (-not (Test-Path -LiteralPath $file)) { return $config }

    $raw = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    $defaultName = [string](Get-JsonValue $raw 'defaultName')
    if ($defaultName -and -not (Get-NameProblem $defaultName -Label)) { $config.defaultName = $defaultName }
    $profiles = @()
    foreach ($p in @(Get-JsonValue $raw 'profiles')) {
        $name = [string](Get-JsonValue $p 'name')
        if (-not $name) { continue }
        $problem = Get-NameProblem $name
        if ($problem) { Write-Warning "Skipping profile '$name' in ${file}: it $problem"; continue }
        if ($profiles | Where-Object { $_.name -eq $name }) { continue }
        $profiles += [pscustomobject]@{ name = $name; ssoSignIn = [bool](Get-JsonValue $p 'ssoSignIn') }
    }
    $config.profiles = $profiles
    return $config
}

function Save-ProfileConfig([string]$Root, $Config) {
    $file = Join-Path $Root 'profiles.json'
    $obj = [ordered]@{ defaultName = $Config.defaultName; profiles = @($Config.profiles) }
    $obj | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $file -Encoding UTF8
}

function Get-ProfileDataDir([string]$Root, [string]$Name) { return Join-Path $Root $Name }

function Get-RouterDir([string]$Root) { return Join-Path $Root $script:RouterFolder }

# Places the default instance may keep its data; used only when its running processes don't say which one.
function Get-DefaultDataDir {
    $dirs = @()
    $dirs += Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Claude-Data') -Directory -Filter 'claude_*' -ErrorAction SilentlyContinue | ForEach-Object FullName
    $dirs += Join-Path $env:APPDATA 'Claude'
    $dirs += Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'LocalCache\Roaming\Claude' }
    return @($dirs | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
}

function Get-UserDataDir([string]$CommandLine) {
    $m = [regex]::Match("$CommandLine", '--user-data-dir=(?:"([^"]+)"|(\S+))')
    if (-not $m.Success) { return $null }
    return $m.Groups[1].Value + $m.Groups[2].Value
}

# Running Claude Desktop main processes, each tagged with its profile ('default' when it has no --user-data-dir) and data folders.
function Get-ClaudeInstance([string]$Root, $Config) {
    $byDir = @{}
    foreach ($p in @($Config.profiles)) { $byDir[(ConvertTo-NormalPath (Get-ProfileDataDir $Root $p.name))] = $p.name }

    $all = @(Get-CimInstance Win32_Process -Filter "Name='Claude.exe'" -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -and $_.ExecutablePath -and
        ($_.ExecutablePath -like '*\WindowsApps\Claude_*' -or $_.ExecutablePath -like '*\AnthropicClaude\*')
    })
    foreach ($proc in @($all | Where-Object { $_.CommandLine -notmatch '--type=' })) {
        $dir = Get-UserDataDir $proc.CommandLine
        if ($dir) {
            $key = ConvertTo-NormalPath $dir
            if ($byDir.ContainsKey($key)) { [pscustomobject]@{ Name = $byDir[$key]; ProcessId = [int]$proc.ProcessId; DataDirs = @($dir) } }
            continue
        }
        # The default instance's child processes are started with the data folder it actually uses.
        $childDirs = @($all | Where-Object { $_.ParentProcessId -eq $proc.ProcessId } |
            ForEach-Object { Get-UserDataDir $_.CommandLine } | Where-Object { $_ } | Select-Object -Unique)
        $dirs = if ($childDirs.Count) { $childDirs } else { Get-DefaultDataDir }
        [pscustomobject]@{ Name = 'default'; ProcessId = [int]$proc.ProcessId; DataDirs = @($dirs) }
    }
}

function Test-IdStored([string[]]$DataDirs, [string]$Id) {
    foreach ($root in @($DataDirs | Where-Object { $_ })) {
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

function Import-ZOrderHelper {
    if ('ClaudeLinkRouterZOrder' -as [type]) { return }
    $dll = Join-Path $PSScriptRoot 'ClaudeLinkRouterZOrder.dll'
    if (Test-Path -LiteralPath $dll) { Add-Type -LiteralPath $dll }
    else { Add-Type -TypeDefinition $script:ZOrderSource }
}

# Compiles the window helper once at install, so the router doesn't compile C# for every link.
function Export-ZOrderHelper([string]$Folder) {
    $dll = Join-Path $Folder 'ClaudeLinkRouterZOrder.dll'
    if (Test-Path -LiteralPath $dll) { Remove-Item -LiteralPath $dll -Force }
    Add-Type -TypeDefinition $script:ZOrderSource -OutputAssembly $dll -OutputType Library
}

# Name of the instance whose window is highest in the z-order, i.e. the Claude window used most recently.
function Get-LastUsedInstance($Instances) {
    Import-ZOrderHelper
    foreach ($windowPid in [ClaudeLinkRouterZOrder]::VisibleTitledWindowPids()) {
        $hit = @($Instances | Where-Object { $_.ProcessId -eq [int]$windowPid }) | Select-Object -First 1
        if ($hit) { return $hit.Name }
    }
    return $null
}

# A link is passed on only if it is a well-formed claude:// URI with nothing that could break out of its quotes.
function Test-ClaudeLink([string]$Link) {
    if (-not $Link -or $Link.Length -gt 8192) { return $false }
    if ($Link -notmatch '^claude://') { return $false }
    if ($Link -match '["\\\s\x00-\x1f\x7f]') { return $false }
    $uri = $null
    return [Uri]::TryCreate($Link, [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -eq 'claude'
}

# The link without its query or fragment, which can hold a one-time sign-in code.
function Get-LinkPath([string]$Link) { return ($Link -split '[?#]', 2)[0] }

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

    $id = [regex]::Match((Get-LinkPath $Link), $script:UuidPattern).Value
    if ($id) {
        $holders = @($alive | Where-Object { & $StoredIn $_ $id })
        if ($holders.Count -eq 1) { return [pscustomobject]@{ Target = $holders[0]; Reason = 'id stored there' } }
    }

    $recent = & $LastUsed $alive
    if ($recent) { return [pscustomobject]@{ Target = $recent; Reason = 'last used window' } }
    return [pscustomobject]@{ Target = 'default'; Reason = 'fallback' }
}

function Get-LaunchArgument([string]$DataDir, [string]$Link) {
    if (-not (Test-ClaudeLink $Link)) { throw 'Refusing to pass on a link that is not a well-formed claude:// link.' }
    $argList = @()
    if ($DataDir) {
        if ($DataDir -match '"') { throw 'The profile folder path contains a quote.' }
        $argList += "--user-data-dir=`"$($DataDir.TrimEnd('\'))`""
    }
    $argList += '--', "`"$Link`""
    return $argList
}

function Open-ClaudeLink([string]$Launcher, [string]$DataDir, [string]$Link) {
    Start-Process -FilePath $Launcher -ArgumentList (Get-LaunchArgument $DataDir $Link)
}

function Write-RouterLog([string]$LogFile, [string]$Message, [long]$MaxBytes = 1MB) {
    try {
        $existing = Get-Item -LiteralPath $LogFile -ErrorAction SilentlyContinue
        if ($existing -and $existing.Length -ge $MaxBytes) { Move-Item -LiteralPath $LogFile -Destination "$LogFile.1" -Force }
        Add-Content -LiteralPath $LogFile -Value "$(Get-Date -Format s)  $($Message -replace '\s*[\r\n]+\s*', ' ')"
    }
    catch { Write-Verbose "Could not write the router log: $($_.Exception.Message)" }
}

# Command Windows runs for a link. conhost --headless (Windows 10 2004 and later) keeps a console window from flashing.
function Get-RouterCommand([string]$RouterScript, [int]$Build = [Environment]::OSVersion.Version.Build) {
    $ps = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $cmd = "`"$ps`" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$RouterScript`" `"%1`""
    $conhost = "$env:WINDIR\System32\conhost.exe"
    if ($Build -ge 19041 -and (Test-Path -LiteralPath $conhost)) { return "`"$conhost`" --headless $cmd" }
    return $cmd
}

function Register-LinkRouter([string]$RouterScript, [string]$IconPath) {
    $progKey = "HKCU:\Software\Classes\$script:ProgId"

    foreach ($k in "$progKey\shell\open\command", "$progKey\Application", "$progKey\DefaultIcon", "HKCU:\$script:CapabilitiesKey\URLAssociations") {
        New-Item -Path $k -Force | Out-Null
    }
    Set-ItemProperty -LiteralPath $progKey -Name '(default)' -Value 'URL:claude'
    Set-ItemProperty -LiteralPath $progKey -Name 'URL Protocol' -Value ''
    Set-ItemProperty -LiteralPath $progKey -Name 'FriendlyTypeName' -Value 'Claude link'
    Set-ItemProperty -LiteralPath "$progKey\Application" -Name 'ApplicationName' -Value $script:AppName
    Set-ItemProperty -LiteralPath "$progKey\shell\open\command" -Name '(default)' -Value (Get-RouterCommand $RouterScript)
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

# Whether the user picked the router as the default app for claude:// links (Windows 11 keeps it under UserChoiceLatest).
function Test-RouterIsLinkDefault {
    $base = 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\claude'
    foreach ($key in "$base\UserChoiceLatest\ProgId", "$base\UserChoice") {
        $value = Get-ItemProperty -LiteralPath $key -Name ProgId -ErrorAction SilentlyContinue
        if ($value) { return $value.ProgId -eq $script:ProgId }
    }
    return $false
}

# True when this shell runs inside Claude Desktop, whose MSIX container keeps registry changes private to the app.
function Test-InsideClaudeApp {
    $procId = $PID
    for ($i = 0; $i -lt 16 -and $procId; $i++) {
        $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue
        if (-not $proc) { return $false }
        if ($proc.ExecutablePath -like '*\WindowsApps\Claude_*') { return $true }
        $procId = [int]$proc.ParentProcessId
    }
    return $false
}

function Open-DefaultAppsPage([switch]$ForRouter) {
    if ($ForRouter) { Start-Process "ms-settings:defaultapps?registeredAppUser=$script:AppName" }
    else { Start-Process 'ms-settings:defaultapps' }
}

Export-ModuleMember -Function Get-ClaudeLauncher, Get-ClaudeIconSource, ConvertTo-NormalPath, Get-NameProblem, Read-ProfileConfig,
    Save-ProfileConfig, Get-ProfileDataDir, Get-RouterDir, Get-DefaultDataDir, Get-UserDataDir, Get-ClaudeInstance, Test-IdStored,
    Import-ZOrderHelper, Export-ZOrderHelper, Get-LastUsedInstance, Test-ClaudeLink, Get-LinkPath, Get-LinkTarget, Get-LaunchArgument,
    Open-ClaudeLink, Write-RouterLog, Get-RouterCommand, Register-LinkRouter, Unregister-LinkRouter, Test-RouterIsLinkDefault,
    Test-InsideClaudeApp, Open-DefaultAppsPage
