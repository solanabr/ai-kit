#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

echo "[test_hooks] Replaying tool payloads through the hooks the way Claude Code runs them (sh -c, JSON on stdin)"

WORK="${TMPDIR:-/tmp}/sak-test-hooks.$$"
mkdir -p "$WORK/bin" "$WORK/mainnet" "$WORK/devnet"
trap 'rm -rf "$WORK"' EXIT
printf '[provider]\ncluster = "mainnet"\n' > "$WORK/mainnet/Anchor.toml"
printf '[provider]\ncluster = "devnet"\n' > "$WORK/devnet/Anchor.toml"
# Stub solana so the results don't depend on this machine's CLI config. `-C`/`--config`
# is honored, because the on-chain gate has to resolve the cluster from the config file
# the command actually names — it mislabelled mainnet otherwise.
cat > "$WORK/bin/solana" <<'EOF'
#!/bin/sh
CFG=""
prev=""
for a in "$@"; do
  case "$prev" in -C|--config) CFG="$a" ;; esac
  case "$a" in --config=*) CFG="${a#--config=}" ;; esac
  prev="$a"
done
case "$1" in
  config)
    if [ -n "$CFG" ] && [ -r "$CFG" ]; then
      echo "RPC URL: $(sed -n 's/^json_rpc_url:[[:space:]]*//p' "$CFG" | head -1)"
    else
      echo "RPC URL: ${FAKE_RPC:-https://api.devnet.solana.com}"
    fi
    ;;
  address) echo 11111111111111111111111111111111 ;;
esac
EOF
chmod +x "$WORK/bin/solana"
printf 'json_rpc_url: https://api.mainnet-beta.solana.com\n' > "$WORK/mainnet-cli.yml"
printf 'json_rpc_url: https://api.devnet.solana.com\n' > "$WORK/devnet-cli.yml"
# A PATH without jq, so the hooks' awk fallback for reading the payload gets exercised too.
mkdir -p "$WORK/nojq"
for b in sh awk sed cat tr head grep dirname; do ln -s "$(command -v "$b")" "$WORK/nojq/$b"; done
ln -s "$WORK/bin/solana" "$WORK/nojq/solana"
NL='
'

# hook <file> <event> <marker>: the command of the <event> hook whose text contains <marker>
hook() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, sys
path, event, marker = sys.argv[1:4]
cmds = [h["command"] for e in json.load(open(path))["hooks"].get(event, []) for h in e["hooks"]]
print(next((c for c in cmds if marker in c), ""))
PY
}

# run <hook> <dir> <bash command> [rpc url]: sets RC, OUT and ERR
run() {
  local payload
  payload="$(python3 -c 'import json, sys; print(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": sys.argv[1]}}))' "$3")"
  set +e
  # From a file, not a pipe: a hook that exits before reading stdin would make printf's
  # EPIPE the pipeline's status under pipefail (see test_decision_hooks.sh's run).
  printf '%s' "$payload" > "$WORK/in"
  OUT="$(cd "$2" && PATH="${HOOK_PATH:-$WORK/bin:$PATH}" FAKE_RPC="${4:-}" \
    CLAUDE_PROJECT_DIR="$REPO_ROOT" CLAUDE_PLUGIN_ROOT="$REPO_ROOT/plugin" \
    KIT_FIREWALL_HEADLESS=0 sh -c "$1" < "$WORK/in" 2>"$WORK/err")"
  RC=$?
  set -e
  ERR="$(cat "$WORK/err")"
}

# A hook with a syntax error exits 2, which Claude Code treats as a block on every matching call.
SYNTAX="$(python3 - "$REPO_ROOT" <<'PY'
import json, os, shutil, subprocess, sys
bad = []
shells = ["sh"] + (["dash"] if shutil.which("dash") else [])
for rel in (".claude/settings.json", "plugin/hooks/hooks.json"):
    for event, entries in json.load(open(os.path.join(sys.argv[1], rel)))["hooks"].items():
        for entry in entries:
            for h in entry["hooks"]:
                for sh in shells:
                    r = subprocess.run([sh, "-n"], input=h["command"], capture_output=True, text=True)
                    if r.returncode:
                        bad.append(f"{rel} {event} ({sh}): {r.stderr.strip()[:120]}")
