# AI configuration

## Modify templates

The source has `home/dot_claude/modify_private_settings.json` and
`home/dot_codex/modify_private_config.toml`. They use chezmoi's
`chezmoi:modify-template` directive, have no `.tmpl` suffix, read the portable
policy raw with a source-relative `include` of `home/.policy/claude-settings.json`
and `home/.policy/codex-config.toml` (a dot-directory chezmoi never deploys), and
let chezmoi write private regular files. They run inside chezmoi with its
builtin JSON and TOML functions, so deployment needs no other tool.

Claude merges objects recursively, portable leaves winning and arrays
replaced wholesale, including empty arrays. Local model, additionalDirectories
and unknown live fields survive. Portable model is forbidden; allow/ask are
required string arrays and deny is a string array when present. Removing a
portable key does not delete a live-only key.

The portable `modelSettings` keeps the auto-compact window on `"auto"` (the
window Claude Code tunes for each model, near 400k tokens for these) for each
current 1M-context model: Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.2 and
Fable 5.1, keyed by canonical model name. `/autocompact` saves a size
under the same per-model key in `~/.claude/settings.json`, so the next login
update stops at that file until it is [reconciled](#reconciling-an-owned-key).
The merge leaves each host's per-model `effortLevel` beside it. A model left
out falls back to the host's own choice, which is `"auto"` unless set there;
add a new 1M-context model when it ships. Whether a host has answered the
auto-compact notice is host state outside `settings.json`, so each host may
show that notice once.

The JSON parser is builtin `jq "fromjson"` on raw text. Its `json.Number`
values pass unchanged through object merge and serialization, retaining large
integers, long decimal fractions, signed zero and extreme exponents. Do not
substitute `fromJson`, which can coerce these values. Duplicate keys use the
parser's last-value-wins rule. Invalid UTF-8 and unpaired surrogate escapes can
become U+FFFD in that parser; the transform conservatively rejects U+FFFD
in all parsed keys/strings before writing. This also rejects otherwise valid
intentional U+FFFD. Valid Unicode and surrogate pairs remain supported.
Empty/whitespace live JSON initializes an object; malformed, trailing or
non-object JSON fails.

Codex applies only the typed owned paths listed below.
`home/.chezmoidata/codex-policy.json` contains paths/types only;
`tests/test_chezmoi_codex.py` pins it to a frozen list (20 owned paths with
types) and requires the portable TOML's leaves to be exactly the owned paths
with those types. The template reads
that manifest literally; local template data cannot expand ownership. Unknown
portable fields do not become policy. Every existing ancestor must be a table
before assignment. Quoted dotted keys, literal `"*"`, int64, unknown tables and
arrays of tables retain their TOML types without a JSON round trip.

TOML local date, local time and local datetime are explicitly unsupported by
this transform: v2.74.0 can shift their wall values, and Windows `TZ=UTC` is not
a fix. A recursive type guard rejects these values anywhere in either
input, including arrays and unowned fields, before changes
are emitted. The affected target remains byte-identical. Offset timestamps are
supported. Physical CRLF is normalized to LF before parsing, matching
the tested multiline basic/literal-string consumer semantics; explicit `\r\n`
escapes retain CRLF values. Empty TOML is valid. Malformed TOML, missing required
policy or invalid types fail without replacing the affected target.

Changed output is canonical JSON/TOML. After all validation and
transformation, each modify compares the result with an independently parsed
original using typed equality: Claude after both JSON parses, the
permission and portable-model checks, the U+FFFD guard and the merge; Codex
after all TOML validation and ownership transformations. An equal result returns
the original input bytes, preserving application formatting (Claude Code's
insertion-ordered JSON, Codex comments and layout) and avoiding a conflict caused
only by reserialization. Empty or whitespace-only Claude input is never kept.
A different result uses chezmoi's sorted-key JSON or TOML serialization; layout and
comments can then change. Object key order is ignored, but array order, value
types and JSON number spelling are not, so `1` and `"1"` or `1.0` still rewrite.
A Claude no-op also keeps duplicate live keys whose last value already
matches. This is a conservative equality check, not a new parser or formatting
engine. Second apply converges. `private_` normally produces Unix 0600;
stricter or read-only existing modes and actual Windows ACLs need a private
review of their own before the first apply. An administrative synthetic ACL is
not that review. Neither failures nor conflict refusal promise a whole-home
transaction.
Exit status matters even when stderr is empty; routine apply must retain
`--mode=file --less-interactive --no-tty --error-on-conflict --force=false`, closed stdin
and no blanket force.

File apply/update also passes `--exclude=dirs`; plain apply can change
existing shared-directory permissions. The operator prepares only inspected
missing parents using the directory-only, nonrecursive apply of
[Preparing missing parents](bootstrap.md#preparing-missing-parents). A later
update requiring another parent fails until that preparation is done; Git and
earlier files may already have changed. Review the local umask (Fresh home by
hand seeds `umask = 0o077`) and existing private-parent modes separately.

A fresh state database provides no first-apply ownership guard: ordinary
apply can replace a preexisting foreign symlink. Inspect exact owners and keep
private snapshots before a first apply ([Fresh home by hand](bootstrap.md#fresh-home-by-hand)
stops on a link at any managed path and copies each regular file it
replaces). A target first added upstream later is protected by
less-interactive mode, which refuses an existing target without a recorded
baseline. The updater refuses missing or empty persistent state. Maintenance
blocks dotfiles updates and explicit payload runs. Failed apply keeps
ownership; removing a guard requires inspected recovery
([Lost state](updates.md#lost-state)).

Apply, update and the modify templates write nothing back to the source.
Do not import an entire application directory or use normal apply as source
cleanup. To change portable policy, edit `home/.policy/`, inspect a
nonsecret targeted chezmoi diff and apply. For live-only edits, use the
application's file/editor and review the resulting diff; do not `add` a
mutable target over its modify template.

## Merge ownership

Codex ownership and required types live in
`home/.chezmoidata/codex-policy.json`, which the Codex modify template reads literally
(paths and types only, no values). The current owned fields are:

| TOML path | Owned required keys |
| --- | --- |
| Top level | `model`, `model_context_window` (positive integer), `model_reasoning_effort`, `plan_mode_reasoning_effort`, `personality`, `default_permissions`, `approval_policy`, `approvals_reviewer`, `project_doc_fallback_filenames` |
| `features` | `network_proxy`, `memories` |
| `features.multi_agent_v2` | `max_concurrent_threads_per_session` (positive integer) |
| `permissions.workspace-net` | `description`, `extends` |
| `permissions.workspace-net.network` | `enabled`, `allow_local_binding` |
| `permissions.workspace-net.network.domains` | `"*"` |
| `memories` | `generate_memories`, `use_memories` |
| `tui` | `status_line` (ordered string array) |

The shared `model_context_window` requests 1,000,000 tokens. Codex caps the
window at the selected model's catalog maximum. Use `/status` to see the
usable window for a session. The auto-compaction threshold stays local.

The shared status line includes the cumulative session token total and
Codex's built-in estimated thread cost item. Codex CLI 0.166.0 exposes cost only for
Enterprise workspaces and omits it when unavailable. `context-used` reports
context window occupancy, independently of cumulative tokens. Other `tui`
settings, including colors, theme and onboarding state, remain local.
`/statusline` edits the live layout. A live edit of any owned key stops the
nonforce login update at `~/.codex/config.toml` until it is
[reconciled](#reconciling-an-owned-key).

`features.multi_agent_v2.max_concurrent_threads_per_session` caps the agent
threads open at once in one Codex session, the root agent included; Codex's
own default is 4. The owned type is a positive integer because Codex refuses
a configuration with 0. This key takes precedence over
`agents.max_concurrent_threads_per_session`, which counts subagents only and
stays local. When Ultra reasoning is selected with a cap of 8 or more, the
Codex TUI warns that the concurrent subagents can increase usage quickly. The
feature flag itself stays local and belongs inside this table as `enabled`;
the bare boolean form `features.multi_agent_v2 = true` makes an owned ancestor
a non-table, so the template refuses it and leaves the target unchanged until
the flag moves into the table. The deprecated `features.multi_agent` flag is
not owned: it only controls the V1 fallback for models that select no subagent
version, its default is already on, and Codex logs a deprecation error while
the key is set, so delete any live copy instead of setting it.

Portable values replace these paths only; other live keys and tables are
retained, with the serialization described above. Unknown portable keys
are not silently deployed as shared policy.

Codex hooks are host runtime state; the modify template leaves them in place
like any other unowned field.

## Transcript retention

Claude Code and Codex keep local transcripts for 90 days after their last
change. Claude Code does this natively: the portable `cleanupPeriodDays` is
90, and Claude Code deletes older transcripts when it starts. Codex has no
retention setting, so on Unix roles dotfiles deploys `~/.codex/hooks.json`
(`home/dot_codex/hooks.json`, a plain owned file) with one async
`SessionStart` hook that runs the coding-agent-kit helper
`prune-codex-sessions.cjs` with `days: 90`. At most once a day, in the
background, the helper runs `codex delete --force` for each session whose
rollout is older than that; the helper's
[documentation](https://github.com/FridrichMethod/coding-agent-kit/blob/main/docs/helpers.md#codex-session-cleanup)
covers its state, log and limits. The hook command does nothing until the kit
installs the helper. Run `sync-payloads kit` to update it from `main`.

Codex runs the hook only once it is trusted: the first session on each host
after deployment shows "Hooks need review", and "Trust all" records the
hook's hash under `[hooks.state]` in the live `~/.codex/config.toml`, which
the modify template leaves in place. A changed hook command needs another
review. Keep both retention values equal when changing one.

Codex rules deploy as an opaque, authoritative ordinary file: the plain source
`home/dot_codex/rules/portable.rules`; siblings such as `default.rules` are untouched.

## Reconciling an owned key

Dotfiles owns the portable Claude leaves of `home/.policy/claude-settings.json`
and the Codex paths listed above; `tui.status_line` is owned too. When a live
owned value differs from the last applied one, the nonforce login update stops
at that file and later targets stay stale. Causes: a local UI choice (Codex
`/statusline`, a persisted model or effort), or a Codex app-server that
started just before the update and wrote its in-memory copy of
`~/.codex/config.toml` back. That race does not depend on the key: any commit
that changes rendered Codex config can meet it, on every host where Codex
app-servers run, Marlowe included.

Reconcile one file, never with a routine force:

1. Stop or let idle the Codex app-servers on that host, including those started
   by a remote desktop client on another machine.
2. Privately compare the live file with `chezmoi cat` of the target under the
   full argument set (`home_cz cat TARGET` from the clone); record only the
   differing key names.
3. Back up the file privately with its mode and owner.
4. If a differing value is a deliberate local choice, change the tracked
   portable value through a reviewed commit, or accept the portable value.
5. Apply only that target with the full argument set, `--exclude=dirs` and
   `--force` (`home_cz apply --exclude=dirs --force TARGET`).
6. Verify an empty status, a file equal to its target, and unchanged mode and
   owner; then restart the app-servers stopped in step 1.

Before rolling out a commit that changes rendered `~/.codex/config.toml`, ask
the user to quit Codex desktop apps that connect to the target hosts, and check
each host's status for that file after its first login update.

## Codex override precedence

Codex uses the first nonempty global guide in its active `CODEX_HOME`,
checking `AGENTS.override.md` before `AGENTS.md`. Dotfiles deploys
[`~/.codex/AGENTS.md`](../home/dot_codex/AGENTS.md). See
[instruction discovery](https://learn.chatgpt.com/docs/agent-configuration/agents-md).

## Shared OneDrive procedure

Both global guides direct agents to read [Git in OneDrive](../home/dot_config/onedrive-git.md)
only for OneDrive paths, before invoking Git or environment tools. The
procedure is a plain file at `~/.config/onedrive-git.md` on every role.
It has no automatic import. If it is unavailable, stop the affected operations.

Before rollout, check for an unmanaged file at that path on each host.
On Windows the file inherits the existing user profile's `.config` ACL.
Verify that untrusted users cannot write there. Follow the
[new target procedure](updates.md#new-targets) if inheritance is too broad.

## No third-party instructions under ~/.claude

The global `CLAUDE.md` is the only cross-host guide loaded automatically for
Claude. No host should hold `~/.claude/AGENTS.md` or third-party Markdown
under `~/.claude/rules/`: Claude Code loads `~/.claude/rules/**/*.md` into
sessions (a file with `paths:` frontmatter when a matching file is touched),
and with `claude-md-and-agents-md` it also loads `~/.claude/AGENTS.md` next to
the global `CLAUDE.md`. An installer that copies a plugin's rules, agents and
commands into `~/.claude` itself, as everything-claude-code's own installer
does, therefore injects unreviewed instructions that conflict with the global
guide (pushing without authorization, an 80% coverage floor, unconditional
delegation) and shadows slash commands such as `/code-review`. Use
such a plugin through the plugin system, which loads no plugin-bundled rules;
adopt a rule worth keeping into the global `CLAUDE.md` and Codex `AGENTS.md`
after review.

## Permission policy rationale

The portable Claude arrays intentionally reserve ask for sudo and deny for the
irrecoverable extremes listed in AGENTS.md. In auto mode an ask rule prompts a
person even when a hook would allow the command, so broad ask rules would remove
commands from classifier review. Ordinary rm, recursive rm, git clean and npx
therefore remain classifier decisions, not portable allow/ask rules.

The classifier has built-in checks for critical paths, including root, its
direct children, HOME, the working directory and parents, directory-wide globs
and Windows drive roots. An allow rule or hook cannot approve these paths;
this also applies inside command/process substitutions. Claude inspects Git
status before work-discarding commands. Denials appear under /permissions,
Recently denied (retry with r); auto mode pauses after 3 consecutive or 20 total
blocks. Keep the literal $defaults entries when tuning autoMode prose so the
built-in allow/soft_deny lists remain included.

`autoMode.environment` gives the classifier shared context after its own
`$defaults`: the research work, the protected default branches, and the lab
workstation and both clusters as multi-user hosts whose other accounts are not
to be touched. The array replaces each host's list wholesale, so it holds only
statements true on every host and names no other account or host-local limit.

With classifyAllShell enabled, Bash allow rules are suspended in auto mode.
Protected-path writes are checked before allow rules even outside that mode.
Adding a shell allow pattern cannot fix a classifier false positive or grant
permission to loosen live .claude settings. A person applies those changes.

### Cluster access

Use the [shared shk installation](payloads.md#sherlock-kit) or the explicitly
selected project environment. Keep configuration in the project. Follow
`sherlock-kit` for Sherlock and `sherlock-kit-marlowe` for Marlowe, including
the site's rules and submission checks. Use `shk` for jobs, status and
transfers, and `shk exec` for login-node commands over an existing control
master. Never authenticate for the user.

Marlowe requires campaign authorization. From a workstation, keep CPU work
local when it fits. For eligible CPU-only `preempt` jobs through
`shk --site marlowe submit`, the user's
[standing allowance](https://github.com/FridrichMethod/sherlock-kit/blob/main/docs/marlowe-policy.md#owner-choices)
supplies the cost ceiling. Check both the limit per job or array element
and the task total across all attempts. This allowance excludes `srun`,
`salloc` and GPUs. Obtain explicit approval of a ceiling for other billed
work and for each GPU round. Include planned retries in that ceiling.

The permission arrays allow `Bash(shk *)`, `Bash(.venv/bin/shk *)` (also written
`./.venv/bin/shk`) and `Bash(python -m sherlock_kit *)`; `uv run shk` and
other paths match none. Like every shell allow rule, the shk rules are
suspended in auto mode, so the classifier still reviews each shk call, billed
Marlowe submissions included; they apply in the other modes.

`ssh` to every host, the cluster aliases `sherlock-plain`, `marlowe-plain` and
`sherlock-dtn` included, stays in allow (`Bash(ssh *)`) with no ask rule, as do
scp and rsync, so no rule makes a raw ssh to a login node prompt a person; in
auto mode the classifier reviews it like any other shell command. The Codex
rules hold no ssh rule either. Codex has no shk allow rule: portable rules
grant no allow, and an allow decision would run the command outside the
sandbox without review.

### Broad allow patterns

Broad allow patterns for network transfers, code loaders, package installers
and remote-mutating Git/GitHub operations are a deliberate, reviewed part of
the policy for the current host threat model. Narrower argument-anchored
alternatives, such as host-limited curl and in-tree requirements-only pip
installs, are the option to weigh if that threat model changes; adopting them
is a host threat-model decision, not authorization for unrelated policy
changes.
