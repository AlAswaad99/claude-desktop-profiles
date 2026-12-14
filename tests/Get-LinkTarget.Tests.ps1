# Plain PowerShell tests for the routing rules (no Pester needed). Exits 1 on any failure.
Import-Module (Join-Path $PSScriptRoot '..\src\ClaudeProfiles.psm1') -Force
$script:failures = 0

function Assert-Target($label, $expected, $actual) {
    if ($actual.Target -eq $expected) { Write-Host "ok    $label -> $expected ($($actual.Reason))" }
    else { Write-Host "FAIL  $label -> expected $expected, got $($actual.Target) ($($actual.Reason))"; $script:failures++ }
}

$id = '8f291d8e-5a54-49e3-8c5b-eca709a8fca8'
$nothingStored = { param($n, $i) $false }
$storedIn = { param($where) { param($n, $i) $n -eq $where }.GetNewClosure() }
$lastUsed = { param($who) { param($names) if ($names -contains $who) { $who } else { $null } }.GetNewClosure() }

Assert-Target 'only default running' 'default' (Get-LinkTarget -Link "claude://claude.ai/chat/$id" -Running 'default' -SsoProfiles 'Work' -StoredIn (& $storedIn 'Work') -LastUsed (& $lastUsed 'Work'))
Assert-Target 'nothing running' 'default' (Get-LinkTarget -Link 'claude://claude.ai/new' -Running @() -SsoProfiles @() -StoredIn $nothingStored -LastUsed (& $lastUsed $null))
Assert-Target 'sso goes to the sso profile' 'Work' (Get-LinkTarget -Link 'claude://claude.ai/sso-callback?code=x&state=y' -Running 'default', 'Work' -SsoProfiles 'Work' -StoredIn $nothingStored -LastUsed (& $lastUsed 'default'))
Assert-Target 'sso with two sso profiles uses last used' 'Client' (Get-LinkTarget -Link 'claude://claude.ai/sso-callback?code=x' -Running 'default', 'Work', 'Client' -SsoProfiles 'Work', 'Client' -StoredIn $nothingStored -LastUsed (& $lastUsed 'Client'))
Assert-Target 'sso, no sso profile configured, last used' 'default' (Get-LinkTarget -Link 'claude://claude.ai/sso-callback?code=x' -Running 'default', 'Work' -SsoProfiles @() -StoredIn $nothingStored -LastUsed (& $lastUsed 'default'))
Assert-Target 'chat id stored in one profile wins over last used' 'Work' (Get-LinkTarget -Link "claude://claude.ai/chat/$id" -Running 'default', 'Work' -SsoProfiles @() -StoredIn (& $storedIn 'Work') -LastUsed (& $lastUsed 'default'))
Assert-Target 'chat id stored in both falls back to last used' 'default' (Get-LinkTarget -Link "claude://claude.ai/chat/$id" -Running 'default', 'Work' -SsoProfiles @() -StoredIn { param($n, $i) $true } -LastUsed (& $lastUsed 'default'))
Assert-Target 'connector callback follows last used window' 'Work' (Get-LinkTarget -Link 'claude://claude.ai/mcp-auth-callback?code=x' -Running 'default', 'Work' -SsoProfiles @() -StoredIn $nothingStored -LastUsed (& $lastUsed 'Work'))
Assert-Target 'no window found falls back to default' 'default' (Get-LinkTarget -Link 'claude://claude.ai/new' -Running 'default', 'Work' -SsoProfiles @() -StoredIn $nothingStored -LastUsed (& $lastUsed $null))

if ($script:failures) { Write-Host "$script:failures failure(s)"; exit 1 }
Write-Host 'All tests passed.'
