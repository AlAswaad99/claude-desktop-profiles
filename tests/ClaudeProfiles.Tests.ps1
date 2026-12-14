# Plain PowerShell tests (no Pester needed). A case fails if its check fails or it throws. Exits 1 on any failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot '..\src\ClaudeProfiles.psm1') -Force
$script:failures = 0
$script:cases = 0

function Test-Case([string]$Label, [scriptblock]$Body, $Value) {
    $script:cases++
    try {
        $result = & $Body $Value
        if ($result -eq $true) { Write-Host "ok    $Label" }
        else { Write-Host "FAIL  $Label -> $result"; $script:failures++ }
    }
    catch { Write-Host "FAIL  $Label -> threw: $($_.Exception.Message)"; $script:failures++ }
}

function Assert-Equal($Expected, $Actual) {
    if ("$Expected" -ceq "$Actual") { return $true }
    return "expected '$Expected', got '$Actual'"
}

function New-TempDir {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("cdp-test-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $dir | Out-Null
    return $dir
}

# --- Routing rules
$id = '8f291d8e-5a54-49e3-8c5b-eca709a8fca8'
$nothingStored = { param($n, $i) $null = $n, $i; $false }
$storedIn = { param($where) { param($n, $i) $null = $i; $n -eq $where }.GetNewClosure() }
$lastUsed = { param($who) { param($names) if ($names -contains $who) { $who } else { $null } }.GetNewClosure() }
function Get-Target([string]$Link, [string[]]$Running, [string[]]$Sso, [scriptblock]$StoredIn, [scriptblock]$LastUsed) {
    (Get-LinkTarget -Link $Link -Running $Running -SsoProfiles $Sso -StoredIn $StoredIn -LastUsed $LastUsed).Target
}

Test-Case 'only default running' { Assert-Equal 'default' (Get-Target "claude://claude.ai/chat/$id" 'default' 'Work' (& $storedIn 'Work') (& $lastUsed 'Work')) }
Test-Case 'nothing running' { Assert-Equal 'default' (Get-Target 'claude://claude.ai/new' @() @() $nothingStored (& $lastUsed $null)) }
Test-Case 'sso goes to the sso profile' { Assert-Equal 'Work' (Get-Target 'claude://claude.ai/sso-callback?code=x&state=y' 'default', 'Work' 'Work' $nothingStored (& $lastUsed 'default')) }
Test-Case 'sso with two sso profiles uses last used' { Assert-Equal 'Client' (Get-Target 'claude://claude.ai/sso-callback?code=x' 'default', 'Work', 'Client' 'Work', 'Client' $nothingStored (& $lastUsed 'Client')) }
Test-Case 'sso, no sso profile configured, last used' { Assert-Equal 'default' (Get-Target 'claude://claude.ai/sso-callback?code=x' 'default', 'Work' @() $nothingStored (& $lastUsed 'default')) }
Test-Case 'chat id stored in one profile wins over last used' { Assert-Equal 'Work' (Get-Target "claude://claude.ai/chat/$id" 'default', 'Work' @() (& $storedIn 'Work') (& $lastUsed 'default')) }
Test-Case 'chat id stored in both falls back to last used' { Assert-Equal 'default' (Get-Target "claude://claude.ai/chat/$id" 'default', 'Work' @() { param($n, $i) $null = $n, $i; $true } (& $lastUsed 'default')) }
Test-Case 'id in the query is not a chat id' { Assert-Equal 'default' (Get-Target "claude://claude.ai/new?organization=$id" 'default', 'Work' @() (& $storedIn 'Work') (& $lastUsed 'default')) }
Test-Case 'connector callback follows last used window' { Assert-Equal 'Work' (Get-Target 'claude://claude.ai/mcp-auth-callback?code=x' 'default', 'Work' @() $nothingStored (& $lastUsed 'Work')) }
Test-Case 'no window found falls back to default' { Assert-Equal 'default' (Get-Target 'claude://claude.ai/new' 'default', 'Work' @() $nothingStored (& $lastUsed $null)) }

# --- Profile names
foreach ($bad in '', ' ', '.', '..', 'Work.', ' Work', 'Work ', 'a/b', 'a\b', 'x"y', 'default', 'Default', 'router', 'CON', 'con.txt', 'LPT1', ('x' * 65)) {
    Test-Case "name '$bad' is refused" { param($v) if (Get-NameProblem $v) { $true } else { 'accepted' } } $bad
}
foreach ($good in 'Work', 'Client A', 'my-work_2', 'v1.2', 'Console') {
    Test-Case "name '$good' is accepted" { param($v) Assert-Equal '' (Get-NameProblem $v) } $good
}
Test-Case "label 'Default' is accepted" { Assert-Equal '' (Get-NameProblem 'Default' -Label) }
Test-Case "label 'Personal.' is refused" { if (Get-NameProblem 'Personal.' -Label) { $true } else { 'accepted' } }

# --- Links
foreach ($good in 'claude://claude.ai/new', 'claude://claude.ai/sso-callback?code=a%22b&state=y', "claude://claude.ai/chat/$id", 'CLAUDE://claude.ai/new') {
    Test-Case "link '$good' is accepted" { param($v) Assert-Equal 'True' (Test-ClaudeLink $v) } $good
}
foreach ($bad in '', 'https://claude.ai/new', 'claude:new', 'claude://claude.ai/new" --inspect=9229 "x', 'claude://claude.ai/a b', "claude://claude.ai/a`tb", 'claude://claude.ai/new\', ('claude://x/' + ('a' * 9000))) {
    Test-Case "link '$($bad.Substring(0, [Math]::Min(45, $bad.Length)))' is refused" { param($v) Assert-Equal 'False' (Test-ClaudeLink $v) } $bad
}
Test-Case 'log path drops query and fragment' { Assert-Equal 'claude://claude.ai/sso-callback' (Get-LinkPath 'claude://claude.ai/sso-callback?code=secret#frag') }

# --- Launch arguments
Test-Case 'launch arguments for a profile' { Assert-Equal '--user-data-dir="C:\p\Work" -- "claude://claude.ai/new"' ((Get-LaunchArgument 'C:\p\Work\' 'claude://claude.ai/new') -join ' ') }
Test-Case 'launch arguments for the default instance' { Assert-Equal '-- "claude://claude.ai/new"' ((Get-LaunchArgument $null 'claude://claude.ai/new') -join ' ') }
Test-Case 'launch arguments refuse a link with a quote' {
    try { Get-LaunchArgument $null 'claude://claude.ai/new" --inspect' | Out-Null; 'did not throw' } catch { $true }
}

# --- Command lines and paths
Test-Case 'user-data-dir quoted' { Assert-Equal 'C:\A B\Work' (Get-UserDataDir '"C:\x\Claude.exe" --user-data-dir="C:\A B\Work" --flag') }
Test-Case 'user-data-dir unquoted' { Assert-Equal 'C:\p\Work' (Get-UserDataDir 'Claude.exe --type=gpu-process --user-data-dir=C:\p\Work /prefetch:2') }
Test-Case 'user-data-dir absent' { Assert-Equal '' (Get-UserDataDir '"C:\x\Claude.exe"') }
Test-Case 'paths compare after normalising' { Assert-Equal (ConvertTo-NormalPath 'C:\Foo\Bar\') (ConvertTo-NormalPath '"c:\foo\bar"') }
Test-Case 'bad path normalises to empty' { Assert-Equal '' (ConvertTo-NormalPath 'C:\a<b>|c') }

# --- Router command
Test-Case 'router command hides the console on new Windows' { Assert-Equal 'True' ((Get-RouterCommand 'C:\r\Route-ClaudeLink.ps1' 26100) -like '*conhost.exe" --headless "*powershell.exe" * -File "C:\r\Route-ClaudeLink.ps1" "%1"') }
Test-Case 'router command runs PowerShell directly on old Windows' { Assert-Equal 'True' ((Get-RouterCommand 'C:\r\Route-ClaudeLink.ps1' 17763) -like '"*powershell.exe" *"%1"') }

# --- profiles.json
Test-Case 'missing config gives defaults' {
    $dir = New-TempDir
    try { $c = Read-ProfileConfig $dir; Assert-Equal 'Personal/0' "$($c.defaultName)/$(@($c.profiles).Count)" } finally { Remove-Item $dir -Recurse -Force }
}
Test-Case 'config with missing fields and bad names still reads' {
    $dir = New-TempDir
    try {
        '{"profiles":[{"name":"Work"},{"name":".."},{"name":"router","ssoSignIn":true},{"other":1},"x",{"name":"work"}]}' |
            Set-Content -LiteralPath (Join-Path $dir 'profiles.json')
        $c = Read-ProfileConfig $dir 3>$null
        Assert-Equal 'Personal|Work:False' "$($c.defaultName)|$((@($c.profiles) | ForEach-Object { "$($_.name):$($_.ssoSignIn)" }) -join ',')"
    }
    finally { Remove-Item $dir -Recurse -Force }
}
Test-Case 'config round-trips a single profile' {
    $dir = New-TempDir
    try {
        Save-ProfileConfig $dir ([pscustomobject]@{ defaultName = 'Home'; profiles = @([pscustomobject]@{ name = 'Work'; ssoSignIn = $true }) })
        $c = Read-ProfileConfig $dir
        Assert-Equal 'Home|Work:True' "$($c.defaultName)|$((@($c.profiles) | ForEach-Object { "$($_.name):$($_.ssoSignIn)" }) -join ',')"
    }
    finally { Remove-Item $dir -Recurse -Force }
}

# --- Router log
Test-Case 'router log rotates when full' {
    $dir = New-TempDir
    try {
        $log = Join-Path $dir 'router.log'
        Write-RouterLog $log 'first' 10
        Write-RouterLog $log "second`r`nline" 10
        Assert-Equal 'True|True' "$((Get-Content -LiteralPath "$log.1") -like '*first')|$((Get-Content -LiteralPath $log) -like '*second line')"
    }
    finally { Remove-Item $dir -Recurse -Force }
}

Write-Host ''
if ($script:failures) { Write-Host "$script:failures of $script:cases case(s) failed"; exit 1 }
Write-Host "All $script:cases cases passed."
