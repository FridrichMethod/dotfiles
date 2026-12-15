"""Lab wake scheduling with a synthetic home, clock, kit and user manager."""

import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "home/dot_config/coding-agent-kit/window_schedule.py"
BATCH = ROOT / "home/dot_local/bin/executable_check-codex-windows"
WATCH = "dotfiles-codex-windows.path"
ALARM = "dotfiles-codex-alarm.timer"
NAMES = ("ayting", "lc1113", "stanford", "szdai", "zihanz")
NOW = 1_800_000_000


@unittest.skipIf(os.name == "nt", "Linux user manager")
class Schedule(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="codex wake ")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.runtime = self.home / "run"
        self.guard = self.home / ".local/state/coding-agent-kit/guard"
        self.units = self.home / ".config/systemd/user"
        self.events = self.guard / "window-events"
        self.pending = self.events / "pending"
        self.calendar = self.runtime / "systemd/user" / (ALARM + ".d") / "next.conf"
        self.kit = self.home / ".local/bin/codex-as"
        for directory in (self.runtime, self.guard, self.kit.parent, self.home / ".config"):
            directory.mkdir(mode=0o700, parents=True)
        self.assertTrue(SOURCE.is_file(), "missing Lab scheduling adapter")
        spec = importlib.util.spec_from_file_location("lab_schedule", SOURCE)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.active = False
        self.calls = []
        self.actions = []
        self.now = NOW
        self.next = NOW + 3600
        self.failed = False

    def control(self, *args):
        self.calls.append(args)
        if args[0] == "show":
            current = self.calendar.read_text().split("@")[1].strip() if self.calendar.exists() else ""
            return "SubState=waiting\nNeedDaemonReload=no\nNextElapseUSecRealtime=" + (
                time.strftime("%a %Y-%m-%d %H:%M:%S UTC", time.gmtime(int(current))) if current else "")
        if args[0] == "enable":
            self.active = True
        elif args[0] == "disable":
            self.active = False
        elif args[0] == "is-active":
            return self.active
        return True

    def plan(self, kit, names, *, run_due=False):
        self.assertEqual((Path(kit), tuple(names)), (self.kit, NAMES))
        self.actions.append(run_due)
        return self.next, self.failed

    def invoke(self, mode, plan=None, control=None):
        with patch.dict(os.environ, {"HOME": str(self.home), "XDG_RUNTIME_DIR": str(self.runtime)}, clear=True):
            return self.module.command(mode, NAMES, plan or self.plan, control or self.control, lambda: self.now)

    def enable(self):
        self.assertEqual(self.invoke("--enable"), 0)
        self.assertTrue(self.active)
        self.assertIn(("enable", "--now", WATCH), self.calls)
        self.assertEqual(self.events.stat().st_mode & 0o777, 0o700)
        self.assertNotIn(True, self.actions)
        self.actions.clear()
        self.calls.clear()

    def test_offline_plan_and_inactive_events_cannot_schedule_or_spend(self):
        self.assertEqual(self.invoke("--plan"), 0)
        self.assertEqual(self.actions, [False])
        self.assertEqual(self.calls, [])
        self.assertFalse(self.units.exists())
        self.assertFalse(self.events.exists())
        self.assertFalse(self.calendar.exists())
        self.assertFalse(self.invoke("--event"))
        self.assertNotIn(True, self.actions)
        self.assertFalse(self.events.exists())

    def test_first_login_deadline_change_unchanged_and_idle(self):
        self.enable()
        self.assertEqual(self.invoke("--event"), 0)
        self.assertEqual(self.actions, [True])
        self.assertEqual(self.calendar.read_text(), "[Timer]\nOnCalendar=@1800003600\n")
        self.assertIn(("daemon-reload",), self.calls)
        self.assertIn(("restart", ALARM), self.calls)
        self.calls.clear()
        self.assertEqual(self.invoke("--event"), 0)
        self.assertNotIn(("daemon-reload",), self.calls)
        self.assertNotIn(("restart", ALARM), self.calls)
        self.next = NOW + 20
        self.assertEqual(self.invoke("--event"), 0)
        self.assertEqual(self.calendar.read_text(), "[Timer]\nOnCalendar=@1800000020\n")
        self.next = None
        self.calls.clear()
        self.assertEqual(self.invoke("--event"), 0)
        self.assertFalse(self.calendar.exists())
        self.assertIn(("restart", ALARM), self.calls)

    def test_pending_is_consumed_before_planning_and_a_concurrent_change_survives(self):
        self.enable()
        self.module.signal_event(self.events)
        self.module.signal_event(self.events)
        self.assertEqual(self.pending.stat().st_mode & 0o777, 0o600)

        def during(*args, **kwargs):
            self.assertFalse(self.pending.exists())
            self.module.signal_event(self.events)
            return self.plan(*args, **kwargs)

        self.assertEqual(self.invoke("--event", during), 0)
        self.assertTrue(self.pending.exists())
        self.invoke("--event")
        self.assertFalse(self.pending.exists())

    def test_a_deadline_crossed_during_arming_requests_another_decision(self):
        self.enable()

        def move_clock(*args):
            if args[0] == "restart":
                self.now = self.next + 60
            return self.control(*args)

        self.assertEqual(self.invoke("--event", control=move_clock), 0)
        self.assertTrue(self.pending.exists())
        self.assertEqual(self.actions, [True])
        self.next = self.now + 604800
        self.invoke("--event")
        self.assertFalse(self.pending.exists())
        self.assertIn("OnCalendar=@" + str(self.next), self.calendar.read_text())

    def test_partial_error_preserves_good_deadlines_and_global_failure_does_not_disarm(self):
        self.enable()
        self.failed = True
        self.assertEqual(self.invoke("--event"), 1)
        installed = self.calendar.read_text()
        self.next = None
        self.assertEqual(self.invoke("--event"), 1)
        self.assertEqual(self.calendar.read_text(), installed)
        self.assertFalse(self.pending.exists())

    def test_disable_stops_delivery_and_leaves_other_units_alone(self):
        self.enable()
        self.invoke("--event")
        unrelated = self.units / "other.timer"
        unrelated.write_text("untouched")
        self.module.signal_event(self.events)
        self.assertEqual(self.invoke("--disable"), 0)
        self.assertIn(("disable", "--now", WATCH), self.calls)
        self.assertNotIn(("restart", ALARM), self.calls[self.calls.index(("disable", "--now", WATCH)):])
        self.assertFalse(self.events.exists())
        self.assertFalse(self.calendar.exists())
        self.assertEqual(unrelated.read_text(), "untouched")
        self.actions.clear()
        self.invoke("--event")
        self.assertFalse(self.actions)

    def test_bad_plan_and_foreign_units_never_enable(self):
        self.assertEqual(self.invoke("--enable", lambda *args: None), 1)
        self.assertFalse(self.active)
        self.units.mkdir(parents=True, exist_ok=True)
        foreign = self.units / WATCH
        foreign.symlink_to(self.home / "external")
        with self.assertRaises((ValueError, OSError)):
            self.invoke("--enable")
        self.assertFalse(self.active)
        self.assertTrue(foreign.is_symlink())
        self.assertFalse((self.home / "external").exists())

    def test_partial_plan_can_enable_delivery_for_the_remaining_names(self):
        self.failed = True
        self.enable()
        self.assertEqual(self.invoke("--event"), 1)
        self.assertIn(f"OnCalendar=@{self.next}", self.calendar.read_text())

    def test_spent_alarm_allows_one_recovery_for_a_global_query_failure_only(self):
        self.enable()
        self.invoke("--event")
        self.now = self.next + 1
        self.next = None
        self.failed = True
        # An account error with a valid response may already have spent quota.
        before = self.calendar.read_text()
        self.assertEqual(self.invoke("--event"), 1)
        self.assertEqual(self.calendar.read_text(), before)
        no_plan = lambda *args, **kwargs: None
        self.assertEqual(self.invoke("--event", plan=no_plan), 1)
        retry = self.calendar.read_text()
        self.assertIn(f"OnCalendar=@{self.now + 90}", retry)
        self.now += 95
        self.calls.clear()
        self.assertEqual(self.invoke("--event", plan=no_plan), 1)
        self.assertEqual(self.calendar.read_text(), retry)
        self.assertNotIn(("restart", ALARM), self.calls)
        self.assertFalse(self.pending.exists())
        self.next = self.now + 500
        self.failed = False
        self.assertEqual(self.invoke("--event"), 0)
        self.assertEqual(self.calendar.read_text(), f"[Timer]\nOnCalendar=@{self.next}\n")

    def test_a_failed_query_preserves_a_future_date(self):
        self.enable()
        self.invoke("--event")
        before = self.calendar.read_text()
        self.assertEqual(self.invoke("--event", plan=lambda *args, **kwargs: None), 1)
        self.assertEqual(self.calendar.read_text(), before)

    def test_an_intervening_valid_plan_cancels_recovery_even_after_a_failed_start(self):
        self.enable()
        self.assertEqual(self.invoke("--event", plan=lambda *args, **kwargs: None), 1)
        self.assertIn(f"OnCalendar=@{NOW + 90}", self.calendar.read_text())
        self.now += 10
        self.next = None
        self.failed = True
        self.module.signal_event(self.events)
        self.assertEqual(self.invoke("--event"), 1)
        self.assertFalse(self.pending.exists())
        self.assertFalse(self.calendar.exists())
        self.assertEqual(self.actions, [True])

    def test_user_overrides_cannot_shadow_the_runtime_calendar(self):
        dropin = self.units / (ALARM + ".d") / "next.conf"
        dropin.parent.mkdir(parents=True)
        dropin.write_text("[Timer]\nOnCalendar=daily\n")
        with self.assertRaises(ValueError):
            self.invoke("--enable")
        self.assertFalse(self.active)
        self.assertEqual(dropin.read_text(), "[Timer]\nOnCalendar=daily\n")

    def test_a_failed_manager_reload_is_retryable_with_the_same_target(self):
        self.enable()

        def interrupted(*args):
            if args[0] == "restart":
                raise OSError("manager disappeared")
            return self.control(*args)

        with self.assertRaises(OSError):
            self.invoke("--event", control=interrupted)
        self.calls.clear()
        self.invoke("--event")
        self.assertIn(("restart", ALARM), self.calls)

    def test_generated_units_pass_offline_systemd_checks(self):
        tool = shutil.which("systemd-analyze")
        if not tool:
            self.skipTest("systemd-analyze unavailable")
        self.enable()
        self.invoke("--event")
        env = {"HOME": str(self.home), "XDG_RUNTIME_DIR": str(self.runtime), "PATH": "/usr/bin:/bin",
               "XDG_CONFIG_HOME": str(self.home / ".config"), "XDG_DATA_HOME": str(self.home / ".local/share"),
               "SYSTEMD_UNIT_PATH": f"{self.units}:{self.runtime}/systemd/user:/usr/lib/systemd/user"}
        result = subprocess.run([tool, "--user", "--man=no", "--generators=no", "verify", *self.units.iterdir()],
                                cwd=self.home, env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("Unknown", result.stderr)
        self.assertNotIn("Failed to parse", result.stderr)

    @unittest.skipUnless(sys.platform == "linux", "Lab CLI")
    def test_shell_plan_is_one_offline_batch_and_never_calls_the_user_manager(self):
        config = self.home / ".config/coding-agent-kit"
        config.mkdir(mode=0o700)
        for source in (SOURCE, SOURCE.with_name("window_plan.py")):
            shutil.copyfile(source, config / source.name)
        plan = {"version": 1, "accounts": {
            "outside": {"state": "due", "next_at": NOW - 1},
            "ayting": {"state": "waiting", "next_at": NOW + 3600},
            "stanford": {"state": "blocked", "next_at": NOW + 100},
        }}
        self.kit.write_text("#!/bin/sh\n"
                            'printf "%s\\n" "$*" >> "$HOME/log"\n'
                            '[ "$CODING_AGENT_KIT_CONFIG" = "$HOME/.config/coding-agent-kit/config.toml" ] || exit 95\n'
                            '[ "$XDG_STATE_HOME" = "$HOME/.local/state" ] || exit 96\n'
                            'printf "%s\\n" "$PLAN"\n')
        self.kit.chmod(0o700)
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "PLAN": json.dumps(plan),
               "CODING_AGENT_KIT_CONFIG": "/wrong", "XDG_STATE_HOME": "/wrong", "BASHOPTS": "nocasematch"}
        for argv in (["--plan", "extra"], ["--ENABLE"], ["--disable", "extra"], ["--event"], ["--plan"]):
            result = subprocess.run(["/bin/bash", BATCH, *argv], cwd=self.home, env=env,
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0 if argv == ["--plan"] else 2, result.stderr)
        self.assertIn("2027-01-15T08:01:40+00:00", result.stdout)
        self.assertEqual((self.home / "log").read_text().splitlines(), ["--window-plan"])
        self.assertFalse(self.units.exists())
        self.assertFalse(self.events.exists())

    def test_a_marker_with_user_data_is_not_deleted(self):
        self.enable()
        self.pending.write_text("unrelated")
        with self.assertRaises(ValueError):
            self.invoke("--event")
        self.assertEqual(self.pending.read_text(), "unrelated")
        self.assertNotIn(True, self.actions)
        self.assertIn(("--no-block", "stop", WATCH), self.calls)

    def test_bad_marker_or_foreign_calendar_is_refused_before_enabling_or_spending(self):
        self.events.mkdir(mode=0o700)
        self.pending.write_text("private")
        with self.assertRaises(ValueError):
            self.invoke("--enable")
        self.assertFalse(self.active)
        self.pending.unlink()
        self.calendar.parent.mkdir(parents=True, exist_ok=True)
        self.calendar.write_text("unrelated user setting")
        self.calendar.chmod(0o600)
        with self.assertRaises(ValueError):
            self.invoke("--enable")
        self.assertFalse(self.active)
        self.active = True
        with self.assertRaises(ValueError):
            self.invoke("--event")
        self.assertNotIn(True, self.actions)
        self.assertEqual(self.calendar.read_text(), "unrelated user setting")

    def test_a_stale_or_inactive_loaded_timer_is_rearmed_even_when_bytes_match(self):
        self.enable()
        self.invoke("--event")
        for status in ("SubState=dead\nNeedDaemonReload=no",
                       "SubState=waiting\nNeedDaemonReload=yes",
                       "SubState=waiting\nNeedDaemonReload=no\nNextElapseUSecRealtime=Fri 2027-01-15 08:00:00 UTC"):
            self.calls.clear()

            def stale(*args):
                return status if args[0] == "show" else self.control(*args)

            self.invoke("--event", control=stale)
            self.assertIn(("restart", ALARM), self.calls)

    def test_disable_does_not_depend_on_auxiliary_template_contents(self):
        self.enable()
        alarm = self.units / ALARM
        alarm.write_text("edited")
        self.assertEqual(self.invoke("--disable"), 0)
        self.assertFalse(self.active)
        self.assertEqual(alarm.read_text(), "edited")

    def test_missing_definition_is_not_proof_that_delivery_stopped(self):
        self.enable()
        (self.units / WATCH).unlink()
        with self.assertRaisesRegex(ValueError, "systemctl --user stop"):
            self.invoke("--disable")
        self.module.signal_event(self.events)
        with self.assertRaises(ValueError):
            self.invoke("--event")
        self.assertFalse(self.pending.exists())
        self.assertNotIn(True, self.actions)

    def test_repeated_enable_requests_a_fresh_plan_without_replacing_user_files(self):
        self.enable()
        before = {entry: entry.stat().st_ino for entry in self.units.iterdir()}
        self.assertEqual(self.invoke("--enable"), 0)
        self.assertTrue(self.pending.is_file())
        self.assertEqual({entry: entry.stat().st_ino for entry in self.units.iterdir()}, before)
        self.assertNotIn(True, self.actions)

    def test_busy_or_unsafe_timer_cannot_authorize_a_request(self):
        self.enable()
        self.calendar.parent.mkdir(parents=True, exist_ok=True)
        self.calendar.symlink_to(self.home / "untouched")
        with self.assertRaises(ValueError):
            self.invoke("--event")
        self.assertNotIn(True, self.actions)
        self.assertFalse((self.home / "untouched").exists())

    def test_no_kit_or_planner_module_cannot_strand_an_event(self):
        self.enable()
        self.module.signal_event(self.events)

        def unavailable(*args, **kwargs):
            raise FileNotFoundError()

        with self.assertRaises(FileNotFoundError):
            self.invoke("--event", plan=unavailable)
        self.assertFalse(self.pending.exists())

    def test_reject_redirected_event_or_timer_state(self):
        self.events.symlink_to(self.runtime)
        with self.assertRaises((ValueError, OSError)):
            self.invoke("--enable")
        self.events.unlink()
        self.enable()
        self.calendar.parent.mkdir(parents=True, exist_ok=True)
        self.calendar.symlink_to(self.home / "external")
        with self.assertRaises((ValueError, OSError)):
            self.invoke("--event")
        self.assertTrue(self.calendar.is_symlink())
        self.assertFalse((self.home / "external").exists())