print("; ".join(bad) or "ok")
PY
)"
assert_eq "ok" "$SYNTAX" "every hook command parses with sh -n (and dash -n when present)"

# No hook may reach its body through a package-manager script. The auto-review workflow
# restores .claude/ from the BASE branch on a pull_request run, so a hook command and the
# guard scripts it execs are the reviewed versions. `npm run x`, `make x` and friends
# resolve their body from package.json or a Makefile instead -- files outside .claude/,
# which come from the PR head. A PR would then supply code that runs inside the review.
# Closed today and this keeps it closed. Matching is command-position only, so a guard
# that names a package manager in a pattern or a comment is not a hit.
# The scanner is a function so the negative control below runs the same code.
pm_delegation() {
  python3 - "$1" <<'PY'
import json, os, re, sys
root = sys.argv[1]
RUN = re.compile(r"(?:^|[;&|(]|\$\()[ \t]*(?:npm|pnpm|yarn|bun)[ \t]+(?:run|exec|dlx|x)\b", re.M)
BIN = re.compile(r"(?:^|[;&|(]|\$\()[ \t]*(?:npx|bunx|pnpx|make|just|rake)[ \t]", re.M)
def decomment(text):
    # Full-line comments are prose, not delegation. lib-tokenize.awk's comments quote
    # shell like `$(echo ')'; npx -y x)` to show what its readers handle; that is an
    # example, not a command it runs. Only whole-line comments are dropped, so an
    # inline `... && npm run x  # why` is still caught.
    return "\n".join("" if re.match(r"[ \t]*#", ln) else ln for ln in text.split("\n"))
def scan(where, text):
    text = decomment(text)
    return [f"{where}: {m.group(0).strip()}"
            for rx in (RUN, BIN) for m in rx.finditer(text)]
bad = []
for rel in (".claude/settings.json", "plugin/hooks/hooks.json"):
    path = os.path.join(root, rel)
    if not os.path.exists(path):
        continue
    for event, entries in json.load(open(path, encoding="utf-8"))["hooks"].items():
        for entry in entries:
            for h in entry["hooks"]:
                bad += scan(f"{rel} {event}", h.get("command", ""))
hooks_dir = os.path.join(root, ".claude", "hooks")
for name in sorted(os.listdir(hooks_dir)) if os.path.isdir(hooks_dir) else []:
    path = os.path.join(hooks_dir, name)
    if os.path.isfile(path):
        bad += scan(f".claude/hooks/{name}", open(path, encoding="utf-8").read())
print("; ".join(bad) or "ok")
PY
}
assert_eq "ok" "$(pm_delegation "$REPO_ROOT")" "no hook command or guard script delegates to a package-manager script"

# Negative control: the same scanner over a planted tree must report the delegation.
PM_FIX="$WORK/pm-fixture"
mkdir -p "$PM_FIX/.claude/hooks"
python3 -c 'import json,sys; json.dump({"hooks":{"PreToolUse":[{"hooks":[{"command":"npm run guard"}]}]}}, open(sys.argv[1],"w"))' \
  "$PM_FIX/.claude/settings.json"
printf '#!/bin/sh\nmake check-secrets\n' > "$PM_FIX/.claude/hooks/planted-guard.sh"
PM_CONTROL="$(pm_delegation "$PM_FIX")"
assert_contains "$PM_CONTROL" "settings.json PreToolUse: npm run" "the delegation check reports a planted hook command"
assert_contains "$PM_CONTROL" "planted-guard.sh: make" "the delegation check reports a planted guard script"

# The heredoc reader lives once, in lib-tokenize.awk (#284). A copy is a corpus that
# drifts, so no includer defines one again. Each defines hd_interp_line, which the reader
# calls: an awk that resolves calls when it compiles fails on a missing one, and the
# guard exits open when its awk fails.
assert_eq "1" "$(grep -c '^function hd_strip(' "$REPO_ROOT/.claude/hooks/lib-tokenize.awk")" \
  "lib-tokenize.awk carries the heredoc reader"
