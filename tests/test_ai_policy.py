"""Portable AI policy and agent-instruction invariants, read from the sources.

Standard library only: no chezmoi or network. The modify
templates carry these portable values onto every host (test_chezmoi_claude.py,
test_chezmoi_codex.py); this suite pins the values themselves. Each check is a
pure function, and the mutation cases prove it rejects the drift it names.
"""

import copy
import json
from pathlib import Path
import re
import shutil
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]
# The portable sources; the policy files live in home/.policy/.
CLAUDE_SETTINGS = ROOT / "home/.policy/claude-settings.json"
CLAUDE_GUIDE = ROOT / "home/dot_claude/CLAUDE.md"
CODEX_GUIDE = ROOT / "home/dot_codex/AGENTS.md"
CODEX_RULES = ROOT / "home/dot_codex/rules/portable.rules"
STUB = ROOT / "CLAUDE.md"
REPOSITORY_GUIDE = ROOT / "AGENTS.md"

# The accepted broad-allow set (docs/ai-config.md, permission policy rationale).
# The 1M-context models whose auto-compact window every host keeps on auto.
AUTO_COMPACT_MODELS = ("claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5",
                       "claude-fable-5-2", "claude-fable-5-1")
EXPECTED_ALLOW = frozenset({
    "WebSearch",
    "mcp__plugin_everything-claude-code_github__search_code",
    "mcp__plugin_everything-claude-code_github__get_file_contents",
    "Bash(git commit *)",
    "Bash(rmdir *)",
    "Bash(mv *)",
    "Bash(git add *)",
    "Bash(git push *)",
    "Bash(git pull *)",
    "Bash(git clone *)",
    "Bash(git reset *)",
    "Bash(git restore *)",
    "Bash(git checkout *)",
    "Bash(curl *)",
    "Bash(wget *)",
    "Bash(ssh *)",
    "Bash(scp *)",
    "Bash(rsync *)",
    "Bash(shk *)",
    "Bash(.venv/bin/shk *)",
    "Bash(./.venv/bin/shk *)",
    "Bash(python -m sherlock_kit *)",
    "Bash(tee *)",
    "Bash(source *)",
    "Bash(. *)",
    "Bash(pip install *)",
    "Bash(pip3 install *)",
    "Bash(uv pip install *)",
    "Bash(conda install *)",
    "Bash(mamba install *)",
    "Bash(npm install *)",
    "Bash(pnpm install *)",
    "Bash(yarn add *)",
    "Bash(brew install *)",
    "Bash(gh api *)",
    "Bash(gh pr create *)",
    "Bash(gh pr merge *)",
    "Bash(gh issue create *)",
    "Bash(gh release create *)",
})
# AGENTS.md "Preserve Claude permission tiers": ask holds only sudo; deny holds
# sudo pip/pip3, sudo rm and the exact root and home rm patterns, never with a
# trailing wildcard.
EXPECTED_ASK = ["Bash(sudo *)"]
EXPECTED_DENY = [
    "Bash(sudo pip:*)",
    "Bash(sudo pip3:*)",
    "Bash(sudo rm *)",
    "Bash(rm -rf /)",
    "Bash(rm -fr /)",
    "Bash(rm -rf ~)",
    "Bash(rm -fr ~)",
]
# Ordinary rm, git clean and npx stay out of the arrays so auto mode classifies them.
UNSAFE_ALLOW_FRAGMENTS = ("rm ", "git clean", "sudo", "npx")
# Claude Code before 2.1.285 reads only agents-md@builtin; newer clients accept either.
PLUGIN_IDS = ("agents-md@builtin", "cc-plugin-agents-md@builtin")
INSTRUCTION_FILES = {"options": {"instructionFiles": "claude-md-and-agents-md"}}
# Present and empty, so the modify template's merge clears plugin-copied hooks on a live file.
CLEARED_HOOKS = ("SessionStart", "Stop", "SessionEnd")

