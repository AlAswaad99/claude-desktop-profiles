<#
.SYNOPSIS
    Removes the claude:// link router. Profile folders (your sign-ins and local data) are kept.
.EXAMPLE
    .\uninstall.ps1 -RemoveShortcuts
#>
param(
    [string]$Root = (Join-Path $env:USERPROFILE 'ClaudeProfiles'),
    [switch]$RemoveShortcuts
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\ClaudeProfiles.psm1') -Force

if (Test-InsideClaudeApp) {
    throw 'Run this from a normal PowerShell window, not from a shell inside Claude Desktop: Windows keeps registry changes made there private to the app, so the link router would stay registered.'
}

$wasDefault = Test-RouterIsLinkDefault
Unregister-LinkRouter
$runtime = Get-RouterDir $Root
Remove-Item -LiteralPath $runtime -Recurse -Force -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $runtime) { Write-Warning "Could not remove all of $runtime (a file may be in use); delete it yourself." }
Write-Host 'Link router removed.'

if ($RemoveShortcuts) {
    $config = Read-ProfileConfig $Root
    $desktop = [Environment]::GetFolderPath('Desktop')
    foreach ($label in @($config.defaultName) + @($config.profiles | ForEach-Object name)) {
        Remove-Item -LiteralPath (Join-Path $desktop "Claude ($label).lnk") -ErrorAction SilentlyContinue
    }
    foreach ($ico in 'claude.ico', 'claude-profile.ico') { Remove-Item -LiteralPath (Join-Path $Root $ico) -ErrorAction SilentlyContinue }
    Write-Host 'Desktop shortcuts removed.'
}

if ($wasDefault) {
    Write-Host ''
    Write-Host 'Windows still has Claude Link Router saved as the default for CLAUDE links. In the Settings page that opens now,'
    Write-Host 'choose Claude for CLAUDE links (Choose defaults by link type > CLAUDE). If Windows later asks which app to use, pick Claude.'
    Open-DefaultAppsPage
}
Write-Host "Profile data and profiles.json are still in $Root. Delete a profile's folder yourself to remove its sign-in and local data."
