<#
.SYNOPSIS
    Sets up extra Claude Desktop profiles and the claude:// link router. Run it again to change profiles or update the router.
.EXAMPLE
    .\install.ps1 -Name Work -SsoProfile Work
.EXAMPLE
    .\install.ps1 -Name Work, Client -DefaultName Personal
.EXAMPLE
    .\install.ps1 -RemoveProfile Client -NoSsoProfile Work
.EXAMPLE
    .\install.ps1
    Updates the installed router to this version and keeps every profile.
#>
param(
    [string[]]$Name = @(),
    [string[]]$SsoProfile = @(),
    [string[]]$NoSsoProfile = @(),
    [string[]]$RemoveProfile = @(),
    [string]$DefaultName,
    [string]$Root = (Join-Path $env:USERPROFILE 'ClaudeProfiles'),
    [switch]$NoShortcuts
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\ClaudeProfiles.psm1') -Force

if (Test-InsideClaudeApp) {
    throw 'Run this from a normal PowerShell window, not from a shell inside Claude Desktop: Windows keeps registry changes made there private to the app, so the link router would not be registered.'
}
$launcher = Get-ClaudeLauncher

# Work out the new profiles.json and check everything before changing anything.
$config = Read-ProfileConfig $Root
$oldDefaultName = $config.defaultName
if ($DefaultName) {
    $problem = Get-NameProblem $DefaultName -Label
    if ($problem) { throw "-DefaultName '$DefaultName' $problem" }
    $config.defaultName = $DefaultName
}
foreach ($n in $Name) {
    $problem = Get-NameProblem $n
    if ($problem) { throw "Profile name '$n' $problem" }
}

$profiles = @($config.profiles)
function Assert-KnownProfile([string]$Parameter, [string]$ProfileName) {
    if (-not ($profiles | Where-Object { $_.name -eq $ProfileName })) {
        throw "$Parameter '$ProfileName' is not one of the profiles: $((@($profiles | ForEach-Object name)) -join ', ')"
    }
}
foreach ($n in $RemoveProfile) {
    Assert-KnownProfile '-RemoveProfile' $n
    $profiles = @($profiles | Where-Object { $_.name -ne $n })
}
foreach ($n in $Name) {
    if (-not ($profiles | Where-Object { $_.name -eq $n })) { $profiles += [pscustomobject]@{ name = $n; ssoSignIn = $false } }
}
foreach ($n in $SsoProfile) { Assert-KnownProfile '-SsoProfile' $n; ($profiles | Where-Object { $_.name -eq $n }).ssoSignIn = $true }
foreach ($n in $NoSsoProfile) { Assert-KnownProfile '-NoSsoProfile' $n; ($profiles | Where-Object { $_.name -eq $n }).ssoSignIn = $false }

if ($profiles.Count -eq 0) { throw 'There are no extra profiles. Add one with -Name (e.g. -Name Work), or run uninstall.ps1 to remove the router.' }
$clash = $profiles | Where-Object { $_.name -eq $config.defaultName }
if ($clash) { throw "Profile '$($clash.name)' has the same name as the default instance's label. Pick another name, or change the label with -DefaultName." }

New-Item -ItemType Directory -Force -Path $Root | Out-Null
$config.profiles = $profiles
Save-ProfileConfig $Root $config
foreach ($p in $profiles) { New-Item -ItemType Directory -Force -Path (Get-ProfileDataDir $Root $p.name) | Out-Null }

# Runtime copy, so the router keeps working if this folder is moved or deleted.
$runtime = Get-RouterDir $Root
New-Item -ItemType Directory -Force -Path $runtime | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'src\ClaudeProfiles.psm1'), (Join-Path $PSScriptRoot 'src\Route-ClaudeLink.ps1') -Destination $runtime -Force
try { Export-ZOrderHelper $runtime }
catch { Write-Warning "Could not precompile the window helper ($($_.Exception.Message)); the router will compile it for each link, which is slower." }

$icon = $null
$profileIcon = $null
$iconSource = Get-ClaudeIconSource
if ($iconSource -and $iconSource -like '*.ico') {
    $icon = Join-Path $Root 'claude.ico'
    Copy-Item $iconSource $icon -Force
    $dark = $iconSource -replace 'Tray-Win32\.ico$', 'Tray-Win32-Dark.ico'
    $profileIcon = Join-Path $Root 'claude-profile.ico'
    if (Test-Path -LiteralPath $dark) { Copy-Item $dark $profileIcon -Force } else { Copy-Item $iconSource $profileIcon -Force }
}
elseif ($iconSource) { $icon = $iconSource; $profileIcon = $iconSource }

# Shortcuts for profiles removed now, or for a default label that changed, would open folders the router no longer knows.
$desktop = [Environment]::GetFolderPath('Desktop')
$stale = @($RemoveProfile)
if ($oldDefaultName -ne $config.defaultName) { $stale += $oldDefaultName }
foreach ($label in $stale) { Remove-Item -LiteralPath (Join-Path $desktop "Claude ($label).lnk") -ErrorAction SilentlyContinue }

if (-not $NoShortcuts) {
    $shell = New-Object -ComObject WScript.Shell
    $items = @([pscustomobject]@{ Label = $config.defaultName; Args = ''; Icon = $icon })
    $items += $profiles | ForEach-Object {
        [pscustomobject]@{ Label = $_.name; Args = "--user-data-dir=`"$(Get-ProfileDataDir $Root $_.name)`""; Icon = $profileIcon }
    }
    foreach ($i in $items) {
        $lnk = $shell.CreateShortcut((Join-Path $desktop "Claude ($($i.Label)).lnk"))
        $lnk.TargetPath = $launcher
        $lnk.Arguments = $i.Args
        $lnk.WorkingDirectory = $env:USERPROFILE
        if ($i.Icon) { $lnk.IconLocation = "$($i.Icon),0" }
        $lnk.Description = "Claude Desktop - $($i.Label)"
        $lnk.Save()
    }
}

Register-LinkRouter (Join-Path $runtime 'Route-ClaudeLink.ps1') $profileIcon

Write-Host ''
$sso = @($profiles | Where-Object ssoSignIn | ForEach-Object name)
Write-Host "Profiles in $Root : $(@($profiles | ForEach-Object name) -join ', ') (plus the default, '$($config.defaultName)')."
Write-Host "SSO sign-in profiles: $(if ($sso.Count) { $sso -join ', ' } else { 'none' })."
foreach ($n in $RemoveProfile) { Write-Host "Removed profile '$n'. Its data is still in $(Get-ProfileDataDir $Root $n); delete that folder yourself to remove it." }
if (-not $NoShortcuts) { Write-Host ('Desktop shortcuts: ' + (($items | ForEach-Object { "Claude ($($_.Label))" }) -join ', ')) }
Write-Host ''
if (Test-RouterIsLinkDefault) {
    Write-Host 'Claude Link Router is already the default app for CLAUDE links.'
}
else {
    Write-Host 'Last step, only you can do it: in the Settings page that opens now, set "Claude Link Router"'
    Write-Host 'as the default for CLAUDE links (or Settings > Apps > Default apps > Choose defaults by link type > CLAUDE).'
    Open-DefaultAppsPage -ForRouter
}