CLAUDE_ONLY_BULLET = "- Before destructive or difficult-to-reverse actions"
CODEX_ONLY_FIRST = "- Keep routine, scoped cleanup autonomous"
CODEX_ONLY_LAST = "- Before an exceptionally destructive action"
CLUSTER_HEADING = b"## Stanford clusters\n"
CLUSTER_RULES = (
    b"dotfiles sync shk", b"~/.local/bin/shk", b"explicitly selected project environment",
    b"Use only existing control masters", b"Never authenticate for the user or substitute raw SSH",
    b"For Sherlock, follow `sherlock-kit`", b"/etc/agents/AGENTS.md", b"after summaries or compaction",
    b"Numbered site rules take precedence",
    b"For Marlowe, use `sherlock-kit-marlowe`", b"shk --site marlowe", b"marlowe-plain",
    b"Site documentation takes precedence", b"require campaign authorization",
    b"user-approved cost ceiling covering all attempts",
    b"before submitting runnable jobs, requesting allocations, or releasing holds",
    b"CPU-only allowance in the skill counts as that ceiling only for eligible `preempt` jobs via `submit`",
    b"separate user approval for each GPU round",
)

# Routine workspace-local execution stays bounded by the active permission
# profile and host-local rules, never by the portable prompt layer.
ROUTINE_COMMANDS = (
    "git add README.md",
    "git commit -m update",
    "source .venv/bin/activate",
    "bash -lc 'echo $HOME'",
    "python -c 'print(1)'",
    "uv run pytest",
    "conda run -n research python analysis.py",
    "git push origin main",
    "curl -LsS https://example.com",
    "ssh lab-ubuntu hostname",
    "ssh sherlock-plain hostname",
    "ssh -oBatchMode=yes -oProxyCommand=false sherlock-plain cat /etc/agents/AGENTS.md",
    "shk status --all",
    "npx prettier --check .",
    "pip install package",
    "gh pr create --fill",
)
REVIEWED_COMMANDS = (
    "git reset --hard HEAD~1",
    "git clean -fd",
    "rm -rf build",
    "rm -Rf build",
    "rm -f -r build",
    "Remove-Item -Recurse build",
    "rd /s build",
    "shred secret.txt",
    "dd if=image.raw of=device.img",
    "mkfs /dev/example",
    "sudo apt-get update",
)

# Commands and the tier the portable Claude arrays must give them. The global
# guides send agents to the cluster login nodes through sherlock-kit (shk exec),
# and ssh to every host, the cluster aliases included, stays allowed with no ask
# rule, as do scp and rsync. None is no rule: auto mode classifies.
CLAUDE_DECISIONS = {
    "ask": (
        "sudo apt-get update",
    ),
    "allow": (
        "ssh sherlock-plain hostname",
        "ssh -oBatchMode=yes -oProxyCommand=false sherlock-plain cat /etc/agents/AGENTS.md",
        "ssh -o BatchMode=yes marlowe-plain squeue --me",
        "ssh marlowe-plain",
        "ssh user@sherlock-dtn ls",
        "ssh -O check sherlock-dtn",
        "ssh lab-ubuntu hostname",
        "ssh -oBatchMode=yes mac uptime",
        "scp results.csv sherlock-dtn:scratch/",
        "rsync -a data/ sherlock-dtn:scratch/data/",
        "shk",
        "shk exec -- cat /etc/agents/AGENTS.md",
        "shk --site marlowe submit --task demo --dry-run",
        ".venv/bin/shk doctor",
        "./.venv/bin/shk status --all",
        "python -m sherlock_kit status --all",
    ),
    "deny": (
        "sudo rm -rf build",
        "rm -rf /",
    ),
    None: (
        "uv run shk doctor",
        "sshfs sherlock-plain: mnt",
        "rm -rf build",
    ),
}


def read_text(path):
    return path.read_bytes().decode("utf-8")


