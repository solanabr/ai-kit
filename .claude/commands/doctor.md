---
description: "Read-only check of toolchain and kit config, with one fix-it command per failure"
model: sonnet
---

Run the thirteen checks below, then report. Status values: `OK` healthy, `WARN` works but fix soon, `FAIL` blocks workflows, `n/a` not applicable.

## Checks

**1. Core toolchain.** `node --version`, `npm --version`. OK when both exist and node is 18+. Missing: `brew install node` / `npm install -g @anthropic-ai/claude-code`. `claude --version` gives the Claude Code version. If it is refused — firewall rule sets before 9 deny every nested `claude`, `--version` included — or fails, report the version as `unknown`; the user sees it in `/status`. WARN below 2.1.295: safe-ai-skill's hooks still run, but this version ignores their `onFailure`, so a gate whose engine cannot start lets the call through instead of blocking it: `claude update`.

**2. Solana CLI and cluster.** `solana --version`; `solana config get | grep "RPC URL"`; `solana balance --url devnet`.
- WARN devnet balance 0: `solana airdrop 2 --url devnet`
- WARN cluster is mainnet during development: `solana config set --url devnet`
- FAIL no CLI: `sh -c "$(curl -sSfL https://release.anza.xyz/stable/install)"`

**3. Rust/Anchor toolchain** (`n/a` unless `Anchor.toml` or `programs/` exists). `rustc --version`, `cargo --version`, `anchor --version`, `avm --version`.
- FAIL no rustc/cargo: `curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh`
- FAIL no anchor: `cargo install --git https://github.com/solana-foundation/anchor avm --force && avm install latest && avm use latest`
- WARN `anchor --version` differs from `anchor_version` in `Anchor.toml`: `avm use <version>`

**4. Git submodules.** `git submodule status`; lines starting with a space are OK.
- FAIL `-` prefix (uninitialized): `git submodule update --init --recursive`
- WARN `+` prefix (checkout differs from the recorded SHA): `git submodule update --recursive`, or `/resync` if intentional

**5. Environment keys.** Expected names come from `.env.example`, which is tracked and holds no values. What is actually set comes from `safe-ai-skill env keys`, which prints one line per key, `set`, `empty` or `placeholder`, and never a value. Do not read `.env`: a value read into the transcript has already left the machine, and safe-ai-skill denies the read from Medium.
```bash
grep -oE '^[A-Z_]+=' .env.example 2>/dev/null | tr -d = | sort -u   # expected names
[ -f .env ] || echo "NO_ENV"
safe-ai-skill env keys 2>/dev/null || echo "HELPER_UNAVAILABLE"
```
The core `colosseum` skill is the one credential that is not an env key: it signs in through a helper that keeps the token in the OS store. Check it the same way the skill does, which neither reads nor prints a credential:
```bash
npx --yes @colosseum-org/copilot-connect status 2>&1 | tail -3 || echo "HELPER_UNAVAILABLE"
```
- `n/a` when there is no network or npx is unavailable.
- WARN no connection: `npx @colosseum-org/copilot-connect login` (Node 20+; `--device` where no browser can open). Until then the colosseum skill has nothing to query.
- `n/a — skipped (safe-ai-skill unavailable, check 11)` on `HELPER_UNAVAILABLE` with a `.env` present: list the expected names and stop.
- WARN key missing, `empty` or `placeholder`: `/setup-mcp` (MCP keys) or edit `.env` by hand
- FAIL `NO_ENV`: `cp .env.example .env`, then `/setup-mcp`

**6. Kit version vs upstream.**
```bash
cat .claude/VERSION
git ls-remote --tags --sort=-v:refname https://github.com/solanabr/ai-kit | head -3
```
- WARN behind the latest tag: `/update`, or from a shell `SOLANA_AI_KIT_BRANCH="$(bash .claude/bin/kit-ref.sh)" bash .claude/bin/update.sh` (`.agents/bin/` for `--agents` installs); preview with `--dry-run`
- FAIL no `VERSION` file (corrupted or pre-1.0 config): the same update command

