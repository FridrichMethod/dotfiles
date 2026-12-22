"""The deployed tmux config loads TPM offline and agrees with bootstrap.

Use a private server and a fake TPM: no user's server, plugins, shell startup
files or network are reached. Real upstream plugin smoke checks are manual.
"""
import csv
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
# Every tmux target and its chezmoi source (tests/fixtures/chezmoi/targets.tsv).
TMUX_FILES = {
    ".tmux.conf": ROOT / "home/dot_tmux.conf",
    ".config/tmux/floax.conf": ROOT / "home/dot_config/tmux/floax.conf",
    ".config/tmux/metric.py": ROOT / "home/dot_config/tmux/metric.py",
    ".config/tmux/modern.conf": ROOT / "home/dot_config/tmux/modern.conf",
    ".config/tmux/which-key.conf": ROOT / "home/dot_config/tmux/which-key.conf",
}
CONFIG = TMUX_FILES[".tmux.conf"]
TMUX = shutil.which("tmux")
TMUX_FLOOR = (3, 4)
# Linux CI sets this: there a missing or below-floor tmux fails instead of
# skipping every real-tmux case unseen.
REQUIRE_TMUX = os.environ.get("DOTFILES_TEST_REQUIRE_TMUX") == "1"
PLUGINS = {
    "tmux-plugins/tpm": "tpm",
    "tmux-plugins/tmux-resurrect": "resurrect.tmux",
    "sainnhe/tmux-fzf": "main.tmux",
    "tmux-plugins/tmux-continuum": "continuum.tmux",
}
CUSTOM_PLUGINS = {
    "laktak/extrakto": ("extrakto", "extrakto.tmux"),
    "tmux-plugins/tmux-yank": ("tmux-yank", "yank.tmux"),
    "omerxx/tmux-floax": ("tmux-floax", "floax.tmux"),
    "alexwforsythe/tmux-which-key": ("tmux-which-key", "plugin.sh.tmux"),
    "tmux-plugins/tmux-cpu": ("tmux-cpu", "cpu.tmux"),
    "tmux-plugins/tmux-battery": ("tmux-battery", "battery.tmux"),
}


def manifest(name):
    with (ROOT / "config/bootstrap" / name).open() as source:
        return {row["id"]: row for row in csv.DictReader(
            (line for line in source if line.strip() and not line.startswith("#")),
            delimiter="\t",
        )}


class PluginProvisioning(unittest.TestCase):
    def test_custom_plugins_have_matching_unix_installation_and_probes(self):
        clones, probes = manifest("git-clones.tsv"), manifest("tools.tsv")
        config = "\n".join(path.read_text() for path in
                           TMUX_FILES.values() if path.suffix == ".conf")
        for plugin, (identifier, entry) in CUSTOM_PLUGINS.items():
            with self.subTest(plugin=plugin):
                self.assertIn(plugin, config)
                self.assertIn(identifier, clones)
                self.assertIn(identifier, probes)
                destination = f"$HOME/.tmux/plugins/{plugin.split('/')[1]}"
                self.assertEqual(clones[identifier]["dest"], destination)
                self.assertEqual(clones[identifier]["url"], f"https://github.com/{plugin}.git")
                self.assertEqual(clones[identifier]["hosts"], "unix")
                self.assertEqual(probes[identifier]["probe"], f"file:{destination}/{entry}")
                self.assertEqual(probes[identifier]["hosts"], "unix")
                self.assertEqual(probes[identifier]["doc"], "S3-clones")

    def test_declared_plugins_are_installed_and_probed_on_unix(self):
        # TPM reads @plugin declarations from the config, not show-options
        # (which contains only the final value of the repeated @plugin key).
        declared = []
        for line in CONFIG.read_text().splitlines():
            words = shlex.split(line, comments=True)
            if words[:3] == ["set", "-g", "@plugin"]:
                declared.append(words[3])
        self.assertEqual(declared, list(PLUGINS))
        clones, probes = manifest("git-clones.tsv"), manifest("tools.tsv")
        for plugin, entry in PLUGINS.items():
            with self.subTest(plugin=plugin):
                name = plugin.split("/")[1]
                self.assertIn(name, clones)
                self.assertIn(name, probes)
                destination = f"$HOME/.tmux/plugins/{name}"
                self.assertEqual(clones[name]["dest"], destination)
                self.assertEqual(clones[name]["url"], f"https://github.com/{plugin}.git")
                self.assertEqual(clones[name]["hosts"], "unix")
                self.assertEqual(probes[name]["probe"], f"file:{destination}/{entry}")
                self.assertEqual(probes[name]["hosts"], "unix")
                self.assertEqual(probes[name]["doc"], "S3-clones")

    def test_tmux_file_map_covers_every_tmux_source(self):
        # A new tmux source must join TMUX_FILES, or no case here reads it.
        self.assertEqual(set(TMUX_FILES.values()),
                         {ROOT / "home/dot_tmux.conf", *(ROOT / "home/dot_config/tmux").iterdir()})
        for target, path in TMUX_FILES.items():
            with self.subTest(target=target):
                self.assertTrue(path.is_file(), path)