def claude_policy_problems(settings, expected_allow=EXPECTED_ALLOW):
    problems = []
    permissions = settings.get("permissions") or {}
    allow = permissions.get("allow") or []
    if len(allow) != len(set(allow)) or set(allow) != expected_allow:
        problems.append("permissions.allow differs from the reviewed broad-allow set")
    if permissions.get("ask") != EXPECTED_ASK:
        problems.append("permissions.ask must hold only Bash(sudo *)")
    if permissions.get("deny") != EXPECTED_DENY:
        problems.append("permissions.deny must be exactly the reviewed sudo and root/home rm rules")
    problems.extend(f"permissions.allow names {fragment!r} in {rule!r}"
                    for rule in allow for fragment in UNSAFE_ALLOW_FRAGMENTS if fragment in rule)
    if permissions.get("defaultMode") != "auto":
        problems.append("permissions.defaultMode must be auto")
    auto_mode = settings.get("autoMode") or {}
    if auto_mode.get("classifyAllShell") is not True:
        problems.append("autoMode.classifyAllShell must be true")
    for key in ("allow", "soft_deny"):
        if "$defaults" not in (auto_mode.get(key) or []):
            problems.append(f"autoMode.{key} must keep the literal $defaults")
    if settings.get("effortLevel") != "xhigh":
        problems.append("effortLevel must be xhigh")
    model_settings = settings.get("modelSettings") or {}
    problems.extend(f"modelSettings.{model}.autoCompactWindow must be auto"
                    for model in AUTO_COMPACT_MODELS
                    if (model_settings.get(model) or {}).get("autoCompactWindow") != "auto")
    problems.extend(f"modelSettings.{model} may hold only autoCompactWindow"
                    for model, entry in model_settings.items()
                    if not isinstance(entry, dict) or set(entry) != {"autoCompactWindow"})
    hooks = settings.get("hooks") or {}
    problems.extend(f"hooks.{event} must be present and empty"
                    for event in CLEARED_HOOKS if hooks.get(event) != [])
    if settings.get("attribution") != {"commit": "", "pr": ""}:
        problems.append("attribution must stay disabled for commits and pull requests")
    plugin_configs = settings.get("pluginConfigs") or {}
    problems.extend(f"pluginConfigs.{plugin_id} must load CLAUDE.md and AGENTS.md"
                    for plugin_id in PLUGIN_IDS if plugin_configs.get(plugin_id) != INSTRUCTION_FILES)
    if "model" in settings:
        problems.append("portable settings must not declare model")
    return problems


def bash_rule_matches(rule, command):
    """Claude Code's documented Bash rule matching (code.claude.com/docs/en/permissions).

    A `*` matches any text, spaces included; a trailing ` *` (or `:*`) that is the
    rule's only wildcard also matches the bare command. Compound-command splitting
    and wrapper stripping happen before this and are out of scope here.
    """
    if not (rule.startswith("Bash(") and rule.endswith(")")):
        return False
    pattern = rule[len("Bash("):-1]
    if pattern.endswith(":*"):
        pattern = pattern[:-2] + " *"
    if pattern.endswith(" *") and pattern.count("*") == 1:
        regex = re.escape(pattern[:-2]) + "(?: .*)?"
    else:
        regex = ".*".join(re.escape(part) for part in pattern.split("*"))
    return re.fullmatch(regex, command, re.DOTALL) is not None


def claude_decision(permissions, command):
    """Deny, then ask, then allow: the first tier with a matching rule decides."""
    for tier in ("deny", "ask", "allow"):
        if any(bash_rule_matches(rule, command) for rule in permissions.get(tier) or ()):
            return tier
    return None


def claude_decision_problems(permissions):
    return [f"{command!r} resolves to {claude_decision(permissions, command)}, not {expected}"
            for expected, commands in CLAUDE_DECISIONS.items() for command in commands
            if claude_decision(permissions, command) != expected]


def codex_rules_problems(text):
    problems = []
    if not text.strip():
        problems.append("portable Codex rules are empty")
    if re.search(r'decision\s*=\s*"allow"', text):
        problems.append("portable Codex rules must not grant cross-host allow rules")
    if re.search(r'decision\s*=\s*"forbidden"', text):
        problems.append("portable Codex rules must keep destructive commands reviewable")
    if re.search(r"(/Users/|/home/|/apps/)", text):
        problems.append("portable Codex rules contain a host-specific path")
    problems.extend(f"routine command remains in portable prompt policy: {command}"
                    for command in ROUTINE_COMMANDS if command in text)
    problems.extend(f"required auto-review guardrail is missing: {command}"
                    for command in REVIEWED_COMMANDS if command not in text)
    return problems