for f in decisions-guard.awk; do
  assert_eq "0" "$(grep -c -E '^function (hd_strip|hd_consumer|hd_stdin_code|strip_heredocs)\(' "$REPO_ROOT/.claude/hooks/$f")" \
    "$f carries no heredoc reader of its own"
  assert_eq "1" "$(grep -c '^function hd_interp_line(' "$REPO_ROOT/.claude/hooks/$f")" \
    "$f defines hd_interp_line, the callback the shared reader calls"
done

# The on-chain and egress guards are retired for safe-ai-skill's gates: no hook entry and
# no script may come back.
for f in onchain-guard.sh onchain-guard.awk onchain-cluster.awk egress-guard.sh egress-guard.awk kit-code-size.awk; do
  assert_eq "no" "$([ -e "$REPO_ROOT/.claude/hooks/$f" ] || [ -e "$REPO_ROOT/plugin/hooks/$f" ] && echo yes || echo no)" \
    "$f is retired, in .claude/hooks and plugin/hooks"
done
for FILE in "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/plugin/hooks/hooks.json"; do
  for g in onchain-guard egress-guard; do
    assert_eq "" "$(hook "$FILE" PreToolUse "$g")" "${FILE#"$REPO_ROOT"/} registers no $g"
  done
done

echo "[SessionStart]"
SESSION="$(hook "$REPO_ROOT/.claude/settings.json" SessionStart 'SessionStart')"
OUT="$(printf '{"hook_event_name":"SessionStart","source":"startup"}' | PATH="$WORK/bin:$PATH" FAKE_RPC='https://mainnet.helius-rpc.com/?api-key=k123' CLAUDE_PROJECT_DIR="$REPO_ROOT" sh -c "$SESSION")"
assert_contains "$OUT" "Solana CLI: RPC https://mainnet.helius-rpc.com, wallet 11111111111111111111111111111111." "Claude gets one line with the RPC host and wallet"
assert_eq "no" "$(grep -q k123 <<<"$OUT" && echo yes || echo no)" "the RPC API key stays out of the session context"
PLUGIN_SESSION="$(hook "$REPO_ROOT/plugin/hooks/hooks.json" SessionStart 'SessionStart')"
if command -v jq >/dev/null 2>&1; then
  assert_contains "$OUT" '"systemMessage"' "the banner goes to the user as a systemMessage, not into context"
  # The user sees the cluster and wallet under the banner (#115), and Claude keeps the same
  # values in additionalContext, so a session pointed at mainnet is visible to both.
  # Same check for the plugin variant, run where there is no full install.
  mkdir -p "$WORK/plugin-project"
  for V in settings plugin; do
    if [ "$V" = settings ]; then CMDV="$SESSION" DIR="$REPO_ROOT"; else CMDV="$PLUGIN_SESSION" DIR="$WORK/plugin-project"; fi
    OUT="$(printf '{"hook_event_name":"SessionStart","source":"startup"}' | PATH="$WORK/bin:$PATH" FAKE_RPC='https://mainnet.helius-rpc.com/?api-key=k123' CLAUDE_PROJECT_DIR="$DIR" CLAUDE_PLUGIN_ROOT="$REPO_ROOT/plugin" sh -c "$CMDV")"
    SM="$(printf '%s' "$OUT" | jq -r '.systemMessage')"
    AC="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext')"
    assert_contains "$SM" "SuperteamBR" "$V: the systemMessage still carries the banner"
    assert_contains "$SM" "🔗 https://mainnet.helius-rpc.com  👛 11111111111111111111111111111111" "$V: the user sees the cluster and wallet under the banner"
    # The host prints the banner after its own "SessionStart:startup says:" prefix, which
    # lands on the same line and shears the first row of the ASCII art. A leading blank
    # line is the whole fix, and it is invisible in every content assertion above — so
    # assert it on the raw JSON, for both hook copies, or they drift apart again.
    assert_eq "true" "$(printf '%s' "$OUT" | jq -r '.systemMessage | startswith("\n")')" "$V: the banner leads with a blank line, clear of the host's SessionStart prefix"
    # Containment, not equality: additionalContext also carries the firewall-tier
    # clause wherever a .claude/security.json is readable. What has to hold is that
    # the banner and the context name the same cluster and wallet.
    assert_contains "$AC" "Solana CLI: RPC https://mainnet.helius-rpc.com, wallet 11111111111111111111111111111111." "$V: Claude gets the same RPC and wallet in additionalContext"
    assert_eq "no" "$(grep -q k123 <<<"$SM" && echo yes || echo no)" "$V: the RPC API key stays out of the banner"
  done
  # Without the Solana CLI the user is told so instead of seeing an empty line.
  mkdir -p "$WORK/nosolana"
  for b in sh awk sed jq cat; do ln -sf "$(command -v "$b")" "$WORK/nosolana/$b"; done
  OUT="$(printf '{"source":"startup"}' | PATH="$WORK/nosolana" CLAUDE_PROJECT_DIR="$REPO_ROOT" sh -c "$SESSION")"
  assert_contains "$(printf '%s' "$OUT" | jq -r '.systemMessage')" "Solana CLI not found on PATH." "without the Solana CLI the banner says so"
