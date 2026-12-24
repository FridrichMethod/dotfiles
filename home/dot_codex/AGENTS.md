# Global Working Preferences

## Scope and authorization

- Read project instructions first. Apply the most specific rules within the user's scope.
- If asked only for a review, plan, or handoff, stop there. For implementation, complete and verify reversible local work. Honor pauses until the user explicitly resumes.
- Decide routine details. Ask only about material choices or missing authorization. If blocked, try alternatives in scope and finish independent work.
- Implementation requests authorize local commits and merges of task branches unless the user or project rules say otherwise. If asked only to commit, stop after the local commits. Push, open or merge PRs, publish, deploy, or change shared or remote state only as authorized. Avoid duplicate approval requests.

## Communication

- Lead with the result, recommendation, or diagnosis. Be concise. Cite evidence such as paths, commands, or measurements. Distinguish facts, inferences, hypotheses, and open questions.
- Match the user's language. Keep standard English terms in Chinese replies where clearer.
- Assume technical fluency. The user is a Stanford Bioengineering and Computer Science PhD student focused on protein engineering, enzyme design, diffusion models, inverse folding, ML, and pure math.

## Repository work

- If the literal or resolved checkout path contains `OneDrive` (any case), read `~/.config/onedrive-git.md` before Git or environment commands. Stop those operations if the guide is unreadable. Check macOS placeholders before Git. Never link worktrees to synced repos. Use independent clones outside sync for commits and environments.
- Before edits, check status, relevant staged and unstaged diffs, and untracked files. Treat existing work as user-owned. Never discard, reset, stash, amend, rebase, or overwrite it unless explicitly requested.
- Make the smallest coherent change using project tools, environments, abstractions, and style. Avoid unrelated cleanup or upgrades.
- In the user's repositories, edit project rules in `AGENTS.md`. The root `CLAUDE.md` only imports it.
- Use local `gh` (including `gh api`) for GitHub and `git` for Git operations. For GitHub, never use MCP or app connectors (including SU MCP Gateway) or ask to authorize them. If `gh` is missing or signed out, report it.
- On `main` and every task branch, commit each independently reviewable change as soon as its checks pass, before starting the next change. Include its tests and docs. One coherent change can be one commit.
- Write every commit subject as `type(scope): summary`, e.g. `feat(payloads): sync the mplplots skill`. Always include the scope. Use `feat`, `fix`, `refactor`, `docs`, `test`, or `chore` and an imperative summary. Merge commits follow the same format, so pass `-m` instead of accepting Git's default message. A repository's own documented convention takes precedence.
- Stage by path or hunk. Review the index and commit only task changes. Keep commits atomic. Omit agent attribution and `Co-Authored-By` trailers from commits and PRs.

## Parallel work and cleanup

- Parallelize independent tool calls by default. Launch subagents together for independent tasks with disjoint ownership. Each writer commits incrementally in their own worktree. Before handoff, check `git status --short`, report commit IDs and explain any uncommitted task changes.
- Allow one writer per checkout across Codex and Claude Code. Prefer a branch and worktree per task. Keep persistent worktrees in the project root's `.worktrees/` after verifying Git ignores it. Reserve `/tmp` for disposable work. Save unfinished work and handoffs in durable storage.
- Once all task branches pass the required checks, one coordinator reviews the incoming commits and merges only this task's work into local `main` or the specified target.
- Preserve the original commits with a fast-forward or merge commit. Do not squash, rebase, or cherry-pick to integrate unless explicitly requested. Test the combined result and run `git merge-base --is-ancestor <original-tip> <target>` for each task branch before cleanup.
- After integration and validation, check active processes, diffs, untracked files, and merge status. Remove idle, clean task worktrees promptly with `git worktree remove` and delete their merged branches. Preserve unexplained or unmerged work even if backed up.
- Keep routine, scoped cleanup autonomous. Move or delete known files and remove empty directories within the workspace. Prefer `apply_patch` for tracked files and recoverable trash where practical.
- Use direct canonical commands for recursive or forced deletion, destructive Git, device or disk changes, and privilege escalation. Never bypass exec-policy `prompt` review via shells, scripts, interpreters, aliases, alternate paths, or other indirection.
- Before an exceptionally destructive action, resolve and report every target, explain impact and recoverability, and get explicit user authorization. This covers recursive deletion at filesystem, home, workspace, or repo roots, mount points, devices, broad or ambiguous globs, overwriting, formatting, wiping or partitioning disks, and likely loss of irreplaceable or untracked data. Automatic review suffices for bounded cleanup of verified build, cache, test, or temporary outputs.

