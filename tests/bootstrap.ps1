#Requires -Version 7.0
# Behavior tests for lib/bootstrap.ps1, scripts/commands/doctor.ps1 and scripts/commands/setup.ps1.
# Library functions run in this process against fixture PATH, module, font and
# APPDATA directories. The entry points run as child pwsh -NoProfile
# -NonInteractive processes on a fixture checkout, with .ps1 shims for winget,
# git, oh-my-posh, bat and every probed tool on a fixture-only PATH, and global
# wrapper functions standing in for Invoke-WebRequest and PSResourceGet.
# Nothing touches the runner's real home, profile, modules or network. Runs on
# Linux and macOS pwsh as well as Windows; Windows-only probes are guarded,
# and every guarded assertion prints a SKIP line.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$sourceRoot = Split-Path $PSScriptRoot -Parent
$powerShell = (Get-Process -Id $PID).Path
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-bootstrap-ps-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
$script:Passed = 0
$script:FixtureNumber = 0
$AutomatedSteps = @('W1-winget', 'W1-psresources', 'W1-font', 'W1-bat-theme', 'W1-chezmoi')
$HumanSteps = @('HW-clone', 'HW-deploy', 'HW-execution-policy', 'HW-ssh-agent', 'HW-wsl', 'HW-auth')
$InstallEvent = '^(winget |Install-PSResource |oh-my-posh font |Invoke-WebRequest |bat cache )'
$ScratchImport = '^(winget import -i ).+[\\/]dotfiles-bootstrap-[0-9a-f]{32}[\\/]winget\.json( --no-upgrade )'
$FontFile = 'Microsoft/Windows/Fonts/CaskaydiaMonoNerdFont-Regular.ttf'
$ThemeFile = 'bat/themes/Catppuccin Mocha.tmTheme'

# Version text each tool shim prints for its version flag (blank: no flag).
$ToolText = [ordered]@{
    git = 'git version 2.47.1.windows.1'; python = 'Python 3.12.7'; python3 = 'Python 3.12.7'; fzf = '0.60.0 (d4c1a6d)'
    zoxide = 'zoxide 0.9.6'; eza = "eza - A modern, maintained replacement for ls`nv0.20.10 [+git]"
    fd = 'fd 10.2.0'; bat = 'bat 0.24.0 (fc954637)'; pwsh = 'PowerShell 7.4.6'; rg = 'ripgrep 14.1.1'
    delta = 'delta 0.18.2'; tldr = 'tlrc v1.9.3'; jq = 'jq-1.7.1'; nvim = 'NVIM v0.10.2'
    aria2c = 'aria2 version 1.37.0'; uv = 'uv 0.5.4'; gh = 'gh version 2.63.0 (2024-11-27)'
    node = 'v22.11.0'; claude = '2.0.14 (Claude Code)'; codex = 'codex-cli 0.161.0'; wezterm = ''; wt = ''
    'oh-my-posh' = '24.11.4'; 'pre-commit' = 'pre-commit 4.0.1'; make = 'GNU Make 4.4.1'
}
# What the chezmoi shim prints (Set-FixtureChezmoi). Not a $ToolText entry:
# the apply cases install every $ToolText shim through winget, and chezmoi
# is no winget package.
$ChezmoiText = 'chezmoi version v2.74.0, commit 0000000, built at 2026-01-01T00:00:00Z'

function Assert-True([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string]$Message) {
    if ([string]$Actual -cne [string]$Expected) { throw "$Message`n  expected: [$Expected]`n  actual:   [$Actual]" }
}
function Assert-Throws {
    # Action must throw; with -InvalidData, an IO.InvalidDataException.
    param([scriptblock]$Action, [string]$Message, [switch]$InvalidData)
    try { & $Action } catch {
        if (-not $InvalidData -or $_.Exception -is [IO.InvalidDataException]) { return }
        throw "${Message}: $($_.Exception.GetType().Name) $($_.Exception.Message)"
    }
    throw $Message
}
function Test-Case {
    param([string]$Name, [scriptblock]$Action)
    & $Action
    $script:Passed++
    Write-Output "PASS: $Name"
}
function Skip-Assertion([string]$Reason) { Write-Output "SKIP: $Reason" }
function Use-Environment {
    # Set process variables for one action and restore them afterwards.
    param([hashtable]$Values, [scriptblock]$Action)
    $saved = @{}
    foreach ($name in $Values.Keys) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $Values[$name])
    }
    try { & $Action }
    finally { foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) } }
}

function New-Shim {
    # A .ps1 tool stand-in: logs "<name> <args>" to the event log, then runs Body.
    param([string]$Directory, [string]$Name, [string]$Body)
    [void][IO.Directory]::CreateDirectory($Directory)
    $prefix = "Add-Content -LiteralPath `$env:BOOTSTRAP_TEST_EVENTS -Value ((@('$Name') + @(`$args | ForEach-Object { `"`$_`" })) -join ' ')"
    [IO.File]::WriteAllText((Join-Path $Directory "$Name.ps1"), "$prefix`n$Body`n")
}
function New-ToolShim {
    # Prints Text for a version flag; auth/login status exits FAKE_AUTH_EXIT.
    # oh-my-posh "font install" drops a font file into the per-user Windows
    # font directory.
    param([string]$Directory, [string]$Name, [string]$Text = $ToolText[$Name])
    $special = @{
        'oh-my-posh' = 'if ("$args" -like ''font install *'') { $f = Join-Path $env:LOCALAPPDATA ''Microsoft/Windows/Fonts''; ' +
            '[void][IO.Directory]::CreateDirectory($f); [IO.File]::WriteAllText((Join-Path $f ''CaskaydiaMonoNerdFont-Regular.ttf''), ''f''); exit 0 }'
        'git' = @'
if ("$args" -like '* rev-parse --absolute-git-dir') { Join-Path $args[1] '.git'; exit 0 }
if ("$args" -like '* rev-parse HEAD') { 'fixture-head'; exit 0 }
'@
        'bat' = @'
if ("$args" -eq 'cache --build') {
    $code = [int]"0$env:FAKE_BAT_CACHE_EXIT"
    if ($code -eq 0) { [IO.File]::WriteAllText($env:BOOTSTRAP_TEST_BAT_CACHE, 'Catppuccin Mocha') }
    exit $code
}
if ($args.Count -and $args[0] -eq '--list-themes') {
    'Monokai Extended'
    if ([IO.File]::Exists($env:BOOTSTRAP_TEST_BAT_CACHE)) { [IO.File]::ReadAllText($env:BOOTSTRAP_TEST_BAT_CACHE) }
    exit 0
}
'@
    }[$Name]
    $common = @'
$first = if ($args.Count) { "$($args[0])" } else { '' }
if ($first -in @('--version', '-V', '-v', 'version')) { Write-Output __TEXT__; exit 0 }
if ($first -in @('auth', 'login')) { exit ([int]"0$env:FAKE_AUTH_EXIT") }
exit 0
'@
    $quoted = "'" + $Text.Replace("'", "''") + "'"
    New-Shim $Directory $Name ([string]$special + "`n" + $common.Replace('__TEXT__', $quoted))
}
function New-StoreStub {
    # A Microsoft Store app execution alias without the app: an install hint
    # and exit 9009, never a version.
    param([string]$Directory, [string]$Name)
    New-Shim $Directory $Name @'
Write-Output 'Python was not found; run without arguments to install from the Microsoft Store, or disable this shortcut from Settings > Manage App Execution Aliases.'
exit 9009
'@
}
function New-WingetShim {
    param([string]$Directory)
    New-Shim $Directory 'winget' @'
$code = if ($env:FAKE_WINGET_EXIT) { [int]$env:FAKE_WINGET_EXIT } else { 0 }
# Record the ids the import file asks for while it exists: W1-winget removes
# its scratch copy afterwards.
if ($args.Count -ge 3 -and $args[0] -eq 'import' -and [IO.File]::Exists("$($args[2])")) {
    $ids = @(([IO.File]::ReadAllText("$($args[2])") | ConvertFrom-Json).Sources | ForEach-Object { $_.Packages } |
            ForEach-Object { $_.PackageIdentifier })
    Add-Content -LiteralPath $env:BOOTSTRAP_TEST_EVENTS -Value ((@('winget-import-packages') + $ids) -join ' ')
}
if ($args.Count -and $args[0] -eq 'import' -and $code -eq 0 -and $env:FAKE_WINGET_PACKAGES) {
    foreach ($file in [IO.Directory]::GetFiles($env:FAKE_WINGET_PACKAGES)) {
        [IO.File]::Copy($file, (Join-Path $PSScriptRoot ([IO.Path]::GetFileName($file))), $true)
    }
}
if ($env:FAKE_WINGET_ECHO) { 'winget fixture output' }
exit $code
'@
}

function New-Fixture {
    # A disposable checkout plus home, APPDATA, LOCALAPPDATA, WINDIR, module,
    # PATH and package directories. Only winget and git are on PATH.
    param([string]$RepoName = 'repo')
    $script:FixtureNumber++
    $root = Join-Path $testRoot $script:FixtureNumber
    $fixture = [pscustomobject]@{
        Root = $root; Repo = Join-Path $root $RepoName; Home = Join-Path $root 'home'
        AppData = Join-Path $root 'appdata'; LocalAppData = Join-Path $root 'localappdata'
        WinDir = Join-Path $root 'windir'; Modules = Join-Path $root 'modules'; Bin = Join-Path $root 'bin'
        Packages = Join-Path $root 'packages'; State = Join-Path $root 'state'; Temp = Join-Path $root 'temp'
        PwshState = Join-Path $root 'pwsh-state'; Events = Join-Path $root 'state/events.log'
        Download = Join-Path $root 'state/theme.download'
        BatCache = Join-Path $root 'state/bat-cache.txt'
        StoreAliases = Join-Path $root 'localappdata/Microsoft/WindowsApps'
    }
    foreach ($directory in @($fixture.Repo, $fixture.Home, $fixture.AppData, $fixture.LocalAppData,
            (Join-Path $fixture.WinDir 'Fonts'), $fixture.Modules, $fixture.Bin, $fixture.Packages,
            $fixture.State, $fixture.Temp, $fixture.PwshState)) {
        [void][IO.Directory]::CreateDirectory($directory)
    }
    foreach ($file in @('dotfiles.ps1', 'scripts/commands/doctor.ps1', 'scripts/commands/setup.ps1', 'lib/bootstrap.ps1', 'lib/terminal.ps1', 'lib/chezmoi-guard.ps1',
            'config/payloads.tsv', 'config/bootstrap/tools.tsv', 'config/bootstrap/installers.tsv',
            'config/bootstrap/winget.json')) {
        $target = Join-Path $fixture.Repo $file
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        [IO.File]::Copy((Join-Path $sourceRoot $file), $target)
    }
    # A clone, as HW-clone requires (only the git shim ever reads it).
    [void][IO.Directory]::CreateDirectory((Join-Path $fixture.Repo '.git'))
    # The real pin cannot match fixture bytes; repin only bat-theme's digest.
    [IO.File]::WriteAllText($fixture.Download, 'fixture Catppuccin Mocha theme')
    $digest = (Get-FileHash -LiteralPath $fixture.Download -Algorithm SHA256).Hash.ToLowerInvariant()
    $installers = Join-Path $fixture.Repo 'config/bootstrap/installers.tsv'
    $lines = foreach ($line in [IO.File]::ReadAllLines($installers)) {
        if (-not $line.StartsWith("bat-theme`t")) { $line; continue }
        $cells = $line.Split("`t"); $cells[3] = $digest; $cells -join "`t"
    }
    [IO.File]::WriteAllLines($installers, [string[]]$lines)
    [IO.File]::WriteAllText($fixture.Events, '')
    New-WingetShim $fixture.Bin
    New-ToolShim $fixture.Bin 'git'
    return $fixture
}

function Set-FixtureHealthy {
    # Everything the win rows probe, plus the structural checks, is present,
    # chezmoi included (Set-FixtureChezmoi) unless Except names it.
    param($Fixture, [string[]]$Except = @())
    foreach ($name in $ToolText.Keys) {
        if ($name -notin $Except) { New-ToolShim $Fixture.Bin $name }
    }
    if ('chezmoi' -notin $Except) { Set-FixtureChezmoi $Fixture }
    foreach ($module in @('PSFzf', 'CompletionPredictor', 'Microsoft.WinGet.CommandNotFound')) {
        [void][IO.Directory]::CreateDirectory((Join-Path $Fixture.Modules $module))
    }
    $files = @{
        (Join-Path $Fixture.LocalAppData $FontFile) = 'font'
        (Join-Path $Fixture.AppData $ThemeFile) = 'fixture Catppuccin Mocha theme'
        $Fixture.BatCache = 'Catppuccin Mocha'
        # The payload repos that install on native Windows, as their
        # installers leave them (config/payloads.tsv; not the kit).
        (Join-Path $Fixture.Home '.pymolrc') = ''
        (Join-Path $Fixture.Home '.pymolrc.py') = ''
        (Join-Path $Fixture.Home '.codex/skills/pymol-figures/SKILL.md') = 'fixture'
        (Join-Path $Fixture.Home '.codex/skills/pymol-figures/agents/openai.yaml') = 'fixture'
        (Join-Path $Fixture.Home '.claude/skills/pymol-figures/SKILL.md') = 'fixture'
        (Join-Path $Fixture.LocalAppData 'awesome-skills/claude.json') = '{}'
        (Join-Path $Fixture.Home 'miniconda3/Scripts/conda.exe') = ''
    }
    foreach ($client in '.agents', '.claude') {
        foreach ($file in 'SKILL.md', 'references/style-guide.md', '.mplplots.json') {
            $files[(Join-Path $Fixture.Home "$client/skills/mplplots/$file")] = 'fixture'
        }
    }
    foreach ($path in $files.Keys) {
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        [IO.File]::WriteAllText($path, $files[$path])
    }
}

function Set-FixtureChezmoi($Fixture) {
    # chezmoi as W1-chezmoi leaves it: a shim on PATH and, on Windows, the
    # private, regular ~/.local/bin/chezmoi.exe that the login updater, and
    # so the doctor and W1-chezmoi, accept, never the PATH shim. Idempotent.
    New-ToolShim $Fixture.Bin 'chezmoi' $ChezmoiText
    $privateCopy = Join-Path $Fixture.Home '.local/bin/chezmoi.exe'
    if ($IsWindows -and $script:RealChezmoi -and -not [IO.File]::Exists($privateCopy)) { Install-FixtureChezmoi $privateCopy }
}