class VersionFloor(unittest.TestCase):
    def test_manifest_floor_instead_of_runtime_version_gates(self):
        # The config uses tmux 3.4 menu styles, popups and display-menu without
        # checks; hpc-login-env.yml mirrors this floor (test_bootstrap_manifest).
        for path in sorted(TMUX_FILES.values()):
            with self.subTest(path=str(path.relative_to(ROOT))):
                self.assertNotRegex(path.read_text(encoding="utf-8"),
                                    r"#\{version\}|tmux\s+-V")
        self.assertEqual(manifest("tools.tsv")["tmux"]["floor"], "3.4")


def real_tmux_problem():
    """Why the real-tmux cases cannot run here, or None."""
    if os.name != "posix":
        return "real tmux runs only on POSIX"
    if not TMUX:
        return "tmux is not on PATH"
    try:
        reported = subprocess.run([TMUX, "-V"], capture_output=True, text=True,
                                  timeout=10).stdout.strip()
    except (OSError, subprocess.SubprocessError) as error:
        return f"{TMUX} -V failed: {error}"
    # "tmux 3.4", "tmux 3.2a", "tmux next-3.6"; "tmux master" has no number.
    version = re.search(r"(\d+)\.(\d+)", reported)
    if not version or (int(version[1]), int(version[2])) < TMUX_FLOOR:
        return f"{TMUX} reports {reported!r}, not tmux 3.4 or newer"
    return None