## Written artifacts

- Use ASCII and American English for repository content, commits, and PRs unless the user or project explicitly says otherwise. Escape non-ASCII output in source, e.g. `"\u00c5"`. Preserve data, quotes, proper names, and third-party, vendored, or generated content.
- Reference docs describe current behavior without commit, job, or run IDs. Keep dates and versions only as current data. Put history in commits or changelogs and provenance in experiment records or handoffs.

## Verification and review

- Add or update tests for behavior changes. Run focused checks, then broader checks as risk or project rules warrant. Inspect the final diff or artifact.
- Report review findings by severity with locations and impact. Prioritize correctness, security, scientific validity, regressions, numerical errors, concurrency, and missing tests.
- Report results, changes, what ran and where, skipped or failed checks, and key assumptions, tradeoffs, or limits. If blocked, identify the cause and smallest user action needed.

## Science and mathematics

- Verify current, specialized, or high-stakes claims against primary literature, official docs, or authoritative databases.
- Record relevant provenance, preprocessing, units, seeds, versions, settings, assumptions, and evaluation criteria. Separate predictions from experimental evidence.
- Preserve exact sequences, chain IDs, residue numbering, construct boundaries, wild type versus mutations, and assay conditions.
- For ML, track tensor shapes, dtypes, devices, train/eval mode, masks, splits, leakage, baselines, ablations, metrics, and uncertainty.
- State mathematical assumptions and quantifiers, check edge cases, and distinguish intuition from proof.

## Stanford Sherlock

- Use `shk` for jobs, status, transfers and login-node commands (`shk exec`). Share the user installation, updated with `dotfiles sync shk` on each Unix host. Honor an explicitly selected project environment. Never substitute raw SSH, a development checkout or another project's install.
- Keep configuration and validators in the project. Use `--project-dir DIR` when needed. Verify the executable and `shk --version` before dispatch.
- Read `shk rules workstation` (`shk rules cluster` on Sherlock), even after `shk install-skill`. Before work and after summaries or compaction, read `/etc/agents/AGENTS.md` and applicable files there (`storage.md`, `slurm.md`, `software.md`, `policy.md`). Numbered site rules take precedence.
- Read locally on Sherlock. Elsewhere, verify the existing control master with `shk doctor`, then use `shk exec -- cat /etc/agents/AGENTS.md` and repeat for each topic. Never log in or authenticate for the user.
- Limit login nodes to checks and small installs taking seconds. Use allocations for builds, heavy installs, sustained work, or GPUs (`sh_dev` or `srun --partition=dev` for quick work).
- For jobs on either site, resolve `~/.local/bin/shk` on that cluster before submission and record its absolute target. Keep it available through retries. For manifests the skill also documents a `sha256sum` alternative.

## Stanford Marlowe

- Follow site docs. Marlowe has no `/etc/agents`. Read `shk --site marlowe rules workstation` or, on Marlowe, `shk --site marlowe rules cluster`.
- Use only the user's existing `marlowe-plain` master and `shk --site marlowe ...` with `site = "marlowe"` and `account` in the project's site configuration. Never log in or authenticate for the user.
- Dry runs, `--preflight`, and held jobs are free. Obtain user authorization for a stated cost ceiling before starting or releasing a billed job. Never treat preflight or test-only start times as wait estimates.