function ConvertTo-FixtureChezmoiPath([string]$Path) {
    # The form chezmoi init writes: on Windows forward slashes and an
    # upper-case drive; elsewhere the canonical path (/var is /private/var on
    # macOS), as the guard compares them.
    $resolved = Resolve-DotfilesDirectory $Path
    if (-not $IsWindows) { return $resolved }
    $resolved = $resolved.Replace('\', '/')
    return $resolved.Substring(0, 1).ToUpperInvariant() + $resolved.Substring(1)
}

function Set-FixtureConfigured {
    # The fixture home's local config naming this home and Source (default:
    # the fixture checkout) in the top-level lines chezmoi init writes, with
    # the role, and a provisioned chezmoi.
    param($Fixture, [string]$Source = $Fixture.Repo)
    [IO.File]::WriteAllText((Join-Path $Source '.chezmoiroot'), "home`n")
    $config = Join-Path $Fixture.Home '.config/chezmoi/chezmoi.toml'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $config))
    [IO.File]::WriteAllText($config, "destDir = `"$(ConvertTo-FixtureChezmoiPath $Fixture.Home)`"`n" +
        "sourceDir = `"$(ConvertTo-FixtureChezmoiPath $Source)`"`n`n[data]`n  host = 'win'`n")
    Set-FixtureChezmoi $Fixture
}

function Install-FixtureChezmoi {
    # A copy of the real chezmoi at Path with the explicit protected DACL
    # W1-chezmoi writes (FullControl for this user, SYSTEM and
    # Administrators, nothing inherited), never the runner's temporary ACL.
    param([Parameter(Mandatory)][string]$Path)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::Copy($script:RealChezmoi, $Path, $true)
    $security = [Security.AccessControl.FileSecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid in @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544')) {
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),
                [Security.AccessControl.FileSystemRights]::FullControl, [Security.AccessControl.AccessControlType]::Allow))
    }
    [IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($Path), $security)
}

function Test-RealChezmoiMissing {
    # True, after a SKIP line, on Windows without a real chezmoi for
    # Install-FixtureChezmoi; CI (DOTFILES_TEST_REQUIRE_CHEZMOI=1) fails instead.
    if (-not $IsWindows -or $script:RealChezmoi) { return $false }
    if ($env:DOTFILES_TEST_REQUIRE_CHEZMOI -eq '1') { throw 'Native Windows cases need a real chezmoi (DOTFILES_TEST_CHEZMOI or PATH).' }
    Write-Host 'SKIP: native Windows cases need a real chezmoi (DOTFILES_TEST_CHEZMOI or PATH).'
    return $true
}

function Invoke-Fixture {
    # Run scripts/commands/doctor.ps1 or scripts/commands/setup.ps1 from the fixture checkout in a child.
    param($Fixture, [string]$Script, [hashtable]$Parameters = @{}, [hashtable]$Environment = @{})
    $wrapper = @'
$ErrorActionPreference = 'Continue'
Set-Variable -Name HOME -Value $env:FIXTURE_HOME -Scope Global -Force
$env:PSModulePath = $env:FIXTURE_MODULES + [IO.Path]::PathSeparator + (Join-Path $PSHOME 'Modules')
function global:Invoke-WebRequest {
    [CmdletBinding()]
    param([string]$Uri, [string]$OutFile, [int]$MaximumRetryCount, [int]$RetryIntervalSec)
    Add-Content -LiteralPath $env:BOOTSTRAP_TEST_EVENTS -Value "Invoke-WebRequest $Uri"
    [IO.File]::Copy($env:FAKE_DOWNLOAD, $OutFile)
}
function global:Get-InstalledPSResource {
    [CmdletBinding()]
    param([string]$Name)
    Add-Content -LiteralPath $env:BOOTSTRAP_TEST_EVENTS -Value "Get-InstalledPSResource $Name"
    if ((([string]$env:FAKE_PSRESOURCE_INSTALLED).Split(',') -contains $Name) -or
        [IO.Directory]::Exists((Join-Path $env:FIXTURE_MODULES $Name))) { [pscustomobject]@{ Name = $Name } }
}
function global:Install-PSResource {
    [CmdletBinding()]
    param([string]$Name, [string]$Scope, [switch]$TrustRepository, [switch]$AcceptLicense)
    $flags = @(if ($TrustRepository) { '-TrustRepository' }) + @(if ($AcceptLicense) { '-AcceptLicense' })
    Add-Content -LiteralPath $env:BOOTSTRAP_TEST_EVENTS -Value (@("Install-PSResource -Name $Name -Scope $Scope") + $flags -join ' ')
    [void][IO.Directory]::CreateDirectory((Join-Path $env:FIXTURE_MODULES $Name))
}
$parameters = $env:FIXTURE_PARAMETERS | ConvertFrom-Json -AsHashtable
& $env:FIXTURE_SCRIPT @parameters
exit $LASTEXITCODE
'@
    $start = [Diagnostics.ProcessStartInfo]::new($powerShell)
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $wrapper)) {
        $start.ArgumentList.Add($argument)
    }
    foreach ($name in @('DOTFILES_COLOR', 'BAT_CONFIG_DIR', 'ZSH', 'ZSH_CUSTOM', 'NVM_DIR',
            'DOTFILES_AUTO_UPDATE', 'FAKE_WINGET_EXIT', 'FAKE_AUTH_EXIT',
            'FAKE_PSRESOURCE_INSTALLED', 'FAKE_BAT_CACHE_EXIT')) {
        [void]$start.Environment.Remove($name)
    }
    $values = @{
        PATH = $Fixture.Bin; HOME = $Fixture.Home; APPDATA = $Fixture.AppData; LOCALAPPDATA = $Fixture.LocalAppData
        TMPDIR = $Fixture.Temp; TEMP = $Fixture.Temp; TMP = $Fixture.Temp
        NO_COLOR = '1'; POWERSHELL_TELEMETRY_OPTOUT = '1'; POWERSHELL_UPDATECHECK = 'Off'
        BOOTSTRAP_TEST_EVENTS = $Fixture.Events; FIXTURE_HOME = $Fixture.Home; FIXTURE_MODULES = $Fixture.Modules
        BOOTSTRAP_TEST_BAT_CACHE = $Fixture.BatCache
        FIXTURE_SCRIPT = Join-Path $Fixture.Repo $Script; FIXTURE_PARAMETERS = ($Parameters | ConvertTo-Json -Compress)
        FAKE_WINGET_PACKAGES = $Fixture.Packages; FAKE_DOWNLOAD = $Fixture.Download
        FAKE_WINGET_ECHO = '1'
    }
    if (-not $IsWindows) {
        # Keep pwsh's own caches out of the snapshotted fixture home; Unix
        # has no WINDIR, so the fixture provides the system font directory.
        $values['WINDIR'] = $Fixture.WinDir
        $values['XDG_CONFIG_HOME'] = Join-Path $Fixture.PwshState 'config'
        $values['XDG_CACHE_HOME'] = Join-Path $Fixture.PwshState 'cache'
        $values['XDG_DATA_HOME'] = Join-Path $Fixture.PwshState 'data'
    }
    foreach ($name in $Environment.Keys) { $values[$name] = $Environment[$name] }
    foreach ($name in $values.Keys) { $start.Environment[$name] = $values[$name] }
    $child = [Diagnostics.Process]::Start($start)
    try {
        $child.StandardInput.Close()
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        if (-not $child.WaitForExit(120000)) {
            $child.Kill($true)
            throw "$Script timed out."
        }
        $outputText = $stdout.GetAwaiter().GetResult()
        return [pscustomobject]@{
            ExitCode = $child.ExitCode; Stdout = $outputText; Stderr = $stderr.GetAwaiter().GetResult()
            Lines = @($outputText.Split("`n") | ForEach-Object { $_.TrimEnd("`r") } | Where-Object { $_ -ne '' })
        }
    }
    finally { $child.Dispose() }
}
function Assert-Exit {
    param($Run, [int]$Expected, [string]$Label)
    Assert-True ($Run.ExitCode -eq $Expected) "$Label exited $($Run.ExitCode), expected ${Expected}:`n$($Run.Stdout)`n$($Run.Stderr)"
    Assert-True ($Run.Stderr -eq '') "$Label wrote to stderr: $($Run.Stderr)"
}
function Get-FixtureEvents($Fixture) { return @([IO.File]::ReadAllLines($Fixture.Events)) }
function Get-InstallEvents($Fixture) {
    # W1-winget's scratch copy of winget.json has a fresh name on every run.
    return @(Get-FixtureEvents $Fixture | Where-Object { $_ -cmatch $InstallEvent } |
            ForEach-Object { $_ -creplace $ScratchImport, '$1<scratch>/winget.json$2' })
}
function Get-ImportEvent {
    # The import event Get-InstallEvents shows: of winget.json itself, or with
    # -Scratch of W1-winget's copy less the provided packages.
    param($Fixture, [switch]$Scratch)
    $manifest = if ($Scratch) { '<scratch>/winget.json' } else { Join-Path $Fixture.Repo 'config/bootstrap/winget.json' }
    return "winget import -i $manifest --no-upgrade --ignore-unavailable " +
        '--accept-package-agreements --accept-source-agreements --disable-interactivity'
}
function Get-ImportedPackages($Fixture) {
    # The PackageIdentifiers of each winget import, as the winget shim read them.
    return @(Get-FixtureEvents $Fixture | Where-Object { $_ -cmatch '^winget-import-packages( |$)' } |
            ForEach-Object { $_.Substring('winget-import-packages'.Length).Trim() })
}
function Get-WingetIds {
    # winget.json's PackageIdentifiers in file order, less Without.
    param([string[]]$Without = @())
    $manifest = [IO.File]::ReadAllText((Join-Path $sourceRoot 'config/bootstrap/winget.json')) | ConvertFrom-Json
    return @($manifest.Sources | ForEach-Object { $_.Packages } | ForEach-Object { $_.PackageIdentifier } |
            Where-Object { $_ -cnotin $Without })
}
function Get-Snapshot {
    # Every file with its size and modification time, and every directory by
    # name only. NTFS enumeration returns a directory's times from its parent's
    # index, which it updates lazily, so a directory's time can change after
    # its files were written without anything writing it again. A new, removed
    # or rewritten file still changes the snapshot. Refresh() reads each
    # file's own record instead of the cached one.
    param([string[]]$Paths)
    $entries = foreach ($path in $Paths) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        Get-ChildItem -LiteralPath $path -Recurse -Force | ForEach-Object {
            if ($_.PSIsContainer) {
                "$($_.FullName)|dir"
            } else {
                $_.Refresh()
                "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)"
            }
        }
    }
    return (@($entries) | Sort-Object) -join "`n"
}
function Get-FixtureRoots {
    param($Fixture)
    # Temp is left out: the .NET runtime keeps its own files there.
    return @($Fixture.Repo, $Fixture.Home, $Fixture.AppData, $Fixture.LocalAppData, $Fixture.WinDir,
        $Fixture.Modules, $Fixture.Bin, $Fixture.Packages)
}
function Get-HumanBlocks {
    # Parse and validate the HUMAN grammar: BEGIN <id> <kind>, lines, END.
    param([string[]]$Lines)
    $blocks = [Collections.Generic.List[object]]::new()
    $current = $null
    foreach ($line in $Lines) {
        if ($line.StartsWith('HUMAN-BEGIN')) {
            Assert-True ($null -eq $current) "Nested HUMAN-BEGIN: $line"
            Assert-True ($line -cmatch '^HUMAN-BEGIN ([A-Za-z0-9-]+) (sudo|auth|gui|alloc|chsh|inspect|judgment)$') "Malformed: $line"
            $current = [pscustomobject]@{ Id = $Matches[1]; Kind = $Matches[2]; Lines = [Collections.Generic.List[string]]::new() }
        }
        elseif ($line -ceq 'HUMAN-END') {
            Assert-True ($null -ne $current) 'HUMAN-END without HUMAN-BEGIN.'
            Assert-True ($current.Lines.Count -gt 0) "Empty HUMAN block $($current.Id)."
            $blocks.Add($current)
            $current = $null
        }
        elseif ($null -ne $current) {
            Assert-True (-not $line.StartsWith('HUMAN-')) "Malformed HUMAN line: $line"
            $current.Lines.Add($line)
        }
    }
    Assert-True ($null -eq $current) 'Unterminated HUMAN block.'
    return , $blocks.ToArray()
}
function Get-WinToolIds {
    # Independent of lib/bootstrap.ps1: data rows whose hosts are all or name
    # win.
    $rows = @([IO.File]::ReadAllLines((Join-Path $sourceRoot 'config/bootstrap/tools.tsv')) |
            Where-Object { $_ -and -not $_.StartsWith('#') } | Select-Object -Skip 1)
    return @($rows | ForEach-Object { $cells = $_.Split("`t"); if ($cells[2] -ceq 'all' -or $cells[2].Split(',') -ccontains 'win') { $cells[0] } })
}

. (Join-Path $sourceRoot 'lib/bootstrap.ps1')
. (Join-Path $sourceRoot 'lib/chezmoi-guard.ps1')

# The real chezmoi Install-FixtureChezmoi copies on Windows, resolved before
# any case changes PATH: DOTFILES_TEST_CHEZMOI, else the chezmoi on this
# process's PATH (Windows CI provisions one with
# .github/scripts/install-test-chezmoi.py).
$script:RealChezmoi = $env:DOTFILES_TEST_CHEZMOI
if (-not $script:RealChezmoi) {
    $found = Get-Command chezmoi -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { -not $IsWindows -or $_.Source -like '*.exe' } | Select-Object -First 1
    if ($found) { $script:RealChezmoi = $found.Source }
}

$script:MockInstalled = @()
$script:MockEvents = [Collections.Generic.List[string]]::new()
$script:DownloadSource = ''
$script:DownloadBytes = $null
function Get-InstalledPSResource {
    [CmdletBinding()] param([string]$Name)
    $script:MockEvents.Add("Get-InstalledPSResource $Name")
    if ($script:MockInstalled -contains $Name) { [pscustomobject]@{ Name = $Name } }
}
function Install-PSResource {
    [CmdletBinding()] param([string]$Name, [string]$Scope, [switch]$TrustRepository, [switch]$AcceptLicense)
    $script:MockEvents.Add("Install-PSResource -Name $Name -Scope $Scope -TrustRepository:$TrustRepository -AcceptLicense:$AcceptLicense")
    if ($Name -eq 'Broken') { throw 'gallery unreachable' }
}
function Invoke-WebRequest {
    [CmdletBinding()] param([string]$Uri, [string]$OutFile, [int]$MaximumRetryCount, [int]$RetryIntervalSec)
    $script:MockEvents.Add("Invoke-WebRequest $Uri")
    if ($null -ne $script:DownloadBytes) { [IO.File]::WriteAllBytes($OutFile, $script:DownloadBytes) }
    else { [IO.File]::WriteAllText($OutFile, $script:DownloadSource) }
}

