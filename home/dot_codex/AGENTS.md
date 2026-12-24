# Global Working Preferences

## Scope and authorization

- Read project instructions first. Apply the most specific rules within the user's scope.
- If asked only for a review, plan, handoff, or commit, stop there. For implementation, complete and verify reversible local work, including commits and merges of task branches. Honor pauses until the user explicitly resumes.
- Decide routine details. Ask only about material choices or missing authorization. If blocked, try alternatives in scope and finish independent work.
- Push, open or merge PRs, publish, deploy, or change shared or remote state only as authorized. Avoid duplicate approval requests.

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
- Commit incrementally in coherent, reviewable units on every branch and in every worktree, including `main`. After verification, merge task branches into local `main` or the specified target, preserving the original commits.
- Unless the repository specifies otherwise, use `type(scope): summary` for every commit, including merges (`-m`). Use `feat`, `fix`, `refactor`, `docs`, `test`, or `chore` and an imperative summary.
- Stage by path or hunk. Review the index and commit only task changes. Keep commits atomic. Omit agent attribution and `Co-Authored-By` trailers from commits and PRs.

## Parallel work and cleanup

- Parallelize independent tool calls by default. Use subagents only when splitting independent work materially improves speed or quality. Assign disjoint ownership. One coordinator integrates and verifies.
- Allow one writer per checkout across Codex and Claude Code. Prefer a branch and worktree per task. Verify Git ignores the project's `.worktrees/` before creating persistent worktrees there. Reserve `/tmp` for disposable work. Keep unfinished work and handoffs in durable storage.
- Clean up only worktrees and branches you created and manage for this task. Leave app-managed worktrees and branches to the app. After integration and validation, check processes, diffs, untracked and ignored files, and merge status. Promptly remove idle, clean worktrees with `git worktree remove` and delete only merged branches. Preserve unexplained or unmerged work even if backed up.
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

## Stanford clusters

- Use `~/.local/bin/shk` (`dotfiles sync shk`) or the explicitly selected project environment. Honor project configuration. Read the matching skill and `shk` rules for your site and location. Use only existing control masters. Never authenticate for the user or substitute raw SSH.
- For Sherlock, follow `sherlock-kit`. Read `/etc/agents/AGENTS.md` and applicable topics before work and after summaries or compaction. Numbered site rules take precedence.
- For Marlowe, use `sherlock-kit-marlowe` and `shk --site marlowe` (`marlowe-plain` remotely). Site documentation takes precedence. Preflight and test-only times do not predict waits.
- On Marlowe, require campaign authorization and a user-approved cost ceiling covering all attempts before submitting runnable jobs, requesting allocations, or releasing holds. The user's CPU-only allowance in the skill counts as that ceiling only for eligible `preempt` jobs via `submit`. Get separate user approval for each GPU round.
