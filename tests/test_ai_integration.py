"""Dotfiles-content halves of the coding-agent-kit suites, on the real files.

The launcher and helper suites live in coding-agent-kit and run there on the
kit's own fixtures. These cases read what only dotfiles owns: the fzf-tab
preview, the alias files and the settings.json commands that run the kit's
Claude helpers. The cases that run the kit need an installed one:
DOTFILES_TEST_KIT_HOME names a home it is installed in, as its installer lays
it out (launchers in .local/bin, zsh completions in
.local/share/zsh/site-functions, helpers in .claude/coding-agent-kit); CI's
Unix jobs install the real kit there through dotfiles payloads sync. The
kit does not install on native Windows, so there, as anywhere without it,
those cases skip. The fixtures are the parts of the launcher suites' setUp
they read; they reach the kit only through its installed paths.
"""

import fnmatch
import io
import json
import os
from pathlib import Path
import re
import runpy
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import tomllib
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
WINDOW_CHECK = ROOT / "home/dot_local/bin/executable_check-codex-windows"
KIT_CONFIG = ROOT / "home/dot_config/coding-agent-kit/config.toml"
WINDOW_ACCOUNTS = ("ayting", "lc1113", "stanford", "szdai", "zihanz")
KIT_HOME = Path(os.environ["DOTFILES_TEST_KIT_HOME"]) if os.environ.get("DOTFILES_TEST_KIT_HOME") else None
SOURCE = KIT_HOME / ".local" if KIT_HOME else None
# The installed tree, whose bin/ the launcher links point into.
KIT = SOURCE and (SOURCE / "bin/codex-as").resolve().parents[1]
needs_kit = unittest.skipUnless(KIT_HOME, "no installed coding-agent-kit (DOTFILES_TEST_KIT_HOME)")
SHELLS = [shutil.which(name) for name in ("bash", "zsh") if shutil.which(name)]
ENV_CONFLICTS = (
    "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_API_KEY",
    "OPENAI_IDENTITY_TOKEN_FILE", "OPENAI_ORGANIZATION", "OPENAI_PROJECT", "OPENAI_FEDERATION_RULE_ID",
    "OPENAI_WORKLOAD_IDENTITY_CONTEXT", "CODEX_REFRESH_TOKEN_URL_OVERRIDE",
    "CODEX_REVOKE_TOKEN_URL_OVERRIDE", "CODEX_APP_SERVER_LOGIN_CLIENT_ID",
    "CODEX_APP_SERVER_LOGIN_ISSUER", "CODEX_AUTHAPI_BASE_URL",
    "CODEX_AGENT_IDENTITY_AUTHAPI_BASE_URL", "CODEX_AGENT_IDENTITY_JWKS_BASE_URL",
)


def setUpModule():
    if KIT_HOME and not (SOURCE / "bin/codex-as").is_file():
        raise RuntimeError(f"DOTFILES_TEST_KIT_HOME={KIT_HOME} has no installed coding-agent-kit launcher.")


class IsolatedHome(unittest.TestCase):
    """A temporary HOME with codex-as installed and a credential it must never read."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="codex-as-test-")
        self.addCleanup(self.tmp.cleanup)
        # macOS TMPDIR uses /var -> /private/var; getcwd() reports the physical
        # path. Keep all fixture expectations in that same directory spelling.
        self.base = Path(self.tmp.name).resolve()
        self.home = self.base / "home with spaces"
        self.home.mkdir(mode=0o700)
        self.secret = self.home / ".secrets"
        self.secret.mkdir(mode=0o700)
        credential = self.secret / "codex-A.json"
        credential.write_text('{"tokens": {"access_token": "fabricated-sensitive-access-A"}}')
        credential.chmod(0o600)
        self.command_bin = self.home / ".local/bin"
        self.command_bin.mkdir(parents=True)
        # Linked as the kit's installer links it: the launcher finds its
        # tree, and so its lib/, through the link. A copy would stand alone.
        if KIT_HOME:
            (self.command_bin / "codex-as").symlink_to(SOURCE / "bin/codex-as")
        self.cwd = self.base / "current working directory"
        self.cwd.mkdir()
        self.env = {name: value for name, value in os.environ.items()
                    if not name.startswith(("CODING_AGENT_KIT_", "_CODING_AGENT_KIT_"))}
        # No configuration of the caller's coding-agent-kit is in reach.
        for name in (*ENV_CONFLICTS, "CODEX_HOME", "CODEX_SQLITE_HOME", "PYTHONPATH", "BASH_ENV", "ENV", "ZDOTDIR",
                     "XDG_CONFIG_HOME", "XDG_STATE_HOME", "CODING_AGENT_KIT_CONFIG", "CODING_AGENT_KIT_COLOR",
                     "CODING_AGENT_KIT_USAGE_FILE", "CODING_AGENT_KIT_TOKEN_ID", "CODING_AGENT_KIT_CLAUDE_PID",
                     "CLAUDE_CODE_OAUTH_TOKEN"):
            self.env.pop(name, None)
        self.env.update(HOME=str(self.home), PATH=os.pathsep.join((str(self.command_bin), self.env["PATH"])))


class CodexWindowPolicy(unittest.TestCase):
    def test_only_the_selected_weekly_windows_are_enabled(self):
        with KIT_CONFIG.open("rb") as stream:
            config = tomllib.load(stream)
        reserves = config["usage_reserve"]
        self.assertEqual((reserves["five_hour"], reserves["weekly"]), (10, 10))
        self.assertNotIn("codex_accounts", reserves)
        self.assertEqual(config.get("window_start"),
                         {name: {"weekly": True, "five_hour": False} for name in WINDOW_ACCOUNTS})


@unittest.skipIf(os.name == "nt", "Lab Bash command")
class CodexWindowBatch(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="codex windows ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.kit = self.home / ".local/bin/codex-as"
        self.kit.parent.mkdir(parents=True)
        self.kit.write_text("""#!/bin/bash
