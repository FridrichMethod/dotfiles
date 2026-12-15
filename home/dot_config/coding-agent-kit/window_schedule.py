"""One Lab decision per event. Only the operator's explicit --enable installs user units."""

from datetime import datetime, timezone
import importlib.util
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time


WATCH = "dotfiles-codex-windows.path"
ALARM = "dotfiles-codex-alarm.timer"
EVENTS = ".local/state/coding-agent-kit/guard/window-events"
OWNER = "# Managed by check-codex-windows\n"
RECOVERY = b"# One retry after a failed plan query\n"
UNITS = {
    WATCH: OWNER + f"""[Unit]
Description=Watch for changed Codex window times
Wants=dotfiles-codex-windows.service dotfiles-codex-alarm.path {ALARM}

[Path]
PathExists=%h/{EVENTS}/pending

[Install]
WantedBy=default.target
""",
    # Keep watching the policy even while the planner is waiting for Codex.
    "dotfiles-codex-alarm.path": f"""[Unit]
Description=Notify the Codex planner of configuration changes
PartOf={WATCH}

[Path]
PathChanged=%h/.config/coding-agent-kit/config.toml
""",
    "dotfiles-codex-windows.service": f"""[Unit]
Description=Check due Codex accounts and select the next alarm
PartOf={WATCH}

[Service]
Type=oneshot
UMask=0077
TimeoutStartSec=240
ExecStart=/bin/bash "%h/.local/bin/check-codex-windows" --event
""",
    ALARM: f"""[Unit]
Description=Wake at the next Codex deadline or on a clock change
PartOf={WATCH}

[Timer]
OnClockChange=yes
AccuracySec=1s
""",
    # Activating a running oneshot is a no-op. Leave a marker for the path unit instead.
    "dotfiles-codex-alarm.service": f"""[Unit]
Description=Notify the Codex window planner
PartOf={WATCH}

[Service]
Type=oneshot
UMask=0077
ExecStart=/usr/bin/python3 -I -B -S "%h/.config/coding-agent-kit/window_schedule.py" --signal
""",
}


def control(*args):
    result = subprocess.run(["/usr/bin/systemctl", "--user", *args], stdin=subprocess.DEVNULL,
                            env=dict(os.environ, TZ="UTC", LC_ALL="C"), text=True,
                            stdout=subprocess.PIPE if args[0] == "show" else None,
                            timeout=30, check=False)
    if args[0] == "is-active" and result.returncode in (3, 4):
        return False
    result.check_returncode()
    return result.stdout if args[0] == "show" else True


def directory(path, *, private=False):
    info = path.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022
            or private and stat.S_IMODE(info.st_mode) != 0o700):
        raise ValueError(f"unsafe directory {path}")
    return path


def child(parent, name):
    path = parent / name
    path.mkdir(mode=0o700, exist_ok=True)
    return directory(path)


def contents(path):
    """Only inspect a small, local, unshared regular file. Never adopt an existing link."""
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
            or info.st_mode & 0o022 or info.st_size > 4096):
        raise ValueError(f"unsafe file {path}")
    return path.read_bytes()


