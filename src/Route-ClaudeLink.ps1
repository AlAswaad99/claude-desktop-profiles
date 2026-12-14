param([string]$Link, [switch]$DryRun)

# Windows hands every claude:// link here once "Claude Link Router" is the default app for CLAUDE links.
Import-Module (Join-Path $PSScriptRoot 'ClaudeProfiles.psm1') -Force
$root = Split-Path $PSScriptRoot -Parent
$logFile = Join-Path $PSScriptRoot 'router.log'

$Link = "$Link".Trim().Trim('"')
if ($Link -notmatch '^claude://') { exit 1 }

$config = Read-ProfileConfig $root
$instances = @(Get-ClaudeInstances $root $config)
$defaultDirs = Get-DefaultDataDirs

$decision = Get-LinkTarget -Link $Link `
    -Running @($instances | ForEach-Object Name) `
    -SsoProfiles @($config.profiles | Where-Object ssoSignIn | ForEach-Object name) `
    -StoredIn {
        param($name, $id)
        $dirs = if ($name -eq 'default') { $defaultDirs } else { @(Get-ProfileDataDir $root $name) }
        Test-IdStored $dirs $id
    } `
    -LastUsed {
        param($names)
        Get-LastUsedInstance @($instances | Where-Object { $names -contains $_.Name })
    }

if ($DryRun) { "$($decision.Target) ($($decision.Reason))"; exit 0 }

# Log only the path: the query of a sign-in link holds a one-time code.
$path = ($Link -split '[?#]', 2)[0]
Add-Content -LiteralPath $logFile -Value "$(Get-Date -Format s)  $($decision.Target)  ($($decision.Reason))  $path"

$dataDir = if ($decision.Target -eq 'default') { $null } else { Get-ProfileDataDir $root $decision.Target }
Open-ClaudeLink (Get-ClaudeLauncher) $dataDir $Link