**7. MCP config.**
```bash
python3 -c "import json; d=json.load(open('.mcp.json')); print('\n'.join(d.get('mcpServers', {}).keys()))" \
  2>/dev/null || echo "INVALID or missing .mcp.json"
if grep -q '"surfpool"' .mcp.json 2>/dev/null; then
  surfpool --version 2>/dev/null || echo "MISSING surfpool CLI"
fi
grep -q 'memsearch-mcp' .mcp.json 2>/dev/null && echo "RETIRED memsearch-mcp entry"
```
OK when it parses and lists the default servers (helius, solana-dev, context7) plus any the user added.
- FAIL parse failure: `curl -fsSL https://raw.githubusercontent.com/solanabr/ai-kit/main/.mcp.json -o .mcp.json`
- WARN a listed server's API key failed check 5: `/setup-mcp`
- WARN `surfpool` listed but the CLI is missing: `curl -sL https://run.surfpool.run/ | bash` (or `brew install txtx/taps/surfpool`)
- WARN `memsearch-mcp` listed: that npm package is not published, so the server never starts; delete the `memsearch` entry from `.mcp.json`. memsearch ships as a Claude Code plugin instead (`/plugin marketplace add zilliztech/memsearch`, `/plugin install memsearch`, then restart Claude Code)