[[ :$PATH: == *:"$HOME/.local/bin":* && :$PATH: == *:/usr/bin:* ]] || exit 97
printf '%s\\t%s\\n' "$CODING_AGENT_KIT_CONFIG" "$XDG_STATE_HOME" >> "$HOME/paths"
if [[ $1 == --list ]]; then
    touch "$HOME/queried"
    printf '%s\\n' "$ENROLLED"
    exit "$LIST_STATUS"
fi
[[ $1 == --start-window ]] || exit 98
printf '%s\\n' "$*" >> "$HOME/log"
if [[ -n "$HOLD" ]]; then
    trap 'touch "$HOME/done-$2"; exit 0' TERM
    touch "$HOME/ready-$2"
    while :; do sleep 0.05; done
fi
[[ "$2" != "$FAIL" ]]
""")
        self.kit.chmod(0o700)
        self.env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "ENROLLED": "\n".join((*WINDOW_ACCOUNTS, "other")),
                    "LIST_STATUS": "0", "HOLD": "", "FAIL": ""}

    def run_check(self, *args, code=0, **extra):
        result = subprocess.run(["/bin/bash", WINDOW_CHECK, *args], env=self.env | extra, cwd=self.home,
                                stdin=subprocess.DEVNULL, text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, code, result.stderr)
        return result

    def test_preview_is_the_default_and_only_now_can_send(self):
        for args in ((), ("--dry-run",), ("--now",)):
            with self.subTest(args=args):
                log = self.home / "log"
                log.unlink(missing_ok=True)
                self.run_check(*args)
                suffix = "" if args == ("--now",) else " --dry-run"
                self.assertCountEqual(log.read_text().splitlines(),
                                      [f"--start-window {name}{suffix}" for name in WINDOW_ACCOUNTS])

    def test_reject_extra_or_invalid_flags_before_reading_accounts(self):
        for args in (("--now", "other"), ("--now", "--dry-run"), ("--NOW",), ("",), ("--all",)):
            self.run_check(*args, code=2, BASHOPTS="nocasematch")
        self.assertFalse((self.home / "queried").exists())
        self.assertFalse((self.home / "log").exists())

    def test_list_and_checks_use_the_deployed_policy_and_guard_state(self):
        self.run_check("--now", CODING_AGENT_KIT_CONFIG="/wrong.toml", XDG_CONFIG_HOME="/other",
                       XDG_STATE_HOME="/another")
        expected = f"{self.home}/.config/coding-agent-kit/config.toml\t{self.home}/.local/state"
        self.assertEqual((self.home / "paths").read_text().splitlines(), [expected] * 6)

    def test_list_failure_stops_the_batch(self):
        self.run_check("--now", code=1, LIST_STATUS="1")
        self.assertFalse((self.home / "log").exists())

    def test_one_failed_check_does_not_hide_the_others(self):
        self.run_check("--now", code=1, FAIL="ayting")
        self.assertCountEqual((self.home / "log").read_text().splitlines(),
                              [f"--start-window {name}" for name in WINDOW_ACCOUNTS])

    def test_missing_accounts_are_reported_and_other_names_are_ignored(self):
        result = self.run_check("--now", code=1, ENROLLED="ayting\nszdai\nother\nzihanz\nlc11130")
        self.assertIn("lc1113", result.stderr)
        self.assertIn("stanford", result.stderr)
        self.assertCountEqual((self.home / "log").read_text().splitlines(),
                              ["--start-window ayting", "--start-window szdai", "--start-window zihanz"])

    def test_missing_launcher_is_reported_once(self):
        self.kit.unlink()
        out = self.run_check("--now", code=1)
        self.assertEqual(len(out.stderr.splitlines()), 1)
        self.assertIn("codex-as", out.stderr)

    def test_the_batch_runs_concurrently_and_forwards_termination(self):
        with subprocess.Popen(["/bin/bash", WINDOW_CHECK, "--now"], cwd=self.home,
                              env=self.env | {"HOLD": "1"}, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True) as run:
            try:
                deadline = time.monotonic() + 10
                while len(list(self.home.glob("ready-*"))) < 5 and run.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.03)
                self.assertEqual(len(list(self.home.glob("ready-*"))), 5)
                run.terminate()
                self.assertEqual(run.wait(timeout=5), 143)
                self.assertEqual(len(list(self.home.glob("done-*"))), 5)
            finally:
                try:
                    os.killpg(run.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


@unittest.skipIf(os.name == "nt", "Lab window planner")
class CodexWindowPlan(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="codex window plan ")
        self.addCleanup(temp.cleanup)
        home = Path(temp.name).resolve()
        self.kit = home / "codex-as"
        self.log = home / "calls"
        self.kit.write_text(r"""#!/bin/bash