try {
    Test-Case 'entry points and library parse, never elevate and keep preferences scoped' {
        foreach ($name in @('scripts/commands/doctor.ps1', 'scripts/commands/setup.ps1', 'lib/bootstrap.ps1', 'tests/bootstrap.ps1')) {
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $sourceRoot $name), [ref]$null, [ref]$errors)
            Assert-True (-not $errors) "$name has parse errors: $($errors -join '; ')"
            if ($name -like 'tests/*') { continue }
            Assert-True ([IO.File]::ReadAllText((Join-Path $sourceRoot $name)) -notmatch '(?i)runas') "$name mentions RunAs."
            $commands = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true) |
                    ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
            foreach ($forbidden in @('Get-Command', 'Start-Process', 'sudo', 'Set-ExecutionPolicy', 'Register-ScheduledTask')) {
                Assert-True ($commands -notcontains $forbidden) "$name runs $forbidden."
            }
            $assignments = $ast.FindAll({ param($node)
                    $node -is [Management.Automation.Language.AssignmentStatementAst] -and
                    $node.Left -is [Management.Automation.Language.VariableExpressionAst] -and
                    $node.Left.VariablePath.UserPath -eq 'ErrorActionPreference' }, $true)
            foreach ($assignment in $assignments) {
                $parent = $assignment.Parent
                while ($parent -and $parent -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $parent = $parent.Parent }
                Assert-True ($null -ne $parent) "$name sets ErrorActionPreference outside a function."
            }
            if ($name -in @('scripts/commands/doctor.ps1', 'scripts/commands/setup.ps1')) {
                # The exact parameters.
                $declared = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) -join ','
                $expected = if ($name -eq 'scripts/commands/doctor.ps1') { 'HostName,Tier,Tsv,Quiet,Online' } else { 'HostName,Tier,Check,Yes,PrintManual' }
                Assert-Equal $declared $expected "$name parameters"
            }
            if ($name -eq 'lib/bootstrap.ps1') {
                Assert-True ($null -eq $ast.ParamBlock) 'The library declares parameters.'
                foreach ($statement in $ast.EndBlock.Statements) {
                    Assert-True ($statement -is [Management.Automation.Language.FunctionDefinitionAst]) "The library runs top-level code: $statement"
                }
            }
        }
    }

    Test-Case 'manifest rows are header driven and skip comments anywhere' {
        $rows = @(Get-BootstrapManifestRows -Path (Join-Path $sourceRoot 'config/bootstrap/tools.tsv') -Header @(
                    'id', 'tier', 'hosts', 'probe', 'version_flag', 'floor', 'absent', 'doc'))
        $dataLines = @([IO.File]::ReadAllLines((Join-Path $sourceRoot 'config/bootstrap/tools.tsv')) |
                Where-Object { $_.Trim() -and -not $_.StartsWith('#') })
        Assert-Equal $rows.Count ($dataLines.Count - 1) 'tools.tsv row count'
        Assert-True (@($rows | Where-Object { $_.id.StartsWith('#') }).Count -eq 0) 'A comment became a row.'
        Assert-Equal (@($rows[0].PSObject.Properties.Name) -join ',') 'id,tier,hosts,probe,version_flag,floor,absent,doc' 'tools.tsv columns'
        $sample = Join-Path $testRoot 'sample.tsv'
        [IO.File]::WriteAllText($sample, "# lead`r`na`tb`r`n`r`n1`tx y`r`n# middle`r`n2`t-`r`n# alias: trailing declaration`r`n")
        $parsed = @(Get-BootstrapManifestRows -Path $sample -Header @('a', 'b'))
        Assert-Equal (($parsed | ForEach-Object { "$($_.a)=$($_.b)" }) -join ';') '1=x y;2=-' 'CRLF rows'
        foreach ($bad in @("a`tb`n1`n", "a`tb`n1`t2`t3`n", "a`tb`n1`t`n", "a`tc`n1`t2`n", "# only comments`n")) {
            [IO.File]::WriteAllText($sample, $bad)
            Assert-Throws { Get-BootstrapManifestRows -Path $sample -Header @('a', 'b') } "Accepted $($bad.Replace("`n", '\n'))" -InvalidData
        }
    }

    Test-Case 'paths expand the contract tokens and reject anything else' {
        $separator = if ($IsWindows) { '\' } else { '/' }
        Use-Environment @{ APPDATA = (Join-Path $testRoot 'appdata'); BAT_CONFIG_DIR = $null; NVM_DIR = $null; ZSH = $null; ZSH_CUSTOM = $null } {
            Assert-Equal (Expand-BootstrapPath '$HOME/miniconda3/Scripts/conda.exe') (($HOME + '/miniconda3/Scripts/conda.exe').Replace('/', $separator)) '$HOME'
            Assert-Equal (Expand-BootstrapPath '$BAT_CONFIG_DIR/themes/Catppuccin Mocha.tmTheme') (
                (Join-Path (Join-Path $testRoot 'appdata') 'bat') + '/themes/Catppuccin Mocha.tmTheme').Replace('/', $separator) '$BAT_CONFIG_DIR'
            Assert-Equal (Expand-BootstrapPath '$NVM_DIR/nvm.sh') ((Join-Path $HOME '.nvm') + '/nvm.sh').Replace('/', $separator) '$NVM_DIR'
            Assert-Equal (Expand-BootstrapPath '$ZSH_CUSTOM') (Join-Path (Join-Path $HOME '.oh-my-zsh') 'custom').Replace('/', $separator) '$ZSH_CUSTOM'
        }
        Use-Environment @{ BAT_CONFIG_DIR = (Join-Path $testRoot 'batcfg') } {
            Assert-Equal (Expand-BootstrapPath '$BAT_CONFIG_DIR') (Join-Path $testRoot 'batcfg') 'BAT_CONFIG_DIR override'
        }
        foreach ($bad in @('~/x', '$HOME/../x', '$FOO/x', '$HOME/$PATH', '$HOMEX/y', '/a/../b')) {
            Assert-Throws { Expand-BootstrapPath $bad } "Expanded $bad." -InvalidData
        }
    }

    Test-Case 'host matching, tiers, doc refs and versions mirror the Bash library' {
        Assert-True (Test-BootstrapHostMatch all win) 'all'
        Assert-True (-not (Test-BootstrapHostMatch unix win)) 'unix excludes win'
        Assert-True (Test-BootstrapHostMatch unix '') 'unix in platform mode'
        Assert-True (Test-BootstrapHostMatch 'mac,win' win) 'list'
        Assert-True (-not (Test-BootstrapHostMatch 'mac,lab-ubuntu' win)) 'list without win'
        Assert-True (-not (Test-BootstrapHostMatch 'win' '')) 'list in platform mode'
        Assert-True (Test-BootstrapTierSelection 'core,desktop') 'tier list'
        Assert-True (-not (Test-BootstrapTierSelection 'core,bogus')) 'unknown tier'
        Assert-True (-not (Test-BootstrapTierSelection '')) 'empty tiers'
        Assert-True (Test-BootstrapTierSelected host all) 'all tiers'
        Assert-True (-not (Test-BootstrapTierSelected desktop 'core,cli,ai')) 'default tiers'
        $refs = [ordered]@{ 'H1-apt-core' = 'W1-winget'; 'S2-brew-bundle' = 'W1-winget'; 'S4-nvm' = 'W1-winget'
            'S5-claude' = 'W1-winget'; 'S5-codex' = 'W1-winget'; 'S3-bat-theme' = 'W1-bat-theme'; 'S6-nerd-font' = 'W1-font'
            'S4-chezmoi' = 'W1-chezmoi'; 'H7-deploy' = 'HW-deploy'; 'H7-auth' = 'HW-auth'; 'X-contributor' = 'X-contributor'
        }
        foreach ($step in $refs.Keys) { Assert-Equal (Get-BootstrapDocRef $step) $refs[$step] "windows $step" }
        Assert-Equal (Get-BootstrapDocRef P0-preflight) 'HW-clone' 'windows git'
        Assert-Equal (Get-BootstrapDocRef S2-brew-bundle hpc) 'S2-login-env' 'hpc brew'
        Assert-Equal (Get-BootstrapDocRef H1-apt-core hpc) 'S2-login-env' 'hpc apt'
        Assert-Equal (Get-BootstrapDocRef H1-locale hpc) 'P0-preflight' 'hpc locale'
        Assert-Equal (Get-BootstrapDocRef S5-claude hpc) 'S2-modules' 'hpc claude'
        Assert-Equal (Get-BootstrapDocRef H1-apt-core macos) 'S2-brew-bundle' 'macos apt'
        foreach ($step in @('H1-apt-core', 'H1-locale', 'S2-brew-bundle', 'S4-nvm', 'S5-claude', 'S5-codex')) {
            Assert-Equal (Get-BootstrapDocRef $step other) 'X-other-linux' "other $step"
        }
        Assert-Equal (Get-BootstrapDocRef S3-clones other) 'S3-clones' 'other clones'
        Assert-Equal (Get-BootstrapDocRef S4-nvm debian) 'S4-nvm' 'debian nvm'
        Assert-Equal (Get-BootstrapDocRef H1-apt-core debian) 'H1-apt-core' 'debian apt'
        foreach ($case in @(@('0.58.0', '0.58', 0), @('v3.14.1', '3.13', 0), @('2.3.1', '2.4', 1), @('10.5.0', '8.3', 0),
                @('0.44.1', '0.58.0', 1), @('7.0', '7.0', 0), @('x', '1.0', 2), @('1.2.3.4', '1.0', 2), @('', '1.0', 2))) {
            Assert-Equal (Compare-BootstrapVersion $case[0] $case[1]) $case[2] "compare $($case[0]) $($case[1])"
        }
        Assert-Equal (ConvertFrom-BootstrapVersionText "eza - ls`nv0.20.10 [+git]") '0.20.10' 'version text'
        Assert-Equal (ConvertFrom-BootstrapVersionText 'jq-1.7.1 build 2.3') '1.7.1' 'first version'
        Assert-Equal (ConvertFrom-BootstrapVersionText 'no version') '' 'no version'
    }

    Test-Case 'tool probes cover every kind without Get-Command' {
        $root = Join-Path $testRoot 'probes'
        $bin, $modules, $windir, $local = @('bin', 'modules', 'windir', 'local') | ForEach-Object { Join-Path $root $_ }
        foreach ($directory in @((Join-Path $modules 'PSFzf'), (Join-Path $windir 'Fonts'), (Join-Path $local 'Microsoft/Windows/Fonts'))) {
            [void][IO.Directory]::CreateDirectory($directory)
        }
        New-ToolShim $bin 'fzf' '0.60.0 (d4c1a6d)'
        New-ToolShim $bin 'python3' 'Python was not found; run without arguments to install from the Microsoft Store'
        New-ToolShim $bin 'python' 'Python 3.12.7'
        [IO.File]::WriteAllText((Join-Path $bin 'broken.ps1'), "throw 'cannot start'")
        [IO.File]::WriteAllText((Join-Path $bin 'both.exe'), '')
        [IO.File]::WriteAllText((Join-Path $bin 'both.ps1'), '')
        [IO.File]::WriteAllText((Join-Path $bin 'batch.cmd'), '')
        # Like recent real gh releases, this gh writes a telemetry device id on
        # every command, --version included, unless GH_TELEMETRY=0.
        $deviceId = Join-Path $root 'device-id'
        New-Shim $bin 'gh' @'
if ($env:GH_TELEMETRY -ne '0') { [IO.File]::WriteAllText($env:BOOTSTRAP_TEST_DEVICE_ID, 'id') }
Write-Output 'gh version 2.81.0 (2025-09-01)'
'@
        # Like the tldr C client, this one downloads its pages archive on any
        # command, --version included, unless TLDR_AUTO_UPDATE_DISABLED is set.
        $pages = Join-Path $root 'tldr-pages'
        New-Shim $bin 'tldr' @'
if (-not $env:TLDR_AUTO_UPDATE_DISABLED) { [IO.File]::WriteAllText($env:BOOTSTRAP_TEST_TLDR_PAGES, 'pages') }
Write-Output 'tldr v1.6.1 (v2.3 spec)'
'@
        Use-Environment @{ PATH = $bin; PSModulePath = $modules; WINDIR = $windir; LOCALAPPDATA = $local
            BOOTSTRAP_TEST_EVENTS = (Join-Path $root 'events.log'); BOOTSTRAP_TEST_FLAG = 'set'
            BOOTSTRAP_TEST_DEVICE_ID = $deviceId; GH_TELEMETRY = 'caller'; GH_NO_UPDATE_NOTIFIER = 'caller'
            BOOTSTRAP_TEST_TLDR_PAGES = $pages; TLDR_AUTO_UPDATE_DISABLED = $null } {
            Assert-Equal (Get-BootstrapToolVersion -Path (Join-Path $bin 'gh.ps1') -Flag '--version') '2.81.0' 'gh version'
            Assert-True (-not (Test-Path -LiteralPath $deviceId)) 'gh --version wrote its telemetry device id'
            Assert-Equal $env:GH_TELEMETRY 'caller' 'the caller GH_TELEMETRY was not restored'
            Assert-Equal $env:GH_NO_UPDATE_NOTIFIER 'caller' 'the caller GH_NO_UPDATE_NOTIFIER was not restored'
            Assert-Equal (Get-BootstrapToolVersion -Path (Join-Path $bin 'tldr.ps1') -Flag '--version') '1.6.1' 'tldr version'
            Assert-True (-not (Test-Path -LiteralPath $pages)) 'tldr --version downloaded its pages archive'
            # Use-Environment's $null leaves an empty variable off Windows.
            Assert-True (-not $env:TLDR_AUTO_UPDATE_DISABLED) 'an unset TLDR_AUTO_UPDATE_DISABLED was left set'
            Remove-Item -LiteralPath Env:GH_TELEMETRY
            [void](Get-BootstrapToolVersion -Path (Join-Path $bin 'gh.ps1') -Flag '--version')
            Assert-True (-not (Test-Path -LiteralPath Env:GH_TELEMETRY)) 'an unset GH_TELEMETRY was left set'
            Assert-Equal (Find-BootstrapCommand both) (Join-Path $bin 'both.exe') '.exe before .ps1'
            Assert-Equal (Find-BootstrapCommand batch) (Join-Path $bin 'batch.cmd') '.cmd'
            Assert-True ($null -eq (Find-BootstrapCommand missing)) 'missing command'
            $fzf = Test-BootstrapTool -Probe fzf -VersionFlag '--version'
            Assert-True ($fzf.Found -and $fzf.Version -eq '0.60.0') "fzf: $($fzf.Version)"
            Assert-Equal (Test-BootstrapTool -Probe fzf).Version '' 'presence-only probe ran the tool'
            $python = Test-BootstrapTool -Probe 'python3,python' -VersionFlag '--version'
            Assert-True ($python.Path -eq (Join-Path $bin 'python.ps1') -and $python.Version -eq '3.12.7') "Store stub won: $($python.Path)"
            $first = Test-BootstrapTool -Probe 'python3,python'
            Assert-Equal $first.Path (Join-Path $bin 'python3.ps1') 'presence-only alternatives: first found wins'
            Assert-Equal (Get-BootstrapToolVersion -Path (Join-Path $bin 'broken.ps1') -Flag '--version') '' 'failing tool'
            Assert-Equal (Get-BootstrapToolVersion -Path (Join-Path $bin 'fzf.ps1') -Flag '-') '' 'flag -'
            Assert-True (Test-BootstrapTool -Probe 'psmodule:PSFzf').Found 'psmodule present'
            Assert-True (-not (Test-BootstrapTool -Probe 'psmodule:CompletionPredictor').Found) 'psmodule absent'
            Assert-True (Test-BootstrapTool -Probe 'env:BOOTSTRAP_TEST_FLAG').Found 'env set'
            Assert-True (-not (Test-BootstrapTool -Probe 'env:BOOTSTRAP_TEST_UNSET').Found) 'env unset'
            Assert-True (-not (Test-BootstrapTool -Probe 'font:CaskaydiaMono Nerd Font').Found) 'font absent'
            [IO.File]::WriteAllText((Join-Path $windir 'Fonts/CaskaydiaMonoNerdFont-Regular.ttf'), '')
            Assert-True (Test-BootstrapTool -Probe 'font:CaskaydiaMono Nerd Font').Found 'system font'
            Remove-Item -LiteralPath (Join-Path $windir 'Fonts/CaskaydiaMonoNerdFont-Regular.ttf')
            [IO.File]::WriteAllText((Join-Path $local 'Microsoft/Windows/Fonts/caskaydiamononerdfontmono-bold.ttf'), '')
            Assert-True (Test-BootstrapTool -Probe 'font:CaskaydiaMono Nerd Font').Found 'per-user font, any case'
            Assert-True (Test-BootstrapTool -Probe "file:$($bin.Replace('\', '/'))/fzf.ps1").Found 'file'
            Assert-Equal (Test-BootstrapTool -Probe "file:$($bin.Replace('\', '/'))/fzf.ps1" -VersionFlag '--version').Version '0.60.0' 'file probe version'
            Assert-True (Test-BootstrapTool -Probe "dir:$($modules.Replace('\', '/'))").Found 'dir'
            foreach ($bad in @('url:x', 'a b', 'C:\tools\x.exe', 'file:~/x')) {
                Assert-Throws { Test-BootstrapTool -Probe $bad } "Accepted probe $bad." -InvalidData
            }
        }
    }

    Test-Case 'Store aliases never pass for Python' {
        $root = Join-Path $testRoot 'interpreters'
        $local = Join-Path $root 'local'
        $aliases, $old, $real = (Join-Path $local 'Microsoft/WindowsApps'), (Join-Path $root 'old'), (Join-Path $root 'real')
        New-StoreStub $aliases 'python3'; New-StoreStub $aliases 'python'
        New-ToolShim $old 'python3' 'Python 3.10.4'
        New-ToolShim $real 'python' 'Python 3.12.7'
        New-Shim $real 'quiet' 'exit 0'
        $separator = [IO.Path]::PathSeparator
        $events = Join-Path $root 'events.log'
        Use-Environment @{ PATH = (@($aliases, $old, $real) -join $separator); LOCALAPPDATA = $local; BOOTSTRAP_TEST_EVENTS = $events } {
            Assert-Equal (@(Find-BootstrapCommand python -All) -join '|') (@((Join-Path $aliases 'python.ps1'), (Join-Path $real 'python.ps1')) -join '|') '-All in PATH order'
            Assert-Equal (Find-BootstrapCommand python) (Join-Path $aliases 'python.ps1') 'first match'
            Assert-Equal @(Find-BootstrapCommand missing -All).Count 0 '-All without a match'
            Assert-True (Test-BootstrapStoreAlias (Join-Path $aliases 'python.ps1')) 'Store alias directory'
            Assert-True (-not (Test-BootstrapStoreAlias (Join-Path $real 'python.ps1'))) 'ordinary directory'
            $tool = Test-BootstrapTool -Probe 'python3,python' -VersionFlag '--version'
            Assert-True ($tool.Path -eq (Join-Path $old 'python3.ps1') -and $tool.Version -eq '3.10.4') "python3 past the alias: $($tool.Path) $($tool.Version)"
            $quiet = Test-BootstrapTool -Probe quiet -VersionFlag '--version'
            Assert-True ($quiet.Found -and $quiet.Version -eq '') 'a tool printing no version outside WindowsApps is found, version unknown'
        }
        Use-Environment @{ PATH = $aliases; LOCALAPPDATA = $local; BOOTSTRAP_TEST_EVENTS = $events } {
            Assert-True (-not (Test-BootstrapTool -Probe 'python3,python' -VersionFlag '--version').Found) 'Store stubs alone count as Python'
            Assert-True (Test-BootstrapTool -Probe 'python3,python').Found 'presence-only probes still see the alias'
        }
    }

    Test-Case 'session PATH merge puts registry entries in new-terminal order behind process-only ones' {
        $process = 'C:\venv\Scripts;c:\windows\system32;C:\Windows;C:\Users\u\AppData\Local\Microsoft\WindowsApps;;C:\Tools\'
        $machine = 'C:\Windows\system32;C:\Windows;C:\Tools'
        $user = 'C:\Users\u\AppData\Local\Programs\Python\Python312\Scripts\;C:\Users\u\AppData\Local\Programs\Python\Python312\;%BOOTSTRAP_TEST_PROFILE%\AppData\Local\Microsoft\WindowsApps'
        Use-Environment @{ BOOTSTRAP_TEST_PROFILE = 'C:\Users\u' } {
            $merged = (Merge-BootstrapPath -Process $process -Machine $machine -User $user).Split(';')
            Assert-Equal ($merged -join ';') ('C:\venv\Scripts;C:\Windows\system32;C:\Windows;C:\Tools;' +
                'C:\Users\u\AppData\Local\Programs\Python\Python312\Scripts\;C:\Users\u\AppData\Local\Programs\Python\Python312\;' +
                'C:\Users\u\AppData\Local\Microsoft\WindowsApps') 'merged PATH'
            Assert-True ([array]::IndexOf($merged, 'C:\Users\u\AppData\Local\Programs\Python\Python312\') -lt
                [array]::IndexOf($merged, 'C:\Users\u\AppData\Local\Microsoft\WindowsApps')) 'User-prepended Python is not ahead of WindowsApps'
        }
        Assert-Equal (Merge-BootstrapPath -Process 'C:\a' -Machine $null -User '') 'C:\a' 'empty registry values'
        if (-not $IsWindows) {
            $before = $env:PATH
            Update-BootstrapSessionPath
            Assert-Equal $env:PATH $before 'Update-BootstrapSessionPath changed PATH off Windows'
        }
    }

    Test-Case 'winget exit codes map to success and fail-closed classes with exact arguments' {
        $root = Join-Path $testRoot 'winget'
        $bin, $events = (Join-Path $root 'bin'), (Join-Path $root 'events.log')
        New-WingetShim $bin
        $cases = @(
            @(0, 'installed', '0x00000000'), @(0x8A150061, 'present', '0x8A150061'), @(0x8A15002B, 'present', '0x8A15002B'),
            @(0x8A150046, 'failed', '0x8A150046'), @(0x8A150041, 'failed', '0x8A150041'),
            @(0x8A150014, 'failed', '0x8A150014'), @(1, 'failed', '0x00000001'), @(0x8A150049, 'failed', '0x8A150049'))
        foreach ($case in $cases) {
            [IO.File]::WriteAllText($events, '')
            Use-Environment @{ PATH = $bin; BOOTSTRAP_TEST_EVENTS = $events; FAKE_WINGET_EXIT = [string]$case[0]; FAKE_WINGET_PACKAGES = $null } {
                $results = @(Invoke-BootstrapWinget -Id junegunn.fzf)
                Assert-Equal $results.Count 1 'winget output leaked into the result'
                $result = $results[0]
                Assert-Equal $result.Status $case[1] "winget $($case[2])"
                Assert-Equal $result.Success ($case[1] -ne 'failed') "winget $($case[2]) success"
                Assert-True $result.Message.Contains($case[2]) "Message lacks hex: $($result.Message)"
                Assert-Equal ([IO.File]::ReadAllText($events).Trim()) 'winget install --id junegunn.fzf -e --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity --no-upgrade' 'install arguments'
            }
        }
        [IO.File]::WriteAllText($events, '')
        Use-Environment @{ PATH = $bin; BOOTSTRAP_TEST_EVENTS = $events; FAKE_WINGET_EXIT = '0'; FAKE_WINGET_PACKAGES = $null } {
            Assert-True (Invoke-BootstrapWingetImport -Path 'C:/x/winget.json').Success 'import'
            Assert-Equal ([IO.File]::ReadAllText($events).Trim()) 'winget import -i C:/x/winget.json --no-upgrade --ignore-unavailable --accept-package-agreements --accept-source-agreements --disable-interactivity' 'import arguments'
        }
        Use-Environment @{ PATH = (Join-Path $root 'empty') } {
            $result = Invoke-BootstrapWinget -Id junegunn.fzf
            Assert-True (-not $result.Success -and $result.Message.Contains('winget is not on PATH')) 'missing winget'
        }
    }

    Test-Case 'alias lines map every winget package to a row and the filtered manifest keeps the rest' {
        $aliases = Get-BootstrapToolAliases -Path (Join-Path $sourceRoot 'config/bootstrap/tools.tsv')
        Assert-Equal ($aliases['OpenAI.Codex'] -join ',') 'codex' 'codex package'
        Assert-Equal ($aliases['Anthropic.ClaudeCode'] -join ',') 'claude' 'claude package'
        Assert-Equal ($aliases['Python.Python.3.12'] -join ',') 'python3' 'python package'
        Assert-True (-not $aliases.ContainsKey('openai.codex')) 'alias lookup ignored case'
        $unmapped = @(Get-WingetIds | Where-Object { -not $aliases.ContainsKey($_) })
        Assert-Equal ($unmapped -join ',') '' 'winget packages without an alias line'
        $sample = Join-Path $testRoot 'aliases.tsv'
        [IO.File]::WriteAllText($sample, "# alias: a X`n# alias: b X`n#alias: c X`n# alias: d`n# alias: e Y z`nid`n")
        $parsed = Get-BootstrapToolAliases -Path $sample
        Assert-Equal "$($parsed.Count):$($parsed['X'] -join ',')" '1:a,b' 'alias lines in file order, malformed ones ignored'

        $source = Join-Path $sourceRoot 'config/bootstrap/winget.json'
        $filtered = Join-Path $testRoot 'winget-filtered.json'
        $kept = Write-BootstrapWingetManifest -Path $source -Destination $filtered -Exclude @('Git.Git', 'OpenAI.Codex')
        $expected = Get-WingetIds -Without @('Git.Git', 'OpenAI.Codex')
        Assert-Equal $kept $expected.Count 'kept count'
        $written = [IO.File]::ReadAllText($filtered) | ConvertFrom-Json
        $original = [IO.File]::ReadAllText($source) | ConvertFrom-Json
        Assert-Equal $written.'$schema' $original.'$schema' 'schema kept'
        Assert-Equal $written.Sources[0].SourceDetails.Name 'winget' 'source details kept'
        $left = @($written.Sources | ForEach-Object { $_.Packages } | ForEach-Object { $_.PackageIdentifier })
        Assert-Equal ($left -join ',') ($expected -join ',') 'remaining packages in file order'
        if ($PSVersionTable.PSVersion -ge [version]'7.5') {
            $date = '"CreationDate"\s*:\s*"([^"]*)"'
            Assert-Equal ([regex]::Match([IO.File]::ReadAllText($filtered), $date).Groups[1].Value) `
            ([regex]::Match([IO.File]::ReadAllText($source), $date).Groups[1].Value) 'CreationDate text'
        }
        Assert-Equal (Write-BootstrapWingetManifest -Path $source -Destination $filtered -Exclude (Get-WingetIds)) 0 'nothing kept'
        Assert-Equal @(([IO.File]::ReadAllText($filtered) | ConvertFrom-Json).Sources).Count 0 'a source without packages dropped'
    }

    Test-Case 'PSResource installs only what PSResourceGet lacks' {
        $script:MockInstalled = @('PSFzf')
        $script:MockEvents.Clear()
        Assert-Equal (Invoke-BootstrapPSResource -Name PSFzf).Status 'present' 'installed module'
        Assert-Equal ($script:MockEvents -join ';') 'Get-InstalledPSResource PSFzf' 'present module was reinstalled'
        $script:MockEvents.Clear()
        Assert-Equal (Invoke-BootstrapPSResource -Name CompletionPredictor).Status 'installed' 'missing module'
        Assert-Equal ($script:MockEvents -join ';') 'Get-InstalledPSResource CompletionPredictor;Install-PSResource -Name CompletionPredictor -Scope CurrentUser -TrustRepository:True -AcceptLicense:True' 'install call'
        $result = Invoke-BootstrapPSResource -Name Broken
        Assert-True (-not $result.Success -and $result.Message.Contains('gallery unreachable')) 'install failure'
    }

    Test-Case 'font install is gated on oh-my-posh and an absent font' {
        $root = Join-Path $testRoot 'font'
        $bin, $local, $events = (Join-Path $root 'bin'), (Join-Path $root 'local'), (Join-Path $root 'events.log')
        [void][IO.Directory]::CreateDirectory($bin)
        [IO.File]::WriteAllText($events, '')
        Use-Environment @{ PATH = $bin; WINDIR = (Join-Path $root 'windir'); LOCALAPPDATA = $local; BOOTSTRAP_TEST_EVENTS = $events } {
            $result = Install-BootstrapFont
            Assert-True ($result.Status -eq 'skipped' -and $result.Success) "No oh-my-posh: $($result.Status)"
            Assert-Equal ([IO.File]::ReadAllText($events)) '' 'font step ran without oh-my-posh'
            New-ToolShim $bin 'oh-my-posh'
            Assert-Equal (Install-BootstrapFont).Status 'installed' 'oh-my-posh present'
            Assert-Equal ([IO.File]::ReadAllText($events).Trim()) 'oh-my-posh font install CascadiaMono' 'font command'
            Assert-Equal (Install-BootstrapFont).Status 'present' 'second font run'
            Assert-Equal @([IO.File]::ReadAllLines($events)).Count 1 'font reinstalled'
        }
    }

    Test-Case 'pinned downloads move into place only with a matching digest' {
        $root = Join-Path $testRoot 'download'
        $destination = Join-Path $root 'bat/themes/Catppuccin Mocha.tmTheme'
        $script:DownloadSource = 'theme bytes'
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes('theme bytes'))).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        $temporary = Join-Path $root 'tmp'
        [void][IO.Directory]::CreateDirectory($temporary)
        Use-Environment @{ TMPDIR = $temporary; TEMP = $temporary; TMP = $temporary } {
            $bad = Install-BootstrapFile -Uri 'https://example.invalid/t' -Sha256 ('0' * 64) -Destination $destination
            Assert-True (-not $bad.Success -and $bad.Message.Contains('sha256 mismatch')) "Mismatch: $($bad.Message)"
            Assert-True (-not (Test-Path -LiteralPath $destination)) 'Mismatched download was installed.'
            $good = Install-BootstrapFile -Uri 'https://example.invalid/t' -Sha256 $digest -Destination $destination
            Assert-True $good.Success "Matching digest failed: $($good.Message)"
            Assert-Equal ([IO.File]::ReadAllText($destination)) 'theme bytes' 'installed bytes'
            $again = Install-BootstrapFile -Uri 'https://example.invalid/t' -Sha256 $digest -Destination $destination
            Assert-True (-not $again.Success) 'An existing destination was replaced.'
            Assert-Equal @([IO.Directory]::GetFileSystemEntries($temporary)).Count 0 'scratch directories left behind'
        }
        foreach ($case in @(@('http://example.invalid/t', $digest), @('https://example.invalid/t', 'ABC'))) {
            Assert-Throws { Install-BootstrapFile -Uri $case[0] -Sha256 $case[1] -Destination $destination } "Accepted $($case -join ' ')." -InvalidData
        }
    }

    Test-Case 'HUMAN blocks follow the shared grammar' {
        $lines = @(Write-BootstrapHumanBlock -Step HW-auth -Kind auth -Line @('gh auth login', 'codex login'))
        Assert-Equal ($lines -join '|') 'HUMAN-BEGIN HW-auth auth|gh auth login|codex login|HUMAN-END' 'block'
        Assert-Equal (Get-HumanBlocks $lines)[0].Id 'HW-auth' 'parsed block'
        foreach ($bad in @(@('HW-auth', 'admin', 'x'), @('HW auth', 'auth', 'x'), @('HW-auth', 'Auth', 'x'),
                @('HW-auth', 'auth', "a`nb"), @('HW-auth', 'auth', 'HUMAN-END'))) {
            Assert-Throws { Write-BootstrapHumanBlock -Step $bad[0] -Kind $bad[1] -Line $bad[2] } "Accepted HUMAN block $($bad -join ' ')."
        }
    }

    # On Windows the children see the real system font directory, and apply
    # runs put this machine's PATH behind the fixture's after winget: font and
    # oh-my-posh expectations hold only when neither is installed on the machine.
    $machineTools = $false
    if ($IsWindows) {
        $machinePath = @('Machine', 'User' | ForEach-Object { [Environment]::GetEnvironmentVariable('Path', $_) }) -join ';'
        $machineTools = Use-Environment @{ PATH = $machinePath; LOCALAPPDATA = $null } {
            [bool]((Find-BootstrapCommand 'oh-my-posh') -or (Find-BootstrapFontFile 'CaskaydiaMono Nerd Font'))
        }
    }

    Test-Case 'doctor reports a healthy host with five TSV columns, keeps gh telemetry off and writes nothing offline' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture
        Set-FixtureConfigured $fixture
        # Like recent real gh releases, this gh writes a telemetry device id
        # on every command, --version included, unless GH_TELEMETRY=0.
        New-Shim $fixture.Bin 'gh' @"
if (`$env:GH_TELEMETRY -ne '0') { [IO.File]::WriteAllText((Join-Path `$env:FIXTURE_HOME 'gh-device-id'), 'id') }
if ("`$args" -eq '--version') { Write-Output '$($ToolText.gh)' }
exit 0
"@
        $before = Get-Snapshot (Get-FixtureRoots $fixture)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tier = 'all'; Tsv = $true }
        Assert-Exit $run 0 'healthy doctor'
        Assert-Equal $run.Lines[0] "status`tid`ttier`tdetail`tfix" 'TSV header'
        $ids = foreach ($line in @($run.Lines | Select-Object -Skip 1)) {
            $cells = $line.Split("`t")
            Assert-Equal $cells.Count 5 "TSV columns in '$line'"
            Assert-Equal $cells[0] 'ok' "status in '$line'"
            Assert-Equal $cells[4] '-' "fix in '$line'"
            $cells[1]
        }
        Assert-Equal (@($ids) -join ',') ((@(Get-WinToolIds) + @('chezmoi-config', 'payloads')) -join ',') 'doctor ids'
        Assert-True ($run.Lines -contains "ok`tchezmoi-config`tcore`t~/.config/chezmoi/chezmoi.toml names this home and this checkout; review configuration with a scoped diff`t-") "chezmoi-config row: $($run.Stdout)"
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before 'doctor wrote files'
        $events = Get-FixtureEvents $fixture
        Assert-True ($events -contains 'fzf --version' -and $events -contains 'oh-my-posh version' -and $events -contains 'gh --version') "version probes did not run: $($events -join '; ')"
        # On Windows the private ~/.local/bin/chezmoi.exe, the real chezmoi,
        # answers before the PATH shim; elsewhere the shim does.
        Assert-True (($events -contains 'chezmoi --version') -ne $IsWindows) "chezmoi probe (Windows: $IsWindows): $($events -join '; ')"
        Assert-True (-not @($events | Where-Object { $_ -match '(auth|login) status|Invoke-WebRequest|^winget|PSResource' }).Count) "Offline doctor used the network: $($events -join '; ')"
        $summary = '^\[dotfiles\] \[info\] summary: \d+ ok, 0 outdated, 0 missing, 0 warn, 0 skip, 0 human \(win, required tiers: core,cli,ai\)$'
        $quiet = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Quiet = $true }; Assert-Exit $quiet 0 'quiet doctor'
        Assert-True ($quiet.Lines.Count -eq 1 -and $quiet.Lines[0] -cmatch $summary) "quiet doctor printed more than the summary: $($quiet.Stdout)"
        $quietTsv = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Quiet = $true; Tsv = $true }; Assert-Exit $quietTsv 0 'quiet TSV doctor'
        Assert-Equal ($quietTsv.Lines -join '|') "status`tid`ttier`tdetail`tfix" 'quiet TSV printed ok rows'
        $plain = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{}; Assert-Exit $plain 0 'plain doctor'
        Assert-Equal $plain.Lines[0] '[dotfiles] [step] Checking host win (windows); required tiers: core,cli,ai' 'header line'
        Assert-True ($plain.Lines -contains '[dotfiles] [ok] core fzf: 0.60.0') 'ok line format'
        Assert-True ($plain.Lines[-1] -cmatch $summary) "summary line: $($plain.Lines[-1])"
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before 'quiet, quiet TSV or plain doctor wrote files'
    }

    Test-Case 'doctor fails selected tiers, warns for the rest and maps fixes to Windows steps' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture -Except @('wezterm')
        Set-FixtureConfigured $fixture
        New-ToolShim $fixture.Bin 'fzf' '0.44.1'
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{}
        Assert-Exit $run 1 'outdated fzf'
        Assert-True ($run.Lines -contains '[dotfiles] [error] core fzf: 0.44.1 < 0.58.0 (docs/bootstrap.md W1-winget)') "fzf line: $($run.Stdout)"
        Assert-True (@($run.Lines | Where-Object { $_ -like '`[dotfiles`] `[warn`] desktop wezterm: missing: *(tier desktop not selected) (docs/bootstrap.md W1-winget)' }).Count -eq 1) 'wezterm warn line'
        Assert-True (-not $run.Stdout.Contains([string][char]27)) 'NO_COLOR output contains ANSI.'
        New-ToolShim $fixture.Bin 'fzf'
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{}) 0 'desktop gap under default tiers'
        $all = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tier = 'all'; Tsv = $true }
        Assert-Exit $all 1 'desktop gap under -Tier all'
        Assert-True (@($all.Lines | Where-Object { $_ -cmatch "^missing`twezterm`tdesktop`tmissing: .+`tdocs/bootstrap.md W1-winget$" }).Count -eq 1) 'wezterm TSV row'
        # The payload repos that install on native Windows (the rows with a
        # windows-install entry, so not the kit): a shortfall warns with what
        # to run (only a person installs them, with sync-payloads), never fails.
        $pymolPy = Join-Path $fixture.Home '.pymolrc.py'
        # -Force: off Windows a dot file is hidden to PowerShell.
        Remove-Item -LiteralPath $pymolPy -Force
        $launcher = Join-Path $fixture.Home '.local/bin/dotfiles.ps1'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $launcher))
        [IO.File]::Copy((Join-Path $sourceRoot 'home/dot_local/bin/dotfiles.ps1'), $launcher)
        $short = 'not installed: pymol: run sync-payloads ITEM'
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true }
        Assert-Exit $run 0 'a payload shortfall only warns'
        Assert-True ($run.Lines -contains "warn`tpayloads`tai`t$short`tdocs/bootstrap.md H7-payloads") "payloads row: $($run.Stdout)"
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true } @{ DOTFILES_PAYLOAD_ITEMS = 'skills' }
        Assert-True ($run.Lines -contains "ok`tpayloads`tai`tinstalled: skills`t-") "selected payloads row: $($run.Stdout)"
        # The kit installs nothing here, so even a selection that names it
        # checks nothing for it; a name the file does not know is named.
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true } @{ DOTFILES_PAYLOAD_ITEMS = 'kit' }
        Assert-True ($run.Lines -contains "ok`tpayloads`tai`tDOTFILES_PAYLOAD_ITEMS selects no payload`t-") "kit-only row: $($run.Stdout)"
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true } @{ DOTFILES_PAYLOAD_ITEMS = 'kit nope skills' }
        Assert-True ($run.Lines -contains "warn`tpayloads`tai`tnot installed: nope (no windows-probe row): run sync-payloads ITEM`tdocs/bootstrap.md H7-payloads") "unknown item row: $($run.Stdout)"
        [IO.File]::WriteAllText($pymolPy, '')
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true }
        Assert-True ($run.Lines -contains "ok`tpayloads`tai`tinstalled: pymol, skills, mplplots`t-") "default payloads row: $($run.Stdout)"
        # The rc files alone are not the pymol item.
        foreach ($file in '.codex/skills/pymol-figures/SKILL.md', '.codex/skills/pymol-figures/agents/openai.yaml', '.claude/skills/pymol-figures/SKILL.md') {
            $path = Join-Path $fixture.Home $file
            [IO.File]::Delete($path)
            $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true }
            Assert-True ($run.Lines -contains "warn`tpayloads`tai`t$short`tdocs/bootstrap.md H7-payloads") "without $($file): $($run.Stdout)"
            [IO.File]::WriteAllText($path, 'fixture')
        }
        # A copy left only in Codex's deprecated location is not an install.
        $skillDir = Join-Path $fixture.Home '.agents/skills/mplplots'
        $oldSkillDir = Join-Path $fixture.Home '.codex/skills/mplplots'
        [IO.Directory]::Move($skillDir, $oldSkillDir)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true } @{ DOTFILES_PAYLOAD_ITEMS = 'mplplots' }
        Assert-True ($run.Lines -contains "warn`tpayloads`tai`tnot installed: mplplots: run sync-payloads ITEM`tdocs/bootstrap.md H7-payloads") "old Codex copy: $($run.Stdout)"
        [IO.Directory]::Move($oldSkillDir, $skillDir)
        [IO.File]::Delete((Join-Path $fixture.Home '.claude/skills/mplplots/references/style-guide.md'))
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tsv = $true } @{ DOTFILES_PAYLOAD_ITEMS = 'mplplots' }
        Assert-True ($run.Lines -contains "warn`tpayloads`tai`tnot installed: mplplots: run sync-payloads ITEM`tdocs/bootstrap.md H7-payloads") "partial skill: $($run.Stdout)"
    }

    Test-Case 'doctor statuses match scripts/commands/doctor.sh: human fails in selected tiers, ok and skip have no fix' {
        # scripts/commands/doctor.ps1 only defines these; evaluate their definitions here.
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $sourceRoot 'scripts/commands/doctor.ps1'), [ref]$null, [ref]$null)
        $parts = $ast.EndBlock.Statements | Where-Object {
            ($_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -in @('New-DoctorResult', 'Limit-DoctorResult', 'Write-DoctorResult')) -or
            ($_ -is [Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -eq '$FailingStatuses') }
        Assert-Equal @($parts).Count 4 'scripts/commands/doctor.ps1 definitions'
        . ([scriptblock]::Create((@($parts) | ForEach-Object { $_.Extent.Text }) -join "`n"))
        $logged = [Collections.Generic.List[string]]::new()
        function Write-DotfilesLog { param([string]$Level, [string]$Message) $logged.Add("$Level $Message") }
        Assert-Equal (New-DoctorResult skip codex-auth ai 'codex not found' HW-auth).Fix '-' 'skip fix'
        Assert-Equal (New-DoctorResult ok gh-auth cli 'gh is authenticated' HW-auth).Fix '-' 'ok fix'
        Assert-Equal (New-DoctorResult warn gh-auth cli 'signed out' HW-auth).Fix 'docs/bootstrap.md HW-auth' 'warn fix'
        $human = Limit-DoctorResult (New-DoctorResult human x ai 'repair it' HW-auth) 'core,cli,ai'
        Assert-Equal $human.Status 'human' 'human in a selected tier'
        Write-DoctorResult $human
        $outside = Limit-DoctorResult (New-DoctorResult human y desktop 'repair it' HW-auth) 'core,cli,ai'
        Assert-True ($outside.Status -eq 'warn' -and $outside.Detail.EndsWith('(tier desktop not selected)')) "human outside the tiers: $($outside.Status)"
        Write-DoctorResult (New-DoctorResult skip z ai 'not checked' HW-auth)
        Assert-Equal ($logged -join '|') 'error ai x: repair it (docs/bootstrap.md HW-auth)|info ai z: not checked' 'levels'
    }

    Test-Case 'doctor runs auth probes only with -Online, warns when signed out and skips absent tools' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture
        Set-FixtureConfigured $fixture
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Online = $true; Tsv = $true }; Assert-Exit $run 0 'online doctor'
        foreach ($expected in @('gh auth status', 'claude auth status', 'codex login status')) { Assert-True ((Get-FixtureEvents $fixture) -contains $expected) "No $expected" }
        Assert-True ($run.Lines -contains "ok`tgh-auth`tcli`tgh is authenticated`t-") 'gh-auth row'
        # As scripts/commands/doctor.sh's bootstrap_check_auth: signed out is warn, never a failure.
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Online = $true; Tsv = $true } @{ FAKE_AUTH_EXIT = '1' }
        Assert-Exit $run 0 'signed-out doctor'
        Assert-Equal @($run.Lines | Where-Object { $_ -cmatch "^warn`t(gh|claude|codex)-auth`t(cli|ai)`t.+ is not authenticated .+`tdocs/bootstrap.md HW-auth$" }).Count 3 'warn auth rows'
        Remove-Item -LiteralPath (Join-Path $fixture.Bin 'codex.ps1') -Force
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Online = $true; Tsv = $true; Tier = 'core,cli' }
        Assert-Exit $run 0 'absent codex outside the tiers'
        Assert-True ($run.Lines -contains "skip`tcodex-auth`tai`tcodex not found, auth not checked`t-") "codex-auth skip row: $($run.Stdout)"
        $quiet = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Online = $true; Tsv = $true; Tier = 'core,cli'; Quiet = $true }
        Assert-Equal (@($quiet.Lines | Select-Object -Skip 1 | ForEach-Object { $_.Split("`t")[1] }) -join ',') 'codex' 'quiet TSV rows'
    }

    Test-Case 'doctor rejects other hosts, unknown tiers and malformed manifests with exit 2' {
        $fixture = New-Fixture
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ HostName = 'mac' }) 2 'mac host'
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{ Tier = 'core,bogus' }) 2 'bogus tier'
        Assert-Equal @(Get-FixtureEvents $fixture).Count 0 'usage errors probed tools'
        Add-Content -LiteralPath (Join-Path $fixture.Repo 'config/bootstrap/tools.tsv') -Value "broken`tcore`twin"
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{}) 2 'short row'
        $tools = Join-Path $fixture.Repo 'config/bootstrap/tools.tsv'
        [IO.File]::WriteAllLines($tools, [string[]]@([IO.File]::ReadAllLines($tools) | Select-Object -SkipLast 1))
        Add-Content -LiteralPath $tools -Value "bad`tcore`twin`turl:x`t-`t-`tbroken`tW1-winget"
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{}) 2 'unknown probe kind'
        foreach ($case in @(@('payloads', 'is reserved for a doctor check'), @('git', 'repeats id'))) {
            [IO.File]::WriteAllLines($tools, [string[]]@([IO.File]::ReadAllLines($tools) | Select-Object -SkipLast 1))
            Add-Content -LiteralPath $tools -Value "$($case[0])`tcore`twin`tgit`t-`t-`tbroken`tHW-clone"
            $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 @{}
            Assert-Exit $run 2 "tools.tsv id $($case[0])"
            Assert-True ($run.Stdout.Contains($case[1])) "id $($case[0]) message: $($run.Stdout)"
        }
    }

    Test-Case 'chezmoi-config names its cause and writes nothing; another checkout only warns' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture
        Set-FixtureConfigured $fixture
        $tsv = @{ Tsv = $true }
        $fix = 'docs/bootstrap.md HW-deploy'
        $repo = Resolve-DotfilesDirectory $fixture.Repo
        function Get-ChezmoiConfigRow($Run) { return @($Run.Lines | Where-Object { $_ -cmatch "^[a-z]+`tchezmoi-config`t" }) -join '|' }
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 0 'configured home'
        Assert-Equal (Get-ChezmoiConfigRow $run) "ok`tchezmoi-config`tcore`t~/.config/chezmoi/chezmoi.toml names this home and this checkout; review configuration with a scoped diff`t-" 'configured row'

        $before = Get-Snapshot (Get-FixtureRoots $fixture)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 0 'configured home again'
        Assert-Equal (Get-ChezmoiConfigRow $run) "ok`tchezmoi-config`tcore`t~/.config/chezmoi/chezmoi.toml names this home and this checkout; review configuration with a scoped diff`t-" 'configured row again'
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before 'the chezmoi-config check wrote or removed files'

        # Nothing else creates ~/.config/dotfiles: only a person's maintenance
        # marker lives there.
        $maintenance = Join-Path $fixture.Home '.config/dotfiles/maintenance'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $maintenance))
        [IO.File]::WriteAllText($maintenance, '')
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 1 'maintenance'
        Assert-Equal (Get-ChezmoiConfigRow $run) "human`tchezmoi-config`tcore`tmaintenance is active (~/.config/dotfiles/maintenance): login updates and payload installs stay off until a person removes it; see docs/updates.md`t$fix" 'maintenance row'
        [IO.File]::Delete($maintenance)
        [IO.Directory]::Delete((Split-Path -Parent $maintenance))

        # Wherever sync-payloads refuses (a config the guard refuses, no
        # config), the payload advice is this checkout's quoted public command.
        $hook = Join-Path $fixture.Repo 'dotfiles.ps1'
        $nowAdvice = "warn`tpayloads`tai`tnot installed: nope (no windows-probe row): run & '$hook' payloads sync ITEM`tdocs/bootstrap.md H7-payloads"
        $config = Join-Path $fixture.Home '.config/chezmoi/chezmoi.toml'
        $configText = [IO.File]::ReadAllText($config)
        $invalid = "human`tchezmoi-config`tcore`t~/.config/chezmoi/chezmoi.toml does not name this home and a dotfiles checkout in exactly one top-level sourceDir and destDir line as chezmoi init writes them; inspect it and never overwrite it blindly`t$fix"
        foreach ($variant in @(@('a case variant', $configText.Replace('sourceDir =', 'SourceDir =')),
                @('a second destDir line', (($configText -split "`n", 2)[0] + "`n" + $configText)),
                @('CRLF', $configText.Replace("`n", "`r`n")),
                @('a workingTree key', ("workingTree = 'x'`n" + $configText)))) {
            [IO.File]::WriteAllText($config, $variant[1])
            $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
            Assert-Exit $run 1 "invalid config: $($variant[0])"
            Assert-Equal (Get-ChezmoiConfigRow $run) $invalid "invalid row: $($variant[0])"
        }
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv @{ DOTFILES_PAYLOAD_ITEMS = 'nope' }
        Assert-True ($run.Lines -contains $nowAdvice) "invalid-config payloads row: $($run.Stdout)"
        [IO.File]::Delete($config)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 1 'no local config'
        Assert-Equal (Get-ChezmoiConfigRow $run) "human`tchezmoi-config`tcore`tthere is no ~/.config/chezmoi/chezmoi.toml; a new home gets one from Fresh Windows home by hand in docs/bootstrap.md`t$fix" 'absent config row'
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv @{ DOTFILES_PAYLOAD_ITEMS = 'nope' }
        Assert-True ($run.Lines -contains $nowAdvice) "absent-config payloads row: $($run.Stdout)"
        [void][IO.Directory]::CreateDirectory($config)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 1 'config directory'
        Assert-Equal (Get-ChezmoiConfigRow $run) "human`tchezmoi-config`tcore`t~/.config/chezmoi/chezmoi.toml is not a regular file; inspect it and never overwrite it blindly`t$fix" 'config directory row'
        [IO.Directory]::Delete($config)
        [IO.File]::WriteAllText($config, $configText)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv @{ DOTFILES_PAYLOAD_ITEMS = 'nope' }
        Assert-True ($run.Lines -contains $nowAdvice) "missing-launcher payloads row: $($run.Stdout)"
        $launcher = Join-Path $fixture.Home '.local/bin/dotfiles.ps1'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $launcher))
        [IO.File]::Copy((Join-Path $sourceRoot 'home/dot_local/bin/dotfiles.ps1'), $launcher)
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv @{ DOTFILES_PAYLOAD_ITEMS = 'nope' }
        Assert-True ($run.Lines -contains "warn`tpayloads`tai`tnot installed: nope (no windows-probe row): run sync-payloads ITEM`tdocs/bootstrap.md H7-payloads") "configured payloads row: $($run.Stdout)"

        $guard = Join-Path $fixture.Repo 'lib/chezmoi-guard.ps1'
        [IO.File]::Move($guard, "$guard.hidden")
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 1 'no guard'
        Assert-True ((Get-ChezmoiConfigRow $run) -cmatch "^human`tchezmoi-config`tcore`t.+lib.chezmoi-guard\.ps1 is unreadable, so the chezmoi config cannot be checked; use a complete checkout`t$fix$") "guard row: $($run.Stdout)"
        [IO.File]::Move("$guard.hidden", $guard)

        # A config naming another checkout, as from a worktree or second
        # clone: warn, naming both, and setup-host keeps HW-deploy pending.
        $other = Join-Path $fixture.Root 'other'
        [void][IO.Directory]::CreateDirectory((Join-Path $other '.git'))
        Set-FixtureConfigured $fixture -Source $other
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 0 'another checkout'
        $otherResolved = Resolve-DotfilesDirectory $other
        $row = Get-ChezmoiConfigRow $run
        Assert-True ($row.StartsWith("warn`tchezmoi-config`tcore`t~/.config/chezmoi/chezmoi.toml names the checkout $otherResolved, not this checkout $repo; run ") -and
            $row.EndsWith("dotfiles.ps1' doctor for its state`t$fix")) "elsewhere row: $($run.Stdout)"
        $adviceRun = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv @{ DOTFILES_PAYLOAD_ITEMS = 'nope' }
        Assert-True ($adviceRun.Lines -contains $nowAdvice) "foreign-source payloads advice: $($adviceRun.Stdout)"
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }
        Assert-True ([bool]($check.Lines -cmatch '^HW-deploy human ')) "HW-deploy for another checkout: $($check.Stdout)"

        # The checkout reached through a junction or symlink is the configured
        # one, for the doctor and for setup-host's HW-deploy alike.
        Set-FixtureConfigured $fixture
        $link = Join-Path $fixture.Root 'repo-link'
        if ($IsWindows) { [void](New-Item -ItemType Junction -Path $link -Target $fixture.Repo) }
        else { [void](New-Item -ItemType SymbolicLink -Path $link -Target $fixture.Repo) }
        $linked = $fixture.PSObject.Copy()
        $linked.Repo = $link
        foreach ($entry in @(@('checkout', $fixture), @('linked checkout', $linked))) {
            $run = Invoke-Fixture $entry[1] scripts/commands/doctor.ps1 $tsv
            Assert-Exit $run 0 "$($entry[0]) doctor"
            Assert-True ((Get-ChezmoiConfigRow $run).StartsWith("ok`tchezmoi-config`t")) "$($entry[0]) row: $($run.Stdout)"
            $check = Invoke-Fixture $entry[1] scripts/commands/setup.ps1 @{ Check = $true }
            Assert-True ([bool]($check.Lines -cmatch '^HW-deploy done ')) "$($entry[0]) HW-deploy: $($check.Stdout)"
        }
    }

    Test-Case 'the public payload advice parses as one command for a checkout path with a typographic quote' {
        # PowerShell also ends a single-quoted string at U+2018 to U+201B, so
        # the advice escapes those too. The child writes the rows to a UTF-8
        # file, which no console code page can mangle.
        $fixture = New-Fixture -RepoName "O$([char]0x2019)Neil"
        $capture = Join-Path $fixture.State 'doctor.tsv'
        [IO.File]::WriteAllText((Join-Path $fixture.Repo 'capture-doctor.ps1'), @'
$rows = @(& (Join-Path $PSScriptRoot 'scripts/commands/doctor.ps1') -Tsv *>&1 | ForEach-Object { "$_" })
[IO.File]::WriteAllLines($env:FIXTURE_CAPTURE, [string[]]$rows)
exit $LASTEXITCODE
'@)
        [void](Invoke-Fixture $fixture capture-doctor.ps1 @{} @{ DOTFILES_PAYLOAD_ITEMS = 'nope'; FIXTURE_CAPTURE = $capture })
        $prefix = "warn`tpayloads`tai`tnot installed: nope (no windows-probe row): run "
        $row = @([IO.File]::ReadAllLines($capture) | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) })
        Assert-Equal $row.Count 1 "payloads row: $([IO.File]::ReadAllText($capture))"
        $advice = $row[0].Substring($prefix.Length).Split("`t")[0]
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($advice, [ref]$null, [ref]$errors)
        $command = $ast.Find({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)
        $elements = @(if ($command) { $command.CommandElements })
        $hook = Join-Path $fixture.Repo 'dotfiles.ps1'
        Assert-True ($errors.Count -eq 0 -and $command.InvocationOperator -eq 'Ampersand' -and $elements.Count -eq 4 -and
            $elements[0].Value -ceq $hook -and $elements[1].Value -ceq 'payloads' -and $elements[2].Value -ceq 'sync' -and $elements[3].Value -ceq 'ITEM') "advice: $advice"
        # Replay only against this disposable recording frontend.
        [IO.File]::WriteAllText($hook, @'
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'advice-replay.json'), (ConvertTo-Json -InputObject @($args)))
exit 0
'@)
        & ([scriptblock]::Create($advice))
        $replayed = @([IO.File]::ReadAllText((Join-Path $fixture.Repo 'advice-replay.json')) | ConvertFrom-Json)
        Assert-Equal ($replayed -join '|') 'payloads|sync|ITEM' 'public advice source and argv replay'
    }

    Test-Case 'on Windows chezmoi-config and W1-chezmoi flag a ~/.local/bin/chezmoi.exe the login updater refuses' {
        if (-not $IsWindows) {
            Skip-Assertion 'the login updater binary check is Windows-only; Unix pwsh keeps the PATH chezmoi readiness.'
            return
        }
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture
        Set-FixtureConfigured $fixture
        $tsv = @{ Tsv = $true }
        $installed = Join-Path $fixture.Home '.local/bin/chezmoi.exe'
        function Get-ChezmoiConfigRow($Run) { return @($Run.Lines | Where-Object { $_ -cmatch "^[a-z]+`tchezmoi-config`t" }) -join '|' }
        function Assert-BinaryRefused([string]$Label) {
            # Read-only: the doctor opens the file for reading and closes it.
            $before = Get-Snapshot (Get-FixtureRoots $fixture)
            $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
            Assert-Exit $run 1 $Label
            $row = Get-ChezmoiConfigRow $run
            Assert-True ($row -cmatch "^human`tchezmoi-config`tcore`t.*login updater refuses ~/\.local/bin/chezmoi\.exe.*W1-chezmoi.*`tdocs/bootstrap\.md W1-chezmoi$" -and
                -not $row.Contains('S-1-')) "$Label chezmoi-config: $($run.Stdout)"
            Assert-True ([bool]($run.Lines -cmatch "^ok`tchezmoi`t")) "$Label keeps the chezmoi tool row: $($run.Stdout)"
            Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before "$Label doctor wrote files"
            $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }
            Assert-True ([bool]($check.Lines -cmatch '^W1-chezmoi todo .*login updater runs only a private')) "$Label W1-chezmoi: $($check.Stdout)"
        }
        $run = Invoke-Fixture $fixture scripts/commands/doctor.ps1 $tsv
        Assert-Exit $run 0 'private copy'
        Assert-True ((Get-ChezmoiConfigRow $run).StartsWith("ok`tchezmoi-config`t")) "private copy row: $($run.Stdout)"
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }
        Assert-True ([bool]($check.Lines -cmatch '^W1-chezmoi done ')) "private copy W1-chezmoi: $($check.Stdout)"

        # Only a PATH chezmoi (winget, scoop): refused.
        [IO.File]::Delete($installed)
        Assert-BinaryRefused 'PATH-only chezmoi'

        # Another account may modify it (an inherited sandbox grant, say).
        Install-FixtureChezmoi $installed
        & (Join-Path $env:SystemRoot 'System32/icacls.exe') $installed /grant '*S-1-5-32-545:(M)' | Out-Null
        Assert-True ($LASTEXITCODE -eq 0) 'icacls grant failed'
        Assert-BinaryRefused 'foreign-writable copy'

        # A private copy reached through a junction at ~/.local/bin.
        $bin = Split-Path -Parent $installed
        [IO.Directory]::Delete($bin, $true)
        $elsewhere = Join-Path $fixture.Root 'elsewhere-bin'
        Install-FixtureChezmoi (Join-Path $elsewhere 'chezmoi.exe')
        [void](New-Item -ItemType Junction -Path $bin -Target $elsewhere)
        Assert-BinaryRefused 'junctioned ~/.local/bin'
    }

    Test-Case 'W1-chezmoi stops before downloading under a linked ~/.local' {
        $fixture = New-Fixture
        $destination = Join-Path $fixture.Home '.local/bin/chezmoi.exe'
        $script:MockEvents.Clear()
        # A link at .local or .local/bin: the updater never runs what it holds.
        $elsewhere = Join-Path $fixture.Root 'elsewhere'
        [void][IO.Directory]::CreateDirectory((Join-Path $elsewhere 'bin'))
        foreach ($entry in @(@('.local', $elsewhere), @('.local/bin', (Join-Path $elsewhere 'bin')))) {
            $link = Join-Path $fixture.Home $entry[0]
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $link))
            if ($IsWindows) { [void](New-Item -ItemType Junction -Path $link -Target $entry[1]) }
            else { [void](New-Item -ItemType SymbolicLink -Path $link -Target $entry[1]) }
            $linked = Install-BootstrapChezmoi -Uri 'https://example.invalid/chezmoi.zip' -Sha256 ('0' * 64) -Destination $destination
            Assert-True (-not $linked.Success -and $linked.Message.Contains('is a link')) "linked $($entry[0]): $($linked.Message)"
            Assert-Equal $script:MockEvents.Count 0 "linked $($entry[0]) downloaded"
            Assert-Equal @(Get-ChildItem -LiteralPath $elsewhere -Recurse -File -Force).Count 0 "linked $($entry[0]) wrote through the link"
            # The link itself, never its target.
            if ($IsWindows) { [IO.Directory]::Delete($link) } else { [IO.File]::Delete($link) }
        }
    }

    Test-Case 'chezmoi ZIP verification preserves old files on failure and extracts only its executable' {
        $fixture = New-Fixture
        $archive = Join-Path $fixture.State 'chezmoi.zip'
        $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in @('chezmoi.exe', 'unrelated.txt')) {
                $stream = [IO.StreamWriter]::new($zip.CreateEntry($name).Open())
                try { $stream.Write("fixture $name") } finally { $stream.Dispose() }
            }
        }
        finally { $zip.Dispose() }
        $script:DownloadBytes = [IO.File]::ReadAllBytes($archive)
        $digest = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
        $destination = Join-Path $fixture.Home '.local/bin/chezmoi.exe'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
        [IO.File]::WriteAllText($destination, 'original binary')
        try {
            $bad = Install-BootstrapChezmoi -Uri 'https://example.invalid/chezmoi.zip' -Sha256 ('0' * 64) -Destination $destination
            Assert-True (-not $bad.Success -and $bad.Message.Contains('sha256 mismatch')) 'bad chezmoi checksum accepted'
            Assert-Equal ([IO.File]::ReadAllText($destination)) 'original binary' 'checksum failure replaced the binary'
            $good = Install-BootstrapChezmoi -Uri 'https://example.invalid/chezmoi.zip' -Sha256 $digest -Destination $destination
            Assert-True $good.Success "chezmoi install failed: $($good.Message)"
            Assert-Equal ([IO.File]::ReadAllText($destination)) 'fixture chezmoi.exe' 'chezmoi executable bytes'
            Assert-True (-not [IO.File]::Exists((Join-Path (Split-Path -Parent $destination) 'unrelated.txt'))) 'unselected ZIP member extracted'
            Assert-True (-not [IO.Directory]::Exists((Join-Path $fixture.Home '.config'))) 'chezmoi install applied configuration'
        }
        finally { $script:DownloadBytes = $null }
    }

    Test-Case 'chezmoi install extracts what it hashed through one handle into a private executable' {
        $fixture = New-Fixture
        $bytes = @{}
        foreach ($name in @('fixture', 'swapped')) {
            $archive = Join-Path $fixture.State "$name.zip"
            $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
            try {
                $stream = [IO.StreamWriter]::new($zip.CreateEntry('chezmoi.exe').Open())
                try { $stream.Write("$name chezmoi.exe") } finally { $stream.Dispose() }
            }
            finally { $zip.Dispose() }
            $bytes[$name] = [IO.File]::ReadAllBytes($archive)
        }
        $script:DownloadBytes = $bytes['fixture']
        $digest = (Get-FileHash -LiteralPath (Join-Path $fixture.State 'fixture.zip') -Algorithm SHA256).Hash.ToLowerInvariant()
        $destination = Join-Path $fixture.Home '.local/bin/chezmoi.exe'
        try {
            # A writer of the temporary directory replaces the archive right
            # after its by-path check; the extracted bytes must not follow it.
            $swapped = & {
                function Get-FileHash {
                    [CmdletBinding()] param([string]$LiteralPath, [string]$Algorithm)
                    Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $LiteralPath -Algorithm $Algorithm
                    [IO.File]::WriteAllBytes($LiteralPath, $bytes['swapped'])
                }
                Install-BootstrapChezmoi -Uri 'https://example.invalid/chezmoi.zip' -Sha256 $digest -Destination $destination
            }
            Assert-True (-not $swapped.Success -and $swapped.Message.Contains('sha256 mismatch')) "swapped archive accepted: $($swapped.Message)"
            Assert-True (-not [IO.File]::Exists($destination)) 'swapped archive installed an executable'
            $good = Install-BootstrapChezmoi -Uri 'https://example.invalid/chezmoi.zip' -Sha256 $digest -Destination $destination
            Assert-True $good.Success "chezmoi install failed: $($good.Message)"
            Assert-Equal ([IO.File]::ReadAllText($destination)) 'fixture chezmoi.exe' 'chezmoi executable bytes'
            Assert-Equal (@(Get-ChildItem -LiteralPath (Split-Path -Parent $destination) -Force -Name) -join ',') 'chezmoi.exe' 'staging left beside the executable'
            if ($IsWindows) {
                # Never a DACL inherited from %TEMP% or ~/.local/bin: exactly
                # this user, SYSTEM and Administrators, explicit and protected.
                $acl = Get-Acl -LiteralPath $destination
                Assert-True $acl.AreAccessRulesProtected 'chezmoi.exe DACL inherits'
                $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object {
                        "$($_.IdentityReference.Value):$($_.AccessControlType):$($_.FileSystemRights):$($_.IsInherited)"
                    } | Sort-Object)
                $expected = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544' |
                        ForEach-Object { "${_}:Allow:FullControl:False" } | Sort-Object)
                Assert-Equal ($rules -join ',') ($expected -join ',') 'chezmoi.exe DACL'
            }
            else { Skip-Assertion 'protected chezmoi.exe DACL is Windows-only.' }
        }
        finally { $script:DownloadBytes = $null }
    }

    Test-Case 'setup-host -Check plans every step, writes nothing and exits 3 while work remains' {
        $fixture = New-Fixture
        $before = Get-Snapshot (Get-FixtureRoots $fixture)
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'all' }
        Assert-Exit $run 3 'check with HW-deploy pending'
        Assert-Equal (@($run.Lines | ForEach-Object { $_.Split(' ')[0] }) -join ',') (($AutomatedSteps + $HumanSteps) -join ',') 'plan step order'
        foreach ($line in $run.Lines) { Assert-True ($line -cmatch '^(W1|HW)-[a-z-]+ (done|todo|human|skip) \S') "Malformed plan line: $line" }
        $status = @{}; foreach ($line in $run.Lines) { $parts = $line.Split(' '); $status[$parts[0]] = $parts[1] }
        foreach ($id in $AutomatedSteps) { if ($id -ne 'W1-font' -or -not $machineTools) { Assert-Equal $status[$id] 'todo' "$id status" } }
        if ($machineTools) { Skip-Assertion 'oh-my-posh or the Nerd Font is installed on this machine; W1-font plan not checked.' }
        else {
            Assert-True ($run.Lines -contains 'W1-font todo oh-my-posh font install CascadiaMono, once W1-winget installs oh-my-posh') 'font waits for winget'
        }
        Assert-True ($run.Lines -contains 'W1-chezmoi todo install pinned, SHA256-verified chezmoi into ~/.local/bin; deploying the home is the separate HW-deploy step') "chezmoi plan: $($run.Stdout)"
        foreach ($pair in @(@('HW-clone', 'done'), @('HW-deploy', 'human'), @('HW-auth', 'human'))) { Assert-Equal $status[$pair[0]] $pair[1] $pair[0] }
        Assert-True ($run.Lines -contains 'HW-deploy human judgment step for a person; blocks completion') 'HW-deploy blocks'
        Assert-True ($run.Lines -contains 'HW-auth human auth step for a person; does not block') 'HW-auth does not block'
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before '-Check wrote files'
        Assert-Equal @(Get-InstallEvents $fixture).Count 0 '-Check installed something'
        Assert-True (-not @(Get-FixtureEvents $fixture | Where-Object { $_ -match 'PSResource|Invoke-WebRequest' }).Count) '-Check queried the network or PSResourceGet'
        $default = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }
        Assert-True ($default.Lines -contains 'W1-psresources skip no selected tier needs PowerShell modules') 'desktop modules under default tiers'
        Assert-True ($default.Lines -contains 'W1-font skip no selected tier needs the Nerd Font') 'font under default tiers'
        Assert-Exit $default 3 'default-tier check with HW-deploy pending'
    }

    Test-Case 'setup-host refuses a non-interactive run without -Yes, bad usage and invalid pins' {
        $fixture = New-Fixture
        $before = Get-Snapshot (Get-FixtureRoots $fixture)
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{}
        Assert-Exit $run 2 'no -Yes'
        Assert-True ($run.Stdout.Contains('without -Yes')) 'refusal message'
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ HostName = 'lab-ubuntu'; Yes = $true }) 2 'unix host'
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Tier = 'nope'; Yes = $true }) 2 'bad tier'
        Assert-Equal @(Get-FixtureEvents $fixture).Count 0 'refused runs probed or installed'
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before 'refused runs wrote files'
        $installers = Join-Path $fixture.Repo 'config/bootstrap/installers.tsv'
        $pinned = [IO.File]::ReadAllLines($installers)
        foreach ($case in @(@(2, 'http://example.invalid/theme'), @(3, 'ABC'))) {
            $lines = foreach ($line in $pinned) {
                if (-not $line.StartsWith("bat-theme`t")) { $line; continue }
                $cells = $line.Split("`t"); $cells[$case[0]] = $case[1]; $cells -join "`t"
            }
            [IO.File]::WriteAllLines($installers, [string[]]$lines)
            $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }
            Assert-Exit $run 2 "bat-theme $($case[1])"
            Assert-True ($run.Stdout.Contains('Invalid manifest: installers.tsv bat-theme needs an https url')) "pin message: $($run.Stdout)"
        }
        [IO.File]::WriteAllLines($installers, $pinned)
        $wingetFile = Join-Path $fixture.Repo 'config/bootstrap/winget.json'
        [IO.File]::WriteAllText($wingetFile, '{"Sources": []}')
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }) 2 'empty winget.json'
        # W1-winget's filter walks every source, so a later broken one is a
        # manifest error too, not a crash during apply.
        $good = '{"Packages": [{"PackageIdentifier": "Git.Git"}], "SourceDetails": {"Name": "winget"}}'
        foreach ($later in @('{"SourceDetails": {"Name": "winget"}}', '{"Packages": [{"Id": "Git.Git"}]}', '{"Packages": []}')) {
            [IO.File]::WriteAllText($wingetFile, "{`"Sources`": [$good, $later]}")
            $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true }
            Assert-Exit $run 2 "winget.json with a later source $later"
            Assert-True ($run.Stdout.Contains('every source needs packages, each with a PackageIdentifier')) "source message: $($run.Stdout)"
        }
    }

    Test-Case 'setup-host -PrintManual prints every HUMAN block accurately' {
        # A checkout path with $, a quote and a space, which no HUMAN command may name.
        $fixture = New-Fixture -RepoName "it's `$HOME dir"
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ PrintManual = $true }
        Assert-Exit $run 0 'print manual'
        $blocks = Get-HumanBlocks $run.Lines
        Assert-Equal (($blocks | ForEach-Object Id) -join ',') ($HumanSteps -join ',') 'HUMAN ids'
        Assert-Equal (($blocks | ForEach-Object Kind) -join ',') 'judgment,judgment,judgment,sudo,judgment,auth' 'HUMAN kinds'
        Assert-Equal @($run.Lines | Where-Object { $_ -notmatch '^HUMAN-' }).Count (@($blocks | ForEach-Object { $_.Lines.Count }) | Measure-Object -Sum).Sum 'text outside blocks'
        $text = $run.Stdout
        foreach ($expected in @('# Follow Fresh Windows home by hand in docs/bootstrap.md from this checkout.',
                '# Select local [data].host = win explicitly; setup-host never initializes or applies configuration.',
                '# As the ordinary user, review with icacls the ACLs of the existing destination parents, such as ~\Documents and ~\AppData\Local\Packages; Invoke-HomeDeploy checks both actual CurrentUserAllHosts paths itself.',
                'Set-ExecutionPolicy RemoteSigned -Scope CurrentUser', 'powershell.exe -NoProfile -Command Set-ExecutionPolicy RemoteSigned -Scope CurrentUser',
                'wsl --install -d Ubuntu', 'named exactly Ubuntu', 'git clone https://github.com/FridrichMethod/dotfiles.git',
                'winget install --id Microsoft.PowerShell -e --source winget --installer-type wix',
                'Set-Service -Name ssh-agent -StartupType Automatic', 'gh auth login --git-protocol ssh', 'ssh-keygen -t ed25519 -f $HOME\.ssh\id_ed25519')) {
            Assert-True ($text.Contains($expected)) "HUMAN blocks lack '$expected'"
        }
        $wsl = ($blocks | Where-Object Id -eq 'HW-wsl').Lines -join "`n"
        Assert-True ($wsl.Contains('~\.wslconfig') -and $wsl.Contains('/etc/wsl.conf') -and $wsl.Contains('mount.vbs')) "HW-wsl lacks the deployed WSL files: $wsl"
        Assert-True ($wsl.Contains('# HW-deploy deploys ~\.wslconfig, ~\wsl.conf and ~\mount.vbs into your home.')) "HW-wsl: $wsl"
        $auth = ($blocks | Where-Object Id -eq 'HW-auth').Lines -join "`n"
        Assert-True ($auth.Contains('Skip gh auth setup-git: it would rewrite ~\.gitconfig, which the dotfiles manage.')) "HW-auth: $auth"
        Assert-True ($auth.Contains("check with & '$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent((Join-Path $fixture.Repo 'dotfiles.ps1')))' doctor --online.")) "HW-auth doctor line: $auth"
        $clone = ($blocks | Where-Object Id -eq 'HW-clone').Lines -join "`n"
        Assert-True ($clone.Contains('then rerun dotfiles.ps1 setup from the clone.')) "HW-clone: $clone"
        $commands = @($blocks | ForEach-Object { $_.Lines } | Where-Object { -not $_.StartsWith('#') })
        Assert-True (-not @($commands | Where-Object { $_ -match 'setup-git' }).Count) 'a HUMAN block runs gh auth setup-git'
        # The HUMAN blocks run no checkout script and name no checkout path.
        $invocations = @($commands | Where-Object { $_.StartsWith('& ') })
        Assert-Equal $invocations.Count 0 'HUMAN blocks run no checkout script'
        $named = @($commands | Where-Object { $_.Contains($fixture.Repo) })
        Assert-Equal $named.Count 0 "HUMAN commands name the checkout: $($named -join ' | ')"
        # Every line is a '# ' note or a command that needs nothing another
        # line set up: no directory change, no variable assigned elsewhere.
        foreach ($block in $blocks) {
            $assigned = @{}
            for ($i = 0; $i -lt $block.Lines.Count; $i++) {
                $line = $block.Lines[$i]
                if ($line.StartsWith('#')) { Assert-True ($line.StartsWith('# ')) "$($block.Id) note without a space: $line"; continue }
                Assert-True ($line -notmatch '^(Set-Location|Push-Location|Pop-Location|cd|chdir|sl)(\s|$)') "$($block.Id) changes directory: $line"
                if ($line -match '^\$(\w+)\s*=') { $assigned[$Matches[1]] = $i }
            }
            foreach ($name in $assigned.Keys) {
                for ($i = 0; $i -lt $block.Lines.Count; $i++) {
                    Assert-True ($i -eq $assigned[$name] -or $block.Lines[$i] -notmatch ('\$' + [regex]::Escape($name) + '\b')) "$($block.Id) line $i uses `$$name from another line"
                }
            }
        }
        Assert-Equal @(Get-FixtureEvents $fixture).Count 0 'print manual probed tools'
    }

    Test-Case 'setup-host applies every todo step once, in order, then hands out HW-deploy' {
        if ($machineTools) { Skip-Assertion 'oh-my-posh or the Nerd Font is installed on this machine; apply not checked.'; return }
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        foreach ($name in $ToolText.Keys) { if ($name -ne 'git') { New-ToolShim $fixture.Packages $name } }
        # chezmoi is no winget package: W1-chezmoi finds it in place. Its
        # pinned download has cases of its own (Install-BootstrapChezmoi).
        Set-FixtureChezmoi $fixture
        [void][IO.Directory]::CreateDirectory((Join-Path $fixture.Modules 'PSFzf'))
        # Store aliases ahead of everything, as WindowsApps is in a fresh session.
        New-StoreStub $fixture.StoreAliases 'python3'; New-StoreStub $fixture.StoreAliases 'python'
        $repoBefore = Get-Snapshot @($fixture.Repo)
        $environment = @{ FAKE_PSRESOURCE_INSTALLED = 'CompletionPredictor'; PATH = ($fixture.StoreAliases, $fixture.Bin) -join [IO.Path]::PathSeparator }
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'all' } $environment
        Assert-Exit $run 3 'full apply'
        $url = @([IO.File]::ReadAllLines((Join-Path $fixture.Repo 'config/bootstrap/installers.tsv')) |
                Where-Object { $_.StartsWith("bat-theme`t") })[0].Split("`t")[2]
        $expected = @((Get-ImportEvent $fixture -Scratch), 'Install-PSResource -Name Microsoft.WinGet.CommandNotFound -Scope CurrentUser -TrustRepository -AcceptLicense',
            'oh-my-posh font install CascadiaMono', "Invoke-WebRequest $url", 'bat cache --build')
        Assert-Equal ((Get-InstallEvents $fixture) -join "`n") ($expected -join "`n") 'apply events'
        # Before the import only git is on PATH, plus the running PowerShell:
        # pwsh puts $PSHOME first on its own PATH. Store stubs do not count.
        Assert-Equal ((Get-ImportedPackages $fixture) -join "`n") ((Get-WingetIds -Without @('Microsoft.PowerShell', 'Git.Git')) -join ' ') 'imported packages'
        $queries = @(Get-FixtureEvents $fixture | Where-Object { $_ -like 'Get-InstalledPSResource *' })
        Assert-Equal ($queries -join ',') 'Get-InstalledPSResource CompletionPredictor,Get-InstalledPSResource Microsoft.WinGet.CommandNotFound' 'PSResourceGet queries'
        Assert-Equal ([IO.File]::ReadAllText((Join-Path $fixture.AppData $ThemeFile))) 'fixture Catppuccin Mocha theme' 'theme bytes'
        Assert-Equal (Get-Snapshot @($fixture.Repo)) $repoBefore 'apply wrote inside the checkout'
        $blocks = Get-HumanBlocks $run.Lines
        $ids = @($blocks | ForEach-Object Id)
        Assert-True ($ids -contains 'HW-deploy' -and $ids -contains 'HW-auth') "HUMAN blocks: $($ids -join ',')"
        Assert-True ($ids -notcontains 'HW-clone') 'HW-clone printed although the checkout is a clone'
        Assert-Equal $run.Lines[-1] "[dotfiles] [warn] HUMAN steps pending: HW-deploy; run the HUMAN blocks above, then rerun & '$([Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent((Join-Path $fixture.Repo 'dotfiles.ps1')))' setup" 'pending summary'
        Assert-Equal @(Get-ChildItem -LiteralPath $fixture.Temp -Filter 'dotfiles-bootstrap-*').Count 0 'scratch left behind'
        $count = @(Get-FixtureEvents $fixture).Count
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'all' } $environment) 3 'second apply'
        $new = @(Get-FixtureEvents $fixture | Select-Object -Skip $count | Where-Object { $_ -cmatch $InstallEvent })
        Assert-Equal ($new -join '; ') '' 'second apply installed again'
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'all' } $environment
        foreach ($id in @('W1-winget', 'W1-font', 'W1-bat-theme', 'W1-chezmoi')) { Assert-True (@($check.Lines -like "$id done *").Count -eq 1) "$id not done after apply" }

        # Once configured, only non-blocking blocks remain: they print, and the run exits 0.
        Set-FixtureConfigured $fixture
        # FAKE_PSRESOURCE_INSTALLED has PSResourceGet report CompletionPredictor
        # without its module directory; give it one, so no step is left todo.
        [void][IO.Directory]::CreateDirectory((Join-Path $fixture.Modules 'CompletionPredictor'))
        $final = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'all' } $environment
        Assert-Exit $final 0 'apply with only non-blocking HUMAN steps'
        $finalBlocks = Get-HumanBlocks $final.Lines
        Assert-True (@($finalBlocks | ForEach-Object Id) -contains 'HW-auth') 'HW-auth block missing once configured'
        Assert-Equal $final.Lines[-1] '[dotfiles] [ok] setup-host: nothing blocking remains for win' 'done summary'
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'all' } $environment) 0 'check once only non-blocking steps remain'
    }

    Test-Case 'setup-host retries a failed bat cache build without downloading the pinned theme again' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture
        $theme = Join-Path $fixture.AppData $ThemeFile
        Remove-Item -LiteralPath $theme, $fixture.BatCache -Force
        $failed = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'core' } @{ FAKE_BAT_CACHE_EXIT = '1' }
        Assert-Exit $failed 1 'failed cache build'
        Assert-True ($failed.Stdout.Contains('bat cache --build exited 1')) 'cache failure was not reported'
        Assert-True ([IO.File]::Exists($theme)) 'the verified theme was not retained after the cache failure'
        $before = Get-Snapshot (Get-FixtureRoots $fixture)
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'core' }
        Assert-Exit $check 3 'cache repair plan'
        Assert-True (@($check.Lines -like 'W1-bat-theme todo *').Count -eq 1) 'the retained theme hid its missing cache'
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before 'cache repair plan wrote files'
        Assert-True (-not [IO.File]::Exists($fixture.BatCache)) '-Check built the cache'
        $count = @(Get-FixtureEvents $fixture).Count
        $themeBefore = Get-Snapshot @($theme)
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'core' }) 3 'retry cache build'
        $new = @(Get-FixtureEvents $fixture | Select-Object -Skip $count | Where-Object { $_ -cmatch $InstallEvent })
        Assert-Equal ($new -join '|') 'bat cache --build' 'cache repair redownloaded or repeated another installer'
        Assert-Equal (Get-Snapshot @($theme)) $themeBefore 'cache repair replaced the pinned theme'
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'core' }
        Assert-True (@($check.Lines -like 'W1-bat-theme done *').Count -eq 1) 'the successful cache repair remained todo'
    }

    Test-Case 'setup-host repairs an existing pinned theme once bat becomes available' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture -Except @('bat')
        Remove-Item -LiteralPath $fixture.BatCache -Force
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'core' }
        Assert-True (@($check.Lines -like 'W1-bat-theme done *').Count -eq 1) 'a valid theme without bat was not accepted'
        New-ToolShim $fixture.Bin bat
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'core' }
        Assert-True (@($check.Lines -like 'W1-bat-theme todo *').Count -eq 1) 'bat became available but its missing cache was ignored'
        $count = @(Get-FixtureEvents $fixture).Count
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'core' }) 3 'build delayed bat cache'
        $new = @(Get-FixtureEvents $fixture | Select-Object -Skip $count | Where-Object { $_ -cmatch $InstallEvent })
        Assert-Equal ($new -join '|') 'bat cache --build' 'delayed bat repair did not reuse the existing pinned theme'
    }

    Test-Case 'setup-host refuses a preexisting bat theme that differs from the pin' {
        if (Test-RealChezmoiMissing) { return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture
        $theme = Join-Path $fixture.AppData $ThemeFile
        [IO.File]::WriteAllText($theme, 'user-owned theme')
        $check = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Check = $true; Tier = 'core' }
        Assert-True (@($check.Lines -like 'W1-bat-theme todo *').Count -eq 1) 'an unverified theme passed the readiness check'
        $before = Get-Snapshot @($theme)
        $count = @(Get-FixtureEvents $fixture).Count
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'core' }
        Assert-Exit $run 1 'preexisting theme differs from pin'
        Assert-True ($run.Stdout.Contains('differs from the pinned theme')) 'the existing theme failure did not explain its cause'
        Assert-Equal (Get-Snapshot @($theme)) $before 'the unverified preexisting theme was overwritten'
        Assert-Equal @(Get-FixtureEvents $fixture | Select-Object -Skip $count | Where-Object { $_ -cmatch $InstallEvent }).Count 0 'a conflicting theme caused a download or cache write'
    }

    Test-Case 'setup-host -WhatIf previews without installing' {
        $fixture = New-Fixture
        foreach ($name in $ToolText.Keys) { if ($name -ne 'git') { New-ToolShim $fixture.Packages $name } }
        $before = Get-Snapshot (Get-FixtureRoots $fixture)
        Assert-Exit (Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'all'; WhatIf = $true }) 3 'what-if'
        Assert-Equal @(Get-InstallEvents $fixture).Count 0 'what-if installed'
        Assert-Equal (Get-Snapshot (Get-FixtureRoots $fixture)) $before 'what-if wrote files'
    }

    Test-Case 'setup-host -WhatIf on a configured home still exits 3 while a step is todo' {
        if (Test-RealChezmoiMissing) { return }
        # No blocking HUMAN step is pending here, so only the unapplied
        # W1-winget (jq missing) keeps the run from exiting 0.
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture -Except @('jq')
        Set-FixtureConfigured $fixture
        New-ToolShim $fixture.Packages 'jq'
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; WhatIf = $true }
        Assert-Exit $run 3 'what-if on a configured home'
        Assert-Equal @(Get-InstallEvents $fixture).Count 0 'what-if installed'
        Assert-True (@($run.Lines -cmatch '^\[dotfiles\] \[warn\] Steps not applied: (\S+ )*W1-winget( |;)').Count -eq 1) "no not-applied summary: $($run.Stdout)"
        Assert-True (-not ($run.Lines -contains '[dotfiles] [ok] setup-host: nothing blocking remains for win')) "what-if claimed completion: $($run.Stdout)"
    }

    Test-Case 'setup-host W1-winget imports only the packages whose tools the doctor does not report ok' {
        if (Test-RealChezmoiMissing) { return }
        # jq is missing and fzf is below its floor; claude and codex come from
        # other installers, so winget must not add a second copy.
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture -Except @('jq')
        New-ToolShim $fixture.Bin 'fzf' '0.44.1 (d4c1a6d)'
        New-ToolShim $fixture.Packages 'jq'
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true }
        Assert-Exit $run 3 'apply with jq missing and fzf outdated'
        Assert-Equal ((Get-ImportedPackages $fixture) -join "`n") 'junegunn.fzf jqlang.jq' 'imported packages'
        $imports = @(Get-FixtureEvents $fixture | Where-Object { $_ -cmatch '^winget import ' })
        Assert-Equal $imports.Count 1 'winget import runs'
        Assert-True ($imports[0] -cmatch $ScratchImport -and $imports[0].Contains($fixture.Temp)) "scratch manifest outside TEMP: $($imports[0])"
        $left = @($run.Lines | Where-Object { $_.StartsWith('[dotfiles] [info] W1-winget: leaving out packages whose tools the doctor already finds: ') })
        Assert-Equal $left.Count 1 "left-out line: $($run.Stdout)"
        foreach ($name in @('Microsoft.PowerShell (pwsh)', 'Git.Git (git)', 'Python.Python.3.12 (python3)',
                'Anthropic.ClaudeCode (claude)', 'OpenAI.Codex (codex)', 'wez.wezterm (wezterm)')) {
            Assert-True $left[0].Contains($name) "left-out line lacks ${name}: $($left[0])"
        }
        Assert-True (-not ($left[0].Contains('junegunn.fzf') -or $left[0].Contains('jqlang.jq'))) "left out a needed package: $($left[0])"
        Assert-Equal @(Get-ChildItem -LiteralPath $fixture.Temp -Filter 'dotfiles-bootstrap-*').Count 0 'scratch left behind'
    }

    Test-Case 'setup-host skips the font without oh-my-posh and stops at a failed step' {
        if ($machineTools) { Skip-Assertion 'oh-my-posh or the Nerd Font is installed on this machine; font skip not checked.'; return }
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture -Except @('oh-my-posh')
        Remove-Item -LiteralPath (Join-Path $fixture.LocalAppData $FontFile) -Force
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true; Tier = 'desktop' }
        Assert-Exit $run 3 'desktop apply without oh-my-posh'
        Assert-True (@(Get-InstallEvents $fixture) -contains (Get-ImportEvent $fixture -Scratch)) 'winget import did not run'
        Assert-Equal ((Get-ImportedPackages $fixture) -join "`n") 'JanDeDobbeleer.OhMyPosh' 'imported more than the missing package'
        Assert-True (-not @(Get-FixtureEvents $fixture | Where-Object { $_ -like 'oh-my-posh*' }).Count) 'font installed without oh-my-posh'
        Assert-True ($run.Lines -contains '[dotfiles] [info] W1-font: skip: oh-my-posh is not on PATH, so the font is not installed') "font skip line: $($run.Stdout)"

        # W1-chezmoi, the step after W1-bat-theme, is todo here: it would
        # download its archive if it ran after the failure.
        $fixture = New-Fixture
        Set-FixtureHealthy $fixture -Except @('chezmoi')
        Remove-Item -LiteralPath (Join-Path $fixture.AppData $ThemeFile) -Force
        [IO.File]::WriteAllText($fixture.Download, 'tampered theme')
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true }
        Assert-Exit $run 1 'digest mismatch'
        Assert-True ($run.Stdout.Contains('sha256 mismatch')) "mismatch message: $($run.Stdout)"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.AppData $ThemeFile))) 'tampered theme installed'
        $url = @([IO.File]::ReadAllLines((Join-Path $fixture.Repo 'config/bootstrap/installers.tsv')) |
                Where-Object { $_.StartsWith("bat-theme`t") })[0].Split("`t")[2]
        Assert-Equal (@(Get-FixtureEvents $fixture | Where-Object { $_ -like 'Invoke-WebRequest *' }) -join '|') "Invoke-WebRequest $url" 'a later step ran after a failure'
        Assert-Equal (Get-HumanBlocks $run.Lines).Count 0 'HUMAN blocks after a failure'
        Assert-Equal @(Get-ChildItem -LiteralPath $fixture.Temp -Filter 'dotfiles-bootstrap-*').Count 0 'scratch left behind'

        $fixture = New-Fixture
        $run = Invoke-Fixture $fixture scripts/commands/setup.ps1 @{ Yes = $true } @{ FAKE_WINGET_EXIT = [string][int]0x8A150046 }
        Assert-Exit $run 1 'winget failure'
        Assert-True ($run.Stdout.Contains('winget exited 0x8A150046 (source agreements were not accepted)')) "winget message: $($run.Stdout)"
        Assert-Equal (@(Get-InstallEvents $fixture) -join '; ') (@(Get-InstallEvents $fixture | Select-Object -First 1) -join '; ') 'steps ran after the winget failure'
    }

    Write-Output "bootstrap-ps=PASS ($script:Passed cases)"
}
finally {
    if ([IO.Path]::GetFileName($testRoot) -notlike 'dotfiles-bootstrap-ps-*') { throw 'Unexpected cleanup target.' }
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}