**8. Dual-install guard.** The plugin (`/plugin install solana-ai-kit@stbr`) and a full install (`install.sh` into `.claude/`) in the same project double-load commands, hooks and MCP servers (`/deploy` beside `/solana-ai-kit:deploy`, the banner printed twice).
Detect it from the project config alone. `$HOME/.claude/settings.json` is outside the working directory, so High's read fence refuses it.
```bash
[ -f .claude/VERSION ] && echo "FULL_INSTALL present"
grep -qE '"solana-ai-kit@[^"]*"[[:space:]]*:[[:space:]]*true' .claude/settings.json 2>/dev/null \
  && echo "PLUGIN enabled (project scope)"
[ -f .claude/VERSION ] && [ -f .agents/VERSION ] && echo "DUAL_INSTALL .claude/ and .agents/"
```
OK with exactly one of the two, `n/a` with neither. WARN with both; the fix is to pick one: `/plugin uninstall solana-ai-kit` (keeps the full install's permissions/sandbox policy and ext/ submodules), or remove the project `.claude/` and rely on the plugin, which carries neither. Report user-scope enablement as `unknown` whenever check 9 shows the read fence on — a plugin enabled only in `~/.claude/settings.json` is invisible then, and `/plugin` is where the user can see it.
`DUAL_INSTALL` (a regular install beside an `--agents` one) is OK and works, but add one line to the report naming which side is governed, since this is where symmetry gets assumed: the rules, sandbox and hooks in `.claude/settings.json` bind Claude Code sessions only, and Codex, opencode or any other harness reading `.agents/` runs against the same repo, keys and clusters with none of them. There is no fix to offer.

**9. Firewall tier.** `.claude/security.json` declares the tier; `bash .claude/bin/firewall.sh apply` writes the kit's generated `permissions` block into `.claude/settings.json` and records the exact rule strings it wrote in `enforced.ruleIds`. The apply also writes the tier into the `tier:` line of `.safe-ai-skill/policy.yaml`: safe-ai-skill (check 11) reads it there as a floor, not from `security.json`, and writes the sandbox into `.claude/settings.local.json`. `firewall.sh show` names a policy whose tier differs (`drift`). Read the files, edit none.
```bash
python3 - <<'PY'
import json, pathlib
def load(p):
    f = pathlib.Path(p)
    return json.loads(f.read_text()) if f.is_file() else {}
sec, cfg = load(".claude/security.json"), load(".claude/settings.json")
loc = load(".claude/settings.local.json")
perms = cfg.get("permissions") or {}
sb = cfg.get("sandbox") or {}
live = {r for k in ("deny", "ask", "allow") for r in (perms.get(k) or [])}
live |= set(sb.get("excludedCommands") or [])
live |= set((sb.get("network") or {}).get("deniedDomains") or [])
for k in ("denyRead", "allowRead", "denyWrite", "allowWrite"):
    live |= set((sb.get("filesystem") or {}).get(k) or [])
enf = sec.get("enforced") or {}
rec = set(enf.get("ruleIds") or [])
def tier(r):  # the maintainer tier is written as relaxed plus "maintainer": true
    return "maintainer" if r.get("maintainer") is True and r.get("tier") in (None, "", "relaxed") else r.get("tier")
print("declared:", tier(sec) or (sec.get("declared") or {}).get("tier") or "none")
print("enforced:", tier(enf) or "none")
print("live_rules:", len(live), "recorded:", len(rec), "absent:", len(rec - live))
print("sandbox:", (cfg.get("sandbox") or {}).get("enabled"), "sandbox_local:", (loc.get("sandbox") or {}).get("enabled"),
      "sandbox_user:", (load(pathlib.Path.home() / ".claude/settings.json").get("sandbox") or {}).get("enabled"))
print("full_install:", pathlib.Path(".claude/VERSION").is_file())
print("config_dir:", pathlib.Path(".claude/VERSION").parent.name)
want = 0
for line in (pathlib.Path(".claude/bin/firewall.sh").read_text().splitlines()
             if pathlib.Path(".claude/bin/firewall.sh").is_file() else []):
    if line.startswith("RULE_SET_VERSION"):
        want = int("".join(c for c in line.split("=", 1)[1] if c.isdigit()) or 0)
        break
print("rule_set:", enf.get("ruleSetVersion") or 0, "shipped:", want)
PY
bash .claude/bin/firewall.sh show 2>/dev/null | grep 'keypair\.json'
```
These states look alike and are not. Read them in this order; stop at the first that matches.
- `n/a` `config_dir: .agents`: an `--agents` install, which ships no `security.json`, no firewall and no `settings.json`, because no harness parses permission rules or a hooks array under `.agents/`. There is no tier to check and nothing to fix; enforcement needs a regular install run under Claude Code.
- FAIL declared or enforced `maintainer`: **the kit's maintainer tier is in force**, so the agent can rewrite the hook scripts in `.claude/hooks/` and the safe-ai-skill policy in `.safe-ai-skill/`. It exists only for working on the solana-ai-kit repository itself. Lead the whole report with this row, above the table, even in the kit repo: it is easy to forget once the kit work is done, and the next commit would fail `validate.sh` on it. Fix: `bash .claude/bin/firewall.sh apply relaxed`
- `n/a` declared `off`: the kit adds no rule but the hook-script deny, and safe-ai-skill runs at the user's own tier (check 11). Nothing is wrong — do not offer a fix. If the user wants the firewall itself off, that is `safe-ai-skill tier off`, in their own terminal.
- WARN `live_rules: 0` and `full_install: False`: this is the plugin path — no kit tier applies, and safe-ai-skill runs at the user's own tier, with its Solana rules off until `solana: on` is in its policy, user-wide in `~/.safe-ai-skill/policy.yaml` (check 11). For a tier, do a full install: `bash <(curl -fsSL https://raw.githubusercontent.com/solanabr/ai-kit/main/install.sh)`
- FAIL `live_rules: 0` and `full_install: True`: a full install whose `settings.json` lost its policy block. Regenerate: `bash .claude/bin/firewall.sh apply`
- WARN `live_rules` > 0 and `declared: none`: rules are present but no tier is recorded — an install from before the firewall. Pick the default: `/firewall relaxed`
- WARN `sandbox`, `sandbox_local` or `sandbox_user` is `False`: safe-ai-skill writes no sandbox while any settings file sets `sandbox.enabled` to false, so the tier's read and write fence is off. Name the file; the user decides. In the project files the fix is to drop the key: `python3 -c "import json;p='<file>';d=json.load(open(p));(d.get('sandbox') or {}).pop('enabled',None);json.dump(d,open(p,'w'),indent=2)"`
- FAIL `declared` ≠ `enforced`: a tier was declared but the generated rules are still the old tier's. Re-apply: `bash .claude/bin/firewall.sh apply`
- FAIL `absent` > 0: rules the last apply recorded are missing from `settings.json` — hand-edited, or a partial merge. Same fix: `bash .claude/bin/firewall.sh apply`
- WARN `rule_set` < `shipped`: the tier was generated by an older rule set, so rules added since then are not in force, and rules dropped since then still are. Below 2, `medium`/`high` are not denying `context-mode`'s code executor; below 3, no tier is denying edits to `.safe-ai-skill/policy.yaml`; below 4, `high` is not denying Cloudflare's `execute`; below 5, no tier is denying the `--receive-pack`/`--upload-pack`/`--exec` git transport overrides or `gh issue delete`, and `medium`/`high` are not denying `gh api`; below 6, no tier is denying `gh repo delete` or `git config alias.*` (a git alias makes the dangerous verb vanish from every later command line), and `medium`/`high` are not denying Playwright's `browser_run_code_unsafe` and `browser_network_request`, nor `high` its `browser_evaluate`; below 7, no tier is denying `git --config-env` (the `git -c` code-execution route reading its value from an environment variable) or `git reflog delete`/`drop`, and `high` is not denying the file tools a repository's `.git/config` and `.git/hooks/`; below 8, `medium` is not denying writes to the project's `.env` and its variants, nor `high` reads of them; below 9, no tier has the permission rule for `git --exec-path=` (git running the helpers it finds in a directory the command names); the egress hook already blocks it from Relaxed up; below 10, every tier still denies `git -C <dir>` outright, every nested `claude` (`claude --version` included), `git branch -D`, `kill -9`/`pkill`/`killall`, container removal and `bash -c` (so memsearch's recall cannot run at any tier), `relaxed` still denies `gh` its host file inside the sandbox, and `medium`/`high` are not denying `docker volume rm` or `docker compose down -v`; below 11, `high` does not ask before a workflow starts or before a command is retried outside the sandbox; below 12, no tier denies `solana transfer`, `spl-token burn`/`close` or the other every-tier on-chain denies when a global option comes first (`solana -um transfer`), nor `solana close-vote-account` or `solana authorize-nonce-account`; below 13, every tier still denies a `git -c` that comes straight after `git` or after `git -C <dir>`, whatever its value, so auditor-skill's `git -c core.fsmonitor=false <subcommand>` is refused, as is `-c core.hooksPath=/dev/null`; below 14, no tier denies `dash -c` or `ksh -c`, nor the keychain tool by path, `/usr/bin/security`; below 15, the credential rules predate safe-ai-skill's shared list: `medium` and `high` do not deny the cloud CLIs' token stores, no tier denies a wallet extension's IndexedDB store or `cat` of the dotenvx and varlock key stores, and `off` and `relaxed` still refuse `solana transfer`, `spl-token burn` and the rest of the on-chain group on every cluster, devnet and a local validator included; below 16, the file tools' allow rules are the `Read(*)` forms, which Claude Code v2.1.317 and later warns about at every session start and which reach different paths on different versions, and on Linux and WSL2 no `cargo` command starts in the sandbox for a user without a `~/.cargo/config.toml`; below 17, the kit still writes a sandbox block of its own beside safe-ai-skill's, and its own copies of safe-ai-skill's denies, which override safe-ai-skill's verdicts: destructive git, `gh secret set` and the default signer on a test cluster are denied where safe-ai-skill asks, and every tier, Off included, keeps them. `/update` re-applies automatically; to do it now: `bash .claude/bin/firewall.sh apply`
- OK otherwise: report the tier and the rule count. At `relaxed`, add one line saying what it leaves open that `medium` and `high` close: the project's `.env` is readable to the agent, and a skill's set-up line may run `bash -c`, which is what lets memsearch's recall run.

