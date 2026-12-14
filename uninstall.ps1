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

Unregister-LinkRouter
Remove-Item -LiteralPath (Join-Path $Root 'router') -Recurse -Force -ErrorAction SilentlyContinue
Write-Host 'Link router removed: claude:// links open in Claude Desktop directly again.'

if ($RemoveShortcuts) {
    $config = Read-ProfileConfig $Root
    $desktop = [Environment]::GetFolderPath('Desktop')
    foreach ($label in @($config.defaultName) + @($config.profiles | ForEach-Object name)) {
        Remove-Item -LiteralPath (Join-Path $desktop "Claude ($label).lnk") -ErrorAction SilentlyContinue
    }
    Write-Host 'Desktop shortcuts removed.'
}
Write-Host "Profile data is still in $Root. Delete a profile's folder yourself to remove its sign-in and local data."