fi
OUT="$(printf '{"hook_event_name":"SessionStart","source":"compact"}' | PATH="$WORK/bin:$PATH" CLAUDE_PROJECT_DIR="$REPO_ROOT" sh -c "$SESSION")"
# The property is that a compact re-adds the context line and NOT the banner; the line
# itself grew a firewall-tier clause, so match on shape rather than pinning it verbatim.
assert_contains "$OUT" "Solana CLI: RPC https://api.devnet.solana.com, wallet 11111111111111111111111111111111." "after /compact or /clear the context line is re-added"
assert_eq "no" "$(grep -q 'SOLANA\|systemMessage' <<<"$OUT" && echo yes || echo no)" "after /compact or /clear the banner is not re-sent"
OUT="$(printf '{"source":"startup"}' | PATH="$WORK/bin:$PATH" CLAUDE_PROJECT_DIR="$REPO_ROOT" CLAUDE_PLUGIN_ROOT="$REPO_ROOT/plugin" sh -c "$PLUGIN_SESSION")"
assert_eq "" "$OUT" "the plugin SessionStart stays quiet next to a full install"

# ── the firewall tier at session start ──────────────────────────────────────
# Claude has to know which tier it is working under: at High a write outside the repo is
# denied outright, and a model that does not know that reads the EPERM as a broken tool.
# The declared-vs-enforced check is the other half — permission lists merge from four
# sources, so the tier in security.json can silently stop describing the live policy.
echo "[firewall tier in SessionStart]"
FIX="$WORK/tierfix"
mkdir -p "$FIX/.claude"
cp "$REPO_ROOT/.claude/VERSION" "$FIX/.claude/VERSION"

# session_start <tier> <settings json path> -> OUT
session_start() {
  python3 - "$REPO_ROOT/.claude/security.json" "$FIX/.claude/security.json" "$1" "${2:-}" <<'PY'
import json, sys
src, dst, tier, extra = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
try:
    d = json.load(open(src))
except Exception:
    d = {}
d["tier"] = tier
if extra == "mismatch":
    d["enforced"] = {"ruleIds": ["Bash(a-rule-that-is-not-in-settings *)"], "hash": "0" * 16}
json.dump(d, open(dst, "w"), indent=2)
PY
  cp "$REPO_ROOT/.claude/settings.json" "$FIX/.claude/settings.json"
  printf '{"hook_event_name":"SessionStart","source":"startup"}' \
    | PATH="$WORK/bin:$PATH" CLAUDE_PROJECT_DIR="$FIX" sh -c "$SESSION"
}