Whatever the row, each line the last command prints is a FAIL of its own: the `Read()` deny or sandbox `denyRead` it names keeps sandboxed commands from reading `target/deploy/*-keypair.json`, and `anchor build`, `keys` and `deploy`, refused that read, write a new keypair over the file, so the program id changes. No tier writes such a rule and `/update` leaves it in place, so removing it is the user's step. Until then nobody should run anchor in this project. Fix, with the file and the rule from the line: `python3 -c "import json;p='<file>';d=json.load(open(p));d['permissions']['deny'].remove('<rule>');json.dump(d,open(p,'w'),indent=2,ensure_ascii=False)"`, or `d['sandbox']['filesystem']['denyRead']` for a sandbox entry.

Whatever the row, Claude Code reloads permission rules when a settings file changes, so a tier change binds the running session too.

**10. Retired guards.** The kit's four guard hooks are retired: `secrets-guard.sh` and `fetch-exec-guard.sh` first, then `onchain-guard.sh` and `egress-guard.sh` (hook set 6). safe-ai-skill (check 11) gates what they covered — credential reads, download-and-run commands, nested Claude Code launches, on-chain writes, git, `gh`, publishes and requests that carry secrets — with the kit's entries in `.safe-ai-skill/policy.yaml`: `solana: on`, which turns its Solana rules on, and the raise-only ones. `/update` deletes their scripts while they are unmodified kit copies and keeps an edited one. It never removes a `settings.json` entry, and an entry exits 0 when its script is gone, so a leftover entry costs nothing.
```bash
python3 - <<'PY'
import json, pathlib
def load(p):
    f = pathlib.Path(p)
    return json.loads(f.read_text()) if f.is_file() else {}
hooks = load(".claude/settings.json").get("hooks") or {}
names = ("secrets-guard.sh", "secrets-guard.awk", "fetch-exec-guard.sh", "fetch-exec-guard.awk",
         "onchain-guard.sh", "onchain-guard.awk", "onchain-cluster.awk", "egress-guard.sh",
         "egress-guard.awk", "kit-code-size.awk")
print("scripts:", ", ".join(n for n in names if pathlib.Path(".claude/hooks", n).is_file()) or "none")
print("entries:", sum(1 for es in hooks.values() if isinstance(es, list) for e in es
                      for h in (e.get("hooks") or [])
                      if any(g in (h.get("command") or "") for g in ("secrets-guard", "fetch-exec-guard",
                                                                     "onchain-guard", "egress-guard"))))
print("hook_set:", int(load(".claude/security.json").get("hookSetVersion") or 0))
print("full_install:", pathlib.Path(".claude/VERSION").is_file())
print("config_dir:", pathlib.Path(".claude/VERSION").parent.name)
PY
```
Read these in order; stop at the first that matches.
- `n/a` `full_install: False`: the plugin path. The plugin's `hooks/hooks.json` registers none of them.
- OK `scripts: none`: no retired guard runs, and safe-ai-skill does their work (check 11). `entries` above 0 is harmless: each entry exits 0 without its script.
- `n/a` `config_dir: .agents`: nothing registers hooks in an `--agents` install, so the files are inert. They can be deleted.
- WARN `hook_set` below 6: this install predates the last retirement. Run `/update`; it deletes the unmodified scripts and names any it kept.
- WARN `entries` above 0 and check 11 does not report safe-ai-skill installed and enabled: `/update` keeps these guards running until it is, because they are still the only guards here. Fix check 11 first, then run `/update`, which retires them.
- WARN `entries` above 0: `/update` kept an edited copy, and `settings.json` still runs it beside safe-ai-skill, so each call is gated twice, and where the guard asks, the ask overrides an allow safe-ai-skill gives. Ask the user whether they still want it; if not, delete the files `scripts` lists.
- OK otherwise: the files `scripts` lists are on disk, but nothing runs them. They can be deleted.