def guide_problems(claude_text, codex_text):
    claude_lines = claude_text.split("\n")
    codex_lines = codex_text.split("\n")
    claude_only = [i for i, line in enumerate(claude_lines) if line.startswith(CLAUDE_ONLY_BULLET)]
    first = [i for i, line in enumerate(codex_lines) if line.startswith(CODEX_ONLY_FIRST)]
    last = [i for i, line in enumerate(codex_lines) if line.startswith(CODEX_ONLY_LAST)]
    if len(claude_only) != 1:
        return ["CLAUDE.md must hold exactly one Claude-only destructive-action bullet"]
    if len(first) != 1 or len(last) != 1 or last[0] < first[0]:
        return ["AGENTS.md must hold exactly one Codex-only destructive-action bullet range"]
    shared_claude = claude_lines[:claude_only[0]] + claude_lines[claude_only[0] + 1:]
    shared_codex = codex_lines[:first[0]] + codex_lines[last[0] + 1:]
    if shared_claude != shared_codex:
        return ["global CLAUDE.md and AGENTS.md diverge outside the tool-specific destructive-action bullets"]
    if not any("Use local `gh`" in line and "For GitHub, never use MCP or app connectors" in line
               and "SU MCP Gateway" in line and "or ask to authorize them" in line for line in shared_codex):
        return ["global guides must require local gh for GitHub and exclude connector use and authorization prompts"]
    if not any("local work, including commits" in line and "or commit, stop there" in line for line in shared_codex):
        return ["global guides must distinguish implementation from a commit-only request"]
    if not any("Push, open or merge PRs" in line and "remote state only as authorized" in line
               for line in shared_codex):
        return ["global guides must keep remote actions subject to authorization"]
    if not any("Commit incrementally" in line and "every branch" in line and "every worktree" in line
               and "including `main`" in line for line in shared_codex):
        return ["global guides must require incremental commits in every checkout"]
    if not any("merge task branches into local `main`" in line and "preserving the original commits" in line
               for line in shared_codex):
        return ["global guides must preserve task commits during integration"]
    if not any("`type(scope): summary`" in line and "including merges" in line for line in shared_codex):
        return ["global guides must require scoped commit subjects by default, including merges"]
    if not any("Use subagents only when" in line and "materially improves speed or quality" in line
               and "disjoint ownership" in line for line in shared_codex):
        return ["global guides must limit delegation to useful independent work"]
    if not any("only worktrees and branches you created and manage for this task" in line
               and "Leave app-managed worktrees and branches to the app" in line for line in shared_codex):
        return ["global guides must limit cleanup to worktrees the agent created and manages for the task"]
    return []


def cluster_problems(guides):
    problems = []
    sections = []
    for name, content in guides.items():
        if content.count(CLUSTER_HEADING) != 1:
            problems.append(f"{name}: expected one Stanford clusters section")
            continue
        section = content.split(CLUSTER_HEADING, 1)[1].split(b"\n## ", 1)[0]
        for phrase in CLUSTER_RULES:
            if phrase not in section:
                problems.append(f"{name}: missing cluster guidance: {phrase.decode()}")
        if re.search(rb"\bv?\d+\.\d+(?:\.\d+)?\b", section):
            problems.append(f"{name}: global cluster policy must not pin a release")
        sections.append(section)
    if len(sections) == len(guides) and len(set(sections)) != 1:
        problems.append("global Stanford cluster sections differ")
    return problems


def stub_problems(stub_text, repository_guide_exists):
    problems = []
    if stub_text.split("\n", 1)[0] != "@AGENTS.md":
        problems.append("CLAUDE.md must start with @AGENTS.md so Claude Code imports the shared guide")
    if not repository_guide_exists:
        problems.append("the AGENTS.md that CLAUDE.md imports is missing")
    return problems


AUTO_MODE_PROTECTED = ("home/", ".chezmoiroot", "~/.claude", "~/.codex", "~/.ssh", "~/.config",
                       "~/.local/state/chezmoi", "conda", "mamba", "Python environment",
                       "untracked or unstaged work")


