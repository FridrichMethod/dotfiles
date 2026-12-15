"""Select Lab wake times from codex-as. The kit owns all timing and guard decisions."""

import json
import subprocess
import sys


def _unique_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def _parse(data, names):
    obj = json.loads(data.decode("utf-8"), object_pairs_hook=_unique_object)
    if (not isinstance(obj, dict) or obj.keys() != {"version", "accounts"}
            or type(obj["version"]) is not int or obj["version"] != 1
            or not isinstance(obj["accounts"], dict)):
        raise ValueError
    plan = {}
    for name, row in obj["accounts"].items():
        if not isinstance(row, dict) or row.keys() != {"state", "next_at"}:
            raise ValueError
        state, at = row["state"], row["next_at"]
        if at is None:
            if state not in ("idle", "blocked", "unavailable", "error"):
                raise ValueError
        elif type(at) is not int or at <= 0 or state not in ("waiting", "due", "blocked"):
            raise ValueError
        if name in names:
            plan[name] = state, at
    return plan


def _plan(kit, names):
    try:
        result = subprocess.run([kit, "--window-plan"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, check=True, timeout=15)
        return _parse(result.stdout, names)
    except (OSError, subprocess.SubprocessError, ValueError, RecursionError):
        print("check-codex-windows: codex-as --window-plan failed or returned invalid data", file=sys.stderr)
        return None


def _start(kit, name):
    try:
        return subprocess.Popen([kit, "--start-window", name], stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        return None


def reconcile(kit, names, *, run_due=False):
    """Return (next epoch or None, partial failure), or None if the initial query failed."""
    initial = _plan(kit, names)
    if initial is None:
        return None  # No starts were attempted, so it is safe to retry the query.
    plan = initial
    failed = False
    # Launch at most one child per fixed Lab name before waiting for any of them.
    # All children stay in the caller's control group for cancellation.
    starts = {name: _start(kit, name) for name, (state, _) in initial.items() if run_due and state == "due"}
    if starts:
        for name, child in starts.items():
            if child is None or child.wait():
                print(f"check-codex-windows: codex-as --start-window {name} failed", file=sys.stderr)
                failed = True
        updated = _plan(kit, names)
        if updated is None:
            failed = True  # Keep the original deadlines for other accounts.
        else:
            plan = updated
    errors = {name: state for snapshot in (initial, plan) for name, (state, _) in snapshot.items()
              if state in ("unavailable", "error")}
    for name, state in errors.items():
        print(f"check-codex-windows: codex-as reported {state} for {name}", file=sys.stderr)
    deadlines = (at for name, (state, at) in plan.items()
                 if at is not None and not (state == "due" and name in starts))
    return min(deadlines, default=None), failed or bool(errors)