**11. safe-ai-skill.** The kit's firewall: its hooks gate commands, files and MCP tools at the project's tier, with its Solana rules on and the tier set through the kit's `.safe-ai-skill/policy.yaml` (`solana: on`, `tier:`), it writes Claude Code's sandbox, and it pins skills and MCPs at session start. Without it the project has no sandbox and no guard. A full install enables it in `.claude/settings.json`, but Claude Code installs a plugin from an external source only when each user runs the install, so "enabled" and "installed" are separate questions. Claude Code's install list is an internal file, read best-effort; never run `claude` here.
```bash
python3 - <<'PY'
import json, os, pathlib, platform, re
def load(p):
    return json.loads(pathlib.Path(p).read_text())
def semver(v):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", str(v or "").strip())
    return tuple(int(x) for x in m.groups()) if m else None
pid = "safe-ai-skill@stbr"
enabled = None
for f in (".claude/settings.json", ".claude/settings.local.json"):  # the local file wins
    try:
        v = (load(f).get("enabledPlugins") or {}).get(pid)
    except (OSError, ValueError):
        continue
    if v is not None:
        enabled = v
cfg = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
here = os.path.realpath(".")
def mine(recs):  # the install records this project runs: its own, else the user-wide one
    return [r for r in recs if r.get("scope") == "user" or os.path.realpath(r.get("projectPath") or "/nonexistent") == here]
def registry():  # the registry a full install copied in, else the kit plugin's own
    try:
        return load(".claude/skills/skill-registry.json")
    except (OSError, ValueError):
        pass
    try:
        kit = (load(os.path.join(cfg, "plugins", "installed_plugins.json")).get("plugins") or {}).get("solana-ai-kit@stbr", [])
        for r in sorted(mine(kit), key=lambda r: r.get("scope") == "user"):
            return load(os.path.join(r.get("installPath") or "/nonexistent", "skills", "skill-registry.json"))
    except (OSError, ValueError, AttributeError):
        pass
    return {}
try:  # the kit's pin
    pin = [e for e in registry()["entries"] if e.get("id") == pid.split("@")[0]][0]
except (KeyError, IndexError, TypeError):
    pin = {}
want = semver(pin.get("version"))
behind, older = [], []
try:
    recs = (load(os.path.join(cfg, "plugins", "installed_plugins.json")).get("plugins") or {}).get(pid, [])
    hits = mine(recs)
    installed = ", ".join("%s %s@%s" % (r.get("scope"), r.get("version") or "?", (r.get("gitCommitSha") or "?")[:7]) for r in hits) or "no"
    for r in recs:
        have = semver(r.get("version"))
        if want and have and have < want:
            if r in hits:
                behind.append("%s %s" % (r.get("scope"), r.get("version")))
            else:
                older.append("%s %s %s" % (r.get("version"), r.get("scope"), r.get("projectPath") or "-"))
except FileNotFoundError:
    installed = "no"
except (OSError, ValueError, AttributeError):
    installed = "unknown"
print("enabled:", enabled)
print("installed:", installed)
print("pinned:", "%s@%s" % (pin.get("version") or "?", (pin.get("commit") or "?")[:7]) if pin else "unknown")
print("behind_pin:", ", ".join(behind) or "none")
print("older_elsewhere:", "; ".join(older) or "none")
print("platform:", platform.system())
print("full_install:", pathlib.Path(".claude/VERSION").is_file())
PY
```
Read these in order; stop at the first that matches.
- `n/a` no `.claude/` directory: an `--agents` install. Its hooks are Claude Code only; vet add-ons with `npx @stbr/safe-ai-skill add skill|mcp <source>`.
- WARN `enabled: False`: turned off in `settings.local.json`. That is a choice, and it turns the firewall off: no sandbox, no guard, only the kit's few rules. Report it, say that, and offer no fix.
- WARN `platform` is not `Darwin`, `Linux` or `Windows` (Git Bash): safe-ai-skill has no engine build here, so its gates fail open with a notice and only Solana CLI calls still ask. Report it; there is no fix.
- WARN `installed: unknown`: Claude Code's install list is unreadable here (High's read fence covers `~/`). Ask the user to run `claude plugin list` in their own shell.
- FAIL `installed: no` and `enabled: True`: enabled but not installed, so none of its gates run and there is no sandbox. In the user's shell, in this directory: `claude plugin marketplace update stbr || claude plugin marketplace add https://github.com/solanabr/ai-kit.git; claude plugin install safe-ai-skill@stbr --scope project`. The refresh comes first because a copy of the marketplace registered before the kit listed safe-ai-skill cannot find it, and `marketplace add` leaves a registered copy as it is; where none is registered, the refresh fails and the add registers it.
- WARN `installed: no` and `enabled: None` and `full_install: True`: an install from before safe-ai-skill was core. The same install command enables it too.
- WARN `behind_pin` other than `none`: an install this project runs is older than the kit's pin, listed as scope and version. Claude Code updates neither a plugin nor this marketplace by itself. In the user's shell, in this directory, for each scope listed: `claude plugin marketplace update stbr && claude plugin update safe-ai-skill@stbr --scope <scope>`.
- OK otherwise: report its scope, version and sha. A version above `pinned` is fine: the marketplace follows the kit's main branch, which can be ahead of this install's kit.

