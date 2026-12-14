param([string]$Link, [switch]$DryRun)

# Windows hands every claude:// link here once "Claude Link Router" is the default app for CLAUDE links.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$logFile = Join-Path $PSScriptRoot 'router.log'
$Link = "$Link".Trim().Trim('"')

try {
    Import-Module (Join-Path $PSScriptRoot 'ClaudeProfiles.psm1') -Force
    if (-not (Test-ClaudeLink $Link)) {
        if ($DryRun) { 'rejected (not a well-formed claude:// link)'; exit 1 }
        Write-RouterLog $logFile 'rejected  (not a well-formed claude:// link)'
        exit 1
    }

    $config = Read-ProfileConfig $root 3>$null
    $instances = @(Get-ClaudeInstance $root $config)

    $decision = Get-LinkTarget -Link $Link `
        -Running @($instances | ForEach-Object Name) `
        -SsoProfiles @($config.profiles | Where-Object ssoSignIn | ForEach-Object name) `
        -StoredIn {
            param($name, $id)
            $dirs = @($instances | Where-Object { $_.Name -eq $name } | ForEach-Object { $_.DataDirs })
            Test-IdStored $dirs $id
        } `
        -LastUsed {
            param($names)
            Get-LastUsedInstance @($instances | Where-Object { $names -contains $_.Name })
        }

    if ($DryRun) { "$($decision.Target) ($($decision.Reason))"; exit 0 }

    Write-RouterLog $logFile "$($decision.Target)  ($($decision.Reason))  $(Get-LinkPath $Link)"
    $dataDir = if ($decision.Target -eq 'default') { $null } else { Get-ProfileDataDir $root $decision.Target }
    Open-ClaudeLink (Get-ClaudeLauncher) $dataDir $Link
}
catch {
    # Fail open: a link that can't be routed still reaches Claude, in the default instance.
    $message = $_.Exception.Message
    if ($DryRun) { "error ($message)"; exit 1 }
    $path = ($Link -split '[?#]', 2)[0]
    if (-not (Get-Command Open-ClaudeLink -ErrorAction SilentlyContinue)) {
        try { Add-Content -LiteralPath $logFile -Value "$(Get-Date -Format s)  dropped  (error: $message)  $path" } catch { $null = $_ }
        exit 1
    }
    Write-RouterLog $logFile "default  (error: $message)  $path"
    try { Open-ClaudeLink (Get-ClaudeLauncher) $null $Link }
    catch { Write-RouterLog $logFile "dropped  (error: $($_.Exception.Message))" }
    exit 1
}