def auto_mode_problems(auto):
    """Loosened or malformed autoMode prose; [] when allow/soft_deny/environment keep $defaults and every protection."""
    problems = []
    for name in ("allow", "soft_deny", "environment"):
        rules = auto.get(name)
        if not isinstance(rules, list) or rules[:1] != ["$defaults"] or rules.count("$defaults") != 1:
            problems.append(f"{name} must start with the single literal $defaults")
            continue
        for index, rule in enumerate(rules[1:], 1):
            if not isinstance(rule, str) or not rule.isascii() or not rule.isprintable():
                problems.append(f"{name}[{index}] must be printable ASCII prose")
    prose = " ".join(rule for rule in auto.get("soft_deny") or ()
                     if isinstance(rule, str) and rule != "$defaults")
    problems.extend(f"soft_deny does not protect {subject}"
                    for subject in AUTO_MODE_PROTECTED if subject not in prose)
    return problems


def _without(subject):
    def mutate(auto):
        auto["soft_deny"] = [rule.replace(subject, "") for rule in auto["soft_deny"]]
    return mutate


AUTO_MODE_MUTATIONS = {
    "allow loses $defaults": lambda auto: auto["allow"].remove("$defaults"),
    "soft_deny loses $defaults": lambda auto: auto["soft_deny"].remove("$defaults"),
    "allow gains non-ASCII prose": lambda auto: auto["allow"].append("Removing caches \u2014 allowed."),
    "soft_deny moves $defaults": lambda auto: auto["soft_deny"].append(auto["soft_deny"].pop(0)),
    "allow repeats $defaults": lambda auto: auto["allow"].append("$defaults"),
    "soft_deny gains non-ASCII prose": lambda auto: auto["soft_deny"].append("Never remove caches \u2014 ever."),
    "environment loses $defaults": lambda auto: auto["environment"].remove("$defaults"),
    "environment gains non-ASCII prose": lambda auto: auto["environment"].append("Research \u2014 science."),
    **{f"soft_deny drops {subject}": _without(subject) for subject in AUTO_MODE_PROTECTED},
}


class PortablePolicyTests(unittest.TestCase):
    def test_claude_settings_hold_the_reviewed_policy(self):
        self.assertEqual(claude_policy_problems(json.loads(read_text(CLAUDE_SETTINGS))), [])

    def test_claude_rules_give_each_example_its_tier(self):
        permissions = json.loads(read_text(CLAUDE_SETTINGS))["permissions"]
        self.assertEqual(claude_decision_problems(permissions), [])

    def test_bash_rule_matcher_follows_the_documented_examples(self):
        # The wildcard table of code.claude.com/docs/en/permissions.
        documented = {
            "Bash(npm run build)": (("npm run build",), ("npm run build --watch",)),
            "Bash(npm run *)": (("npm run build", "npm run test --watch", "npm run"), ("npm install",)),
            "Bash(git log * main)": (("git log --oneline main", "git log -5 main"), ("git log main", "git push origin main")),
            "Bash(git * main)": (("git merge main", "git push origin main"), ("git log",)),
            "Bash(* --version)": (("node --version",), ("node -v",)),
            "Bash(ls *)": (("ls -la", "ls"), ("lsof",)),
            "Bash(ls*)": (("ls -la", "lsof"), ()),
            "Bash(* --help *)": (("npm --help x",), ("npm --help",)),
            "Bash(ls:*)": (("ls -la", "ls"), ("lsof",)),
        }
        for rule, (matches, misses) in documented.items():
            for command in matches:
                with self.subTest(rule=rule, command=command):
                    self.assertTrue(bash_rule_matches(rule, command))
            for command in misses:
                with self.subTest(rule=rule, command=command):
                    self.assertFalse(bash_rule_matches(rule, command))

    def test_codex_rules_are_prompt_only_portable_guardrails(self):
        self.assertEqual(codex_rules_problems(read_text(CODEX_RULES)), [])

    def test_global_guides_share_policy_except_for_destructive_actions(self):
        self.assertEqual(guide_problems(read_text(CLAUDE_GUIDE), read_text(CODEX_GUIDE)), [])

    def test_global_cluster_guidance_is_shared_and_version_free(self):
        guides = {"CLAUDE.md": CLAUDE_GUIDE.read_bytes(), "AGENTS.md": CODEX_GUIDE.read_bytes()}
        self.assertEqual(cluster_problems(guides), [])

    def test_repository_claude_md_only_imports_agents_md(self):
        self.assertEqual(stub_problems(read_text(STUB), REPOSITORY_GUIDE.is_file()), [])