Then, whatever the list above said: WARN `older_elsewhere` other than `none`: other projects on this machine still run an older safe-ai-skill, each listed as version, scope and project directory. Claude Code keeps one install per project and moves none of them by itself. Give the user, for each, the line to run in their own shell, and never run it yourself, since those projects are theirs: `cd <dir> && claude plugin marketplace update stbr && claude plugin update safe-ai-skill@stbr --scope <scope>`, with the scope listed for it (`project`, or `local` for an install made through the kit plugin). For a `user` install the same, from any directory, with `--scope user`. For a directory that no longer exists, `mkdir -p <dir> && cd <dir> && claude plugin uninstall safe-ai-skill@stbr --scope <scope>` removes its record.

**12. Decision hooks.** `decisions-inject.sh` (SessionStart, SubagentStart) and `decisions-push.sh` (PreToolUse, every tool) hand the session and every subagent the user's decisions in force from the record in check 13; `decisions-report-check.sh` (SubagentStop) sends one of the kit's agents back once when its report leaves out one of its five labelled lines. It holds an agent to them where the project's instruction files carry the subagent line, or — when they don't — where the agent's own brief named the labels, as the agent-workflow commands write it; otherwise it steps aside (a plugin install, or files that predate the line until the user merges the `.upstream` copy `/update` leaves beside them). `contract:` below reports which. None of those three can block a tool call. `decisions-guard.sh` (PreToolUse) is the one that can: it refuses a subagent's write to the record, so only the main session writes it. `/update` copies the scripts and registers any the project lacks, recording the hook set it applied as `hookSetVersion` in `.claude/security.json`.
```bash
python3 - <<'PY'
import json, pathlib
def load(p):
    f = pathlib.Path(p)
    return json.loads(f.read_text()) if f.is_file() else {}
hooks = load(".claude/settings.json").get("hooks") or {}
def has(event, name):
    return any(name in (h.get("command") or "") for e in (hooks.get(event) or []) for h in (e.get("hooks") or []))
want = [("SessionStart", "decisions-inject.sh"), ("SubagentStart", "decisions-inject.sh"),
        ("PreToolUse", "decisions-push.sh"), ("SubagentStop", "decisions-report-check.sh"),
        ("PreToolUse", "decisions-guard.sh")]
print("wired:", sum(has(e, s) for e, s in want), "of", len(want))
print("missing:", ", ".join("%s/%s" % (e, s) for e, s in want if not has(e, s)) or "none")
print("scripts:", all(pathlib.Path(".claude/hooks", s).is_file() for _, s in want))
print("guard_files:", all(pathlib.Path(".claude/hooks", f).is_file() for f in ("decisions-guard.awk", "lib-tokenize.awk", "lib-headless.sh")))
print("hook_set:", load(".claude/security.json").get("hookSetVersion") or 0)
print("full_install:", pathlib.Path(".claude/VERSION").is_file())
print("config_dir:", pathlib.Path(".claude/VERSION").parent.name)
# contract: does anything ask the kit's agents for the five labelled lines? The report
# check holds an agent only where a project instruction file carries the subagent line,
# or the agent's own brief does (the agent-workflow commands write it).
labels = ("verified", "decisions made", "decisions needed", "assumptions", "next owner")
def teaches(p, strip=True):
    try:
        text = pathlib.Path(p).read_text(encoding="utf-8")
    except OSError:
        return False
    incomment = False
    for line in text.splitlines():
        if strip:
            s = line.lstrip()
            if incomment:
                incomment = "-->" not in line; continue
            if s.startswith("<!--") and "-->" not in s[4:]:
                incomment = True; continue
        if all(k in line.lower() for k in labels):
            return True
    return False
instr = ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md", "AGENTS.md"]
if any(teaches(p) for p in instr):
    print("contract: present")
elif any(teaches(".claude/commands/%s.md" % c, strip=False) for c in ("implement", "parallel", "research", "decide")):
    print("contract: briefs")
else:
    print("contract: absent")
PY
```
Read these in order; stop at the first that matches.
- `n/a` `config_dir: .agents`: an `--agents` install has no `settings.json` (check 9 says why), so nothing hands agents the list or checks their reports. `bin/decisions.sh` still records.
- `n/a` `full_install: False`: the plugin path. The plugin's own `hooks/hooks.json` carries all four, so there is nothing to register in the project.
- WARN `scripts: False`: a decision hook's script is missing, and a registration whose script is gone runs nothing, silently. Usually **this install predates the decision hooks**; `/update` copies the scripts in and registers the ones the project lacks.
- WARN `guard_files: False`: a file `decisions-guard.sh` reads is missing (`decisions-guard.awk`, `lib-tokenize.awk` or `lib-headless.sh`), so the guard lets every call through, silently. `/update` copies `hooks/` wholesale; run it.
- OK `wired: 5 of 5`: the hooks are live. `contract:` says whether the report check fires — `present`, an instruction file carries the subagent line, so every kit agent is held to the five labels; `briefs`, no instruction file does, but the agent-workflow commands (`/implement`, `/parallel`, `/research`, `/decide`) still brief their agents with the labels, so those are held and any other agent steps aside; `absent`, nothing asks for the labels, so the check steps aside for every agent (the line was never merged in, or the commands were removed). Informational, not a fault. Report check 13's state beside it.
- WARN `wired: 0` and `hook_set` below 4: the scripts are on disk, but `/update`'s registration has not run since they shipped, or it skipped this project. Run `/update`; it prints `[registered]`, or `[skipped]` with the reason.
- WARN `wired: 0`: `/update` registered them and they were removed since — **removed on purpose**. Report it and offer no fix; the kit re-registers them only when a later version changes its hook set.
- WARN anything else (`wired` 1 to 4): partly hand-edited. Name what `missing` lists and let the user decide; do not rewrite it. A missing `PreToolUse/decisions-guard.sh` means a subagent can write the record.

