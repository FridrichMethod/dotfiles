# Payload repos

Run `dotfiles sync` to install or update the payloads for this host. The full
command `dotfiles payloads sync` and interactive `sync-payloads` use the same
backend, `scripts/commands/payloads-sync.sh` on Unix or
`scripts/commands/payloads-sync.ps1` on native Windows. Each repository owns
its installer, updates, selection and locking. [The manifest](../config/payloads.tsv)
lists the commands. No login, profile or schedule runs them.

By default each sync follows the latest commit on each selected repository's
`main` branch. An untagged commit is eligible as soon as it reaches `main`.
Dotfiles has no submodules, version pins or bump workflows for payloads.
Each repository's README documents what it installs and the state it keeps.

| Item | Repository | Unix | Native Windows |
| --- | --- | --- | --- |
| `kit` | [coding-agent-kit](https://github.com/FridrichMethod/coding-agent-kit) | A managed install from `main` with `codex-as` and `claude-as` in `~/.local/bin`, their Bash completions in bash-completion's user directory and their zsh completions in `~/.local/share/zsh/site-functions`, and four helpers in `~/.claude/coding-agent-kit/` | skipped |
| `pymol` | [PyMOLScripts](https://github.com/FridrichMethod/PyMOLScripts) | `~/.pymolrc`, `~/.pymolrc.py` and the `pymol-figures` skill in `~/.codex/skills/pymol-figures/` and `~/.claude/skills/pymol-figures/` | the same files in `$HOME` |
| `skills` | [awesome-skills](https://github.com/FridrichMethod/awesome-skills) | Skill copies under `~/.claude/skills/`, `~/.codex/skills/` and `~/.agents/skills/awesome-skills/`, with selection and visibility managed by its installer | the same, through its `install.ps1` |
| `shk` | [sherlock-kit](https://github.com/FridrichMethod/sherlock-kit) | [Shared CLI and both site skills](#sherlock-kit) for workstations, Sherlock and Marlowe | skipped |
| `mplplots` | [mplplots](https://github.com/FridrichMethod/mplplots) | [Publication figure skill](#mplplots) in `~/.agents/skills/mplplots/` and `~/.claude/skills/mplplots/` | the same two directories in `$HOME` |

`home/.policy/claude-settings.json` runs the helpers by their home-relative
path, for example
`node -e "const f=require('os').homedir()+'/.claude/coding-agent-kit/statusline.cjs';if(process.platform!=='win32')require(f).main()"`,
so they need Node.js 22 or newer on PATH. On Unix a missing helper stays
visible: the command exits 1, so Claude Code shows no status line and a
non-blocking hook error. On native Windows, where the kit installs nothing,
the command runs no helper and exits 0 (a blank status line, no hook).
`home/dot_zshrc` appends `~/.local/share/zsh/site-functions` to `fpath` before
oh-my-zsh runs `compinit`, so the kit's zsh completions load.

## config/payloads.tsv

The manifest lists the download URLs, the probes that detect an install,
the commands to run and which platforms support each item. Each row is
`ITEM<TAB>FIELD<TAB>VALUE`. Lines starting with `#` are comments.
The first row for an item and field wins. `tests/payload-update.sh`
rejects duplicate rows and unknown fields.

| Field | Meaning |
| --- | --- |
| `unix-probe`, `windows-probe` | succeeds once the item is installed; until then the backend runs its install command, after that its update command |
| `unix-install`, `windows-install` | First install. Windows skips items without a `windows-install` row (`kit` and `shk`) and reports an explicit request for either with exit 0. |
| `unix-update`, `windows-update` | Optional update command. All items reuse the install command for updates. |
| `person-status` | A stop that needs a person. Exit 3 covers local edits to the PyMOL rc or skill files, a conflicting sherlock-kit or mplplots destination, an edited or unowned mplplots copy in Codex's deprecated location, or an awesome-skills recovery or selection decision. The installer explains how to proceed. |

The Unix backend evaluates `unix-*` entries in POSIX `sh`. The Windows
backend evaluates `windows-*` entries in PowerShell 7. Each backend provides
one installer helper.

- `payload_script INTERPRETER SOURCE [ARG...]` (sh) and
  `Invoke-DotfilesPayloadScript SOURCE [ARG...]` (PowerShell) run SOURCE with
  ARG and return its exit status. The Unix `python3` interpreter and PowerShell's
  `.py` handler both use `-I -B` to isolate imports and suppress bytecode.
  PowerShell runs `.ps1` scripts in a child
  `pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File`.
  A URL is downloaded first
  (curl, else wget with timeout/gtimeout; PowerShell uses .NET HttpClient), never piped into a shell, so a
  failed or empty download runs nothing. It goes, under the name it was
  published with, into a fresh directory of the temporary directory that
  holds nothing else and that only this user can enter (`mktemp -d` under
  umask 077 in `${TMPDIR:-/tmp}`; on Windows a new subdirectory of `%TEMP%`
  created in one step with an access list that grants this account alone,
  not even SYSTEM, and inherits nothing from `%TEMP%`, so it stays private
  where `TEMP` is a shared `C:\Temp`; when it cannot be made so, nothing
  runs), and that directory is removed afterwards: PyMOLScripts' and
  awesome-skills' installers read files beside themselves as a checkout's,
  so a `configs/` or `scripts/` another user planted in a shared `/tmp`, or
  added during the download, must never be there. Each download is bounded
  by `DOTFILES_PAYLOAD_TIMEOUT` seconds (default 60: curl
  `--connect-timeout 10 --max-time 60`; wget's whole process wrapped by an
  existing `timeout` or `gtimeout`, in addition to its inactivity timeout;
  PowerShell's built-in .NET HttpClient.Timeout covering the entire HTTP(S)
  response body, which is buffered before writing). Wget without a total
  deadline tool fails with a named dependency message: install curl or provide
  timeout/gtimeout explicitly; the hook installs neither. Header receipt or
  intermittent body bytes do not complete a download. An empty HTTP 200 body
  is a download failure too. Once a download fails or is empty, that run tries
  no later installer downloads, so a stalled network holds a run for one
  download deadline, not one per item.
  This deadline covers dotfiles' script download, not networking performed
  inside the upstream installer. Local file:// fixture paths use local copies. A path must be an existing file. On Unix the installer's
  stdin is closed. Every installer, a download or an installed script,
  starts in `/` (PowerShell: in `$PSHOME`, which only whoever could replace
  that pwsh can write) and finds its own files through its path. It never
  runs in the caller's working directory, which may be a shared one too (a
  shell started in `/tmp`) or an untrusted checkout (a VS Code terminal
  starts in its workspace). The upstream installers also own their Python
  import and executable lookup isolation; dotfiles does not rely on their
  internal implementation to choose a neutral starting directory.
  Nor does it run in its download
  directory, whose parent may be shared: git looks for a repository from
  its working directory upwards, so a Git command started outside
  any repository could read a `/tmp/.git` another user made wherever
  `safe.directory = *` turns git's ownership check off (no host sets the
  wildcard; lab-ubuntu's `.gitconfig_local` lists its shared repositories
  one by one). On Unix `/` ends that walk, since only root can
  create `/.git`. On Windows no directory does: from any path on `C:`,
  `$PSHOME` included, git reaches `C:\.git`, which any authenticated user
  can create (CVE-2022-24765), so there only git's own ownership check
  refuses such a repository. Dotfiles chooses only the directory each
  installer starts in; git that an installer runs from another directory is
  that repository's to guard.

Every installer URL starts with `https://raw.githubusercontent.com/FridrichMethod/`.
The payload tests redirect that prefix to local `file://` fixtures and fail
if any other remote URL remains.

### Following main

On Unix, both a fresh install and an update download coding-agent-kit's
`main/install.sh` and run it with `--managed --channel main`. This explicit
choice lets the kit migrate an existing installation even when its installed
script only understands numeric release channels. The kit resolves the branch
tip under its own lock and switches the managed `current` link. A failed
download fails the update and leaves the installed kit alone. Dotfiles never
falls back to a tag or to an installed copy of the script.

PyMOLScripts and awesome-skills use their `main` installers. PyMOLScripts'
gets `--client all` (`-Client all` on Windows), which adds the
`pymol-figures` skill for Codex and Claude Code to the two rc files. The
[installer overrides](#knobs) still reach each repository's installer.

### Skills

On Unix and native Windows, `dotfiles sync skills` passes
`--non-interactive --profile workstation` to the awesome-skills installer.
Every sync that includes `skills` applies the current profile to both Claude
Code and Codex, replacing any custom selection. Both get the full bundled
library. Only the router and curated skills are candidates for automatic
discovery. The rest are available by name.

To keep a custom selection, omit `skills` from dotfiles syncs and use the
[awesome-skills installer](https://github.com/FridrichMethod/awesome-skills)
directly.

## The hook

### Unix

Only a person runs `dotfiles payloads sync`, in the foreground: no login,
profile or schedule installs or updates a payload repo. The frontend invokes
the internal backend directly with `--now`; the backend keeps no state of its own.

```sh
sync-payloads [kit] [pymol] [skills] [shk] [mplplots]     # uses the chezmoi config
dotfiles sync mplplots                                    # only the figure skill
dotfiles sync shk                                         # only sherlock-kit and its skills
sync-skills                                               # sync-payloads skills
dotfiles payloads sync [ITEM...]                         # default: DOTFILES_PAYLOAD_ITEMS
~/dotfiles/dotfiles payloads sync [ITEM...]                # explicit checkout, before configuration
```

`sync-payloads` and `sync-skills` are interactive aliases that call the
installed `~/.local/bin/dotfiles` explicitly; `sync-skills` prepends `skills`
to caller arguments. A missing launcher prints
`dotfiles: missing ~/.local/bin/dotfiles; run CHECKOUT/dotfiles payloads sync explicitly to recover.`
and returns 1. The installed launcher validates the home's regular
`~/.config/chezmoi/chezmoi.toml` with the selected checkout's
`lib/chezmoi-guard.sh`. A missing/invalid config or missing dispatcher prints
`dotfiles: ~/.config/chezmoi/chezmoi.toml must name this home and an available dotfiles checkout; run CHECKOUT/dotfiles explicitly to recover.`
and returns 1. It uses only the configured sourceDir, with no cwd fallback.
Use `CHECKOUT/dotfiles payloads sync [ITEM...]` before deployment or when
recovering configuration. This selects that explicit checkout; installed
commands always use the configured checkout. Internal backend paths are not
a public interface. Public commands retain the backend's status and maintenance
refusal: `dotfiles: payload update refused during maintenance.` and exit 1.

A run takes the items it is given, else those of `DOTFILES_PAYLOAD_ITEMS`
(all five when unset, none when empty), and exits 1 before anything runs
when one is unknown.
For each item in order it runs the install command while the item's probe
fails and the update command once it passes, with stdin closed, and ends the
item with one line:

- exit 0: `kit: install done` or `kit: update done`;
- exit 75, which coding-agent-kit, sherlock-kit, mplplots and awesome-skills return while
  another run holds their lock (PyMOLScripts takes none): the info line
  `kit: another run holds its lock; run sync-payloads kit again once it has
  finished`, and no failure;
- the item's `person-status`: `skills: stopped for a person (exit 3): do what
  its message says, then run sync-payloads skills`, since the installer's
  message just above names what to do;
- any other status: `kit: install failed (exit 1); retry with: sync-payloads
  kit`.

These lines name `sync-payloads` only when the home's valid chezmoi config
and available installed launcher route to this checkout. With no config, a
different configured source or a missing launcher, they name this backend's
own checkout frontend, with its path quoted:
`retry with: '/path/to/dotfiles/dotfiles' payloads sync kit`
(Windows: `& 'C:\path\to\dotfiles\dotfiles.ps1' payloads sync pymol`).

It exits 1 when an item failed, and 0 otherwise. A failed item is retried
only by a person's next run.

PyMOLScripts exits 3 when an rc or skill file was edited locally since it last
installed it: it writes nothing and its message names the file, how to see the
edit and the command that overrides it. A local edit therefore stops every
`pymol` run the same way until the edit is committed upstream, reverted, moved
(from an rc file) to `~/.pymolrc.local.pml` (which PyMOL runs after both rc
files and the installer never touches), or forced with that command (its
`--force`, `-Force` on Windows, which keeps the edited file as
`NAME.local-<timestamp>`). It also exits 3, and writes nothing, when a symlink
or something other than a directory is on the way to a skill file; forcing
does not override that.

The internal backend requires `--now` first; without it, it prints
`dotfiles: usage: dotfiles payloads sync [ITEM...]` on stderr and exits 2
before anything else, under maintenance too. The public CLI supplies the
sentinel itself and rejects user-supplied `--now`.

Sherlock's site rules forbid detached login-node workers, and dotfiles starts
none: no login starts a run (`tests/test_chezmoi_guard.py` checks bash and sh
logins with and without the Sherlock overlay), and `--now` returns only once
its installers have finished (`tests/payload-update.sh`). The overlay needs no
override.

### Native Windows

`scripts/commands/payloads-sync.ps1` is the internal Windows backend: the
tail of `home/Documents/PowerShell/profile.ps1` runs only the update
hook. Its items are those with a `windows-install` row, PyMOLScripts,
awesome-skills and mplplots. Naming `kit` or `shk` as an argument or in
`DOTFILES_PAYLOAD_ITEMS` reports that the item is unavailable on native
Windows and skips it without a failure. It keeps the Unix contract:
`DOTFILES_PAYLOAD_ITEMS`, `DOTFILES_PAYLOAD_TIMEOUT`, install or update in the
foreground, an unknown item failing the run, exit 75 no failure and the
`person-status` wording. It exits 1 when an item failed
and 0 otherwise, so `$LASTEXITCODE` is the run's status, not an installer's.
Under maintenance a `-Now` run warns
`dotfiles: payload update refused during maintenance.` and exits 1. A call
without `-Now` prints
`dotfiles: usage: dotfiles.ps1 payloads sync [ITEM...]` on stderr and
exits 2, under maintenance too.

A `.py` installer (mplplots) runs with the first `python` or `python3` on PATH
that is 3.11 or newer, including one from the Microsoft Store, else with
`py -3`. Candidates that fail this check, such as a Store alias without Python
behind it, are skipped. If none passes, the item fails with one line that
names Python 3.11 or newer.

Run it and the functions below from an ordinary PowerShell: an installer run
elevated would leave its git clone owned by Administrators, which Git then
refuses to update from an ordinary shell. From an elevated session they run
but warn first.

```powershell
sync-payloads [pymol] [skills] [mplplots]   # profile function in interactive non-agent sessions
sync-skills
& "$HOME/.local/bin/dotfiles.ps1" payloads sync [ITEM...]
& $HOME\dotfiles\dotfiles.ps1 payloads sync [ITEM...] # explicit checkout, before configuration
```

The interactive functions call `~/.local/bin/dotfiles.ps1` explicitly;
`sync-skills` invokes only `skills` and retains its fixed argument behavior.
A missing launcher prints
`dotfiles: missing ~/.local/bin/dotfiles.ps1; run & CHECKOUT\dotfiles.ps1 payloads sync explicitly to recover.`
and sets `$LASTEXITCODE` to 1. Missing/invalid configuration or a missing
dispatcher prints
`dotfiles: ~/.config/chezmoi/chezmoi.toml must name this home and an available dotfiles checkout; run & CHECKOUT\dotfiles.ps1 explicitly to recover.`
and exits 1. The config must be a regular file without a reparse point and
pass the selected checkout's `lib/chezmoi-guard.ps1`. Installed routing uses
only its validated sourceDir. Recover with the explicit public checkout
command `& 'CHECKOUT\dotfiles.ps1' payloads sync [ITEM...]`.
Bare `dotfiles payloads sync` works after the manual
[User PATH procedure](bootstrap.md#windows-command-discovery), including in a
fresh `-NoProfile` PowerShell 7; the functions keep their interactive placement.
Never elevate payload installation.

## Knobs

| Variable | Default | Effect |
| --- | --- | --- |
| `DOTFILES_PAYLOAD_ITEMS` | `kit pymol skills shk mplplots` on Unix, `pymol skills mplplots` on native Windows | Space-separated items to sync by default and check in the doctor. An empty value selects none. Native Windows skips items without a `windows-install` row. |
| `DOTFILES_PAYLOAD_TIMEOUT` | `60` | the bound in seconds for each installer script download |

Set them in the environment your terminals and ssh sessions start with: every
rc file in this repository is tracked, so there is no local file to set them
in. The repositories' own variables (for example
`CODING_AGENT_KIT_REPO_URL`, `PYMOLSCRIPTS_REF`, the `SKILLS_*` overrides)
reach their installers unchanged, and on Unix `XDG_DATA_HOME` moves the kit's
managed root, which its probe follows.

## State

Dotfiles keeps no payload state.

The repositories keep their own state: the kit's managed root in
`${XDG_DATA_HOME:-~/.local/share}/coding-agent-kit/` (Unix only),
awesome-skills' library in
`${XDG_DATA_HOME:-~/.local/share}/awesome-skills/library` and its selections
and ownership manifests (`claude.json`, `codex.json`) and its lock in
`~/.local/share/awesome-skills/` (Windows both in
`%LOCALAPPDATA%\awesome-skills\`). The `skills` probe passes on a manifest or
the library clone, as awesome-skills documents an install.
PyMOLScripts keeps a record of the files it last installed, which tells a
local edit from an older upstream version (in
`${XDG_STATE_HOME:-~/.local/state}/pymolscripts/`, Windows
`%LOCALAPPDATA%\pymolscripts\`; its README has the details), and takes no
lock: concurrent runs converge.

## Doctor and setup-host

- The doctor's `payloads` row (tier `ai`, step
  [H7-payloads](bootstrap.md#h7-payloads-payload-repos)) runs each selected
  item's probe (for `pymol` and `mplplots`, the skill files in both personal
  directories, which must not be links) and, once the kit's passes, checks that the three Claude helpers are
  in `~/.claude/coding-agent-kit/`; `.\dotfiles.ps1 doctor` checks only the items with
  a `windows-install` row, skipping `kit` and `shk`, and names an
  item the file does not know. Missing items end with public payload advice.
  Windows doctor uses `sync-payloads ITEM` only when a valid config and installed
  launcher reach its own checkout; otherwise it names its own quoted frontend.
  Unix doctor uses a quoted explicit checkout frontend. Its helper
  `bootstrap_payload_source ROOT` returns the usable configured checkout,
  or ROOT when no config exists. Doctor keeps explicit ROOT advice if the
  helper refuses; the H7-payloads block instead prints notes only.
  The helper returns a path, never a command string.
  When the kit or one of its helpers is missing, it also says what fails until
  then. All of it is `warn`,
  never `missing`. It reads paths and files, never a record of an
  earlier run, and runs only `~/.local/bin/shk --version`, which uses no
  network and writes nothing, so the doctor stays offline and read-only.
- `./dotfiles setup` prints H7-payloads as a non-blocking judgment block until
  the `payloads` row is `ok`. Its run line,
  `'<checkout>/dotfiles' payloads sync`, uses the running clone on a home
  without a chezmoi config and the configured checkout otherwise, and
  installs the selected items now and, run again later, updates them, as
  `sync-payloads` does in an interactive shell of a configured home (the
  block of a home without a config names only the line). On a home with a
  chezmoi config, under maintenance or while the config does not resolve
  from this checkout, the block prints no run line and points at the
  doctor's `chezmoi-config` row.
- `./dotfiles setup`, `.\dotfiles.ps1 setup` and the login update never run an
  installer of a payload repository.

## Trust

Sync executes code from the head of each repository's `main` branch.
Downloads use HTTPS and have no pinned digest. A change on `main` can
reach a host at its next explicit sync even if there is no release tag.
A host keeps its installed copy between runs.

The Linux and macOS jobs in `ci.yml` install the kit from `main` into a
temporary home through the same command. The [integration tests](testing.md)
check launcher versions and commands, completions and the helper paths
used by `settings.json` and `~/.codex/hooks.json`. They cover the commit
installed in that CI run. A subsequent sync can select another commit.

If an upstream change breaks the integration, fix the kit or adapt the
affected consumers and manifest rows through the normal CI process. Keep
the tests focused on the kit's public contract and preserve test environment
isolation. Additional upstream helpers or variable names are allowed.

## Adapting to the repositories' interfaces

The rows follow the repositories' published README interfaces. Recheck the
commands, exit statuses and persistent probe paths when upstream
changes them, including awesome-skills' Windows data root
(`%LOCALAPPDATA%\awesome-skills`). Change the rows in `config/payloads.tsv`
and their contract documentation together, in one reviewed change:

1. Take the commands from the repository's README, the section it names as its
   stable interface, never from its code.
2. For each item, check that the probe tests a path the installer creates and
   keeps for as long as the install exists; that the install row runs the
   documented bootstrap command with the documented arguments and the
   interpreter the README specifies. Check that the update
   row runs the documented update command, or is absent when the install
   command is also the update. Do the same for the `windows-*` rows.
3. Run `bash tests/payload-update.sh`, then on a real host `sync-payloads` and
   `./dotfiles doctor --host <host>` (the `payloads` row), and on Windows
   `sync-payloads` and `.\dotfiles.ps1 doctor`.

A probe that never passes makes every run reinstall the item; a probe that
passes too early makes the hook update an item that was never installed.

## mplplots

Run `dotfiles sync mplplots` to install or refresh just the publication figure
skill. A default sync includes it on Unix and native Windows. `sync-skills`
continues to select awesome-skills alone.

Dotfiles downloads the [upstream installer](https://github.com/FridrichMethod/mplplots#agent-skill)
from `main` and runs `install_skill.py --client all` with isolated Python 3.11
or newer: `python3` on Unix, and `python`, `python3` or the `py` launcher on
[native Windows](#native-windows). The installer resolves `main` with Git once,
then downloads both documents at that commit. Each personal directory,
`~/.agents/skills/mplplots/` (Codex) and `~/.claude/skills/mplplots/`, holds
`SKILL.md`, `references/style-guide.md` and a `.mplplots.json` receipt as
regular files. The installer removes its own unedited copy from Codex's
deprecated location, `~/.codex/skills/mplplots/`, and stops at anything else
there. No local checkout is needed.
Install the Python package in the project that draws the figures.

The offline doctor checks both directories and all six files. A sync repairs
missing documents and preserves local edits. On a conflict, inspect the named
path and preserve any local work before retrying. After an interruption, follow
the [installer recovery notes](https://github.com/FridrichMethod/mplplots/blob/main/docs/coding-agents.md#personal-installation).

## Sherlock Kit

Run `dotfiles sync shk` to install or update the shared CLI and skills in
this home. A default Unix sync includes this item. The same command works
on the clusters from their login environments. It runs sherlock-kit's
`main/install.sh` with Git and Python 3.11 or newer. No project environment,
package build or account login is needed. An occupied destination stops the
installer for review. Check `~/.local/bin/shk --version` for the selected
commit.

The installer owns `~/.local/share/sherlock-kit`, `~/.local/bin/shk` and
the `sherlock-kit` and `sherlock-kit-marlowe` skills in both `~/.codex/skills`
and `~/.claude/skills`. A single release switch updates the CLI and all four
skill links. The launcher names the Python that installed it by path. The
offline doctor checks the four `SKILL.md` files and that
`~/.local/bin/shk --version` succeeds, so it reports `shk` as not installed
once that Python is gone. `dotfiles sync shk` then installs it again with the
current `python3`. `sync-skills` selects awesome-skills alone.

Keep configuration and validators in each project. An activated project
environment can still provide its own `shk`. Check `command -v shk` to see
which one the shell selected. [Resolve the cluster path](hosts.md#cluster-access)
for jobs so later updates leave pending and requeued work on its original
release.

## The kit on a dotfiles host

Dotfiles calls the [kit](https://github.com/FridrichMethod/coding-agent-kit)
installer through `dotfiles payloads sync kit` and deploys account policy
through chezmoi. The kit owns the wrapper design, CLI, completions,
account handling, usage checks, runtime state and systemd units. Add
reusable behavior and options to the kit. Select accounts and reserves
here, and call the public kit commands directly. Keep wrapper aliases,
private state readers and scheduling code out of dotfiles.

- The Claude and Codex settings and their modify templates
  ([ai-config.md](ai-config.md)) stay in this repository; the kit needs
  none of them.
- Dotfiles ships `${XDG_CONFIG_HOME:-~/.config}/coding-agent-kit/config.toml`
  on every Unix role (win ignores it) from one plain source file,
  `home/dot_config/coding-agent-kit/config.toml`, that owns the whole target:
  usage reserves of 10% of every account's 5-hour and weekly limits, with both
  windows `"off"` for each Claude account it names, which are all the Claude
  accounts enrolled on the hosts, so every Codex account keeps the 10% and a
  Claude account enrolled later starts with it until a table of its own turns
  it off (a flag such as `--reserve-weekly 10` turns one on for a launch).
  The file also selects [weekly Codex windows](#weekly-codex-checks-on-lab).
  The kit's defaults for `codex_home` and `secrets_dir` apply
  (`codex-as --show-config` prints them); never add a host copy beside it, and
  set those two before the first enrolment on a host if one ever needs them,
  because account links are absolute. For an account with a reserve the kit
  refuses headless Claude forms (`claude-as NAME -p`), a guarded Claude session
  cannot move to the background, and a headless `codex-as` run is refused until
  an interactive launch on that host, after you trust the guard's hooks, has
  run the guard's tool hook; the kit's documentation describes the reserve
  guard. The kit refuses a configuration
  file whose directories up to the home are writable by another group or carry
  an access list, and that refusal stops every launcher on the host.
- The fzf-tab preview in `home/dot_oh-my-zsh/custom/fzf-tab.zsh` shows
  the kit's `--info NAME` for an account, offline and without opening a
  credential, so emails and labels show in previews, screen shares and agent
  transcripts; no token is printed. By hand, use `--info` (`-i`), `--list`
  (`-l`), `claude-as --label NAME LABEL` and `--version` (`-V`).
- The launchers color their messages by `CODING_AGENT_KIT_COLOR`, not
  `DOTFILES_COLOR`.
- Develop the kit in a clone of its own. Never edit its managed root: its
  `releases/` are exported trees that the next switch replaces.

### Weekly Codex checks on Lab

In `home/dot_config/coding-agent-kit/config.toml`, the `[window_start.NAME]`
tables select weekly starts for `ayting`, `lc1113`, `stanford`, `szdai` and
`zihanz`. Five-hour starts stay off. The 10% reserves on both limits still
apply. Use one name per login and workspace. Although the configuration
is shared across Unix roles, run these checks only on `lab-ubuntu`.

### Event-driven checks

Use the installed `codex-as` with the default configuration and state
paths on Lab. Deploying the policy, updating the kit or logging in
never enables the schedule.

```sh
codex-as --windows             # Preview the configured accounts offline
codex-as --windows --plan      # Show the next target in UTC
codex-as --windows --status    # Inspect the actual user schedule
```

**Both `--now` and `--enable` can spend quota immediately.** Use
`codex-as --windows --now` for a single check or
`codex-as --windows --enable` to schedule future starts too. Verify
delivery with `codex-as --windows --status`. Stop scheduling with
`codex-as --windows --disable`. See the kit's
[scheduled window starts](https://github.com/FridrichMethod/coding-agent-kit/blob/main/docs/codex-as.md#scheduled-window-starts)
for timing, login requirements and troubleshooting.

## Verify

```sh
sync-payloads                                   # each item: install done or update done
./dotfiles doctor --host <host>                       # payloads ok
ls ~/.claude/coding-agent-kit/                  # check-git-hooks.cjs notify.cjs prune-codex-sessions.cjs statusline.cjs
readlink ~/.local/bin/codex-as                  # a path in the kit's managed root, .../current/bin/codex-as
codex-as --version                              # coding-agent-kit X.Y.Z (managed main-<full-commit-id>, channel main)
shk --version                                   # sherlock-kit with its Git commit
ls -l ~/.pymolrc ~/.pymolrc.py                  # regular files
ls -la ~/.codex/skills/pymol-figures ~/.claude/skills/pymol-figures
ls -la ~/.agents/skills/mplplots ~/.claude/skills/mplplots
```

On Windows, use `sync-payloads` (PyMOLScripts, awesome-skills and mplplots) and
`.\dotfiles.ps1 doctor`.

Loopback download fixtures cover a server that stalls after headers and a
trickling body, and empty HTTP 200 responses with the failed-download latch.
Linux PowerShell execution exercises the .NET download path, not native
Windows ACL, process or network behavior; retain native Windows validation
for those platform claims.
