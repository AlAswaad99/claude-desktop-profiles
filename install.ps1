<#
.SYNOPSIS
    Sets up extra Claude Desktop profiles and the claude:// link router.
.EXAMPLE
    .\install.ps1 -Name Work -SsoProfile Work
.EXAMPLE
    .\install.ps1 -Name Work, Client -DefaultName Personal
#>
param(
    [Parameter(Mandatory)][string[]]$Name,
    [string[]]$SsoProfile = @(),
    [string]$DefaultName,
    [string]$Root = (Join-Path $env:USERPROFILE 'ClaudeProfiles'),
    [switch]$NoShortcuts
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\ClaudeProfiles.psm1') -Force

$launcher = Get-ClaudeLauncher
foreach ($n in $Name + $SsoProfile) {
    if ($n -notmatch '^[A-Za-z0-9 _.-]+$' -or $n -eq 'default') { throw "Profile name '$n' is not allowed: use letters, digits, space, '_', '-' or '.'." }
}
New-Item -ItemType Directory -Force -Path $Root | Out-Null

# Merge into profiles.json, keeping profiles from earlier runs.
$config = Read-ProfileConfig $Root
if ($DefaultName) { $config.defaultName = $DefaultName }
$profiles = @($config.profiles)
foreach ($n in $Name) {
    if (-not ($profiles | Where-Object { $_.name -eq $n })) { $profiles += [pscustomobject]@{ name = $n; ssoSignIn = $false } }
}
foreach ($n in $SsoProfile) {
    $p = $profiles | Where-Object { $_.name -eq $n }
    if (-not $p) { throw "-SsoProfile '$n' is not one of the profiles: $(@($profiles.name) -join ', ')" }
    $p.ssoSignIn = $true
}
$config.profiles = $profiles
Save-ProfileConfig $Root $config
foreach ($p in $profiles) { New-Item -ItemType Directory -Force -Path (Get-ProfileDataDir $Root $p.name) | Out-Null }

# Runtime copy, so the router keeps working if this folder is moved or deleted.
$runtime = Join-Path $Root 'router'
New-Item -ItemType Directory -Force -Path $runtime | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'src\ClaudeProfiles.psm1'), (Join-Path $PSScriptRoot 'src\Route-ClaudeLink.ps1') -Destination $runtime -Force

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

if (-not $NoShortcuts) {
    $desktop = [Environment]::GetFolderPath('Desktop')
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
Write-Host "Profiles in $Root : $(@($profiles.name) -join ', ') (plus the default, '$($config.defaultName)')."
if (-not $NoShortcuts) { Write-Host ('Desktop shortcuts: ' + (($items | ForEach-Object { "Claude ($($_.Label))" }) -join ', ')) }
Write-Host ''
Write-Host 'Last step, only you can do it: in the Settings page that opens now, set "Claude Link Router"'
Write-Host 'as the default for CLAUDE links (or Settings > Apps > Default apps > Choose defaults by link type > CLAUDE).'
Open-DefaultAppsPage