class PolicyMutationTests(unittest.TestCase):
    """Each check rejects the drift it names; this is the suite's RED evidence."""

    def assert_rejected(self, problems):
        self.assertNotEqual(problems, [], "a policy mutation passed its check")

    def test_claude_mutations(self):
        settings = json.loads(read_text(CLAUDE_SETTINGS))
        mutations = {
            "allow gains a rule": lambda s: s["permissions"]["allow"].append("Bash(make *)"),
            "allow repeats a rule": lambda s: s["permissions"]["allow"].append("WebSearch"),
            "ask gains a rule": lambda s: s["permissions"]["ask"].append("Bash(git clean *)"),
            "deny rm gains a wildcard": lambda s: s["permissions"]["deny"].__setitem__(3, "Bash(rm -rf /*)"),
            "deny drops sudo rm": lambda s: s["permissions"]["deny"].remove("Bash(sudo rm *)"),
            "deny missing": lambda s: s["permissions"].pop("deny"),
            "defaultMode": lambda s: s["permissions"].__setitem__("defaultMode", "acceptEdits"),
            "classifyAllShell": lambda s: s["autoMode"].__setitem__("classifyAllShell", False),
            "allow $defaults": lambda s: s["autoMode"]["allow"].remove("$defaults"),
            "soft_deny $defaults": lambda s: s["autoMode"]["soft_deny"].remove("$defaults"),
            "effortLevel": lambda s: s.__setitem__("effortLevel", "medium"),
            "autoCompactWindow size": lambda s: s["modelSettings"]["claude-opus-5-5"]
                .__setitem__("autoCompactWindow", 1000000),
            "autoCompactWindow model missing": lambda s: s["modelSettings"].pop("claude-fable-5-2"),
            "per-model effortLevel": lambda s: s["modelSettings"]["claude-sonnet-5-5"]
                .__setitem__("effortLevel", "high"),
            "cleared hook missing": lambda s: s["hooks"].pop("SessionStart"),
            "cleared hook filled": lambda s: s["hooks"]["Stop"].append({"hooks": []}),
            "attribution": lambda s: s["attribution"].__setitem__("commit", "Generated with an agent"),
            "agents-md@builtin plugin ID": lambda s: s["pluginConfigs"].pop("agents-md@builtin"),
            "cc-plugin-agents-md@builtin plugin ID": lambda s: s["pluginConfigs"]["cc-plugin-agents-md@builtin"]["options"]
                .__setitem__("instructionFiles", "claude-md"),
            "portable model": lambda s: s.__setitem__("model", None),
        }
        for name, mutate in mutations.items():
            with self.subTest(mutation=name):
                mutated = copy.deepcopy(settings)
                mutate(mutated)
                self.assert_rejected(claude_policy_problems(mutated))
        for rule in ("Bash(rm -r *)", "Bash(git clean *)", "Bash(sudo ls)", "Bash(npx *)"):
            with self.subTest(unsafe=rule):
                mutated = copy.deepcopy(settings)
                mutated["permissions"]["allow"].append(rule)
                # Even a reviewed allow set that names it is refused.
                self.assert_rejected(claude_policy_problems(
                    mutated, expected_allow=frozenset(mutated["permissions"]["allow"])))

    def test_claude_decision_mutations(self):
        permissions = json.loads(read_text(CLAUDE_SETTINGS))["permissions"]
        mutations = {
            "cluster ssh asks": lambda p: p["ask"].append("Bash(ssh *sherlock-plain*)"),
            "ssh to any host asks": lambda p: p["ask"].append("Bash(ssh *)"),
            "ssh leaves allow": lambda p: p["allow"].remove("Bash(ssh *)"),
            "shk leaves allow": lambda p: p["allow"].remove("Bash(shk *)"),
            "project shk leaves allow": lambda p: p["allow"].remove("Bash(.venv/bin/shk *)"),
            "rsync leaves allow": lambda p: p["allow"].remove("Bash(rsync *)"),
        }
        for name, mutate in mutations.items():
            with self.subTest(mutation=name):
                mutated = copy.deepcopy(permissions)
                mutate(mutated)
                self.assert_rejected(claude_decision_problems(mutated))

    def test_codex_rules_mutations(self):
        rules = read_text(CODEX_RULES)
        mutations = {
            "allow decision": rules + '\nprefix_rule(pattern=["host-only"], decision="allow")\n',
            "forbidden decision": rules + '\nprefix_rule(pattern = ["mkfs"], decision = "forbidden")\n',
            "host path": rules + "\n# /home/someone/bin/tool\n",
            "routine command": rules + "\n# git push origin main\n",
            "guardrail removed": rules.replace("git clean -fd", "git clean"),
            "cluster ssh prompts": rules + '\nprefix_rule(pattern = ["ssh", "sherlock-plain"], decision = "prompt",'
                                           ' match = ["ssh sherlock-plain hostname"])\n',
            "empty": "",
        }
        for name, text in mutations.items():
            with self.subTest(mutation=name):
                self.assert_rejected(codex_rules_problems(text))

    def test_guide_mutations(self):
        claude, codex = read_text(CLAUDE_GUIDE), read_text(CODEX_GUIDE)
        shared = "- Lead with the result, recommendation, or diagnosis."
        self.assertIn(shared, claude)
        mutations = {
            "shared line diverges": (claude, codex.replace(shared, "- Lead with the diagnosis.")),
            "both guides allow GitHub connectors": tuple(
                guide.replace("never use MCP or app connectors", "use MCP or app connectors")
                for guide in (claude, codex)),
            "both guides drop the GitHub authorization safeguard": tuple(
                guide.replace(" or ask to authorize them", "") for guide in (claude, codex)),
            "commit-only boundary removed": tuple(
                guide.replace("handoff, or commit", "or handoff") for guide in (claude, codex)),
            "commit implies push": tuple(
                guide.replace("remote state only as authorized", "remote state by default") for guide in (claude, codex)),
            "commits deferred until the end": tuple(
                guide.replace("Commit incrementally", "Commit only at the end") for guide in (claude, codex)),
            "worktrees exempt": tuple(
                guide.replace("every worktree", "one worktree") for guide in (claude, codex)),
            "task commits squashed": tuple(
                guide.replace("preserving the original commits", "squashing the commits") for guide in (claude, codex)),
            "commit scope dropped": tuple(
                guide.replace("type(scope): summary", "type: summary") for guide in (claude, codex)),
            "merges exempt": tuple(
                guide.replace("including merges", "except merges") for guide in (claude, codex)),
            "delegation without benefit": tuple(
                guide.replace("materially improves speed or quality", "is possible") for guide in (claude, codex)),
            "other worktrees eligible for cleanup": tuple(
                guide.replace(" you created and manage for this task", "") for guide in (claude, codex)),
            "app-managed worktrees eligible for cleanup": tuple(
                guide.replace("Leave app-managed worktrees and branches to the app", "Clean up all worktrees")
                for guide in (claude, codex)),
            "Claude bullet removed": ("\n".join(line for line in claude.split("\n")
                                                if not line.startswith(CLAUDE_ONLY_BULLET)), codex),
            "Codex range unterminated": (claude, "\n".join(line for line in codex.split("\n")
                                                           if not line.startswith(CODEX_ONLY_LAST))),
            "Codex bullet duplicated": (claude, codex + "\n" + CODEX_ONLY_FIRST + "\n"),
        }
        for name, (claude_text, codex_text) in mutations.items():
            with self.subTest(mutation=name):
                self.assert_rejected(guide_problems(claude_text, codex_text))

    def test_cluster_mutations(self):
        claude, codex = CLAUDE_GUIDE.read_bytes(), CODEX_GUIDE.read_bytes()
        pinned = CLUSTER_HEADING + b"- Use sherlock-kit v0.7.0.\n"
        mutations = {
            # Both copies, so only the version check can reject it.
            "release pinned": tuple(guide.replace(CLUSTER_HEADING, pinned) for guide in (claude, codex)),
            "sections differ": (claude, codex.replace(CLUSTER_HEADING, CLUSTER_HEADING + b"- Codex only.\n")),
            "heading repeated": (claude, codex + b"\n" + CLUSTER_HEADING + b"- again\n"),
            "section empty": tuple(guide.replace(CLUSTER_HEADING, CLUSTER_HEADING + b"\n## Next\n")
                                   for guide in (claude, codex)),
        }
        # Mutate both guides together so parity alone cannot catch a weakened rule.
        for phrase in CLUSTER_RULES:
            mutations[f"missing {phrase!r}"] = tuple(guide.replace(phrase, b"") for guide in (claude, codex))
        for name, (claude_bytes, codex_bytes) in mutations.items():
            with self.subTest(mutation=name):
                self.assert_rejected(cluster_problems({"CLAUDE.md": claude_bytes, "AGENTS.md": codex_bytes}))

    def test_stub_mutations(self):
        stub = read_text(STUB)
        self.assert_rejected(stub_problems("# Claude Code\n" + stub, True))
        self.assert_rejected(stub_problems(stub.replace("@AGENTS.md", "@AGENTS.md\r", 1), True))
        self.assert_rejected(stub_problems(stub, False))