**13. Decision record.** The record is a directory under the clone's git directory, `$(git rev-parse --git-common-dir)/decisions/`, shared by every worktree of the clone. The hooks inject its `in-force.md`, the list `.claude/bin/decisions.sh` regenerates on every write. Read the directory directly rather than through the helper, whose `in-force` and `hash` can rewrite files, and never print an entry.
```bash
python3 - <<'PY'
import pathlib, subprocess
try:
    r = subprocess.run(["git", "rev-parse", "--git-common-dir"], capture_output=True, text=True)
    out = r.stdout.strip() if r.returncode == 0 else ""
except OSError:
    out = ""
if not out:
    print("record:", "unreadable" if pathlib.Path(".git").exists() else "none")
    raise SystemExit
rec = pathlib.Path(out).resolve() / "decisions"
lst, sha = rec / "in-force.md", rec / "in-force.sha"
try:
    if rec.is_symlink() or lst.is_symlink():
        print("record: link")
    elif not rec.is_dir():
        print("record: absent")
    else:
        entries = [p for p in rec.iterdir()
                   if p.name[:2] in ("D-", "P-", "S-") and p.suffix == ".md" and not p.is_symlink()]
        newest = max((p.stat().st_mtime for p in entries), default=0)
        # Ids the list still names whose entry file is gone: deleted by hand since.
        listed = [l[2:].split(":", 1)[0].split(" ", 1)[0]
                  for l in (lst.read_text(errors="replace").splitlines() if lst.is_file() else [])
                  if l.startswith("- ")]
        gone = [i for i in listed if not (rec / (i + ".md")).is_file()]
        print("record: present")
        print("entries:", len(entries))
        print("in_force_bytes:", lst.stat().st_size if lst.is_file() else "missing")
        # The helper touches in-force.sha on every regeneration, so an entry newer than it
        # was edited since. Not the directory's own mtime: the hooks' seen/ directory moves it.
        print("stale:", bool(gone) or (bool(entries) and not (lst.is_file() and sha.is_file() and newest <= sha.stat().st_mtime)))
except OSError as exc:
    print("record: unreadable", exc.strerror)
PY
```
Read these in order; stop at the first that matches.
- `n/a` `record: none`: not inside a git repository, and the record lives under one.
- WARN `record: unreadable`: this shell cannot read the git directory; at High, the sandbox fences reads under the home directory. Report it and offer no fix: the hooks read the record outside the sandbox.
- OK `record: absent`: nothing is recorded yet, and the hooks stay silent until the first entry.
- WARN `record: link`: the record directory or its `in-force.md` is a symlink, which the hooks refuse, so that a tracked file can never speak as the user: nothing reaches agents. The user replaces the link with the directory itself; never point it into the repository.
- WARN `stale: True`: an entry was edited or deleted since the list was last generated, or the list is missing, usually after a hand edit, so agents are handed an out-of-date list or none. Regenerate it: `bash .claude/bin/decisions.sh in-force`.
- WARN `in_force_bytes` over 9000: the hooks cut the list there and point agents at the file for the rest. Ask the user which entries to shorten; superseding one with shorter wording keeps its history.
- OK otherwise: report the entry count and the list's size, never its contents.