if [ -f "$REPO_ROOT/.claude/security.json" ]; then
  for t in relaxed high; do
    OUT="$(session_start "$t")"
    TOTAL=$((TOTAL + 1))
    if grep -q "$t" <<<"$OUT" && grep -qiE 'firewall|tier' <<<"$OUT"; then
      echo "  PASS: SessionStart names the $t tier"
      PASS=$((PASS + 1))
    else
      echo "  FAIL: SessionStart does not name the $t tier"
      FAIL=$((FAIL + 1))
    fi
  done
  # A healthy record is quiet; a drifted one warns the user, not the context.
  OUT="$(session_start relaxed)"
  assert_eq "no" "$(grep -qiE 'does not match|mismatch|drift' <<<"$OUT" && echo yes || echo no)" \
    "no mismatch warning when the record matches the live policy"
  OUT="$(session_start relaxed mismatch)"
  TOTAL=$((TOTAL + 1))
  if grep -q '"systemMessage"' <<<"$OUT"; then
    echo "  PASS: a declared-vs-enforced mismatch is reported as a systemMessage"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: a declared-vs-enforced mismatch produced no systemMessage"
    FAIL=$((FAIL + 1))
  fi
  # Whatever it says, an RPC key still never reaches the prompt.
  OUT="$(FAKE_RPC='https://mainnet.helius-rpc.com/?api-key=k123' session_start high mismatch)"
  assert_eq "no" "$(grep -q k123 <<<"$OUT" && echo yes || echo no)" \
    "the tier line and the mismatch warning both keep the RPC API key out"
else
  echo "  FAIL: .claude/security.json is missing, so the tier line cannot be checked"
  FAIL=$((FAIL + 1)); TOTAL=$((TOTAL + 1))
fi

# ── the decision-record hooks: registration ─────────────────────────────────
# Three scripts on four events, in two copies. What they do is
# tests/test_decision_hooks.sh's job; this holds the wiring. Each event runs its script
# once in settings.json and once in the plugin. Injection and the push carry no matcher,
# since they serve every agent and every tool; the report check names the kit's agents.
# None goes through `exec`: the wrapper exits 0 whatever the script does, so a hook that
# only adds context, or checks a report, can never block a tool call. They are not
# guards, so they stay out of the guard tuple above. The record's one guard,
# decisions-guard.sh, is checked on its own below.
echo "[decision hooks: registration]"
for FILE in "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/plugin/hooks/hooks.json"; do
  NAME="${FILE#"$REPO_ROOT"/}"
  DREG="$(python3 - "$FILE" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]
want = [("SessionStart", "decisions-inject.sh", None), ("SubagentStart", "decisions-inject.sh", None),
        ("PreToolUse", "decisions-push.sh", None), ("SubagentStop", "decisions-report-check.sh", "agents")]
out = []
for event, script, matcher in want:
    found = [(e, h) for e in hooks.get(event, []) for h in e.get("hooks", [])
             if script in (h.get("command") or "")]
    if len(found) != 1:
        out.append("%s/%s registered %d times" % (event, script, len(found)))
        continue
    entry, h = found[0]
    m = entry.get("matcher")
    if matcher is None and m not in (None, "", "*"):
        out.append("%s/%s is narrowed to %r" % (event, script, m))
    if matcher and not m:
        out.append("%s/%s matches every agent" % (event, script))
    if h.get("type") != "command":
        out.append("%s/%s is not a command hook" % (event, script))
    cmd = (h.get("command") or "").rstrip()
    if "exec " in cmd or not cmd.endswith("; exit 0"):
        out.append("%s/%s can pass on the script's exit status" % (event, script))
print("; ".join(out) or "ok")
PY
)"
  assert_eq "ok" "$DREG" "$NAME: each decision hook is registered once, for its event, through an exit-0 wrapper"
done
for f in decisions-inject.sh decisions-push.sh decisions-report-check.sh; do
  TOTAL=$((TOTAL + 1))
  if [ -L "$REPO_ROOT/plugin/hooks/$f" ] && [ -e "$REPO_ROOT/plugin/hooks/$f" ]; then
    echo "  PASS: plugin/hooks/$f resolves (symlink into .claude/hooks)"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: plugin/hooks/$f is missing, so a plugin install never runs it"
    FAIL=$((FAIL + 1))
  fi