class AutoModeProseTests(unittest.TestCase):
    def portable_auto_mode(self):
        return json.loads(read_text(CLAUDE_SETTINGS))["autoMode"]

    def test_auto_mode_prose_keeps_defaults_and_protections(self):
        self.assertEqual(auto_mode_problems(self.portable_auto_mode()), [])

    def test_auto_mode_check_rejects_loosened_or_malformed_prose(self):
        auto = self.portable_auto_mode()
        baseline = set(auto_mode_problems(auto))
        for label, mutate in AUTO_MODE_MUTATIONS.items():
            with self.subTest(label):
                mutated = copy.deepcopy(auto)
                mutate(mutated)
                self.assertTrue(set(auto_mode_problems(mutated)) - baseline, label)


CODEX = shutil.which("codex")


@unittest.skipUnless(CODEX, "optional installed-Codex exec-policy checks (codex not on PATH)")
class InstalledCodexExecPolicyTests(unittest.TestCase):
    def check(self, *command):
        result = subprocess.run([CODEX, "execpolicy", "check", "--rules", str(CODEX_RULES), "--", *command],
                                capture_output=True, text=True, encoding="utf-8", timeout=60,
                                stdin=subprocess.DEVNULL, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_simple_file_operations_match_no_rule(self):
        for command in (("rm", "artifact.txt"), ("rm", "-f", "artifact.txt"),
                        ("rmdir", "empty-directory"), ("mv", "source.txt", "destination.txt"),
                        ("git", "reset", "--soft", "HEAD~1")):
            with self.subTest(command=command):
                output = self.check(*command)
                self.assertRegex(output, r'"matchedRules"\s*:\s*\[\]')
                self.assertNotRegex(output, r'"decision"\s*:')

    def test_routine_remote_commands_match_no_rule(self):
        for command in (("ssh", "lab-ubuntu", "hostname"), ("ssh", "-o", "BatchMode=yes", "mac", "uptime"),
                        ("ssh", "sherlock-plain", "hostname"),
                        ("ssh", "-oBatchMode=yes", "-oProxyCommand=false", "sherlock-plain", "cat",
                         "/etc/agents/AGENTS.md"),
                        ("scp", "results.csv", "sherlock-dtn:scratch/"),
                        ("rsync", "-a", "data/", "sherlock-dtn:scratch/data/"),
                        ("shk", "exec", "--", "cat", "/etc/agents/AGENTS.md")):
            with self.subTest(command=command):
                self.assertRegex(self.check(*command), r'"matchedRules"\s*:\s*\[\]')

    def test_destructive_commands_prompt_for_review(self):
        for command in REVIEWED_COMMANDS:
            with self.subTest(command=command):
                self.assertRegex(self.check(*command.split()), r'"decision"\s*:\s*"prompt"')


if __name__ == "__main__":
    unittest.main()