class TmuxConfiguration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        problem = real_tmux_problem()
        if problem and REQUIRE_TMUX:
            raise AssertionError(f"DOTFILES_TEST_REQUIRE_TMUX=1, but {problem}")
        if problem:
            raise unittest.SkipTest(f"optional real tmux is unavailable: {problem}")

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="tmux-", dir="/tmp")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.home = self.root / "home with spaces"
        self.home.mkdir()
        self.config = self.home / ".tmux.conf"
        for target, source in TMUX_FILES.items():
            (self.home / target).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, self.home / target)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        # Config shell commands need the native tool on this isolated PATH.
        (self.bin / "tmux").symlink_to(TMUX)
        for command in ("git", "curl", "wget"):
            executable = self.bin / command
            executable.write_text('#!/bin/sh\necho unexpected-network >> "$HOME/network"\nexit 99\n')
            executable.chmod(0o755)
        self.env = {
            "HOME": str(self.home), "SHELL": "/bin/sh", "TERM": "xterm-256color",
            "PATH": f"{self.bin}:/usr/bin:/bin", "LC_ALL": "C",
            "XDG_CONFIG_HOME": str(self.home / ".config"),
        }
        self.socket = self.root / "socket"
        self.addCleanup(self.stop_server)
        self.tmux("-f", "/dev/null", "new-session", "-d", "-s", "fixture", "/bin/sh")

    def tmux(self, *args, check=True):
        result = subprocess.run(
            [TMUX, "-S", str(self.socket), *args], env=self.env,
            capture_output=True, text=True, timeout=10,
        )
        if check:
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, "")
        return result.stdout.strip()

    def stop_server(self):
        self.tmux("kill-server", check=False)

    def source(self):
        self.tmux("source-file", str(self.config))
        self.assertFalse((self.home / "network").exists(), "config attempted a network install")

    def option(self, name):
        return self.tmux("show-options", "-gqv", name)

    def test_missing_tpm_keeps_native_tmux_usable_offline(self):
        self.source()
        for name, value in {
            "prefix": "C-b", "mouse": "on", "history-limit": "100000",
            "base-index": "1", "pane-base-index": "1", "renumber-windows": "on",
        }.items():
            with self.subTest(option=name):
                self.assertEqual(self.option(name), value)
        self.assertFalse((self.home / ".tmux").exists())
        self.assertEqual(self.tmux("list-sessions", "-F", "#{session_name}"), "fixture")

    def test_native_theme_and_copy_keys_work_without_any_plugins(self):
        self.source()
        self.assertIn("bg=default", self.option("status-style"))
        self.assertIn("#cba6f7", self.option("pane-active-border-style"))
        self.assertEqual(self.option("mode-keys"), "vi")
        self.assertIn("copy-selection", self.tmux("list-keys", "-T", "copy-mode-vi", "y"))
        self.assertEqual(self.option("set-clipboard"), "on")
        # An application that resets its cursor inherits the pane default.
        self.assertEqual(self.tmux("display-message", "-p", "#{cursor-style}"), "blinking-bar")
        # Neovim reads Esc promptly and receives focus events.
        self.assertEqual(self.tmux("show-options", "-sqv", "escape-time"), "10")
        self.assertEqual(self.tmux("show-options", "-sqv", "focus-events"), "on")
        # Reload must preserve every native pane and the ordinary previous-window key.
        before = self.tmux("list-panes", "-a", "-F", "#{pane_id}")
        self.source()
        self.assertEqual(before, self.tmux("list-panes", "-a", "-F", "#{pane_id}"))
        self.assertIn("previous-window", self.tmux("list-keys", "-T", "prefix", "p"))

    def attach(self, columns):
        """Attach a client inside a second private tmux, used as its terminal."""
        self.terminal = ["-S", str(self.root / f"terminal-{columns}")]
        self.addCleanup(subprocess.run, [TMUX, *self.terminal, "kill-server"],
                        env=self.env, capture_output=True, timeout=10)
        client = shlex.join([TMUX, "-u", "-S", str(self.socket), "attach-session", "-t", "7"])
        for command in (["-f", "/dev/null", "new-session", "-d", "-x", str(columns), "-y", "12",
                         f"env -u TMUX -u TMUX_PANE {client}"],
                        ["set-option", "-g", "status", "off"],
                        ["set-option", "-g", "prefix", "None"]):
            subprocess.run([TMUX, *self.terminal, *command], env=self.env, check=True, timeout=10)

    def type(self, key):
        subprocess.run([TMUX, *self.terminal, "send-keys", key], env=self.env,
                       check=True, timeout=10)

    def bar(self, *expected, absent=()):
        """Return the drawn status line once it shows and hides the given texts."""
        deadline = time.monotonic() + 8
        while True:
            screen = subprocess.run([TMUX, "-u", *self.terminal, "capture-pane", "-p"],
                                    env=self.env, capture_output=True, timeout=10)
            lines = screen.stdout.decode().splitlines()
            line = lines[-1] if lines else ""
            if (all(text in line for text in expected)
                    and not any(text in line for text in absent)):
                # Every capsule is whole: caps alternate, left then right.
                self.assertRegex(re.sub("[^\ue0b6\ue0b4]", "", line), "^(\ue0b6\ue0b4)+$")
                return line
            if time.monotonic() > deadline:
                self.fail(f"status line {line!r} lacks {expected} or shows {absent}")
            time.sleep(0.05)

    def sessions(self, windows, others=()):
        """Load the config with session 7 holding the named windows."""
        self.source()
        project = self.home / "project"
        project.mkdir(exist_ok=True)
        for index, name in enumerate(windows):
            command = (("new-session", "-s", "7") if index == 0 else ("new-window", "-t", "7:"))
            self.tmux(*command, "-d", "-n", name, "-c", str(project), "/bin/sh")
        self.tmux("select-window", "-t", "7:1")
        for name in others:
            self.tmux("new-session", "-d", "-s", name, "/bin/sh")

    def ring(self, *names):
        # Let the metric jobs of a new client finish, since each one redraws it.
        # Then nothing but the bell can, before the 15 seconds of status-interval.
        time.sleep(1)
        for name in names:
            self.tmux("send-keys", "-t", f"{name}:", "printf '\\a'", "Enter")

    def test_status_survives_plugin_rewriters_with_spaces_in_home(self):
        scripts = self.home / ".tmux/plugins/tmux-cpu/scripts"
        scripts.mkdir(parents=True)
        for metric, value in (("cpu", "  7"), ("ram", "93.4")):
            script = scripts / f"{metric}_percentage.sh"
            script.write_text(f'#!/bin/sh\nprintf "%s%%" "{value}"\n')
            script.chmod(0o755)
        self.sessions(["editor", "train"])
        # CPU, battery and continuum read status via show-options before
        # writing it back. This exposes tmux's literal-dollar escaping and, in
        # this C locale, the loss of glyphs.
        for _ in range(3):
            for side in ("status-left", "status-right"):
                self.tmux("set-option", "-g", side, self.option(side))
        self.attach(150)
        host = self.tmux("display-message", "-p", "#{=18:host_short}")
        self.bar("7", "project", "1  editor", "2  train", " 7%", "93%", host)
        # Calm loads are green, and 90% or more is red.
        drawn = subprocess.run([TMUX, "-u", *self.terminal, "capture-pane", "-e", "-p"],
                               env=self.env, capture_output=True, timeout=10).stdout.decode()
        self.assertRegex(drawn, r"38;2;166;227;161m[^%]* 7%[^%]*38;2;243;139;168m[^%]*93%")

    def test_modes_are_named_without_moving_the_windows(self):
        self.sessions(["editor", "train"], ["0", "11"])
        # An automatically named window keeps its name in a mode too.
        self.tmux("set-option", "-w", "-t", "7:1", "automatic-rename", "on")
        self.tmux("split-window", "-d", "-t", "7:1", "/bin/sh")
        self.attach(150)
        column = self.bar("2  train", absent=("editor", "PREFIX", "11")).index("train")
        self.type("C-b")
        # The prefix lists every session, one-character names first.
        line = self.bar("PREFIX")
        names = line[line.index("PREFIX"):line.index("\ue0b4")].split()[1:]
        self.assertCountEqual(names, ["0", "7", "11", "fixture"])
        self.assertCountEqual(names[:2], ["0", "7"])
        self.assertEqual(line.index("train"), column)
        self.type("Escape")
        self.bar("train", absent=("PREFIX",))
        self.tmux("copy-mode", "-t", "7:1")
        self.assertEqual(self.bar("COPY").index("train"), column)
        time.sleep(0.8)  # Past tmux's automatic rename interval.
        self.assertEqual(self.bar("COPY").index("train"), column)
        self.tmux("send-keys", "-t", "7:1", "-X", "cancel")
        for command, word in (("clock-mode", "CLOCK"), ("choose-tree", "CHOOSE")):
            self.tmux(command, *(["-Z"] if word == "CHOOSE" else []), "-t", "7:1")
            self.assertEqual(self.bar(word).index("train"), column)
            self.type("q")
            self.bar("train", absent=(word,))
        self.tmux("set-option", "-w", "-t", "7:1", "synchronize-panes", "on")
        self.assertEqual(self.bar("SYNC", absent=("COPY",)).index("train"), column)

    def test_bells_in_other_sessions_stay_visible_when_columns_run_out(self):
        others = [f"job-{number}" for number in range(10, 15)]
        self.sessions(["zsh", "claude", "codex"], others)
        self.attach(180)
        self.bar("3  codex", absent=("\U000f009e",))
        self.ring(*others)
        self.bar("\U000f009e  " + " ".join(others), "project")
        # Narrow: a count, then a bell beside the current window.
        # Even the longest host name, cut to 18 characters, fits here.
        self.attach(84)
        self.bar("\U000f009e  5", "3  codex", absent=("project",))
        for number in range(4, 14):
            self.tmux("new-window", "-d", "-t", "7:", "-n", "window", "/bin/sh")
        self.bar("\uf489", "\U000f009e \ue0b61  zsh", "13", absent=("window", "claude"))
        self.tmux("copy-mode", "-t", "7:1")
        self.bar("\U000f018f", "\U000f009e \ue0b61  zsh")

    def test_wide_terminals_show_every_session_in_full(self):
        others = [f"project-{number:02}" for number in range(1, 11)]
        self.sessions(["zsh"], others)
        self.attach(340)
        self.ring(*others)
        self.bar("\U000f009e  " + " ".join(others) + "\ue0b4")
        self.type("C-b")
        self.bar("PREFIX", *others)

    def test_names_with_format_characters_are_shown_literally(self):
        # new-window -n expands formats itself, so escape these hashes for it.
        self.sessions(["C##", "#[bg=red]x", "a,b}##S"])
        self.attach(150)
        self.bar("1  C#", "2  #[bg=red]x", "3  a,b}#S")

    def test_only_split_windows_label_their_panes(self):
        self.tmux("split-window", "-d", "-t", "fixture:", "/bin/sh")
        self.tmux("new-window", "-d", "-t", "fixture:", "-n", "single", "/bin/sh")
        def labels():
            return dict(line.split() for line in self.tmux(
                "list-windows", "-t", "fixture", "-F",
                "#{window_panes} #{pane-border-status}").splitlines())
        # Windows older than the config follow it too.
        self.source()
        self.assertEqual(labels(), {"2": "top", "1": "off"})
        self.tmux("split-window", "-d", "-t", "fixture:single", "/bin/sh")
        self.assertEqual(labels(), {"2": "top"})
        self.tmux("resize-pane", "-Z", "-t", "fixture:single")
        self.assertEqual(self.tmux("display-message", "-p", "-t", "fixture:single",
                                   "#{pane-border-status}"), "off")

    def test_menu_autobuild_is_disabled_without_startup_installers(self):
        self.source()
        self.assertEqual(self.option("@tmux-which-key-disable-autobuild"), "1")
        self.assertFalse((self.home / ".tmux/plugins/tmux-which-key").exists())
        binding = self.tmux("list-keys", "-T", "prefix", "Space")
        self.assertIn("display-menu", binding)
        self.assertIn("+Sessions", binding)

    def test_floor_features_load_unconditionally(self):
        self.source()
        self.assertEqual(self.option("@tpm_plugins").split()[-2:], [
            "alexwforsythe/tmux-which-key", "omerxx/tmux-floax"])
        for name, value in {
            "popup-style": "bg=#1e1e2e,fg=#cdd6f4", "popup-border-style": "fg=#cba6f7",
            "popup-border-lines": "rounded", "menu-style": "bg=#1e1e2e,fg=#cdd6f4",
            "menu-selected-style": "bg=#cba6f7,fg=#1e1e2e,bold",
            "menu-border-style": "fg=#cba6f7", "menu-border-lines": "rounded",
            "@extrakto_clip_mode": "bg",
        }.items():
            with self.subTest(option=name):
                self.assertEqual(self.option(name), value)
        # FloaX's corrected bindings load only once its shipped script exists.
        self.assertEqual(self.tmux("list-keys", "-T", "prefix", "M-f", check=False), "")
        floax = self.home / ".tmux/plugins/tmux-floax/scripts/floax.sh"
        floax.parent.mkdir(parents=True)
        floax.write_text("#!/bin/sh\n")
        floax.chmod(0o755)
        # Like tmux-yank, extrakto's OSC 52 choice follows the session
        # environment: a session-only SSH client turns it on, and a session
        # removal hides a server-global SSH_CONNECTION. (update-environment
        # refreshes only SSH_CONNECTION of the gate's variables, so a server
        # started over SSH keeps SSH_CLIENT/SSH_TTY and stays on OSC 52.) tmux
        # expands "$VAR" itself from the global environment.
        self.tmux("set-environment", "-t", "fixture", "SSH_CONNECTION", "fixture-ssh")
        self.source()
        self.assertEqual(self.option("@extrakto_clip_mode"), "tmux_osc52")
        self.tmux("set-environment", "-g", "SSH_CONNECTION", "fixture-ssh")
        self.tmux("set-environment", "-t", "fixture", "-r", "SSH_CONNECTION")
        self.source()
        self.assertEqual(self.option("@extrakto_clip_mode"), "bg")
        self.assertIn("scripts/floax.sh", self.tmux("list-keys", "-T", "prefix", "M-f"))
        tools = shlex.split(self.tmux("display-message", "-p", "#{@wk_menu_tools}"))
        self.assertIn("Floating shell (M-f)", tools)

    def test_optional_plugin_registration_is_idempotent_and_remote_aware(self):
        for command in ("fzf", "pbcopy"):
            executable = self.bin / command
            executable.write_text("#!/bin/sh\nexit 0\n")
            executable.chmod(0o755)
        self.source()
        first = self.option("@tpm_plugins").split()
        self.assertIn("laktak/extrakto", first)
        self.assertIn("tmux-plugins/tmux-yank", first)
        self.source()
        self.assertEqual(first, self.option("@tpm_plugins").split())
        self.assertEqual(len(first), len(set(first)))
        # Sessions retain removals from update-environment, which override a
        # server-global value. Model the SSH client's session environment.
        self.tmux("set-environment", "-t", "fixture", "SSH_CONNECTION",
                  "127.0.0.1 1234 127.0.0.1 22")
        self.source()
        self.assertNotIn("tmux-plugins/tmux-yank", self.option("@tpm_plugins").split())

    def test_remote_reload_removes_previous_desktop_clipboard_bindings(self):
        for table, key in (("prefix", "y"), ("prefix", "Y"),
                           ("copy-mode", "MouseDragEnd1Pane"),
                           ("copy-mode-vi", "MouseDragEnd1Pane")):
            self.tmux("bind-key", "-T", table, key, "run-shell", "desktop-clipboard-marker")
        self.tmux("set-environment", "-t", "fixture", "SSH_CONNECTION", "fixture-ssh")
        self.source()
        self.assertNotIn("desktop-clipboard-marker", self.tmux("list-keys"))

    def test_menu_actions_preserve_quoted_directory_without_executing_its_text(self):
        self.source()
        for name in ('space \\"; set -g @cwd-injected yes; #',
                     "single 'quote' `false` #{pane_id} #S"):
            directory = self.root.resolve() / name
            directory.mkdir()
            # -c is a tmux format: escape literal hashes even when using argv.
            # Resolve /tmp as well: macOS reports its physical /private/tmp path.
            origin = self.tmux("new-window", "-P", "-F", "#{pane_id}",
                               "-c", str(directory).replace("#", "##"), "/bin/sh")
            self.assertEqual(self.tmux("display-message", "-p", "-t", origin,
                                       "#{pane_current_path}"), str(directory))
            for menu, label in (("windows", "New here"),
                                ("panes", "Split side by side"),
                                ("panes", "Split top / bottom")):
                with self.subTest(directory=name, action=label):
                    self.tmux("select-pane", "-t", origin)
                    items = shlex.split(self.tmux("display-message", "-p", f"#{{@wk_menu_{menu}}}"))
                    action = items[items.index(label) + 2]
                    # display-menu expands the action's formats before parsing it.
                    expanded = self.tmux("display-message", "-p", "-t", origin, action)
                    command = self.root / "menu-action.conf"
                    command.write_text(expanded + "\n")
                    before = set(self.tmux("list-panes", "-a", "-F", "#{pane_id}").splitlines())
                    self.tmux("source-file", str(command))
                    after = set(self.tmux("list-panes", "-a", "-F", "#{pane_id}").splitlines())
                    self.assertEqual(len(after - before), 1)
                    pane = (after - before).pop()
                    try:
                        self.assertEqual(self.tmux("display-message", "-p", "-t", pane,
                                                   "#{pane_current_path}"), str(directory))
                        self.assertEqual(self.option("@cwd-injected"), "")
                    finally:
                        self.tmux("kill-pane", "-t", pane)

    def test_menu_does_not_run_commands_from_a_window_name(self):
        self.source()
        items = shlex.split(self.tmux("display-message", "-p", "#{@wk_menu_windows}"))
        action = items[items.index("Close") + 2]
        self.tmux("rename-window", "-t", "fixture:", 'x" ; set -g @name-injected yes ; "')
        # display-menu expands the action's formats before parsing it.
        expanded = self.tmux("display-message", "-p", "-t", "fixture:", action)
        self.assertNotIn("injected", expanded)
        self.assertIn("Close window #W? (y/n)", expanded)

    def test_recovery_policy_uses_a_concrete_host_directory(self):
        self.source()
        for name, value in {
            "@resurrect-processes": "false",
            "@resurrect-capture-pane-contents": "off",
            "@resurrect-dir": f"~/.local/share/tmux/resurrect/{socket.gethostname()}",
            "@continuum-save-interval": "15",
            "@continuum-restore": "on", "@continuum-boot": "off",
            "status": "on",
        }.items():
            with self.subTest(option=name):
                self.assertEqual(self.option(name), value)
        self.assertEqual(self.tmux("show-environment", "-g", "TMUX_FZF_ORDER"),
                         "TMUX_FZF_ORDER=session|window|pane")

    def pane_update_mark(self, name):
        """_DOTFILES_CHECKED as a new pane's command inherits it, or ''."""
        record = self.home / name
        self.tmux("new-window", "-d", "/bin/sh", "-c",
                  'printenv _DOTFILES_CHECKED > "$1"; tmux wait-for -S "$2"',
                  "sh", str(record), name)
        self.tmux("wait-for", name)
        return record.read_text().strip()

    def test_new_panes_drop_the_login_update_mark_of_the_starting_shell(self):
        # A server typed in a shell that already ran the login update inherits
        # that shell's exported mark and hands it to every pane, whose shells
        # then never update (scripts/chezmoi-update.sh).
        self.stop_server()
        # The stopped server may still be removing its socket.
        self.socket = self.root / "marked-socket"
        self.env["_DOTFILES_CHECKED"] = "1"
        self.tmux("-f", "/dev/null", "new-session", "-d", "-s", "fixture", "/bin/sh")
        self.assertEqual(self.pane_update_mark("inherited"), "1")
        self.source()
        self.assertEqual(self.pane_update_mark("removed"), "")

    def test_tpm_uses_bootstrap_directory_and_reloads_with_spaces_in_home(self):
        tpm = self.home / ".tmux/plugins/tpm/tpm"
        tpm.parent.mkdir(parents=True)
        tpm.write_text(
            '#!/bin/sh\n'
            'printf "%s\\n" "$TMUX_PLUGIN_MANAGER_PATH" >> "$HOME/tpm-loaded"\n'
            f'{shlex.quote(TMUX)} set-option -g @test-tpm-loaded yes\n'
            f'{shlex.quote(TMUX)} bind-key -T prefix M-u display-message tpm-clean\n'
        )
        tpm.chmod(0o755)
        self.source()
        self.source()
        self.assertEqual(self.option("@test-tpm-loaded"), "yes")
        # TPM's clean key would delete the host-gated clones setup-host owns.
        self.assertNotIn("tpm-clean", self.tmux("list-keys", "-T", "prefix"))
        self.assertEqual((self.home / "tpm-loaded").read_text().splitlines(),
                         [str(self.home / ".tmux/plugins") + "/"] * 2)
        self.assertEqual(self.tmux("list-sessions", "-F", "#{session_name}"), "fixture")