done
# The report check holds the kit's agents to the return contract and no one else, so the
# list in the script, the matcher in both copies and .claude/agents/ name the same
# agents. An agent added to the kit fails here until it is added to all three.
AGENT_SYNC="$(python3 - "$REPO_ROOT" <<'PY'
import glob, json, os, re, sys
root = sys.argv[1]
agents = set()
for p in glob.glob(os.path.join(root, ".claude", "agents", "*.md")):
    m = re.search(r"^name:\s*(\S+)", open(p, encoding="utf-8").read(), re.M)
    if m:
        agents.add(m.group(1))
script = open(os.path.join(root, ".claude", "hooks", "decisions-report-check.sh"), encoding="utf-8").read()
case = re.search(r"case \$\{V#solana-ai-kit:\} in\n(.*?)\) ;;", script, re.S)
listed = set(re.findall(r"[a-z][a-z0-9-]+", case.group(1))) if case else set()
out = [] if agents else ["no agents found under .claude/agents/"]
if listed != agents:
    out.append("script lists +%s -%s" % (sorted(listed - agents), sorted(agents - listed)))
for rel in (".claude/settings.json", "plugin/hooks/hooks.json"):
    for e in json.load(open(os.path.join(root, rel)))["hooks"].get("SubagentStop", []):
        if any("decisions-report-check.sh" in (h.get("command") or "") for h in e.get("hooks", [])):
            m = re.fullmatch(r"\^\(solana-ai-kit:\)\?\(([a-z0-9|-]+)\)\$", e.get("matcher") or "")
            names = set(m.group(1).split("|")) if m else set()
            if names != agents:
                out.append("%s matcher +%s -%s" % (rel, sorted(names - agents), sorted(agents - names)))
print("; ".join(out) or "ok")
PY
)"
assert_eq "ok" "$AGENT_SYNC" "the report check, both SubagentStop matchers and .claude/agents/ name the same agents"

# ── the decision record's guard: registration ───────────────────────────────
# decisions-guard.sh is the one decision hook that blocks: a subagent's write to the
# record. So it is wired as the firewall guards are, through `exec`, for its exit 2 to
# reach Claude Code, and its matcher adds the file-editing tools to their Bash and
# context-mode. What it decides is tests/test_decisions_guard.sh's job.
echo "[decisions guard: registration]"
DG_MATCHER='Bash|Write|Edit|MultiEdit|NotebookEdit|mcp__context-mode__.*'
for FILE in "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/plugin/hooks/hooks.json"; do
  NAME="${FILE#"$REPO_ROOT"/}"
  DGREG="$(python3 - "$FILE" "$DG_MATCHER" <<'PY'
import json, sys
hooks, want = json.load(open(sys.argv[1]))["hooks"], sys.argv[2]
found = [(ev, e, h) for ev, entries in hooks.items() for e in entries for h in e.get("hooks", [])
         if "decisions-guard.sh" in (h.get("command") or "")]
out = []
if len(found) != 1:
    out.append("registered %d times" % len(found))
for ev, e, h in found:
    if ev != "PreToolUse":
        out.append("on %s" % ev)
    if e.get("matcher") != want:
        out.append("matcher %r" % e.get("matcher"))
    if h.get("type") != "command" or 'exec sh "$H"' not in (h.get("command") or ""):
        out.append("not run through exec, so its exit 2 never blocks")
print("; ".join(out) or "ok")
PY
)"
  assert_eq "ok" "$DGREG" "$NAME: the decisions guard is registered once, on PreToolUse, through exec, for Bash, the file tools and context-mode"
done
for f in decisions-guard.sh decisions-guard.awk; do
  TOTAL=$((TOTAL + 1))
  if [ -L "$REPO_ROOT/plugin/hooks/$f" ] && [ -e "$REPO_ROOT/plugin/hooks/$f" ]; then
    echo "  PASS: plugin/hooks/$f resolves (symlink into .claude/hooks)"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: plugin/hooks/$f is missing, so a plugin install never runs the guard"
    FAIL=$((FAIL + 1))
  fi
done

print_summary
