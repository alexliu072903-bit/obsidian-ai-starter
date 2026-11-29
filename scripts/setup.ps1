# Obsidian AI Starter - Windows setup

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$VaultPath,

    [Parameter(Mandatory = $false)]
    [string]$GitHubUrl,

    [Parameter(Mandatory = $false)]
    [switch]$PushToGitHub
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$PiVersion = "0.82.1"
$VaultPackageVersion = "0.2.3"
$PluginRef = "3ccd701160009d256528ee7794e80ee95b380a74"
$PluginRepository = "https://github.com/sigilmakes/obsidian-pi-plugin.git"
$MinNodeVersion = [version]"22.19.0"
$RootDir = Split-Path -Parent $PSScriptRoot
$PatchFile = Join-Path $RootDir "patches\obsidian-pi-plugin-cross-platform.patch"

function Log([string]$Message) {
    Write-Host "  $Message" -ForegroundColor Cyan
}

function Ok([string]$Message) {
    Write-Host "  OK  $Message" -ForegroundColor Green
}

function Fail([string]$Message) {
    throw $Message
}

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $false)]
        [string[]]$Arguments = @()
    )

    $ErrorActionPreference = "Continue"
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath failed with exit code $LASTEXITCODE."
    }
}

function Get-NativeOutput {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $false)]
        [string[]]$Arguments = @()
    )

    $ErrorActionPreference = "Continue"
    $Output = & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath failed with exit code $LASTEXITCODE."
    }
    return $Output
}

function Require-Command([string]$Name) {
    $Command = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $Command) {
        Fail "$Name is not installed or not available on PATH."
    }
    if ($Command.Source) { return $Command.Source }
    return $Command.Name
}

function Set-PluginData {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DataPath,

        [Parameter(Mandatory = $true)]
        [string]$PiBinaryPath
    )

    if (Test-Path $DataPath) {
        try {
            $Data = Get-Content -LiteralPath $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -eq $Data -or $Data -isnot [PSCustomObject]) { throw "Settings must be a JSON object." }
        }
        catch {
            Fail "Cannot parse existing plugin settings at ${DataPath}: $($_.Exception.Message)"
        }
    }
    else {
        $Data = New-Object PSObject
    }

    $Defaults = [ordered]@{
        piBinaryPath     = $PiBinaryPath
        workingDirectory = ""
        defaultProvider  = ""
        defaultModel     = ""
        sessionSaveDir   = "Pi-Sessions"
        persistSessions  = $true
        thinkingLevel    = "medium"
    }

    foreach ($Entry in $Defaults.GetEnumerator()) {
        if ($Entry.Key -eq "piBinaryPath" -or -not ($Data.PSObject.Properties.Name -contains $Entry.Key)) {
            $Data | Add-Member -NotePropertyName $Entry.Key -NotePropertyValue $Entry.Value -Force
        }
    }

    $Json = $Data | ConvertTo-Json -Depth 100
    [IO.File]::WriteAllText($DataPath, "$Json`n", (New-Object Text.UTF8Encoding($false)))
}

