# Payload repos

Three first-party repositories are installed on every host but are not part
of this one: [coding-agent-kit](https://github.com/FridrichMethod/coding-agent-kit)
(the `codex-as` and `claude-as` account launchers, their completions and the
Claude status line, notification and Git hook check helpers; Linux, macOS and
WSL only, nothing on native Windows),
[PyMOLScripts](https://github.com/FridrichMethod/PyMOLScripts) (the PyMOL
start-up configuration) and
[awesome-skills](https://github.com/FridrichMethod/awesome-skills) (the skill
library of Claude Code and Codex). Each repository owns its installation,
update, selection and locking, and documents one command that installs it and
one that updates it. Dotfiles runs those commands only when a person asks:
`dotfiles payloads sync` (or the interactive `sync-payloads` shortcut) runs the
internal payload backend, `scripts/commands/payloads-sync.sh` (Unix) or
`scripts/commands/payloads-sync.ps1` (native Windows), and
[`config/payloads.tsv`](../config/payloads.tsv) names them. No login, profile
or schedule installs or refreshes them.

By default each sync follows the latest commit on each selected repository's
`main` branch. An untagged commit is eligible as soon as it reaches `main`.
Dotfiles has no submodules, version pins or bump workflows for payloads.
Each repository's README documents what it installs and the state it keeps.

| Item | Repository | Unix | Native Windows |
| --- | --- | --- | --- |
| `kit` | coding-agent-kit | a managed install from `main` with `codex-as` and `claude-as` in `~/.local/bin`, their Bash completions in bash-completion's user directory and their zsh completions in `~/.local/share/zsh/site-functions`, and the four helpers in `~/.claude/coding-agent-kit/` | nothing: the kit is not available there (it has no `windows-*` rows) |
| `pymol` | PyMOLScripts | `~/.pymolrc` and `~/.pymolrc.py` | the same two files in `$HOME` |
| `skills` | awesome-skills | its skill copies under `~/.claude/skills/`, `~/.codex/skills/` and `~/.agents/skills/awesome-skills/`, with selection and visibility managed by its installer | the same, through its `install.ps1` |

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
| `unix-install`, `windows-install` | the first-install command; an item without a `windows-install` row (the kit) is not available on native Windows: it is no default item there, and a run that names it says so (exit 0) |
| `unix-update`, `windows-update` | optional update command. All three items reuse the install command for updates. |
| `person-status` | an exit status with which the repo stops for a person, whose message names what to do; the backend words such a failure as one that waits for a person. `3` for both: PyMOLScripts at a locally edited `~/.pymolrc` or `~/.pymolrc.py`, which it leaves alone (see [the hook](#unix)); awesome-skills where it will not go on alone: an interrupted update it cannot undo because a file it would restore was edited since, an update that would remove many installed skills at once, a Codex skill folder that would pass 1,990 entries, or a Codex folder layout it cannot use; its message names the command to run, such as `--restore` |

The Unix backend evaluates `unix-*` entries in POSIX `sh`. The Windows
backend evaluates `windows-*` entries in PowerShell 7. Each backend provides
one installer helper.

- `payload_script INTERPRETER SOURCE [ARG...]` (sh) and
  `Invoke-DotfilesPayloadScript SOURCE [ARG...]` (PowerShell, which runs the
  script in a child `pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File`)
  run SOURCE with ARG and return its exit status. A URL is downloaded first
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

PyMOLScripts and awesome-skills use their `main` installers and follow
`main` by default. The [installer overrides](#knobs) still reach each
repository's installer.

## The hook

### Unix

Only a person runs `dotfiles payloads sync`, in the foreground: no login,
profile or schedule installs or updates a payload repo. The frontend invokes
the internal backend directly with `--now`; the backend keeps no state of its own.

```sh
sync-payloads [kit] [pymol] [skills]                      # home/dot_aliases; follows the chezmoi config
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
(unset: all three; set but empty: none), and exits 1 before anything runs
when one is unknown.
For each item in order it runs the install command while the item's probe
fails and the update command once it passes, with stdin closed, and ends the
item with one line:

- exit 0: `kit: install done` or `kit: update done`;
- exit 75, which the kit's and awesome-skills' installers return while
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

PyMOLScripts exits 3 when `~/.pymolrc` or `~/.pymolrc.py` was edited locally
since it last installed them: it writes nothing and its message names the
file, how to see the edit and the command that overrides it. A local edit
therefore stops every `pymol` run the same way until the edit is committed
upstream, reverted, moved to `~/.pymolrc.local.pml` (which PyMOL runs after
both files and the installer never touches), or forced with that command (its
`--force`, `-Force` on Windows, which keeps the edited file as
`NAME.local-<timestamp>`).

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
hook. Its items are those with a `windows-install` row, PyMOLScripts and
awesome-skills: the kit has none, since it installs nothing on native
Windows, so a run that names it, as an argument or in
`DOTFILES_PAYLOAD_ITEMS`, prints `kit: not available on native Windows ...`
and leaves it out without a failure. It keeps the Unix contract:
`DOTFILES_PAYLOAD_ITEMS`, `DOTFILES_PAYLOAD_TIMEOUT`, install or update in the
foreground, an unknown item failing the run, exit 75 no failure and the
`person-status` wording. It exits 1 when an item failed
and 0 otherwise, so `$LASTEXITCODE` is the run's status, not an installer's.
Under maintenance a `-Now` run warns
`dotfiles: payload update refused during maintenance.` and exits 1. A call
without `-Now` prints
`dotfiles: usage: dotfiles.ps1 payloads sync [ITEM...]` on stderr and
exits 2, under maintenance too.

Run it and the functions below from an ordinary PowerShell: an installer run
elevated would leave its git clone owned by Administrators, which Git then
refuses to update from an ordinary shell. From an elevated session they run
but warn first.

```powershell
sync-payloads [pymol] [skills]   # profile functions, defined in interactive non-agent sessions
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
| `DOTFILES_PAYLOAD_ITEMS` | `kit pymol skills` (native Windows: `pymol skills`, the items with a `windows-install` row) | the items a run without arguments installs or updates and the doctor's `payloads` row checks, separated by spaces; set but empty selects none; on native Windows a named item without a `windows-install` row (the kit) is left out |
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
PyMOLScripts keeps a copy of the rc files it last installed, which tells a
local edit from an older upstream version (in
`${XDG_STATE_HOME:-~/.local/state}/pymolscripts/`, Windows
`%LOCALAPPDATA%\pymolscripts\`; its README has the details), and takes no
lock: concurrent runs converge.

## Doctor and setup-host

- The doctor's `payloads` row (tier `ai`, step
  [H7-payloads](bootstrap.md#h7-payloads-payload-repos)) runs each selected
  item's probe and, once the kit's passes, checks that the three Claude helpers are
  in `~/.claude/coding-agent-kit/`; `.\dotfiles.ps1 doctor` checks only the items with
  a `windows-install` row, so neither the kit nor its helpers, and names an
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
  never `missing`. It only reads paths and files, never a record of an
  earlier run, so the doctor stays read-only.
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
   interpreter the README pipes it to (`sh` or `bash`); and that the update
   row runs the documented update command, or is absent when the install
   command is also the update. Do the same for the `windows-*` rows.
3. Run `bash tests/payload-update.sh`, then on a real host `sync-payloads` and
   `./dotfiles doctor --host <host>` (the `payloads` row), and on Windows
   `sync-payloads` and `.\dotfiles.ps1 doctor`.

A probe that never passes makes every run reinstall the item; a probe that
passes too early makes the hook update an item that was never installed.

## The kit on a dotfiles host

The kit documents itself in its
[README](https://github.com/FridrichMethod/coding-agent-kit): account views,
login, completion, concurrency, takeover, resume, the account details, the
optional configuration file and the `CODING_AGENT_KIT_*` variables. What
dotfiles adds:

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

The shared Unix kit configuration enables weekly starts for `ayting`,
`lc1113`, `stanford`, `szdai` and `zihanz`. Five-hour starts stay off.
The 10% reserves on both limits still apply. Keep one name per login
and workspace, and run checks only on `lab-ubuntu`. If a kit still warns
about `window_start`, update it with `dotfiles payloads sync kit`.

Only Lab receives `~/.local/bin/check-codex-windows`. The command always
uses `~/.config/coding-agent-kit/config.toml` and the state under
`~/.local/state`, even when the caller overrides the kit or XDG paths.
Run it without arguments or with `--dry-run` for an offline preview in UTC.
It checks the five names above against `codex-as --list` and runs the
enrolled accounts in parallel.
A missing account or failed check makes the batch exit 1 after the other
checks finish. Unlisted names cannot get a request from the batch.

`check-codex-windows --now` checks once and can spend quota. It calls
`codex-as --start-window NAME` for each selected account. The kit targets
15 seconds after a recorded reset and can wait up to 60 seconds for that
time. A missing or stale reading needs a normal guarded session first.
The kit records attempts, so a failed confirmation can also require a
normal session. See the [kit's window checks](https://github.com/FridrichMethod/coding-agent-kit/blob/main/docs/account-launchers.md#starting-a-codex-usage-window).

### Event-driven checks

Lab can schedule the next known deadline with its existing systemd user
manager. Applying dotfiles leaves this feature off. The login hooks never
activate it. Use only one host and remove any separate cron
entry for this batch before opting in. Run `dotfiles payloads sync kit` if
`codex-as --window-plan` is unavailable.

```sh
check-codex-windows --plan       # Offline earliest target, in UTC
check-codex-windows --enable     # Opt in, including any eligible overdue requests
systemctl --user list-timers --all dotfiles-codex-alarm.timer
```

Enabling this feature **can spend quota immediately and on future resets**.
The initial plan must be readable. If an account has no guarded reading,
use it normally with its reserve first. A reset stored by another machine
cannot move this host's alarm until a local guarded session learns of it.

The batch reads [the kit's offline plan](https://github.com/FridrichMethod/coding-agent-kit/blob/main/docs/codex-as.md#window-plan-and-change-notifications)
once for all enabled names. It keeps only the five Lab names. At a wake it
rechecks eligibility, runs `--start-window` only for due accounts in parallel
and reads back the next times after any attempt. An active reserve can
defer a check. A failed account does not discard other deadlines. A request
still due after a failed launch waits for another event or operator action.
An already recorded attempt stays protected by the kit. If the entire
initial query fails and no future date remains, one recovery check runs
90 seconds later. A second failure waits for another event. This recovery
never retries a submitted prompt.

The user manager owns one absolute `OnCalendar` date in
`$XDG_RUNTIME_DIR/systemd/user/dotfiles-codex-alarm.timer.d/next.conf`.
With no eligible time it has no calendar alarm. The timer also watches
clock changes. It lets the machine sleep. A deadline missed in suspend
is processed on resume. After a reboot the initial check runs when the
user manager starts, typically on login. A logged-out user without
lingering has no running manager. See [systemd timers](https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html).

`--enable` writes the user units under `~/.config/systemd/user`. The
`dotfiles-codex-windows.path` watch starts an initial check and watches
for the kit's `guard/window-events/pending` marker. The planner removes
the marker before reading the plan so a new change during a check survives.
A configuration watch and the timer both signal through that marker.
The two services run only for individual events. There is no minute job,
resident Python process or periodic network query.

To investigate, use `journalctl --user -u dotfiles-codex-windows.service`
and compare `--plan` with the loaded timer. Rerun `--enable` to request a
fresh decision. Check for other timer drop-ins first. The helper refuses
conflicting settings and will not overwrite unrelated unit definitions.

Use `check-codex-windows --disable` to stop delivery and remove the
runtime date. This leaves the unit definitions inactive and preserves
guarded usage and previous attempts.

## Verify

```sh
sync-payloads                                   # each item: install done or update done
./dotfiles doctor --host <host>                       # payloads ok
ls ~/.claude/coding-agent-kit/                  # check-git-hooks.cjs notify.cjs prune-codex-sessions.cjs statusline.cjs
readlink ~/.local/bin/codex-as                  # a path in the kit's managed root, .../current/bin/codex-as
codex-as --version                              # coding-agent-kit X.Y.Z (managed main-<full-commit-id>, channel main)
ls -l ~/.pymolrc ~/.pymolrc.py                  # regular files
```

On Windows: `sync-payloads` (PyMOLScripts and awesome-skills) and
`.\dotfiles.ps1 doctor`.

Loopback download fixtures cover a server that stalls after headers and a
trickling body, and empty HTTP 200 responses with the failed-download latch.
Linux PowerShell execution exercises the .NET download path, not native
Windows ACL, process or network behavior; retain native Windows validation
for those platform claims.