@unittest.skipUnless(os.name == "posix", "Unix-only metric forwarder")
class MetricForwarding(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="tmux-metric-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.home = self.root / "home with spaces"
        self.home.mkdir()
        self.scripts = self.home / ".tmux/plugins/tmux-cpu/scripts"
        self.scripts.mkdir(parents=True)
        script = self.scripts / "cpu_percentage.sh"
        script.write_text('#!/bin/sh\nprintf "%s" "$TMPDIR" > "$HOME/forwarded-tmpdir"\nprintf "42%%"\n')
        script.chmod(0o755)
        self.env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin",
                    "TMPDIR": str(self.root / "shared-temp")}
        self.forwarder = TMUX_FILES[".config/tmux/metric.py"]

    def run_metric(self, argument="cpu"):
        result = subprocess.run([sys.executable, "-I", "-B", str(self.forwarder), argument],
                                env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        return result.stdout

    def test_upstream_metric_uses_private_cache_without_changing_host_tmpdir(self):
        self.assertEqual(self.run_metric(), "42%")
        cache = Path((self.home / "forwarded-tmpdir").read_text())
        self.assertNotEqual(str(cache), self.env["TMPDIR"])
        self.assertEqual(cache.stat().st_mode & 0o777, 0o700)
        self.assertEqual(cache.stat().st_uid, os.getuid())
        self.assertEqual(self.env["TMPDIR"], str(self.root / "shared-temp"))

    def test_symlink_or_shared_cache_is_refused_without_running_upstream(self):
        cache = self.home / ".cache/tmux-metrics"
        cache.parent.mkdir()
        outside = self.root / "outside"
        outside.mkdir()
        cache.symlink_to(outside, target_is_directory=True)
        self.assertEqual(self.run_metric(), "")
        self.assertFalse((self.home / "forwarded-tmpdir").exists())
        cache.unlink()
        cache.mkdir(mode=0o755)
        cache.chmod(0o755)
        self.assertEqual(self.run_metric(), "")
        self.assertEqual(cache.stat().st_mode & 0o777, 0o755)
        self.assertFalse((self.home / "forwarded-tmpdir").exists())

if __name__ == "__main__":
    unittest.main()