function Write-GitIgnoreIfMissing {
    $GitIgnorePath = Join-Path $VaultPath ".gitignore"
    if (Test-Path $GitIgnorePath) {
        Ok "Existing .gitignore preserved"
        return
    }

    @"
.obsidian/workspace.json
.obsidian/workspace-mobile.json
.obsidian/plugins/*/data.json
.trash/
.DS_Store
"@ | ForEach-Object { [IO.File]::WriteAllText($GitIgnorePath, "$_`n", (New-Object Text.UTF8Encoding($false))) }
    Ok "Created a conservative Obsidian .gitignore"
}

function Push-PrivateBackup {
    if (-not $PushToGitHub) {
        return
    }
    if ([string]::IsNullOrWhiteSpace($GitHubUrl)) {
        Fail "-PushToGitHub requires -GitHubUrl."
    }

    Write-Host ""
    Log "Preparing an optional GitHub backup."
    Log "Use an empty PRIVATE repository. This script cannot verify repository visibility."

    $Existing = $false
    $CurrentBranch = "main"
    $ExistingOrigin = ""
    $ErrorActionPreference = "Continue"
    $Top = & $GitPath -C $VaultPath rev-parse --show-toplevel 2>$null
    $TopExit = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    if ($TopExit -eq 0) {
        if ([IO.Path]::GetFullPath($Top) -ne $VaultPath) { Fail "Vault is inside a parent Git repository." }
        $Existing = $true
        $CurrentBranch = Get-NativeOutput $GitPath @("-C", $VaultPath, "symbolic-ref", "--quiet", "--short", "HEAD")
        Invoke-Native $GitPath @("-C", $VaultPath, "diff", "--cached", "--quiet")
        $Remotes = @(Get-NativeOutput $GitPath @("-C", $VaultPath, "remote"))
        if ($Remotes -contains "origin") {
            $ExistingOrigin = Get-NativeOutput $GitPath @("-C", $VaultPath, "remote", "get-url", "--all", "origin")
            $PushOrigin = Get-NativeOutput $GitPath @("-C", $VaultPath, "remote", "get-url", "--push", "--all", "origin")
            if ($ExistingOrigin -cne $GitHubUrl -or $PushOrigin -cne $GitHubUrl) { Fail "Existing origin does not match -GitHubUrl." }
        }
    } elseif (Test-Path -LiteralPath (Join-Path $VaultPath ".git")) { Fail "Invalid Git metadata in vault." }

    $RemoteRefs = Get-NativeOutput $GitPath @("-C", $VaultPath, "ls-remote", $GitHubUrl)
    if ($RemoteRefs) { Fail "The remote is not empty. Refusing to overwrite or merge automatically." }
    Write-Host "Backup preview (file snapshot; existing history is also pushed on $CurrentBranch):"
    $PreviewIndex = Join-Path $BuildRoot "backup-preview.index"
    $PreviewGit = Join-Path $BuildRoot "backup-preview.git"
    $PreviewExcludes = Join-Path $BuildRoot "backup-excludes"
    $Exclusions = ""
    if (-not (Test-Path -LiteralPath (Join-Path $VaultPath ".gitignore"))) {
        $Exclusions = ".obsidian/workspace.json`n.obsidian/workspace-mobile.json`n.obsidian/plugins/*/data.json`n.trash/`n.DS_Store`n"
    }
    [IO.File]::WriteAllText($PreviewExcludes, $Exclusions, (New-Object Text.UTF8Encoding($false)))
    $PreviousIndex = $env:GIT_INDEX_FILE
    try {
        if ($Existing) {
            $GitDir = Get-NativeOutput $GitPath @("-C", $VaultPath, "rev-parse", "--absolute-git-dir")
            $OriginalIndex = Join-Path $GitDir "index"
            if (Test-Path -LiteralPath $OriginalIndex) { Copy-Item -LiteralPath $OriginalIndex -Destination $PreviewIndex }
            $env:GIT_INDEX_FILE = $PreviewIndex
            Invoke-Native $GitPath @("-C", $VaultPath, "-c", "core.excludesFile=$PreviewExcludes", "add", "--", ".")
            Invoke-Native $GitPath @("-C", $VaultPath, "ls-files")
        } else {
            Invoke-Native $GitPath @("init", "--bare", "-q", $PreviewGit)
            Invoke-Native $GitPath @("--git-dir=$PreviewGit", "--work-tree=$VaultPath", "-c", "core.excludesFile=$PreviewExcludes", "add", "--", ".")
            Invoke-Native $GitPath @("--git-dir=$PreviewGit", "--work-tree=$VaultPath", "ls-files")
        }
    } finally { $env:GIT_INDEX_FILE = $PreviousIndex }
    Log "A conservative .gitignore is created only if missing. Existing history is preserved and will also leave this machine."
    $Confirmation = Read-Host "Push to ${GitHubUrl}? Type 'push' to continue"
    if ($Confirmation -cne "push") { Fail "GitHub backup cancelled. No Git files were staged or pushed by this run." }
    if (-not $Existing) { Invoke-Native $GitPath @("-C", $VaultPath, "init", "-b", "main") }
    Invoke-Native $GitPath @("-C", $VaultPath, "diff", "--cached", "--quiet")
    if (-not $ExistingOrigin) { Invoke-Native $GitPath @("-C", $VaultPath, "remote", "add", "origin", $GitHubUrl) }
    Write-GitIgnoreIfMissing
    Invoke-Native $GitPath @("-C", $VaultPath, "add", "--", ".")
    & $GitPath -C $VaultPath diff --cached --quiet
    if ($LASTEXITCODE -eq 0) {
        Ok "No new vault files to commit"
    }
    elseif ($LASTEXITCODE -eq 1) {
        Invoke-Native -FilePath $GitPath -Arguments @(
            "-C", $VaultPath, "commit", "-m", "Initial private Obsidian vault backup"
        )
    }
    else {
        Fail "git diff failed with exit code $LASTEXITCODE."
    }

    try { Invoke-Native $GitPath @("-C", $VaultPath, "push", "-u", "origin", $CurrentBranch) }
    catch { Fail "Push failed. Local commit retained; resolve the remote issue and retry git push -u origin $CurrentBranch. $_" }
    Ok "Vault pushed to GitHub"
}

Write-Host ""
Write-Host "Obsidian AI Starter - Windows setup" -ForegroundColor Magenta
Write-Host ""

if ($PSVersionTable.PSEdition -eq "Core" -and -not $IsWindows) {
    Fail "This script supports Windows only. Use scripts/setup.sh on macOS."
}

if (-not (Test-Path -LiteralPath $VaultPath -PathType Container)) {
    Fail "Vault path not found: $VaultPath"
}
$VaultPath = (Resolve-Path -LiteralPath $VaultPath).Path
if (-not (Test-Path (Join-Path $VaultPath ".obsidian") -PathType Container)) {
    Fail "The selected folder is not an Obsidian vault: .obsidian is missing."
}
Ok "Vault verified: $VaultPath"

$NodePath = Require-Command "node"
$NpmPath = Require-Command "npm.cmd"
$GitPath = Require-Command "git.exe"

$Bash = Get-Command "bash.exe" -ErrorAction SilentlyContinue
if (-not $Bash) {
    $GitBash = Join-Path $env:ProgramFiles "Git\bin\bash.exe"
    if (-not (Test-Path $GitBash)) {
        Fail "Pi requires bash on Windows. Install Git for Windows, then run this script again."
    }
}
Ok "Git Bash available"

$NodeVersionText = (Get-NativeOutput -FilePath $NodePath -Arguments @("-p", "process.versions.node") | Out-String).Trim()
$NodeVersion = [version]$NodeVersionText
if ($NodeVersion -lt $MinNodeVersion) {
    Fail "Node.js $MinNodeVersion or newer is required. Found $NodeVersion."
}
Ok "Node.js $NodeVersion"

Log "Installing Pi $PiVersion..."
Invoke-Native -FilePath $NpmPath -Arguments @(
    "install", "-g", "--ignore-scripts", "@earendil-works/pi-coding-agent@$PiVersion"
)
$PiCommand = Get-Command "pi.cmd" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $PiCommand) {
    Fail "Pi installed but pi.cmd was not found on PATH."
}
$PiPath = $PiCommand.Source
Ok "Pi installed at $PiPath"

Log "Installing pi-obsidian-vault $VaultPackageVersion..."
Invoke-Native -FilePath $PiPath -Arguments @("install", "npm:pi-obsidian-vault@$VaultPackageVersion")
Ok "Vault tools installed"

if (-not (Test-Path $PatchFile -PathType Leaf)) {
    Fail "Required patch not found: $PatchFile"
}

$BuildRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("obsidian-ai-starter-" + [guid]::NewGuid())
$PluginDir = Join-Path $BuildRoot "obsidian-pi-plugin"
New-Item -ItemType Directory -Force $PluginDir | Out-Null

$KeepBuild = $false
try {
    Log "Fetching the pinned Obsidian Pi plugin..."
    Invoke-Native -FilePath $GitPath -Arguments @("init", $PluginDir)
    Invoke-Native -FilePath $GitPath -Arguments @("-C", $PluginDir, "remote", "add", "origin", $PluginRepository)
    Invoke-Native -FilePath $GitPath -Arguments @("-C", $PluginDir, "fetch", "--depth", "1", "origin", $PluginRef)
    Invoke-Native -FilePath $GitPath -Arguments @("-C", $PluginDir, "checkout", "--detach", "FETCH_HEAD")
    Invoke-Native -FilePath $GitPath -Arguments @("-C", $PluginDir, "apply", $PatchFile)
    Ok "Plugin source prepared"

    Log "Building the Obsidian plugin..."
    Invoke-Native -FilePath $NpmPath -Arguments @("--prefix", $PluginDir, "ci", "--ignore-scripts")
    Invoke-Native -FilePath $NpmPath -Arguments @("--prefix", $PluginDir, "run", "build")
    Ok "Plugin built"

    $DestDir = Join-Path $VaultPath ".obsidian\plugins\pi-plugin"
    $CandidateDir = Join-Path $BuildRoot "candidate"
    $OldDir = Join-Path $BuildRoot "installed-backup"
    New-Item -ItemType Directory -Path $CandidateDir, $OldDir | Out-Null
    foreach ($Directory in @((Join-Path $VaultPath ".obsidian"), (Join-Path $VaultPath ".obsidian\plugins"), $DestDir)) {
        if (Test-Path -LiteralPath $Directory) {
            if ((Get-Item -Force -LiteralPath $Directory).Attributes -band [IO.FileAttributes]::ReparsePoint) { Fail "Plugin directory is a link: $Directory" }
        }
    }
    foreach ($File in @("main.js", "styles.css", "manifest.json")) {
        $Artifact = Join-Path $PluginDir $File
        if (-not (Test-Path -LiteralPath $Artifact -PathType Leaf) -or (Get-Item -LiteralPath $Artifact).Length -eq 0) { Fail "Build artifact missing or invalid: $File" }
        Copy-Item -LiteralPath $Artifact -Destination (Join-Path $CandidateDir $File)
    }
    $ManagedFiles = @("main.js", "styles.css", "manifest.json", "data.json")
    foreach ($File in $ManagedFiles) {
        $Target = Join-Path $DestDir $File
        if (Test-Path -LiteralPath $Target) {
            $Item = Get-Item -Force -LiteralPath $Target
            if ($Item.PSIsContainer -or ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Fail "Installed target is not an ordinary file: $Target" }
            Copy-Item -LiteralPath $Target -Destination (Join-Path $OldDir $File)
        }
    }
    $OldData = Join-Path $OldDir "data.json"
    if (Test-Path -LiteralPath $OldData) { Copy-Item -LiteralPath $OldData -Destination (Join-Path $CandidateDir "data.json") }
    Set-PluginData -DataPath (Join-Path $CandidateDir "data.json") -PiBinaryPath $PiPath
    function Same-File([string]$A, [string]$B) {
        return ((Test-Path -LiteralPath $A -PathType Leaf) -and (Test-Path -LiteralPath $B -PathType Leaf) -and
            (Get-FileHash -LiteralPath $A -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $B -Algorithm SHA256).Hash)
    }
    function Assert-Original([string]$File) {
        $Old = Join-Path $OldDir $File; $Target = Join-Path $DestDir $File
        if (Test-Path -LiteralPath $Old) { if (-not (Same-File $Old $Target)) { Fail "Plugin changed while preparing installation: $File" } }
        elseif (Test-Path -LiteralPath $Target) { Fail "Plugin appeared while preparing installation: $File" }
    }
    foreach ($File in $ManagedFiles) { Assert-Original $File }
    New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
    $Published = @()
    try {
        foreach ($File in $ManagedFiles) {
            $Temporary = Join-Path $DestDir ".install-$File-$PID"
            Copy-Item -LiteralPath (Join-Path $CandidateDir $File) -Destination $Temporary
            Assert-Original $File
            Move-Item -LiteralPath $Temporary -Destination (Join-Path $DestDir $File) -Force
            $Published += $File
        }
    } catch {
        foreach ($File in $Published) {
            $Target = Join-Path $DestDir $File
            if (Same-File $Target (Join-Path $CandidateDir $File)) {
                try {
                    if (Test-Path -LiteralPath (Join-Path $OldDir $File)) {
                        $Restore = Join-Path $DestDir ".restore-$File-$PID"
                        Copy-Item -LiteralPath (Join-Path $OldDir $File) -Destination $Restore
                        Move-Item -LiteralPath $Restore -Destination $Target -Force
                    } else { Remove-Item -LiteralPath $Target -Force }
                } catch { Write-Warning "Could not restore $Target. Backup retained at $OldDir"; $KeepBuild = $true }
            } else { Write-Warning "Preserved later change to $Target; inspect installation manually." }
        }
        throw
    } finally {
        foreach ($File in $ManagedFiles) { Remove-Item -LiteralPath (Join-Path $DestDir ".install-$File-$PID") -Force -ErrorAction SilentlyContinue }
    }
    Ok "Plugin installed in the vault"
    Push-PrivateBackup
}
finally {
    if (-not $KeepBuild -and (Test-Path -LiteralPath $BuildRoot)) {
        Remove-Item $BuildRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Setup complete." -ForegroundColor Green
Write-Host "Next: open README.md or README.zh-CN.md and finish the steps under 'Finish in Obsidian'."
