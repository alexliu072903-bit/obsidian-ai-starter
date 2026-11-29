Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = Join-Path ([IO.Path]::GetTempPath()) "starter-test-$([Guid]::NewGuid())"
$Bin = Join-Path $Root 'bin'
$null = New-Item -ItemType Directory -Path $Bin -Force
$env:STARTER_REAL_GIT = (Get-Command git.exe -CommandType Application | Select-Object -First 1).Source
$env:STARTER_SCRIPT = (Resolve-Path (Join-Path $PSScriptRoot '../scripts/setup.ps1')).Path
$env:GIT_CONFIG_NOSYSTEM = '1'; $env:GIT_CONFIG_GLOBAL = Join-Path $Root 'empty-config'
$env:GIT_AUTHOR_NAME = 'Fixture'; $env:GIT_AUTHOR_EMAIL = 'fixture@example.test'
$env:GIT_COMMITTER_NAME = 'Fixture'; $env:GIT_COMMITTER_EMAIL = 'fixture@example.test'
$OldPath = $env:PATH; $env:PATH = "$Bin;$OldPath"
$Engine = (Get-Process -Id $PID).Path
function Write-Utf8($Path, $Text) { [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false))) }
Write-Utf8 (Join-Path $Bin 'npm.cmd') @'
@echo off
if "%~1"=="--prefix" if "%~3"=="run" (
 if "%FAIL_BUILD%"=="yes" exit /b 31
 >"%~2\main.js" echo new plugin
 if not "%MISSING_BUILD%"=="yes" >"%~2\styles.css" echo new styles
 >"%~2\manifest.json" echo {"id":"pi-plugin"}
)
exit /b 0
'@
Write-Utf8 (Join-Path $Bin 'pi.cmd') "@echo off`r`nexit /b 0`r`n"
$Bootstrap = Join-Path $Root 'bootstrap.ps1'
Write-Utf8 $Bootstrap @'
$ErrorActionPreference = 'Stop'
# Replace external build checkout only. Every vault Git operation uses real Git.
function global:git.exe {
    $arguments = @($args)
    if ($arguments.Count -gt 1 -and $arguments[0] -eq 'init' -and $arguments[1] -match 'obsidian-ai-starter-[^\\/]+[\\/]obsidian-pi-plugin$') {
        $null = New-Item -ItemType Directory -Path $arguments[1] -Force; $global:LASTEXITCODE = 0; return
    }
    if ($arguments.Count -gt 2 -and $arguments[0] -eq '-C' -and $arguments[1] -match 'obsidian-ai-starter-[^\\/]+[\\/]obsidian-pi-plugin$') {
        $global:LASTEXITCODE = if ($arguments[2] -eq 'apply' -and $env:FAIL_PATCH -eq 'yes') { 32 } else { 0 }; return
    }
    & $env:STARTER_REAL_GIT @arguments
    $global:LASTEXITCODE = $LASTEXITCODE
}
function global:Copy-Item {
    [CmdletBinding()]
    param([string]$LiteralPath, [string]$Destination, [switch]$Force)
    if ($env:FAIL_COPY -eq 'yes' -and $Destination -match '\.install-styles\.css-') {
        if ($env:LATER_EDIT -eq 'yes') { [IO.File]::WriteAllText((Join-Path (Split-Path $Destination) 'main.js'), 'later-user-edit') }
        throw 'Injected publication copy failure'
    }
    Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
}
try {
    $params = @{ VaultPath = $env:STARTER_VAULT }
    if ($env:STARTER_REMOTE) { $params.GitHubUrl = $env:STARTER_REMOTE; $params.PushToGitHub = $true }
    & $env:STARTER_SCRIPT @params
    exit 0
} catch { Write-Host $_; exit 1 }
'@
function G([string[]]$A) { $ErrorActionPreference = 'Continue'; $r = @(& $env:STARTER_REAL_GIT @A 2>&1); if ($LASTEXITCODE) { throw ($r -join "`n") }; return $r }
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Case($Name) {
    Write-Host "Fixture: $Name"
    $script:V = Join-Path $Root "$Name/My Vault $([char]0x7b14)$([char]0x8bb0)"
    $script:D = Join-Path $V '.obsidian/plugins/pi-plugin'
    $null = New-Item -ItemType Directory -Path $D -Force
    $env:STARTER_VAULT = $V; $env:STARTER_REMOTE = ''
    $env:FAIL_BUILD = ''; $env:FAIL_PATCH = ''; $env:MISSING_BUILD = ''; $env:FAIL_COPY = ''; $env:LATER_EDIT = ''
}
function Old {
    Write-Utf8 (Join-Path $D 'main.js') 'old-main'; Write-Utf8 (Join-Path $D 'styles.css') 'old-style'
    Write-Utf8 (Join-Path $D 'manifest.json') '{"id":"old"}'; Write-Utf8 (Join-Path $D 'custom.txt') 'unrelated'
}
function Unchanged {
    foreach ($pair in @(@('main.js','old-main'), @('styles.css','old-style'), @('manifest.json','{"id":"old"}'), @('custom.txt','unrelated'))) {
        Assert ([IO.File]::ReadAllText((Join-Path $D $pair[0])) -eq $pair[1]) "Old file overwritten: $($pair[0])"
    }
}
function Run([bool]$Success = $true, [string]$InputText = '') {
    $ErrorActionPreference = 'Continue'
    $output = @($InputText | & $Engine -NoProfile -ExecutionPolicy Bypass -File $Bootstrap 2>&1)
    $code = $LASTEXITCODE
    Assert (($code -eq 0) -eq $Success) "Unexpected exit $code`: $($output -join "`n")"
    if (-not $Success) { Assert (-not (($output -join "`n").Contains('Setup complete.'))) 'Failure reported setup complete' }
}
try {
    Case new; Run
    foreach ($file in @('main.js', 'styles.css', 'manifest.json', 'data.json')) { Assert (Test-Path -LiteralPath (Join-Path $D $file) -PathType Leaf) "Missing output $file" }
    Case custom; Old; Write-Utf8 (Join-Path $D 'data.json') '{"defaultProvider":"custom","persistSessions":false,"thinkingLevel":"high","custom":{"a":1}}'; Run; Run
    $data = Get-Content -LiteralPath (Join-Path $D 'data.json') -Raw | ConvertFrom-Json
    Assert ($data.defaultProvider -eq 'custom' -and $data.persistSessions -eq $false -and $data.thinkingLevel -eq 'high' -and $data.custom.a -eq 1 -and $data.piBinaryPath -and $data.sessionSaveDir -eq 'Pi-Sessions') 'Settings merge lost custom values'
    $bytes = [IO.File]::ReadAllBytes((Join-Path $D 'data.json')); Assert (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'Unexpected JSON BOM'
    Case badjson; Old; Write-Utf8 (Join-Path $D 'data.json') '{bad'; Run $false; Unchanged
    Assert ([IO.File]::ReadAllText((Join-Path $D 'data.json')) -eq '{bad') 'Bad JSON was overwritten'
    foreach ($failure in @('FAIL_PATCH', 'FAIL_BUILD', 'MISSING_BUILD', 'FAIL_COPY')) {
        Case $failure; Old; Write-Utf8 (Join-Path $D 'data.json') '{"custom":1}'; [Environment]::SetEnvironmentVariable($failure, 'yes', 'Process')
        Run $false; Unchanged; Assert ([IO.File]::ReadAllText((Join-Path $D 'data.json')) -eq '{"custom":1}') 'Failure changed settings'
    }
    Case later; Old; $env:FAIL_COPY = 'yes'; $env:LATER_EDIT = 'yes'; Run $false
    Assert ([IO.File]::ReadAllText((Join-Path $D 'main.js')) -eq 'later-user-edit') 'Rollback overwrote later user edit'
    Assert ([IO.File]::ReadAllText((Join-Path $D 'styles.css')) -eq 'old-style') 'Unpublished old style lost'
    Case branch
    $null = G @('-C', $V, 'init', '-q', '-b', 'notes'); Write-Utf8 (Join-Path $V 'n.md') note
    $null = G @('-C', $V, 'add', 'n.md'); $null = G @('-C', $V, 'commit', '-qm', 'initial'); $null = G @('-C', $V, 'branch', 'main')
    $main = G @('-C', $V, 'rev-parse', 'main'); $r = Join-Path $Root 'branch/remote.git'; $null = G @('init', '--bare', '-q', $r); $env:STARTER_REMOTE = $r
    Run $true 'push'
    Assert ((G @('-C', $V, 'symbolic-ref', '--short', 'HEAD')) -eq 'notes') 'Current branch renamed'
    Assert ((G @('-C', $V, 'rev-parse', 'main')) -eq $main) 'Other main ref overwritten'
    Case cancel
    $r = Join-Path $Root 'cancel/remote.git'; $null = G @('init', '--bare', '-q', $r); $env:STARTER_REMOTE = $r; Run $false 'cancel'
    Assert (-not (Test-Path -LiteralPath (Join-Path $V '.git'))) 'Cancelled backup initialized vault Git'
    Case dirty
    $null = G @('-C', $V, 'init', '-q'); Write-Utf8 (Join-Path $V 'n.md') note; $null = G @('-C', $V, 'add', 'n.md'); $before = G @('-C', $V, 'write-tree')
    $r = Join-Path $Root 'dirty/remote.git'; $null = G @('init', '--bare', '-q', $r); $env:STARTER_REMOTE = $r; Run $false
    Assert ((G @('-C', $V, 'write-tree')) -eq $before) 'Dirty index changed'
    Case origin
    $null = G @('-C', $V, 'init', '-q'); $null = G @('-C', $V, 'remote', 'add', 'origin', 'wrong'); $env:STARTER_REMOTE = 'nowhere'; Run $false
    Assert ((G @('-C', $V, 'remote', 'get-url', 'origin')) -eq 'wrong') 'Origin changed'
    Case reject
    $r = Join-Path $Root 'reject/remote.git'; $null = G @('init', '--bare', '-q', $r)
    Write-Utf8 (Join-Path $r 'hooks/pre-receive') "#!/bin/sh`nexit 1`n"; $env:STARTER_REMOTE = $r; Run $false 'push'; $null = G @('-C', $V, 'rev-parse', 'HEAD')
    Write-Host 'Windows installer fixtures passed (real PowerShell JSON merge and vault Git)'
} finally { $env:PATH = $OldPath; Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
