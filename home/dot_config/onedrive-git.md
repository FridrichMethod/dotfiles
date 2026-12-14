# Git in OneDrive

OneDrive can sync Git refs, objects, and the index out of order. A successful
fetch or pull does not prove that the local object store is complete. Linked
worktrees share that store and record machine-specific paths.

In the synced tree, limit work to requested file edits, read-only inspection,
and the specific Git writes below. Never run `git pull`, `git commit`,
`git worktree add`, rebase, or garbage collection there. Merge only by the
fast-forwards below. Run tools that create, sync, or rebuild project environments
(including `uv run`, `uv sync`, and installs into `node_modules`) in an independent
clone outside sync. Follow the project's instructions for clone setup.

## Before Git on macOS

A dataless placeholder can block Git. Locate the checkout root by inspecting
parent directories without invoking Git. From that root, check `.git` metadata
without opening file contents. Stop on the first suspect entry or scan error.

```bash
python3 -I -B - <<'PY'
from pathlib import Path
import stat

root = Path(".git")

def check(path):
    info = path.lstat()
    if info.st_flags & getattr(stat, "SF_DATALESS", 0x40000000):
        raise SystemExit(f"Dataless entry: {path}")
    if stat.S_ISDIR(info.st_mode):
        for child in path.iterdir():
            check(child)
    elif path == root or not stat.S_ISREG(info.st_mode):
        raise SystemExit(f"Unexpected Git layout: {path}")
    elif info.st_size and not info.st_blocks:
        raise SystemExit(f"Possible placeholder: {path}")

check(root)
PY
```

If the check fails, run no Git command there. Report the path or error.
An unreadable entry alone does not establish corruption. See recovery below.

## Inspect and prepare

- Use `git --no-optional-locks status --porcelain -uall`. Inspect staged and
  unstaged changes with `git --no-optional-locks diff --cached` and
  `git --no-optional-locks diff`. Timestamps, mode bits, or line endings may
  reflect sync. Check the summary and the content before drawing conclusions.
  Preserve unexplained changes, including whitespace and ignored files.
- Before a Git write and after replacing `.git`, set `core.fileMode=false`,
  `maintenance.auto=false`, and `gc.auto=0` with `git config --local`.
  Keep host paths out of the shared config. Never copy it into a clone.
- For the Bash examples, `main` stands for the verified default branch.
  Confirm the expected branch is checked out and the remote is correct.
  Run steps individually. Stop on unexpected changes or failures.

## Sync an authorized, clean checkout

Check `git count-objects -vH` first. Ask before refetching if packs exceed
about 100 MB. Refetch requests the objects a fresh clone would get. Leave
duplicate packs in place. Local-only objects may still be missing.

```bash
git fetch --refetch --no-auto-maintenance --no-write-commit-graph origin
git fsck --connectivity-only
```

Only `dangling` notices are expected. This checks reachability. Blob contents
remain unverified. For errors see recovery below. Recheck the branch and
confirm status is empty before advancing.

```bash
git -c maintenance.auto=false merge --ff-only --no-autostash --no-overwrite-ignore origin/main
git merge-base --is-ancestor origin/main HEAD
```

If histories diverge, reconcile them only in the independent clone within
the authorized scope. If a local path would be overwritten, preserve it and
resolve the conflict before proceeding.

## Make and return an authorized change

1. Use absolute paths for `ONEDRIVE` (the synced root) and `CLONE` (a new,
   unique local destination outside sync). Keep unfinished work on durable
   storage. A disposable clone may use `/tmp`. Start from the reviewed remote,
   then bring in local commits from the checked synced branch.

   ```bash
   git clone --no-local --branch main -- "$(git -C "$ONEDRIVE" remote get-url origin)" "$CLONE"
   git -C "$CLONE" fetch --no-tags "$ONEDRIVE" refs/heads/main
   git -C "$CLONE" merge --ff-only --no-autostash --no-overwrite-ignore FETCH_HEAD
   ```

2. If carrying over edits made in the synced tree, isolate task changes first.
   Never stage someone else's edits. For task-only paths, stage them there
   with `git add -- <paths>` and save `git diff --cached --binary -- <paths>`
   to a private patch outside sync. In the clone, inspect the patch and run
   `git apply --check --index <patch>` before `git apply --index <patch>`.
   Keep the originals staged until the return. If edits overlap or differ from
   the result, preserve both copies and reconcile them before any fast-forward.
3. Work and validate in the clone. Verify that external environments and
   editable installs import the clone. Commit and integrate on the intended
   branch only as authorized. Record the tested commit ID in `TESTED` with
   `TESTED=$(git -C "$CLONE" rev-parse refs/heads/main)`.
4. Recheck the synced branch, index, and files. Only matching, task-owned
   staged changes may remain for the return. Fetch as a pack.

   ```bash
   git -C "$ONEDRIVE" -c fetch.unpackLimit=1 fetch --no-tags --no-auto-maintenance --no-write-commit-graph "$CLONE" refs/heads/main
   git -C "$ONEDRIVE" fsck --connectivity-only FETCH_HEAD
   ```

   Verify the synced checkout's `FETCH_HEAD` equals `$TESTED` and the current
   `HEAD` is its ancestor. If the branch moved, inspect both histories,
   integrate in the clone if authorized, rerun checks, and repeat the return.

   ```bash
   git -C "$ONEDRIVE" -c maintenance.auto=false merge --ff-only --no-autostash --no-overwrite-ignore "$TESTED"
   git -C "$ONEDRIVE" fsck --connectivity-only
   ```

5. Verify the synced `HEAD` equals the tested commit and review status again.
   Push only if authorized, from the clone before cleanup. Otherwise report
   local commits ahead of the last verified remote tip.
6. Before removing the task clone, verify no process or worktree uses it.
   Check staged, unstaged, untracked, and ignored files, stashes, detached
   HEAD, reflogs, and local branches for unique work. Verify integration with
   `git merge-base --is-ancestor` for each relevant tip. Keep the clone if a
   check fails, work remains, or ownership is uncertain. Follow the usual
   cleanup safeguards.

## Recovery

- If the only errors concern the commit-graph cache, verify and remove only
  the affected `commit-graph` file or `commit-graphs/` directory under
  `.git/objects/info/` using the usual cleanup rules. Rerun the connectivity
  check. Stop and report missing objects, broken links, or any remaining error.
- Replacing `.git` requires explicit authorization and confirmation that no
  unpushed branches, staged work, stashes, or other local-only state will be
  lost. Preserve the original metadata and working files. Prepare a separate
  `git clone --no-checkout` of the verified remote and branch, swap in its
  `.git`, repeat the macOS check where applicable, and restore the local
  settings above. Rebuild only the index with `git reset --mixed HEAD`.
  Recheck connectivity and inspect all differences. Preserve the recovery
  copy until the user confirms the result.
