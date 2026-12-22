#Requires -Version 7.0
# scripts/commands/payloads-sync.ps1 against fake installers served from file:// URIs:
# the real config/payloads.tsv with its raw.githubusercontent.com prefix
# pointed at a temporary directory. PowerShell's $HOME is the account's
# profile on Windows whatever HOME says, so the fixture copy of the config
# also reads PyMOL and mplplots files from DOTFILES_TEST_PAYLOAD_HOME, where the
# fakes write; every other path is under LOCALAPPDATA, which the cases set.
# Nothing here writes outside the temporary directory or reaches a network.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
. (Join-Path $PSScriptRoot 'lib/environment.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot
$pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-payload-ps-' + [Guid]::NewGuid().ToString('N'))
$names = @('LOCALAPPDATA', 'DOTFILES_TEST_PAYLOAD_HOME', 'PAYLOAD_EVENTS', 'FAKE_PYMOL_STATUS', 'FAKE_SKILLS_STATUS',
    'FAKE_MPLPLOTS_STATUS', 'DOTFILES_PAYLOAD_ITEMS', 'DOTFILES_PAYLOAD_TIMEOUT', 'PYTHON_MANAGER_AUTOMATIC_INSTALL',
    'TEMP', 'TMP', 'TMPDIR', 'HOME', 'PATH')
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
$script:Passed = 0
$script:Case = 0

# Set a process variable, or remove it for $null: PowerShell passes $null to
# a .NET string parameter as '', so SetEnvironmentVariable would leave an
# empty variable, which the hook reads as a selection of no items.
function Set-TestVariable([string]$Name, $Value) {
    if ($null -eq $Value) { Remove-Item -LiteralPath "Env:$Name" -ErrorAction Ignore }
    else { [Environment]::SetEnvironmentVariable($Name, [string]$Value) }
}
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Write-Fixture([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text)
}
function Test-Case([string]$Name, [scriptblock]$Action) {
    & $Action
    $script:Passed++
    Write-Output "PASS: $Name"
}

try {
    [void][IO.Directory]::CreateDirectory($testRoot)
    $remote = Join-Path $testRoot 'remote'
    $fixture = Join-Path $testRoot 'repo'
    # file:///C:/... or file:///tmp/..., with a trailing slash. Built by hand:
    # a [Uri] cast reads a Unix path as a relative URI.
    $slashed = $remote.Replace('\', '/')
    $base = 'file://' + $(if ($slashed.StartsWith('/')) { '' } else { '/' }) + $slashed + '/'
    $config = [IO.File]::ReadAllText((Join-Path $repoRoot 'config/payloads.tsv'))
    Assert-True ($config.Contains('https://raw.githubusercontent.com/FridrichMethod/PyMOLScripts/main/install.ps1')) 'config/payloads.tsv no longer downloads PyMOLScripts from raw.githubusercontent.com/FridrichMethod'
    Assert-True ($config.Contains('https://raw.githubusercontent.com/FridrichMethod/mplplots/main/install_skill.py')) 'mplplots must download its skill installer from main'
    Assert-True (-not ($config -match "(?m)^(kit|shk)`twindows-")) 'A Unix-only payload has a Windows installer or probe.'
    $config = $config.Replace('https://raw.githubusercontent.com/FridrichMethod/', $base).Replace('Join-Path $HOME ', 'Join-Path $env:DOTFILES_TEST_PAYLOAD_HOME ')
    Assert-True (-not ($config -match 'https?://')) 'config/payloads.tsv names a URL outside raw.githubusercontent.com/FridrichMethod'
    Write-Fixture (Join-Path $fixture 'config/payloads.tsv') $config
    Write-Fixture (Join-Path $fixture 'scripts/commands/payloads-sync.ps1') ([IO.File]::ReadAllText((Join-Path $repoRoot 'scripts/commands/payloads-sync.ps1')))
    Write-Fixture (Join-Path $fixture 'lib/terminal.ps1') ([IO.File]::ReadAllText((Join-Path $repoRoot 'lib/terminal.ps1')))
    # The guard, .git and .chezmoiroot make the fixture a source a chezmoi
    # config can name.
    Write-Fixture (Join-Path $fixture 'lib/chezmoi-guard.ps1') ([IO.File]::ReadAllText((Join-Path $repoRoot 'lib/chezmoi-guard.ps1')))
    Write-Fixture (Join-Path $fixture '.chezmoiroot') "home`n"
    [void][IO.Directory]::CreateDirectory((Join-Path $fixture '.git'))
    $hook = Join-Path $fixture 'scripts/commands/payloads-sync.ps1'
    # PyMOLScripts' and awesome-skills' installers read a configs/ or scripts/
    # directory beside themselves as a checkout's, so their fakes record the
    # directory they run from, who may enter it (its mode; on Windows its
    # access list) and its entries. Every fake also records the
    # working directory it runs in, as PowerShell and the process see it, and
    # where /proc shows it (Linux) its parent's, the hook's
    # (EVENTS.NAME-cwd). The skills fake also leaves the installed update
    # script of the fixture's windows-update row.
    Write-Fixture (Join-Path $remote 'PyMOLScripts/main/install.ps1') @'
Add-Content -LiteralPath $env:PAYLOAD_EVENTS -Value "pymol-install [$($args -join '] [')]"
$here = Split-Path -Parent $PSCommandPath
$mode = if (-not $IsWindows) { "$(& ls -ld $here)".Substring(0, 10) }
else {
    $acl = [IO.FileSystemAclExtensions]::GetAccessControl([IO.DirectoryInfo]::new($here), 'Access')
    "protected=$($acl.AreAccessRulesProtected) " + (@($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
        ForEach-Object { "$($_.IdentityReference.Value):$($_.FileSystemRights):$($_.AccessControlType):inherited=$($_.IsInherited)" }) -join ' ')
}
[IO.File]::WriteAllLines("$env:PAYLOAD_EVENTS.pymol-dir", [string[]]@($here, $mode, ((Get-ChildItem -LiteralPath $here -Force -Name) -join ' ')))
$parent = if (Test-Path -LiteralPath /proc/self/cwd) { [IO.FileInfo]::new("/proc/$((Get-Process -Id $PID).Parent.Id)/cwd").LinkTarget } else { '-' }
[IO.File]::WriteAllLines("$env:PAYLOAD_EVENTS.pymol-cwd", [string[]]@((Get-Location).ProviderPath, [Environment]::CurrentDirectory, $parent))
if ($env:FAKE_PYMOL_STATUS -and $env:FAKE_PYMOL_STATUS -ne '0') { exit ([int]$env:FAKE_PYMOL_STATUS) }
foreach ($name in '.pymolrc', '.pymolrc.py', '.agents/skills/pymol-figures/SKILL.md',
    '.agents/skills/pymol-figures/agents/openai.yaml', '.claude/skills/pymol-figures/SKILL.md') {
    $file = Join-Path $env:DOTFILES_TEST_PAYLOAD_HOME $name
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
    [IO.File]::WriteAllText($file, '')
}
'@
    Write-Fixture (Join-Path $remote 'awesome-skills/main/install.ps1') @'
Add-Content -LiteralPath $env:PAYLOAD_EVENTS -Value "skills-install [$($args -join '] [')]"
$here = Split-Path -Parent $PSCommandPath
$mode = if (-not $IsWindows) { "$(& ls -ld $here)".Substring(0, 10) }
else {
    $acl = [IO.FileSystemAclExtensions]::GetAccessControl([IO.DirectoryInfo]::new($here), 'Access')
    "protected=$($acl.AreAccessRulesProtected) " + (@($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
        ForEach-Object { "$($_.IdentityReference.Value):$($_.FileSystemRights):$($_.AccessControlType):inherited=$($_.IsInherited)" }) -join ' ')
}
[IO.File]::WriteAllLines("$env:PAYLOAD_EVENTS.skills-dir", [string[]]@($here, $mode, ((Get-ChildItem -LiteralPath $here -Force -Name) -join ' ')))
$parent = if (Test-Path -LiteralPath /proc/self/cwd) { [IO.FileInfo]::new("/proc/$((Get-Process -Id $PID).Parent.Id)/cwd").LinkTarget } else { '-' }
[IO.File]::WriteAllLines("$env:PAYLOAD_EVENTS.skills-cwd", [string[]]@((Get-Location).ProviderPath, [Environment]::CurrentDirectory, $parent))
if ($env:FAKE_SKILLS_STATUS -and $env:FAKE_SKILLS_STATUS -ne '0') { exit ([int]$env:FAKE_SKILLS_STATUS) }
$root = Join-Path $env:LOCALAPPDATA 'awesome-skills'
[void][IO.Directory]::CreateDirectory((Join-Path $root 'library'))
[IO.File]::WriteAllText((Join-Path $root 'update.ps1'), @"
param([switch]`$Update)
Add-Content -LiteralPath `$env:PAYLOAD_EVENTS -Value "skills-update [-Update `$Update]"
`$parent = if (Test-Path -LiteralPath /proc/self/cwd) { [IO.FileInfo]::new("/proc/`$((Get-Process -Id `$PID).Parent.Id)/cwd").LinkTarget } else { '-' }
[IO.File]::WriteAllLines("`$env:PAYLOAD_EVENTS.skills-update-cwd", [string[]]@((Get-Location).ProviderPath, [Environment]::CurrentDirectory, `$parent))
Write-Output 'skills-update: fake output'
if (`$env:FAKE_SKILLS_STATUS -and `$env:FAKE_SKILLS_STATUS -ne '0') { exit ([int]`$env:FAKE_SKILLS_STATUS) }
"@)
'@
    Write-Fixture (Join-Path $remote 'mplplots/main/install_skill.py') @'
import os
import sys
from pathlib import Path

assert sys.flags.isolated and sys.dont_write_bytecode and sys.version_info >= (3, 11)
script = Path(__file__)
assert script.name == "install_skill.py" and list(script.parent.iterdir()) == [script]
events = Path(os.environ["PAYLOAD_EVENTS"])
with events.open("a", encoding="utf-8") as log:
    print(f"mplplots-install [{' '.join(sys.argv[1:])}]", file=log)
Path(f"{events}.mplplots-cwd").write_text(str(Path.cwd()), encoding="utf-8")
automatic = os.environ.get("PYTHON_MANAGER_AUTOMATIC_INSTALL", "unset")
Path(f"{events}.mplplots-automatic").write_text(automatic, encoding="utf-8")
if os.environ.get("FAKE_MPLPLOTS_STATUS"):
    sys.exit(int(os.environ["FAKE_MPLPLOTS_STATUS"]))
for client in (".agents", ".claude"):
    target = Path(os.environ["DOTFILES_TEST_PAYLOAD_HOME"]) / client / "skills/mplplots"
    (target / "references").mkdir(parents=True, exist_ok=True)
    for name in ("SKILL.md", "references/style-guide.md", ".mplplots.json"):
        (target / name).write_text("fixture", encoding="utf-8")
'@
    # The working directory a child started in $PSHOME sees, in the spelling
    # PowerShell and the process report (a symlink resolved, say).
    Push-Location -LiteralPath $PSHOME
    try { $pshomeCwd = @(& $pwsh -NoProfile -NonInteractive -Command '(Get-Location).ProviderPath; [Environment]::CurrentDirectory') }
    finally { Pop-Location }
    Assert-True ($pshomeCwd.Count -eq 2) "cannot read the working directory of a pwsh started in $($PSHOME): $pshomeCwd"
    # Assert that the fake NAME, a download or an installed script, ran in
    # $PSHOME.
    function Assert-RanInPSHome($Case, [string]$Name) {
        $cwd = @([IO.File]::ReadAllLines("$($Case.Events).$Name-cwd"))
        Assert-True ($cwd[0] -eq $pshomeCwd[0] -and $cwd[1] -eq $pshomeCwd[1]) "$Name ran in $($cwd[0]) ($($cwd[1])), not in $PSHOME"
        return $cwd
    }
    # A fresh case: its own LOCALAPPDATA, test home and event log.
    function New-Case {
        $script:Case++
        $root = Join-Path $testRoot "case $script:Case"
        $case = [pscustomobject]@{ Root = $root; Data = Join-Path $root 'localappdata'; Home = Join-Path $root 'home'
            Events = Join-Path $root 'events.log' }
        foreach ($directory in @($case.Data, $case.Home, (Join-Path $root 'tmp'))) { [void][IO.Directory]::CreateDirectory($directory) }
        [IO.File]::WriteAllText($case.Events, '')
        return $case
    }
    # Run the hook in a child pwsh with the case's environment; Environment
    # adds or ($null) removes variables. Off Windows HOME is the case's home
    # too (PowerShell's $HOME follows it there, not on Windows).
    function Invoke-Hook($Case, [string[]]$Arguments, [hashtable]$Environment = @{}, [string]$Hook = $hook) {
        $values = @{ LOCALAPPDATA = $Case.Data; DOTFILES_TEST_PAYLOAD_HOME = $Case.Home; PAYLOAD_EVENTS = $Case.Events
            TEMP = Join-Path $Case.Root 'tmp'; TMP = Join-Path $Case.Root 'tmp'; TMPDIR = Join-Path $Case.Root 'tmp'
            FAKE_PYMOL_STATUS = $null; FAKE_SKILLS_STATUS = $null; FAKE_MPLPLOTS_STATUS = $null; PATH = $saved.PATH
            DOTFILES_PAYLOAD_ITEMS = $null; DOTFILES_PAYLOAD_TIMEOUT = $null; PYTHON_MANAGER_AUTOMATIC_INSTALL = $null }
        if (-not $IsWindows) { $values['HOME'] = $Case.Home }
        foreach ($key in $Environment.Keys) { $values[$key] = $Environment[$key] }
        foreach ($key in $values.Keys) { Set-TestVariable $key $values[$key] }
        # A merged stderr record must not end the suite under the file's Stop
        # (PowerShell 7.0 and 7.1 apply it to native stderr).
        $ErrorActionPreference = 'Continue'
        $output = & $pwsh -NoProfile -NonInteractive -File $Hook @Arguments 2>&1 | ForEach-Object { "$_" }
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
    }
    function Get-Events($Case) { @([IO.File]::ReadAllLines($Case.Events)) -join "`n" }
    function Clear-Events($Case) { [IO.File]::WriteAllText($Case.Events, '') }
    # No run keeps payload state of its own.
    function Assert-NoState($Case, [string]$What) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $Case.Data 'dotfiles'))) "$What kept payload state"
    }
    # The default items are those with a windows-install row, in config order.
    $skillsEvent = 'skills-install [--non-interactive] [--profile] [workstation]'
    # The fake logs each argument in its own brackets: -Client and its value
    # reach install.ps1 as two, not bound or dropped on the way.
    $pymolEvent = 'pymol-install [-Client] [all]'
    $installAll = "$pymolEvent`n$skillsEvent`nmplplots-install [--client all]"

    Test-Case '-Now installs in config order and reapplies Workstation on update' {
        $case = New-Case
        $run = Invoke-Hook $case @('-Now')
        Assert-True ($run.Code -eq 0) $run.Text
        Assert-True ((Get-Events $case) -ceq $installAll) "events: $(Get-Events $case); output: $($run.Text)"
        Assert-True ($run.Text.Contains('[dotfiles] [step] pymol: installing')) $run.Text
        Assert-True ($run.Text.Contains('[dotfiles] [step] mplplots: installing')) $run.Text
        Assert-True ([IO.File]::ReadAllText("$($case.Events).mplplots-cwd") -eq $pshomeCwd[1]) 'Python ran outside PSHOME'
        Assert-True (-not $run.Text.Contains('kit')) "the default items named the kit: $($run.Text)"
        Clear-Events $case
        $run = Invoke-Hook $case @('-Now', 'skills', 'pymol')
        Assert-True ($run.Code -eq 0 -and (Get-Events $case) -ceq "$skillsEvent`n$pymolEvent") "update: $(Get-Events $case); output: $($run.Text)"
        Assert-True ($run.Text.Contains('[dotfiles] [ok] skills: update done')) $run.Text
        Assert-True (-not @(Get-ChildItem -LiteralPath (Join-Path $case.Root 'tmp') -Filter 'dotfiles-payload-*').Count) 'a download was left behind'
        Assert-NoState $case 'a -Now run'
    }
    Test-Case 'pymol installs again when any of its rc or skill files is missing' {
        $case = New-Case
        $run = Invoke-Hook $case @('-Now', 'pymol')
        Assert-True ($run.Code -eq 0 -and $run.Text.Contains('pymol: install done')) $run.Text
        $run = Invoke-Hook $case @('-Now', 'pymol')
        Assert-True ($run.Code -eq 0 -and $run.Text.Contains('pymol: update done')) $run.Text
        foreach ($name in '.pymolrc.py', '.agents/skills/pymol-figures/SKILL.md',
            '.agents/skills/pymol-figures/agents/openai.yaml', '.claude/skills/pymol-figures/SKILL.md') {
            [IO.File]::Delete((Join-Path $case.Home $name))
            $run = Invoke-Hook $case @('-Now', 'pymol')
            Assert-True ($run.Code -eq 0 -and $run.Text.Contains('pymol: install done')) "without $($name): $($run.Text)"
        }
    }
    Test-Case 'mplplots updates both skill copies and propagates Python installer exits' {
        $case = New-Case
        $run = Invoke-Hook $case @('-Now', 'mplplots')
        Assert-True ($run.Code -eq 0 -and (Get-Events $case) -ceq 'mplplots-install [--client all]') $run.Text
        $run = Invoke-Hook $case @('-Now', 'mplplots')
        Assert-True ($run.Code -eq 0 -and $run.Text.Contains('mplplots: update done')) $run.Text
        [IO.File]::Delete((Join-Path $case.Home '.agents/skills/mplplots/references/style-guide.md'))
        $run = Invoke-Hook $case @('-Now', 'mplplots')
        Assert-True ($run.Code -eq 0 -and $run.Text.Contains('mplplots: install done')) $run.Text
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ FAKE_MPLPLOTS_STATUS = '3' }
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains('mplplots: stopped for a person (exit 3)')) $run.Text
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ FAKE_MPLPLOTS_STATUS = '75' }
        Assert-True ($run.Code -eq 0 -and $run.Text.Contains('mplplots: another run holds its lock')) $run.Text
        Assert-True (-not @(Get-ChildItem -LiteralPath (Join-Path $case.Root 'tmp') -Filter 'dotfiles-payload-*').Count) 'Python installer left staging behind'
    }
    # The Python search cases put only fake commands on PATH. Each is an sh
    # script or, on Windows, a .cmd, which the backend finds through PATHEXT.
    # It logs its name and arguments in EVENTS.python and the install
    # manager's setting in EVENTS.automatic, then runs the real Python
    # ('python'), does so only after -3 ('launcher'), or prints noise and
    # fails as a Store alias or an old Python does ('stub'). The real
    # commands are resolved here, since a run leaves its PATH in this process.
    $realPython = "$(& $(if ($IsWindows) { 'python' } else { 'python3' }) -I -B -c 'import sys; print(sys.executable)')"
    if (-not $IsWindows) {
        $mkdir = (Get-Command mkdir -CommandType Application -TotalCount 1).Source
        $chmod = (Get-Command chmod -CommandType Application -TotalCount 1).Source
    }
    function Add-FakeCommand([string]$Directory, [string]$Name, [string]$Kind) {
        # Explicit newlines: cmd.exe wants CRLF and sh LF, whatever this file has.
        if ($IsWindows) {
            $lines = @('@echo off', ">>`"%PAYLOAD_EVENTS%.python`" echo $Name %*",
                '>>"%PAYLOAD_EVENTS%.automatic" echo [%PYTHON_MANAGER_AUTOMATIC_INSTALL%]') + $(switch ($Kind) {
                    'python' { "`"$realPython`" %*", 'exit /b %ERRORLEVEL%' }
                    'launcher' { 'if not "%~1"=="-3" exit /b 2', "`"$realPython`" %2 %3 %4 %5 %6", 'exit /b %ERRORLEVEL%' }
                    'stub' { 'echo fake noise', 'echo fake noise>&2', 'exit /b 9009' }
                })
            Write-Fixture (Join-Path $Directory "$Name.cmd") (($lines -join "`r`n") + "`r`n")
        }
        else {
            $lines = @('#!/bin/sh', "printf '%s\n' `"$Name `$*`" >>`"`$PAYLOAD_EVENTS.python`"",
                'printf "[%s]\n" "$PYTHON_MANAGER_AUTOMATIC_INSTALL" >>"$PAYLOAD_EVENTS.automatic"') + $(switch ($Kind) {
                    'python' { "exec '$realPython' `"`$@`"" }
                    'launcher' { '[ "$1" = -3 ] || exit 2', 'shift', "exec '$realPython' `"`$@`"" }
                    'stub' { 'echo fake noise', 'echo fake noise >&2', 'exit 49' }
                })
            Write-Fixture (Join-Path $Directory $Name) (($lines -join "`n") + "`n")
            & $chmod 700 (Join-Path $Directory $Name)
        }
    }
    function New-PythonCase {
        $case = New-Case
        $case | Add-Member -NotePropertyName Bin -NotePropertyValue (Join-Path $case.Root 'bin')
        [void][IO.Directory]::CreateDirectory($case.Bin)
        # The off-Windows download helper uses mkdir to protect its staging directory.
        if (-not $IsWindows) { Copy-Item -LiteralPath $mkdir -Destination $case.Bin }
        return $case
    }
    # One line per call, without the spacing cmd.exe leaves around %*.
    function Get-PythonCalls($Case) {
        @([IO.File]::ReadAllLines("$($Case.Events).python") | ForEach-Object { ($_ -replace '\s+', ' ').Trim() })
    }
    # Python's install manager installs a missing runtime when launched unless
    # this setting is off: each of the Probes calls saw it off, and the
    # installer saw the caller's value again.
    function Assert-AutomaticInstall($Case, [int]$Probes, [string]$Original) {
        $seen = @([IO.File]::ReadAllLines("$($Case.Events).automatic") | Select-Object -First $Probes)
        Assert-True (($seen -join '') -ceq ('[false]' * $Probes)) "the probes saw $($seen -join '')"
        $after = [IO.File]::ReadAllText("$($Case.Events).mplplots-automatic")
        Assert-True ($after -ceq $Original) "the installer saw '$after', not '$Original'"
    }
    function Assert-MplplotsInstalled($Case, $Run) {
        Assert-True ($Run.Code -eq 0 -and (Get-Events $Case) -ceq 'mplplots-install [--client all]') "exit $($Run.Code): $($Run.Text)"
        Assert-True (-not $Run.Text.Contains('fake noise')) "a skipped candidate was not quiet: $($Run.Text)"
        foreach ($client in '.agents', '.claude') {
            Assert-True (Test-Path -LiteralPath (Join-Path $Case.Home "$client/skills/mplplots/SKILL.md") -PathType Leaf) "no mplplots skill in $client"
        }
    }
    Test-Case 'an unavailable Python is named and no Python installer runs' {
        $case = New-PythonCase
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ PATH = $case.Bin }
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains('Python 3.11 or newer') -and (Get-Events $case) -ceq '') $run.Text
        # The same with only failing candidates, the launcher included.
        foreach ($name in 'python', 'python3', 'py') { Add-FakeCommand $case.Bin $name 'stub' }
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ PATH = $case.Bin }
        $errors = @($run.Text -split "`r?`n" | Where-Object { $_.Contains('Python 3.11 or newer') })
        Assert-True ($run.Code -eq 1 -and $errors.Count -eq 1 -and $errors[0].Contains('py launcher') -and (Get-Events $case) -ceq '') $run.Text
        Assert-True (-not $run.Text.Contains('fake noise')) "a failing candidate was not quiet: $($run.Text)"
        $calls = Get-PythonCalls $case
        Assert-True ($calls.Count -eq 3 -and $calls[2].StartsWith('py -3 -I -B -c ')) "calls: $($calls -join '; ')"
    }
    Test-Case 'the py launcher alone runs the Python installer as py -3' {
        $case = New-PythonCase
        Add-FakeCommand $case.Bin 'py' 'launcher'
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ PATH = $case.Bin }
        Assert-MplplotsInstalled $case $run
        Assert-True ([IO.File]::ReadAllText("$($case.Events).mplplots-cwd") -eq $pshomeCwd[1]) 'Python ran outside PSHOME'
        $calls = Get-PythonCalls $case
        Assert-True ($calls.Count -eq 2 -and $calls[0].StartsWith('py -3 -I -B -c ') -and
            $calls[1] -cmatch '^py -3 -I -B .*install_skill\.py"? --client all$') "calls: $($calls -join '; ')"
        Assert-AutomaticInstall $case 1 'unset'
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ PATH = $case.Bin; FAKE_MPLPLOTS_STATUS = '3' }
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains('mplplots: stopped for a person (exit 3)')) $run.Text
    }
    Test-Case 'a Python candidate that fails is skipped for a later one, and PATH comes before the py launcher' {
        $case = New-PythonCase
        $first = Join-Path $case.Root 'first'
        Add-FakeCommand $first 'python' 'stub'
        # Off Windows python3 comes first, and here it cannot even start. On
        # Windows PowerShell retries such a file through the desktop shell,
        # which may open a dialog, so there python3 is another stub.
        Add-FakeCommand $first 'python3' 'stub'
        if (-not $IsWindows) { [IO.File]::WriteAllText((Join-Path $first 'python3'), 'not a program') }
        Add-FakeCommand $case.Bin 'python' 'python'
        Add-FakeCommand $case.Bin 'py' 'launcher'
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ PATH = $first + [IO.Path]::PathSeparator + $case.Bin
            PYTHON_MANAGER_AUTOMATIC_INSTALL = 'true' }
        Assert-MplplotsInstalled $case $run
        Assert-AutomaticInstall $case 2 'true'
        $calls = Get-PythonCalls $case
        Assert-True ($calls.Count -eq 3 -and -not @($calls | Where-Object { -not $_.StartsWith('python -I -B ') }).Count) "calls: $($calls -join '; ')"
    }
    Test-Case 'a working Python in the Microsoft Store alias directory is accepted' {
        $case = New-PythonCase
        $aliases = Join-Path $case.Root 'Microsoft/WindowsApps'
        Add-FakeCommand $aliases 'python' 'python'
        $run = Invoke-Hook $case @('-Now', 'mplplots') @{ PATH = $aliases + [IO.Path]::PathSeparator + $case.Bin }
        Assert-MplplotsInstalled $case $run
    }
    Test-Case 'the Unix tools are not available on native Windows' {
        $case = New-Case
        $run = Invoke-Hook $case @('-Now', 'kit', 'shk')
        Assert-True ($run.Code -eq 0 -and $run.Text.Contains('[dotfiles] [info] kit: not available on native Windows')) "exit $($run.Code): $($run.Text)"
        Assert-True ($run.Text.Contains('[dotfiles] [info] shk: not available on native Windows')) $run.Text
        Assert-True ((Get-Events $case) -ceq '') "events: $(Get-Events $case)"
        $run = Invoke-Hook $case @('-Now', 'kit', 'pymol')
        Assert-True ($run.Code -eq 0 -and (Get-Events $case) -ceq $pymolEvent) "events: $(Get-Events $case); output: $($run.Text)"
    }
    # Where sync-payloads refuses (here: a home without a chezmoi config), the
    # retry line uses this checkout's public frontend.
    function Test-Rerun([string]$Text, [string]$Before, [string]$After) {
        $at = $Text.IndexOf($Before + "& '")
        $end = $Text.IndexOf("dotfiles.ps1' payloads sync " + $After, [Math]::Max($at, 0))
        return $at -ge 0 -and $end -gt $at -and -not $Text.Substring($at, $end - $at).Contains("`n")
    }
    Test-Case '-Now fails for a failed or unknown item and says how to retry; exit 75 is no failure; nothing is recorded' {
        $case = New-Case
        $run = Invoke-Hook $case @('-Now', 'pymol', 'skills') @{ FAKE_SKILLS_STATUS = '4' }
        Assert-True ($run.Code -eq 1) "exit $($run.Code): $($run.Text)"
        Assert-True (Test-Rerun $run.Text 'skills: install failed (exit 4); retry with: ' 'skills') $run.Text
        $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '75' }
        Assert-True ($run.Code -eq 0 -and (Test-Rerun $run.Text 'pymol: another run holds its lock; run ' 'pymol again once it has finished')) "exit 75: $($run.Text)"
        $run = Invoke-Hook $case @('-Now', 'nope')
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains("unknown item 'nope'")) $run.Text
        Assert-NoState $case 'a failed run'
    }
    Test-Case 'an exit with the item''s person-status row waits for a person; another exit is an ordinary failure' {
        $case = New-Case
        $run = Invoke-Hook $case @('-Now', 'skills') @{ FAKE_SKILLS_STATUS = '3' }
        Assert-True ($run.Code -eq 1 -and (Test-Rerun $run.Text 'skills: stopped for a person (exit 3): do what its message says, then run ' 'skills')) $run.Text
        $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '4' }
        Assert-True ($run.Code -eq 1 -and (Test-Rerun $run.Text 'pymol: install failed (exit 4); retry with: ' 'pymol')) $run.Text
        # PyMOLScripts' 3: a locally edited file it leaves alone.
        $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '3' }
        Assert-True ($run.Code -eq 1 -and (Test-Rerun $run.Text 'pymol: stopped for a person (exit 3): do what its message says, then run ' 'pymol')) $run.Text
    }
    Test-Case 'a home whose chezmoi config names this checkout retries with sync-payloads' {
        # Off Windows only: there PowerShell's $HOME is the account's profile.
        if (-not $IsWindows) {
            $case = New-Case
            . (Join-Path $repoRoot 'lib/chezmoi-guard.ps1')
            Write-Fixture (Join-Path $case.Home '.config/chezmoi/chezmoi.toml') (
                "destDir = `"$(Resolve-DotfilesDirectory $case.Home)`"`nsourceDir = `"$(Resolve-DotfilesDirectory $fixture)`"`n")
            $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '4' }
            Assert-True ($run.Code -eq 1 -and (Test-Rerun $run.Text 'pymol: install failed (exit 4); retry with: ' 'pymol')) $run.Text
            Write-Fixture (Join-Path $case.Home '.local/bin/dotfiles.ps1') ([IO.File]::ReadAllText((Join-Path $repoRoot 'home/dot_local/bin/dotfiles.ps1')))
            $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '4' }
            Assert-True ($run.Code -eq 1 -and $run.Text.Contains('pymol: install failed (exit 4); retry with: sync-payloads pymol')) $run.Text
            $foreign = Join-Path $case.Root 'foreign checkout'
            Write-Fixture (Join-Path $foreign '.chezmoiroot') "home`n"
            [void][IO.Directory]::CreateDirectory((Join-Path $foreign '.git'))
            Write-Fixture (Join-Path $case.Home '.config/chezmoi/chezmoi.toml') (
                "destDir = `"$(Resolve-DotfilesDirectory $case.Home)`"`nsourceDir = `"$(Resolve-DotfilesDirectory $foreign)`"`n")
            $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '4' }
            Assert-True ($run.Code -eq 1 -and (Test-Rerun $run.Text 'pymol: install failed (exit 4); retry with: ' 'pymol')) $run.Text
        }
    }
    Test-Case 'the public retry line parses as one command for a checkout path with a typographic quote' {
        # PowerShell also ends a single-quoted string at U+2018 to U+201B, so
        # the line escapes those too. The child writes its log to a UTF-8
        # file, which no console code page can mangle.
        $quoted = Join-Path $testRoot "O$([char]0x2019)Neil"
        foreach ($file in 'config/payloads.tsv', 'scripts/commands/payloads-sync.ps1', 'lib/terminal.ps1', 'lib/chezmoi-guard.ps1') {
            Write-Fixture (Join-Path $quoted $file) ([IO.File]::ReadAllText((Join-Path $fixture $file)))
        }
        $quotedHook = Join-Path $quoted 'scripts/commands/payloads-sync.ps1'
        $capture = Join-Path $testRoot 'quoted.log'
        $wrapper = Join-Path $testRoot 'capture.ps1'
        Write-Fixture $wrapper @'
$lines = @(& $env:DOTFILES_TEST_QUOTED_HOOK -Now pymol *>&1 | ForEach-Object { "$_" })
[IO.File]::WriteAllLines($env:DOTFILES_TEST_CAPTURE, [string[]]$lines)
exit $LASTEXITCODE
'@
        $case = New-Case
        try {
            $run = Invoke-Hook $case @() @{ FAKE_PYMOL_STATUS = '4'; DOTFILES_TEST_QUOTED_HOOK = $quotedHook; DOTFILES_TEST_CAPTURE = $capture } $wrapper
        }
        finally { foreach ($name in 'DOTFILES_TEST_QUOTED_HOOK', 'DOTFILES_TEST_CAPTURE') { Set-TestVariable $name $null } }
        $text = [IO.File]::ReadAllText($capture)
        $marker = 'pymol: install failed (exit 4); retry with: '
        $line = @($text -split "`r?`n" | Where-Object { $_.Contains($marker) })
        Assert-True ($run.Code -eq 1 -and $line.Count -eq 1) "exit $($run.Code): $text"
        $rerun = $line[0].Substring($line[0].IndexOf($marker) + $marker.Length)
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($rerun, [ref]$null, [ref]$errors)
        $command = $ast.Find({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)
        $elements = @(if ($command) { $command.CommandElements })
        Assert-True ($errors.Count -eq 0 -and $command.InvocationOperator -eq 'Ampersand' -and $elements.Count -eq 4 -and
            $elements[0].Value -ceq (Join-Path $quoted 'dotfiles.ps1') -and $elements[1].Value -ceq 'payloads' -and
            $elements[2].Value -ceq 'sync' -and $elements[3].Value -ceq 'pymol') "retry line: $rerun"
        Write-Fixture (Join-Path $quoted 'dotfiles.ps1') @'
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'retry-replay.json'), (ConvertTo-Json -InputObject @($args)))
exit 0
'@
        & ([scriptblock]::Create($rerun))
        $replayed = @([IO.File]::ReadAllText((Join-Path $quoted 'retry-replay.json')) | ConvertFrom-Json)
        Assert-True (($replayed -join '|') -ceq 'payloads|sync|pymol') "Retry source or argv changed: $replayed"
    }
    Test-Case 'a download runs alone in a fresh private directory, removed afterwards' {
        # What another user planted in a shared temporary directory is never
        # beside the installer, and no other user can add anything there
        # while it downloads: mode 0700, and on Windows (where %TEMP% may be
        # a shared C:\Temp) an access list that grants only this account and
        # inherits nothing from the temporary directory.
        $private = if ($IsWindows) { "protected=True $([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):FullControl:Allow:inherited=False" } else { 'drwx------' }
        $case = New-Case
        $temporary = Join-Path $case.Root 'tmp'
        Write-Fixture (Join-Path $temporary 'configs/.pymolrc.py') 'planted'
        Write-Fixture (Join-Path $temporary 'scripts/install_skills.py') 'planted'
        $run = Invoke-Hook $case @('-Now', 'pymol', 'skills')
        Assert-True ($run.Code -eq 0) $run.Text
        foreach ($name in 'pymol', 'skills') {
            $record = @([IO.File]::ReadAllLines("$($case.Events).$name-dir"))
            # A fresh directory beside the planted ones, whatever spelling of
            # the temporary path (a Windows short name) the run saw.
            Assert-True ((Split-Path -Leaf $record[0]) -like 'dotfiles-payload-*' -and
                (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $record[0]) 'configs/.pymolrc.py'))) "$name ran from $($record[0])"
            Assert-True ($record[1] -ceq $private) "$name ran from a directory that is not private: $($record[1]), not $private"
            Assert-True ($record[2] -ceq 'install.ps1') "$name's directory held more than its script: $($record[2])"
            Assert-True (-not (Test-Path -LiteralPath $record[0])) "$name's staging directory was left behind"
        }
        $run = Invoke-Hook $case @('-Now', 'pymol') @{ FAKE_PYMOL_STATUS = '1' }
        $here = @([IO.File]::ReadAllLines("$($case.Events).pymol-dir"))[0]
        Assert-True ($run.Code -eq 1 -and -not (Test-Path -LiteralPath $here)) 'a failed installer left its staging directory behind'
        # A private directory that cannot be made (the temporary directory
        # lies below a file) runs nothing and fails.
        Clear-Events $case
        $blocked = Join-Path $case.Events 'tmp'
        $run = Invoke-Hook $case @('-Now', 'pymol') @{ TEMP = $blocked; TMP = $blocked; TMPDIR = $blocked }
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains('cannot run')) "exit $($run.Code): $($run.Text)"
        Assert-True ((Get-Events $case) -ceq '') "events: $(Get-Events $case)"
    }
    # Only the installed-script tests need an explicit update row. The real
    # config reuses the downloaded installer on every sync.
    $config = $config.TrimEnd() + "`n" +
        "skills`twindows-update`tInvoke-DotfilesPayloadScript (Join-Path `$env:LOCALAPPDATA 'awesome-skills/update.ps1') -Update`n"
    Write-Fixture (Join-Path $fixture 'config/payloads.tsv') $config
    Test-Case 'every installer, a download or an installed script, runs in $PSHOME, never in the caller''s working directory' {
        # The caller's directory may be an untrusted checkout (a VS Code
        # terminal starts in its workspace, holding a git.cmd here), and
        # awesome-skills' installer finds git with Python's shutil.which,
        # which on Windows searches the working directory first. A download's
        # own directory lies in the temporary directory, which may be shared
        # (git looks for a repository from its working directory upwards,
        # though on Windows it reaches C:\.git from $PSHOME too).
        $case = New-Case
        $caller = Join-Path $case.Root 'caller'
        Write-Fixture (Join-Path $caller 'git.cmd') '@echo planted'
        Push-Location -LiteralPath $caller
        try {
            $run = Invoke-Hook $case @('-Now', 'pymol', 'skills')
            Assert-True ($run.Code -eq 0) $run.Text
            foreach ($name in 'pymol', 'skills') { [void](Assert-RanInPSHome $case $name) }
            # skills is installed now, so its update row runs the installed script.
            $run = Invoke-Hook $case @('-Now', 'skills')
            Assert-True ($run.Code -eq 0 -and (Get-Events $case).EndsWith('skills-update [-Update True]')) "events: $(Get-Events $case); output: $($run.Text)"
            [void](Assert-RanInPSHome $case skills-update)
        }
        finally { Pop-Location }
    }
    Test-Case 'a download that fails runs nothing and fails' {
        $case = New-Case
        $source = Join-Path $remote 'PyMOLScripts/main/install.ps1'
        Move-Item -LiteralPath $source -Destination "$source.hidden"
        try { $run = Invoke-Hook $case @('-Now', 'pymol') }
        finally { Move-Item -LiteralPath "$source.hidden" -Destination $source }
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains('cannot run')) $run.Text
        Assert-True ((Get-Events $case) -ceq '') "events: $(Get-Events $case); output: $($run.Text)"
    }
    Test-Case 'a missing installed script runs nothing and fails' {
        $case = New-Case
        [void](Invoke-Hook $case @('-Now', 'skills'))
        Remove-Item -LiteralPath (Join-Path $case.Data 'awesome-skills/update.ps1')
        Clear-Events $case
        $run = Invoke-Hook $case @('-Now', 'skills')
        Assert-True ($run.Code -eq 1 -and $run.Text.Contains('update.ps1 is missing')) $run.Text
        Assert-True ((Get-Events $case) -ceq '') "events: $(Get-Events $case)"
    }
    Test-Case 'a stalled download ends within the timeout and the run tries no other' {
        # A loopback port that accepts connections and never answers.
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        $listener.Start()
        try {
            $stalled = Join-Path $testRoot 'stalled'
            $port = $listener.LocalEndpoint.Port
            Write-Fixture (Join-Path $stalled 'config/payloads.tsv') ([IO.File]::ReadAllText((Join-Path $fixture 'config/payloads.tsv')).Replace($base, "http://127.0.0.1:$port/"))
            Write-Fixture (Join-Path $stalled 'scripts/commands/payloads-sync.ps1') ([IO.File]::ReadAllText($hook))
            # Every file the hook loads, as in a checkout, so the limit times a real run.
            foreach ($library in 'lib/terminal.ps1', 'lib/chezmoi-guard.ps1') {
                Write-Fixture (Join-Path $stalled $library) ([IO.File]::ReadAllText((Join-Path $fixture $library)))
            }
            $case = New-Case
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $run = Invoke-Hook $case @('-Now') @{ DOTFILES_PAYLOAD_TIMEOUT = '3' } (Join-Path $stalled 'scripts/commands/payloads-sync.ps1')
            $clock.Stop()
            Assert-True ($clock.Elapsed.TotalSeconds -lt 9) "a stalled download held the run for $($clock.Elapsed.TotalSeconds)s"
            Assert-True ($run.Code -eq 1 -and $run.Text.Contains("cannot run http://127.0.0.1:$port/PyMOLScripts/main/install.ps1")) $run.Text
            Assert-True ($run.Text.Contains("cannot run http://127.0.0.1:$port/awesome-skills/main/install.ps1: skipped: a download already failed in this run")) $run.Text
        }
        finally { $listener.Stop() }
    }
    Test-Case 'a call without -Now, a bare item or an unknown argument included, prints one usage line and exits 2' {
        $case = New-Case
        $usage = 'dotfiles: usage: dotfiles.ps1 payloads sync [ITEM...]'
        function Assert-UsageError([string[]]$Arguments, [string]$What) {
            $run = Invoke-Hook $case $Arguments
            Assert-True ($run.Code -eq 2 -and $run.Text -ceq $usage -and (Get-Events $case) -ceq '') "$($What): exit $($run.Code), events $(Get-Events $case), output: $($run.Text)"
        }
        Assert-UsageError @() 'no arguments'
        Assert-UsageError @('pymol') 'a bare item'
        Assert-UsageError @('-Bogus') 'an unknown argument'
        # Under maintenance too; a -Now run is refused there. Off Windows only:
        # PowerShell's $HOME on Windows is the account's profile.
        if (-not $IsWindows) {
            $maintenance = Join-Path $case.Home '.config/dotfiles/maintenance'
            Write-Fixture $maintenance ''
            try {
                Assert-UsageError @() 'no arguments under maintenance'
                $run = Invoke-Hook $case @('-Now', 'pymol')
                Assert-True ($run.Code -eq 1 -and $run.Text.Contains('payload update refused during maintenance') -and (Get-Events $case) -ceq '') "-Now under maintenance: exit $($run.Code): $($run.Text)"
            }
            finally { [IO.File]::Delete($maintenance) }
        }
        Assert-NoState $case 'a usage error'
    }
    Write-Output "payload-update-ps=PASS ($script:Passed cases)"
}
finally {
    foreach ($name in $names) { Set-TestVariable $name $saved[$name] }
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