[[ $OSTYPE != linux* || /dev/stdin -ef /dev/null ]] || exit 97
printf '%s\n' "$*" >> "$HOME/calls"
printf 'sensitive detail\n' >&2
if [[ $# == 1 && $1 == --window-plan ]]; then
    if [[ -e $HOME/started ]]; then
        printf '%s\n' "$AFTER"
    else
        printf '%s\n' "$PLAN"
    fi
    [[ -z $BAD_EXIT ]]
    exit
fi
[[ $# == 2 && $1 == --start-window ]] || exit 98
: > "$HOME/started"
: > "$HOME/ready-$2"
if [[ -n $BARRIER ]]; then
    for ((i=0; i<150; i++)); do
        [[ -e $HOME/ready-ayting && -e $HOME/ready-szdai ]] && break
        sleep 0.02
    done
    ((i < 150)) || exit 99
fi
[[ $2 != "$FAIL" ]]
""")
        self.kit.chmod(0o700)
        self.env = self.enterContext(mock.patch.dict(os.environ, {"HOME": str(home), "PATH": "/usr/bin:/bin"},
                                                     clear=True))
        self.stderr = self.enterContext(mock.patch("sys.stderr", new_callable=io.StringIO))
        self.reconcile = runpy.run_path(str(KIT_CONFIG.with_name("window_plan.py")))["reconcile"]

    @staticmethod
    def plan(**rows):
        return json.dumps({"version": 1, "accounts": {name: {"state": state, "next_at": at}
                                                      for name, (state, at) in rows.items()}})

    def test_preview_includes_due_without_starting_or_refreshing(self):
        self.env["PLAN"] = self.plan(ayting=("due", 10), stanford=("waiting", 40), szdai=("blocked", None),
                                     lc1113=("idle", None), other=("due", 1))
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS), (10, False))
        self.assertEqual(self.log.read_text().splitlines(), ["--window-plan"])
        self.assertEqual(self.stderr.getvalue(), "")

    def test_only_due_names_start_in_parallel_and_refresh_skips_a_still_due_name(self):
        self.env.update(PLAN=self.plan(ayting=("due", 1), szdai=("due", 2), lc1113=("waiting", 3),
                                       stanford=("blocked", 4), other=("due", 1)),
                        AFTER=self.plan(ayting=("due", 1), szdai=("waiting", 99), lc1113=("due", 3)),
                        BARRIER="1")
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (3, False))
        calls = self.log.read_text().splitlines()
        self.assertEqual([calls[0], calls[-1]], ["--window-plan"] * 2)
        self.assertCountEqual(calls[1:-1], ["--start-window ayting", "--start-window szdai"])

    def test_disabled_and_unselected_names_are_ignored_and_named_errors_do_not_hide_alarms(self):
        self.env["PLAN"] = self.plan(ayting=("error", None), stanford=("unavailable", None),
                                     szdai=("blocked", 30), lc1113=("waiting", 50), other=("due", 1))
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (30, True))
        self.assertEqual(self.log.read_text().splitlines(), ["--window-plan"])
        for name in ("ayting", "stanford"):
            self.assertIn(name, self.stderr.getvalue())
        self.assertNotIn("sensitive", self.stderr.getvalue())

    def test_one_start_failure_still_refreshes_and_keeps_other_accounts(self):
        self.env.update(PLAN=self.plan(ayting=("due", 1), szdai=("due", 2)),
                        AFTER=self.plan(ayting=("due", 1), szdai=("waiting", 80)), FAIL="ayting")
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (80, True))
        self.assertCountEqual(self.log.read_text().splitlines(),
                              ["--window-plan", "--start-window ayting", "--start-window szdai", "--window-plan"])
        self.assertIn("ayting", self.stderr.getvalue())

    def test_account_failures_before_or_after_starts_are_reported_without_rearming(self):
        self.env.update(PLAN=self.plan(ayting=("due", 1), zihanz=("unavailable", None)),
                        AFTER=self.plan(ayting=("due", 1), stanford=("error", None)))
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (None, True))
        self.assertEqual(self.log.read_text().splitlines(), ["--window-plan", "--start-window ayting", "--window-plan"])
        self.assertIn("zihanz", self.stderr.getvalue())
        self.assertIn("stanford", self.stderr.getvalue())

    def test_empty_refresh_clears_previous_deadlines(self):
        self.env.update(PLAN=self.plan(ayting=("due", 1), szdai=("waiting", 2)), AFTER=self.plan())
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (None, False))

    def test_failed_refresh_preserves_other_deadlines_without_rearming_the_attempt(self):
        self.env.update(PLAN=self.plan(ayting=("due", 5), stanford=("waiting", 60)), AFTER="sensitive")
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (60, True))
        self.assertNotIn("sensitive", self.stderr.getvalue())

    def test_invalid_plans_never_start_even_a_valid_sibling(self):
        valid = self.plan(ayting=("due", 1))
        cases = ["sensitive", "[]", valid.replace("1,", "true,"), valid.replace("1,", "2,"),
                 valid.replace("1,", "1.0,"), valid.replace("1,", '1, "version": 1,'),
                 valid.replace("1,", '1, "extra": 1,'), '{"version": 1, "accounts": []}',
                 valid.replace('"state"', '"extra"'), valid.replace('"due"', '"due", "extra": 1')]
        for row in (("due", None), ("waiting", 0), ("waiting", -1), ("blocked", True), ("due", 1.5),
                    ("idle", 5), ("error", 1), ("unavailable", 1), ("unknown", None), ([], None)):
            cases.append(self.plan(ayting=("due", 1), lc1113=row))
        for data in cases:
            with self.subTest(data=data):
                self.env["PLAN"] = data
                self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (None, True))
        self.assertEqual(self.log.read_text().splitlines(), ["--window-plan"] * len(cases))
        self.assertNotIn("sensitive", self.stderr.getvalue())

    def test_failed_planner_never_uses_stdout_and_reports_missing_cli_or_timeout(self):
        self.env.update(PLAN=self.plan(ayting=("due", 1)), BAD_EXIT="1")
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS, run_due=True), (None, True))
        self.assertEqual(self.log.read_text().splitlines(), ["--window-plan"])
        self.kit.unlink()
        self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS), (None, True))
        with mock.patch.object(subprocess, "run", side_effect=subprocess.TimeoutExpired("sensitive", 1)) as run:
            self.assertEqual(self.reconcile(self.kit, WINDOW_ACCOUNTS), (None, True))
            self.assertGreater(run.call_args.kwargs["timeout"], 0)
        self.assertEqual(self.stderr.getvalue().count("codex-as"), 3)
        self.assertNotIn("sensitive", self.stderr.getvalue())


class IntegrationIsolation(unittest.TestCase):
    def test_new_kit_variables_cannot_reach_fixture_launchers(self):
        with mock.patch.dict(os.environ, {"CODING_AGENT_KIT_FUTURE_OPTION": "caller", "_CODING_AGENT_KIT_FUTURE_OPTION": "caller"}):
            fixture = IsolatedHome()
            try:
                fixture.setUp()
                self.assertNotIn("CODING_AGENT_KIT_FUTURE_OPTION", fixture.env)
                self.assertNotIn("_CODING_AGENT_KIT_FUTURE_OPTION", fixture.env)
            finally:
                fixture.doCleanups()


@needs_kit
@unittest.skipIf(os.name == "nt", "coding-agent-kit is Unix only")
class ManagedKit(IsolatedHome):
    def test_offline_plan_contract_of_the_managed_launcher(self):
        config = self.home / ".config/coding-agent-kit/config.toml"
        config.parent.mkdir(parents=True, mode=0o700)
        shutil.copyfile(KIT_CONFIG, config)
        for name in WINDOW_ACCOUNTS:
            path = self.secret / f"codex-{name}.json"
            path.write_text("not a login")
            path.chmod(0o600)
        result = subprocess.run([self.command_bin / "codex-as", "--window-plan"], cwd=self.cwd,
                                env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertEqual(json.loads(result.stdout), {"version": 1, "accounts": {
            name: {"state": "idle", "next_at": None} for name in WINDOW_ACCOUNTS}})
        self.assertFalse((self.home / ".local/state").exists())
        self.assertFalse((self.home / ".codex").exists())

    def test_selected_accounts_preview_offline_in_the_installed_kit(self):
        config = self.home / ".config/coding-agent-kit/config.toml"
        config.parent.mkdir(parents=True, mode=0o700)
        shutil.copyfile(KIT_CONFIG, config)
        for name in (*WINDOW_ACCOUNTS, "unselected"):
            result = subprocess.run([self.command_bin / "codex-as", "--start-window", name, "--dry-run"],
                                    cwd=self.cwd, env=self.env, stdin=subprocess.DEVNULL, capture_output=True,
                                    text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, "")
            self.assertIn("disabled" if name == "unselected" else "no guarded reset for weekly", result.stdout)
        self.assertFalse((self.home / ".local/state").exists())
        self.assertFalse((self.home / ".codex").exists())

    def test_launchers_report_the_same_main_commit(self):
        versions = []
        for launcher in ("codex-as", "claude-as"):
            result = subprocess.run([SOURCE / "bin" / launcher, "--version"], cwd=self.cwd, env=self.env,
                                    stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            versions.append(result.stdout.strip())
        self.assertEqual(versions[0], versions[1])
        self.assertRegex(versions[0], r"^coding-agent-kit \d+\.\d+\.\d+ "
                                       r"\(managed main-[a-f0-9]{40}(?:[a-f0-9]{24})?, channel main\)$")


class CodexAs(IsolatedHome):
    @needs_kit
    @unittest.skipIf(os.name == "nt", "POSIX shells and alias files")
    def test_real_alias_files_run_codex_as(self):
        (self.home / ".aliases").write_text("")
        for shell in SHELLS:
            flags = ["-f"] if Path(shell).name == "zsh" else ["--noprofile", "--norc"]
            alias_file = ROOT / ("home/dot_zsh_aliases" if Path(shell).name == "zsh" else "home/dot_bash_aliases")
            command = [shell, *flags, "-c", '. "$1"; . "$1"; codex-as --help', "alias", str(alias_file)]
            result = subprocess.run(command, cwd=self.cwd, env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Concurrent accounts", result.stdout)
            self.assertIn("Details and manual repair: ", result.stdout)


PREVIEW = ROOT / "home/dot_oh-my-zsh/custom/fzf-tab.zsh"


def sgr(style, text):
    """TEXT in the SGR STYLE the kit's --info paints its own words with."""
    return f"\x1b[{style}m{text}\x1b[0m"


# fzf-tab runs the preview with the description of each candidate and these.
FAKE_FZF = r"""
import os, subprocess, sys
preview = next(a[len("--preview="):] for a in sys.argv[1:] if a.startswith("--preview="))
header = next((int(a.split("=", 1)[1]) for a in sys.argv[1:] if a.startswith("--header-lines=")), 0)
lines = [line for line in sys.stdin.read().split("\n")[header:] if line]
with open(os.environ["FAKE_FZF_LOG"], "a") as log:
    for number, line in enumerate(lines):
        selected = os.environ["FAKE_FZF_LOG"] + f".{number}"
        open(selected, "w").write(line)
        result = subprocess.run([os.environ["SHELL"], "-c", preview.replace("{f}", selected)],
                                capture_output=True, text=True)
        shown = line.split("\0")[1] if "\0" in line else line
        log.write("=== " + shown + "\n" + result.stdout + result.stderr)
# Closing the log publishes all buffered preview records before completion.
open(os.environ["FAKE_FZF_LOG"] + ".done", "w").close()
sys.exit(130)
"""


class Enrollment(IsolatedHome):
    def preview_home(self):
        """Two accounts per launcher, a recorded email and a label, and the launchers on PATH."""
        (self.secret / "codex-B.json").write_text('{"tokens": {"access_token": "fabricated-sensitive-access-B"}}')
        (self.secret / "codex-B.json").chmod(0o600)
        for name in ("work", "play"):
            (self.secret / f"claude-{name}").write_text("sk-ant-oat01-fabricated-sensitive-claude\n")
            (self.secret / f"claude-{name}").chmod(0o600)
        state = self.home / ".local/state/coding-agent-kit/accounts"
        state.mkdir(parents=True, mode=0o700)
        for name, data in (("codex-A.json", {"email": "alice@example.com", "plan": "plus"}),
                           ("claude-work.json", {"label": "Work: billing"})):
            (state / name).write_text(json.dumps(data))
            (state / name).chmod(0o600)
        (self.command_bin / "claude-as").symlink_to(SOURCE / "bin/claude-as")

    @needs_kit
    @unittest.skipIf(os.name == "nt", "zsh and fzf-tab")
    def test_account_preview_shows_account_info_and_never_reads_a_secret(self):
        zsh = shutil.which("zsh")
        if not zsh:
            self.skipTest("zsh not installed")
        self.preview_home()
        # The context fzf-tab looks up for any argument of the launchers: their
        # completions call _describe without _arguments, so it has no tag.
        command = ('source "$1"; zstyle -s :fzf-tab:complete:"$2": fzf-preview preview; word=$3; group=$4; '
                   'realpath="$HOME/.secrets/codex-$word.json"; my-fzf-preview.sh() { print LEAK; }; eval "$preview"')
        # The preview is a pipe, so it asks the kit for colour; the caller's NO_COLOR still wins.
        env = {name: value for name, value in self.env.items() if name != "NO_COLOR"} | {"TERM": "xterm-256color"}
        missing = sgr(33, "not recorded yet")
        cases = (("codex-as", "A", "[Codex accounts]", f"{sgr(36, 'A (Codex)')}\nemail   alice@example.com\n"
                  f"plan    plus\nusage   {missing}\n", env),
                 ("claude-as", "work", "[Claude accounts]",
                  f"{sgr(36, 'work (Claude)')}\nlabel   Work: billing\nusage   {missing}\n", env),
                 ("codex-as", "A", "[Codex accounts]", "A (Codex)\nemail   alice@example.com\nplan    plus\n"
                  "usage   not recorded yet\n", env | {"NO_COLOR": "1"}),
                 ("claude-as", "work", "[Claude accounts]", "work (Claude)\nlabel   Work: billing\nusage   not recorded yet\n",
                  env | {"TERM": "dumb"}),
                 ("codex-as", "exec", "[Codex arguments]", "exec\n", env),
                 ("claude-as", "--print", "[Claude arguments]", "--print\n", env),
                 # Not an account (a renamed file, a stale completion): the word itself.
                 ("codex-as", "gone", "[Codex accounts]", "gone\n", env))
        for tool, word, group, expected, case_env in cases:
            with self.subTest(tool=tool, word=word, no_color=case_env.get("NO_COLOR"), term=case_env["TERM"]):
                result = subprocess.run([zsh, "-f", "-c", command, "preview", str(PREVIEW), tool, word, group],
                                        cwd=self.cwd, env=case_env, text=True, capture_output=True)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (0, expected, ""))

    @needs_kit
    @unittest.skipIf(os.name == "nt", "zsh and fzf-tab")
    def test_real_fzf_tab_previews_accounts_through_the_kit(self):
        # Real fzf-tab (FZF_TAB_TEST_DIR names a checkout; the bootstrap clones
        # it to $ZSH_CUSTOM/plugins/fzf-tab, CI's macOS job to the runner's temp)
        # in an interactive zsh, with dotfiles' zstyles and a fake fzf that runs
        # fzf-tab's own preview command.
        zsh, plugin = shutil.which("zsh"), Path(os.environ.get("FZF_TAB_TEST_DIR", "/nonexistent"))
        if not zsh or not (plugin / "fzf-tab.plugin.zsh").is_file():
            self.skipTest("zsh and an fzf-tab checkout in FZF_TAB_TEST_DIR")
        import pty  # POSIX only: native Windows Python has no termios, so not at module level
        # A hang below fails with its traceback, not the CI job's timeout. An alarm, not a
        # watchdog thread: forking a multi-threaded process can deadlock the child.
        def hung(signum, frame):
            signal.alarm(10)  # again, should the cleanup of the session hang too
            raise TimeoutError("the real fzf-tab case hung")
        self.addCleanup(signal.signal, signal.SIGALRM, signal.signal(signal.SIGALRM, hung))
        self.addCleanup(signal.alarm, 0)
        signal.alarm(120)
        self.preview_home()
        log = self.base / "previews.log"
        # fzf-tab splits its fzf-command on spaces, so not below the spaced HOME.
        fake = self.base / "fake-fzf"
        fake.write_text(f"#!{sys.executable}\n" + FAKE_FZF)
        fake.chmod(0o700)
        leak = self.command_bin / "my-fzf-preview.sh"
        leak.write_text(f"#!/bin/sh\necho LEAK >>'{log}'\n")
        leak.chmod(0o700)
        rc = self.base / "zdotdir"
        rc.mkdir()
        (rc / ".zshrc").write_text(
            f"fpath=({KIT_HOME}/.local/share/zsh/site-functions $fpath)\n"
            f"autoload -Uz compinit && compinit -u -d '{self.base}/zcompdump'\n"
            f"source '{plugin}/fzf-tab.plugin.zsh'\nsource '{PREVIEW}'\n"
            f"zstyle ':fzf-tab:*' fzf-command '{fake}'\nzstyle ':fzf-tab:*' fzf-flags --ansi\nPS1='READY> '\n")
        # The caller's PATH behind the launchers, as in every other case: they
        # need Python 3.11+, which /usr/bin does not have on a macOS runner.
        env = {name: value for name, value in self.env.items() if name != "NO_COLOR"} | {
            "ZDOTDIR": str(rc), "SHELL": zsh, "TERM": "xterm-256color", "FAKE_FZF_LOG": str(log),
            "TMPPREFIX": str(self.base / "zsh")}
        missing = sgr(33, "not recorded yet")
        for line, expected in ((b"codex-as \t", ["=== A  -- alice@example.com", sgr(36, "A (Codex)"),
                                                 "email   alice@example.com", "plan    plus", f"usage   {missing}",
                                                 "=== B", sgr(36, "B (Codex)"), f"email   {missing}",
                                                 f"plan    {missing}", f"usage   {missing}"]),
                               (b"claude-as \t", ["=== play", sgr(36, "play (Claude)"),
                                                  f"label   {sgr(33, 'not set (claude-as --label play LABEL)')}",
                                                  f"usage   {missing}", "=== work  -- Work: billing", sgr(36, "work (Claude)"),
                                                  "label   Work: billing", f"usage   {missing}"])):
            with self.subTest(line=line):
                log.unlink(missing_ok=True)
                complete = Path(str(log) + ".done")
                complete.unlink(missing_ok=True)
                pid, fd = pty.fork()
                if pid == 0:
                    os.chdir(self.cwd)
                    # No global rc: a distribution zshrc may run its own compinit, which prompts.
                    os.execve(zsh, [zsh, "--no-globalrcs", "-i"], env)
                output = b""
                try:
                    deadline = time.monotonic() + 20
                    while b"READY> " not in output and time.monotonic() < deadline:
                        if select.select([fd], [], [], 0.1)[0]:
                            output += os.read(fd, 4096)
                    self.assertIn(b"READY> ", output, "zsh never became ready: " + output.decode(errors="replace"))
                    os.write(fd, line)
                    deadline = time.monotonic() + 20
                    while not complete.exists() and time.monotonic() < deadline:
                        if select.select([fd], [], [], 0.1)[0]:
                            output += os.read(fd, 4096)
                    self.assertTrue(complete.exists(), "fake fzf did not finish its previews; terminal:\n" +
                                    output.decode(errors="replace")[-2000:] + "\npartial previews:\n" +
                                    (log.read_text() if log.exists() else "<no log>"))
                finally:
                    # The session pty.fork started (its pid is the process group too): only
                    # the test's own zsh and what it ran. The terminal is closed before the
                    # wait: on macOS and the BSDs the last close of a terminal with unread
                    # output can wait for it to drain, and nothing would read it.
                    try:
                        os.killpg(pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    os.close(fd)
                    os.waitpid(pid, 0)
                shown = output.decode(errors="replace")[-2000:]
                self.assertTrue(log.exists(), "fzf-tab never ran the fake fzf; the terminal showed:\n" + shown)
                previews = log.read_text().splitlines()
                self.assertEqual(previews, expected, shown)


SETTINGS = ROOT / "home/.policy/claude-settings.json"
# The Claude helpers the kit's installer puts in ~/.claude/coding-agent-kit/.
HELPERS = KIT_HOME / ".claude/coding-agent-kit" if KIT_HOME else None
HELPER_PATH = re.compile(r"/\.claude/coding-agent-kit/([^/'\"\s]+)")


def bash_tool(command):
    return {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": command}}


# Where settings.json wires each delivered helper, and for each run the JSON
# Claude Code writes to its stdin there (inputs as in the kit's own suite),
# the exit status, and the stream that must carry output (None: neither may).
# A command that cannot load its helper exits 1 instead, except on native
# Windows, where the kit installs none and the command runs no helper
# (tests/claude-customizations.cjs).
HELPER_RUNS = {
    "statusline.cjs": ("statusLine", [({"model": {"display_name": "Opus"}}, 0, "stdout")]),
    "notify.cjs": ("Notification", [({"hook_event_name": "Notification", "notification_type": "idle_prompt"},
                                     0, "stdout")]),
    "check-git-hooks.cjs": ("PreToolUse", [(bash_tool("git status"), 0, None),
                                           (bash_tool("git commit --no-verify -m test"), 2, "stderr")]),
}


def wired_helpers():
    """(event, command, helper) for the status line and each hook command loading a helper from ~/.claude/coding-agent-kit/."""
    settings = json.loads(SETTINGS.read_text(encoding="utf-8"))
    commands = [("statusLine", settings.get("statusLine", {}).get("command", ""))]
    commands += [(event, hook.get("command", "")) for event, groups in settings.get("hooks", {}).items()
                 for group in groups for hook in group.get("hooks", [])]
    return [(event, command, name) for event, command in commands for name in HELPER_PATH.findall(command)]


class ClaudeHelperWiring(unittest.TestCase):
    def test_settings_wire_each_helper_where_its_runs_say(self):
        wired = wired_helpers()
        self.assertEqual(sorted({name for _, _, name in wired}), sorted(HELPER_RUNS),
                         "settings.json must load exactly the helpers of HELPER_RUNS from ~/.claude/coding-agent-kit/")
        for event, command, name in wired:
            self.assertEqual(event, HELPER_RUNS[name][0], command)

    @needs_kit
    def test_settings_required_helpers_are_installed(self):
        for name in {name for _, _, name in wired_helpers()}:
            self.assertTrue((HELPERS / name).is_file(), f"configured helper {HELPERS / name} is missing")


    @needs_kit
    def test_additional_installed_helpers_are_optional(self):
        with tempfile.TemporaryDirectory() as directory:
            helpers = Path(directory)
            for name in {name for _, _, name in wired_helpers()}:
                (helpers / name).write_text("fixture")
            (helpers / "future-helper.cjs").write_text("optional")
            (helpers / "future-assets").mkdir()
            with mock.patch(__name__ + ".HELPERS", helpers):
                self.test_settings_required_helpers_are_installed()


class ClaudeHelperCommands(IsolatedHome):
    @needs_kit
    @unittest.skipIf(os.name == "nt", "a POSIX shell runs the commands; tests/claude-customizations.cjs covers Windows")
    def test_settings_commands_run_the_installed_helpers_through_a_shell(self):
        if not shutil.which("node", path=self.env["PATH"]):
            self.skipTest("node not installed")
        # A pre-commit run exports the GIT_DIR of the commit in progress; the
        # status line runs git.
        env = {key: value for key, value in self.env.items() if not key.startswith("GIT_")}

        def run(command, stdin):
            # As Claude Code runs a status line or hook command: the exact
            # string through a shell, the event JSON on stdin.
            return subprocess.run(command, shell=True, cwd=self.cwd, env=env, input=json.dumps(stdin),
                                  capture_output=True, text=True, timeout=60)

        wired = wired_helpers()
        self.assertTrue(wired, "settings.json loads no helper from ~/.claude/coding-agent-kit/")
        installed = self.home / ".claude/coding-agent-kit"
        # Before the install, each command looks for its helper under the
        # spaced HOME and finds none.
        for _, command, name in wired:
            self.assertIn(name, HELPER_RUNS, f"{command} loads no helper the coding-agent-kit delivers")
            first_stdin = HELPER_RUNS[name][1][0][0]
            result = run(command, first_stdin)
            self.assertEqual((result.returncode, result.stdout), (1, ""), command)
            self.assertIn(str(installed / name), result.stderr)
        installed.mkdir(parents=True)
        for name in {name for _, _, name in wired}:
            shutil.copyfile(HELPERS / name, installed / name)  # only helpers these settings configure
        for _, command, name in wired:
            for stdin, status, stream in HELPER_RUNS[name][1]:
                with self.subTest(helper=name, stdin=stdin):
                    result = run(command, stdin)
                    self.assertEqual(result.returncode, status, result.stderr)
                    if stream:
                        self.assertTrue(getattr(result, stream).strip(), f"{name} wrote nothing to {stream}")
                    else:
                        self.assertEqual((result.stdout, result.stderr), ("", ""))


class ProjectGuides(unittest.TestCase):
    def test_nested_global_guides_are_excluded_from_project_memory(self):
        # The global guides are real CLAUDE.md/AGENTS.md files under home/; a
        # Claude Code session in any checkout or worktree must not load them
        # as nested project guides.
        patterns = json.loads((ROOT / ".claude/settings.json").read_text(encoding="utf-8"))["claudeMdExcludes"]
        env = {name: value for name, value in os.environ.items() if not name.upper().startswith("GIT_")}
        listed = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, env=env, check=True,
                                capture_output=True, timeout=30).stdout.decode("utf-8").split("\0")
        nested = sorted(path for path in listed
                        if "/" in path and path.rsplit("/", 1)[1] in ("CLAUDE.md", "AGENTS.md"))
        self.assertEqual(nested, ["home/dot_claude/CLAUDE.md", "home/dot_codex/AGENTS.md"])
        for path in nested:
            with self.subTest(guide=path):
                self.assertTrue(any(fnmatch.fnmatchcase((ROOT / path).as_posix(), pattern) for pattern in patterns),
                                patterns)


if __name__ == "__main__":
    unittest.main()