## Output

One table, then fix-its for the non-OK rows only, in the order to run them:

```
## Doctor Report - <date>

| # | Check              | Status | Detail                          |
|---|--------------------|--------|---------------------------------|
| 1 | Core toolchain     | OK     | node 22.x, npm 10.x, claude 2.x |
| 2 | Solana CLI         | WARN   | cluster=mainnet, devnet bal 0   |
| 3 | Rust/Anchor        | OK     | anchor 1.0.2 = Anchor.toml      |
| 4 | Submodules         | FAIL   | 2 uninitialized (-)             |
| 5 | Credentials        | WARN   | HELIUS_API_KEY empty; colosseum not signed in |
| 6 | Config version     | OK     | 2.1.0 = upstream                |
| 7 | MCP config         | OK     | 3 servers parsed                |
| 8 | Dual-install guard | OK     | full install only (no plugin)   |
| 9 | Firewall tier      | OK     | relaxed declared = enforced     |
| 10| Retired guards     | OK     | none on disk                    |
| 11| safe-ai-skill      | FAIL   | enabled, not installed          |
| 12| Decision hooks     | OK     | wired 5 of 5                    |
| 13| Decision record    | OK     | 6 entries, 1.8 KB in force      |

### Fix-its (run in order)
1. `git submodule update --init --recursive`
2. `/setup-mcp`
3. `solana airdrop 2 --url devnet`
4. In your shell: `claude plugin marketplace update stbr || claude plugin marketplace add https://github.com/solanabr/ai-kit.git; claude plugin install safe-ai-skill@stbr --scope project`
```

## Guardrails

- Read-only: never write, edit or delete files. Print fix-its for the user to run.
- Never print `.env` values, keypair contents or anything secret-shaped.
- Network use is limited to read-only lookups (`git ls-remote`, `solana balance`). Never airdrop, deploy or send transactions for the user.
- If a check errors unexpectedly, mark it `WARN` with the one-line error and run the remaining checks.