def signal_event(events):
    """Coalesce with any notification the kit has already published."""
    marker = directory(events, private=True) / "pending"
    try:
        fd = os.open(marker, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except FileExistsError:
        return
    os.close(fd)


def check_marker(events, *, consume=False):
    marker = directory(events, private=True) / "pending"
    data = contents(marker)
    if data is not None:
        if data:
            raise ValueError("unexpected data in the window change marker")
        if consume:
            marker.unlink()


def unit_files(home):
    folder = child(child(directory(home / ".config"), "systemd"), "user")
    missing = {}
    for name, text in UNITS.items():
        path = folder / name
        current = contents(path)
        if current is None:
            missing[path] = text
        elif current != text.encode("ascii"):
            raise ValueError(f"review existing unit {path} before continuing")
    return missing


def calendar(*, stopping=False):
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", ""))
    if not runtime.is_absolute():
        raise ValueError("a user session with XDG_RUNTIME_DIR is required")
    folder = child(child(directory(runtime, private=True), "systemd"), "user")
    dropins = child(folder, ALARM + ".d")
    # A same-named persistent drop-in takes precedence over a runtime one.
    if not stopping:
        persistent = Path(os.environ["HOME"]) / ".config/systemd/user" / dropins.name
        if (persistent.is_symlink() or any(persistent.glob("*.conf"))
                or any(p.name != "next.conf" for p in dropins.glob("*.conf"))):
            raise ValueError(f"review conflicting drop-ins for {ALARM}")
    return dropins / "next.conf"


def publish(path, data):
    if data is None:
        path.unlink(missing_ok=True)
        return
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with tmp:
            tmp.write(data)
        os.replace(tmp.name, path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def read_calendar(path):
    old = contents(path)
    if old is not None and not re.fullmatch(rb"\[Timer\]\nOnCalendar=@[1-9][0-9]*\n", old.removeprefix(RECOVERY)):
        raise ValueError(f"review existing timer settings {path} before continuing")
    return old


def loaded(manager, target):
    """When the manager was interrupted, a matching file can still need a reload."""
    state = manager("show", "-p", "NeedDaemonReload", "-p", "SubState", "-p", "NextElapseUSecRealtime", ALARM)
    if "SubState=waiting" not in state.splitlines() or "NeedDaemonReload=no" not in state.splitlines():
        return False
    if target is None:
        return "NextElapseUSecRealtime=" in state.splitlines()
    stamp = datetime.fromtimestamp(target, timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    return any(line.startswith("NextElapseUSecRealtime=") and line.endswith(stamp) for line in state.splitlines())


def arm(path, target, manager, *, stopping=False, recovery=False):
    """Change only our runtime drop-in. A single absolute calendar date has no weekly repeat."""
    old = read_calendar(path)
    new = f"[Timer]\nOnCalendar=@{target}\n".encode("ascii") if target is not None else None
    if recovery:
        new = RECOVERY + new
    if old == new and (stopping or loaded(manager, target)):
        return
    if old != new:
        publish(path, new)
    try:
        manager("daemon-reload")
        if not stopping:
            manager("restart", ALARM)
    except (OSError, subprocess.SubprocessError):
        # A failed reload must not look like an already-armed date at the next event.
        if not stopping and contents(path) == new:
            publish(path, old)
        raise


def command(mode, names, reconcile, manager=control, clock=time.time):
    home = Path(os.environ["HOME"])
    if not home.is_absolute():
        raise ValueError("HOME must be absolute")
    kit = home / ".local/bin/codex-as"
    events = home / EVENTS
    watch_file = home / ".config/systemd/user" / WATCH
    if mode == "--signal":
        signal_event(events)
        return 0
    if mode in ("--plan", "--enable"):
        result = reconcile(kit, names)
        if result is None:
            return 1
        target, failed = result
    if mode == "--plan":
        print("Next target " + datetime.fromtimestamp(target, timezone.utc).isoformat()
              if target is not None else "No known target")
        return int(failed)
    if mode == "--enable":
        # A readable plan can contain a failing account beside healthy ones.
        read_calendar(calendar())
        missing = unit_files(home)
        was_active = manager("is-active", "--quiet", WATCH)
        if was_active and watch_file in missing:
            raise ValueError(f"an unmanaged {WATCH} is active")
        directory(events.parent, private=True)
        events.mkdir(mode=0o700, exist_ok=True)
        check_marker(events)
        for path, text in missing.items():
            with path.open("x", encoding="ascii") as stream:
                os.fchmod(stream.fileno(), 0o600)
                stream.write(text)
        manager("daemon-reload")
        manager("enable", "--now", WATCH)
        if was_active:
            signal_event(events)
        return 0
    if mode == "--disable":
        # Stopping delivery must not depend on an updated kit or auxiliary unit templates.
        watch = contents(watch_file)
        if watch is None:
            if manager("is-active", "--quiet", WATCH):
                raise ValueError(f"watch definition missing but still active. Review systemctl --user stop {WATCH}")
            return 0
        if not watch.startswith(OWNER.encode("ascii")):
            raise ValueError(f"refusing to disable an unrelated {WATCH}")
        manager("disable", "--now", WATCH)
        if events.exists():
            check_marker(events, consume=True)
            events.rmdir()
        arm(calendar(stopping=True), None, manager, stopping=True)
        return 0
    if mode != "--event":
        raise ValueError("unknown window scheduling option")
    if not manager("is-active", "--quiet", WATCH):
        return 0
    # Never clear the marker on exit. A write during the request must survive for the next pass.
    try:
        check_marker(events, consume=True)
        if not (contents(watch_file) or b"").startswith(OWNER.encode("ascii")):
            raise ValueError(f"missing or foreign watch definition {WATCH}")
    except (ValueError, OSError):
        # Do not let an unreadable PathExists marker trigger a tight loop.
        manager("--no-block", "stop", WATCH)
        raise
    path = calendar()
    previous = read_calendar(path)
    result = reconcile(kit, names, run_due=True)
    if result is None:
        # Only an initial query failure can get a recovery check. Keep a live deadline
        # or an exhausted retry. The flag travels with the date, even through reloads.
        now = int(clock())
        if previous is None or (not previous.startswith(RECOVERY) and int(previous.split(b"@")[1]) <= now):
            arm(path, now + 90, manager, recovery=True)
        return 1
    target, failed = result
    # A successful query supersedes its recovery, even if a subsequent launch failed.
    if target is not None or not failed or (previous or b"").startswith(RECOVERY):
        arm(path, target, manager)
    if target is not None and target <= clock():
        # systemd skips calendar dates in the past, including one crossed during daemon-reload.
        signal_event(events)
    return int(failed)


def reconcile(*args, **kwargs):
    # Loading the kit adapter must not prevent disabling delivery or acknowledging an event.
    module = Path(__file__).resolve().with_name("window_plan.py")
    spec = importlib.util.spec_from_file_location("window_plan", module)
    planner = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(planner)
    return planner.reconcile(*args, **kwargs)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        sys.exit(command(sys.argv[1], tuple(sys.argv[2:]), reconcile))
    except (OSError, ValueError, subprocess.SubprocessError, ImportError, IndexError, KeyError) as error:
        print(f"check-codex-windows: {error}", file=sys.stderr)
        sys.exit(1)
