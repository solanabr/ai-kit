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
s.setdefault("sandbox", {}).setdefault("filesystem", {}).setdefault("allowWrite", []).extend(machine + [mine])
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
s.setdefault("sandbox", {}).setdefault("filesystem", {}).setdefault("allowWrite", []).extend(r for r in drop if r.startswith("~/"))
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


# ── what each tier writes since rule set 17 ─────────────────────────────────
# safe-ai-skill writes the sandbox and holds every deny it has a counterpart for. The kit
# writes its allow list, its own hooks' deny at every tier, and the few denies nothing
# else has. A kit deny that safe-ai-skill also holds would override the verdict chosen
# there (an ask, or no opinion at Off), so the exact set is pinned here.
echo "[what each tier writes]"
deny_of() {  # deny_of <tier> -> the generated permissions.deny, one line, in order
  python3 -c "
import json, sys
print(' | '.join((json.load(open(sys.argv[1])).get('permissions') or {}).get('deny') or []))" "$WORK/gen.$1.json" 2>/dev/null
}
HOOKS_DENY="Edit(/.claude/hooks/**) | Edit(~/.claude/hooks/**)"
KIT_DENY="Bash(chmod 777 *) | Bash(chmod -R 777 *) | Bash(chown *) | Bash(defaults *) | Edit(/.safe-ai-skill/**) | Edit(/.claude/security.json)"
assert_eq "$HOOKS_DENY" "$(deny_of off)" "off writes the kit's own hooks deny and nothing else"
assert_eq "$HOOKS_DENY | $KIT_DENY" "$(deny_of relaxed)" "relaxed adds chmod 777, chown, defaults, the safe-ai-skill policy and the kit's tier file"
assert_eq "$HOOKS_DENY | $KIT_DENY | Edit(/.claude/bin/**) | Bash(bash -c *)" "$(deny_of medium)" "medium adds the kit's own scripts in .claude/bin, and bash -c"
assert_eq "$HOOKS_DENY | $KIT_DENY | Edit(/.claude/bin/**) | Edit(**/.git/config) | Edit(**/.git/hooks) | Edit(**/.git/hooks/**)" \
  "$(deny_of high)" "high adds the kit's own scripts, and the file tools' writes to .git/config and .git/hooks/, and not bash -c (safe-ai-skill writes it there)"
assert_eq "" "$(deny_of relaxed | grep -F '.claude/bin' || true)" "relaxed leaves .claude/bin writable, as the maintainer tier built on it needs"
for t in $TIERS; do
  assert_eq "none" "$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
keys = []
if 'sandbox' in d:
    keys.append('sandbox')
p = d.get('permissions') or {}
keys += ['permissions.' + k for k in p if k not in ('allow', 'deny')]
print(' '.join(keys) or 'none')" "$WORK/gen.$t.json" 2>/dev/null)" \
    "$t writes no sandbox key and no permissions key but allow and deny"
  assert_eq "same" "$(python3 -c "
import json, sys
a = (json.load(open(sys.argv[1])).get('permissions') or {}).get('allow')
b = (json.load(open(sys.argv[2])).get('permissions') or {}).get('allow')
print('same' if a == b and a else 'differs')" "$WORK/gen.$t.json" "$WORK/gen.relaxed.json" 2>/dev/null)" \
    "$t writes the same allow list as every other tier"
done

# ── an install from rule set 16 moves to 17 ─────────────────────────────────
# Its record lists the sandbox block and the denies 17 drops, which an apply subtracts as
# it always has. Two things it does not list: the three sandbox scalars, which rule sets
# 1-16 rewrote on every apply, and the `git -c` twins the kit's own committed settings.json
# carried unrecorded, which every install kept as its own. Both leave on the first apply
# of 17, and only then: a value the user sets afterwards stays.
echo "[from rule set 16]"
OLD16="$WORK/old16"
mkdir -p "$OLD16/.claude/bin"
python3 - "$WORK/gen.relaxed.json" "$SECURITY" "$OLD16" <<'PY'
import json, sys
gen, sec_src, root = sys.argv[1:4]
s = json.load(open(gen))
twins = ["Bash(git -c core.fsmonitor=false clean *)", "Bash(git -c core.hooksPath=/dev/null reflog drop)"]
recorded = ["Bash(sudo *)", "Read(~/.ssh/**)"]
s["permissions"]["deny"] = recorded + twins + s["permissions"]["deny"] + ["Bash(my-own-rule *)"]
s["sandbox"] = {"enabled": True, "excludedCommands": ["surfpool *", "my-own-excluded *"],
                "network": {"allowLocalBinding": True, "deniedDomains": ["webhook.site"]},
                "filesystem": {"denyRead": ["~/.ssh"], "allowWrite": [".", "~/.avm"]}}
sec = json.load(open(sec_src))
sec["enforced"]["ruleSetVersion"] = 16
sec["enforced"]["ruleIds"] = [r for r in sec["enforced"]["ruleIds"]] + recorded + ["surfpool *", "webhook.site", "~/.ssh", ".", "~/.avm"]
json.dump(s, open(root + "/.claude/settings.json", "w"), indent=2)
json.dump(sec, open(root + "/.claude/security.json", "w"), indent=2)
PY
cp "$FIREWALL" "$OLD16/.claude/bin/firewall.sh"
OLD_OUT="$( (cd "$OLD16" && CLAUDE_PROJECT_DIR="$OLD16" bash .claude/bin/firewall.sh apply relaxed) 2>&1 || true)"
assert_eq "Bash(my-own-rule *) | $HOOKS_DENY | $KIT_DENY" "$(python3 -c "
import json, sys
print(' | '.join(json.load(open(sys.argv[1]))['permissions']['deny']))" "$OLD16/.claude/settings.json" 2>/dev/null)" \
  "recorded denies and the unrecorded git -c twins leave; the user's own rule stays, ahead of the block"
assert_eq '{"excludedCommands": ["my-own-excluded *"]}' "$(python3 -c "
import json, sys
print(json.dumps(json.load(open(sys.argv[1])).get('sandbox')))" "$OLD16/.claude/settings.json" 2>/dev/null)" \
  "the recorded sandbox entries and the three scalars leave; the user's own excluded command stays"
assert_contains "$OLD_OUT" "sandbox.enabled: removed" "the apply says the sandbox scalar left"
python3 -c "
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d['sandbox']['enabled'] = True
json.dump(d, open(p, 'w'), indent=2)" "$OLD16/.claude/settings.json"
(cd "$OLD16" && CLAUDE_PROJECT_DIR="$OLD16" bash .claude/bin/firewall.sh apply high) > /dev/null 2>&1 || true
assert_eq "True" "$(python3 -c "
import json, sys
print(json.load(open(sys.argv[1]))['sandbox'].get('enabled'))" "$OLD16/.claude/settings.json" 2>/dev/null)" \
  "a sandbox.enabled the user sets after the move to 17 is theirs: a later apply leaves it"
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
plant "a mid gap with no twin (Bash(anchor * --final*))" "misses 'anchor --final'" \
  "Bash(anchor * --final*)" -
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


# ── no tier writes an ask rule ──────────────────────────────────────────────
# High's two asks (a workflow, a command retried outside the sandbox) are safe-ai-skill's
# since rule set 17: its High block writes them into settings.local.json.
echo "[high's ask rules]"
assert_eq "0" "$(python3 -c "
import json
p = json.load(open('$WORK/gen.high.json')).get('permissions') or {}
print(len(p.get('ask') or []))" 2>/dev/null)" "high emits zero permissions.ask entries too"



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


  # #165: in a linked worktree of the KIT's repository, High's absolute path would land in
  # the settings.json every install copies. High is refused there, dry run aside; the
  # other tiers emit no machine path since rule set 17 and apply, maintainer included.
  for wt in "$WT_SIB" "$WT_MAIN/.claude/worktrees/inner"; do
    WT_LABEL="$(basename "$wt")"
    cp "$REPO_ROOT/.claude/settings.json" "$SECURITY" "$wt/.claude/"
    touch "$wt/CLAUDE-solana.md" "$wt/install.sh"
    cp "$wt/.claude/settings.json" "$WORK/wt-kit-before.json"
    cp "$wt/.claude/security.json" "$WORK/wt-kit-before-sec.json"
    set +e
    WT_OUT="$( (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply high) 2>&1 )"; WT_RC=$?
    set -e
    TOTAL=$((TOTAL + 1))
    if [ "$WT_RC" -ne 0 ] && printf '%s' "$WT_OUT" | grep -q "refusing to write" \
       && cmp -s "$WORK/wt-kit-before.json" "$wt/.claude/settings.json" \
       && cmp -s "$WORK/wt-kit-before-sec.json" "$wt/.claude/security.json"; then
      echo "  PASS: kit worktree '$WT_LABEL' at high: apply refused, both files untouched"
      PASS=$((PASS + 1))
    else
      echo "  FAIL: kit worktree '$WT_LABEL' at high: apply not refused (exit $WT_RC): $(printf '%s' "$WT_OUT" | head -2)"
      FAIL=$((FAIL + 1))
    fi
    set +e
    WT_OUT="$( (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply high --dry-run) 2>&1 )"; WT_RC=$?
    set -e
    assert_eq "1" "$WT_RC" "kit worktree '$WT_LABEL': --dry-run at high exits 1, as the refused apply would"
    assert_contains "$WT_OUT" "WARNING: a real apply would be refused" "kit worktree '$WT_LABEL': --dry-run says a real apply would be refused"
    for t in relaxed maintainer; do
      set +e
      (cd "$wt" && CLAUDE_PROJECT_DIR="$wt" bash .claude/bin/firewall.sh apply "$t") > "$WORK/wt-apply.log" 2>&1; WT_RC=$?
      set -e
      assert_eq "0" "$WT_RC" "kit worktree '$WT_LABEL': $t applies"
      assert_eq "no" "$(grep -qF "$COMMON" "$wt/.claude/settings.json" && echo yes || echo no)" \
        "kit worktree '$WT_LABEL': $t writes no machine path"
    done
    rm -f "$wt/CLAUDE-solana.md" "$wt/install.sh"
  done
fi

# The kit installed in a monorepo's subfolder: the parent repository's .git is the common
# dir, outside the project. High denies its config and hooks/ by absolute path; no other
# tier does. A plain repository gets no absolute .git entry at any tier.
echo "[a monorepo parent's .git, and a plain repository]"
MONO="$WORK/mono"
if git init -q "$MONO" > "$WORK/mono.log" 2>&1 && mkdir -p "$MONO/app/.claude/bin" && git init -q "$WORK/plainrepo" >> "$WORK/mono.log" 2>&1 \
   && mkdir -p "$WORK/plainrepo/.claude/bin"; then
  MCOMMON="$(python3 -c "import os, sys; print(os.path.realpath(sys.argv[1]))" "$MONO/.git")"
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
    "monorepo subfolder at high: the parent's .git/config and hooks are denied by absolute path"
  for t in off relaxed medium; do
    assert_eq "no" "$(grep -qF "$MCOMMON" "$WORK/mono.$t.json" && echo yes || echo no)" \
      "monorepo subfolder at $t: no absolute .git rule"
  done
  for t in off relaxed medium high; do
    assert_eq "none" "$(python3 -c "
import json, sys
deny = (json.load(open(sys.argv[1])).get('permissions') or {}).get('deny') or []
print(' '.join(r for r in deny if r.startswith('Edit(//')) or 'none')" "$WORK/plainrepo.$t.json" 2>/dev/null)" \
      "plain repository at $t: no absolute .git rule"
  done
else
  echo "  FAIL: could not build the monorepo fixture: $(tail -3 "$WORK/mono.log")"
  TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
fi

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
assert_eq "permissions.deny -['Edit(/.claude/hooks/**)', 'Edit(/.claude/security.json)', 'Edit(/.safe-ai-skill/**)'] +[]" \
  "$MAINT_DIFF" "maintainer differs from relaxed by exactly the three kit-self-protection denies"
assert_eq "yes" "$(python3 -c "
import json
deny = (json.load(open('$WORK/gen.maintainer.json')).get('permissions') or {}).get('deny') or []
print('yes' if 'Edit(~/.claude/hooks/**)' in deny else 'no')" 2>/dev/null)" \
  "maintainer keeps the user-scope hooks deny"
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
# <where> is the file that holds the entry: project, local or user.
kp() {
  cp "$WORK/kp-base.json" "$WORK/proj/.claude/settings.json"
  rm -f "$WORK/proj/.claude/settings.local.json" "$KPH/.claude/settings.json"
  kp_fw apply "${4:-relaxed}" > /dev/null
  # safe-ai-skill's block in the local file turns the sandbox on from Relaxed up, and
  # takes it back at Off; the kit writes no sandbox key.
  [ "${4:-relaxed}" = off ] || printf '{"sandbox": {"enabled": true}}\n' > "$WORK/proj/.claude/settings.local.json"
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


# ── safe-ai-skill's state: show names it, apply warns when it is not on ─────
# Without the plugin installed and enabled there is no sandbox and no guard at all, only
# the kit's few rules, so /firewall leads with it. Read the way /update reads it.
echo "[safe-ai-skill state]"
CC="$WORK/cc"; mkdir -p "$CC/plugins"
PROJ_REAL="$(cd "$WORK/proj" && pwd -P)"
sas_show() { (cd "$WORK/proj" && CLAUDE_CONFIG_DIR="$CC" bash .claude/bin/firewall.sh show 2>&1 | sed -n 's/^safe-ai-skill : //p') || true; }
rm -f "$CC/plugins/installed_plugins.json"
assert_contains "$(sas_show)" "enabled but not installed" "show: enabled in settings.json, no install record"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "/x"}]}}\n' \
  "$PROJ_REAL" > "$CC/plugins/installed_plugins.json"
assert_eq "installed and enabled (project scope)" "$(sas_show)" "show: a project-scope install for this project"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "/elsewhere", "installPath": "/x"}]}}\n' \
  > "$CC/plugins/installed_plugins.json"
assert_contains "$(sas_show)" "enabled but not installed" "show: another project's install does not count"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "user", "installPath": "/x"}]}}\n' \
  > "$CC/plugins/installed_plugins.json"
assert_eq "installed and enabled (user scope)" "$(sas_show)" "show: a user-scope install counts"
printf '{"enabledPlugins": {"safe-ai-skill@stbr": false}}\n' > "$WORK/proj/.claude/settings.local.json"
assert_contains "$(sas_show)" "not enabled in this project" "show: turned off in settings.local.json"
assert_contains "$( (cd "$WORK/proj" && CLAUDE_CONFIG_DIR="$CC" bash .claude/bin/firewall.sh apply relaxed) 2>&1)" \
  "WARNING: safe-ai-skill is not enabled in this project" "apply warns when it is not on"
rm -f "$WORK/proj/.claude/settings.local.json"
assert_eq "no" "$( (cd "$WORK/proj" && CLAUDE_CONFIG_DIR="$CC" bash .claude/bin/firewall.sh apply relaxed) 2>&1 | grep -q 'WARNING: safe-ai-skill' && echo yes || echo no)" \
  "apply says nothing when it is installed and enabled"

# ── safe-ai-skill's tier: apply writes it into the project policy, that line alone ─
# safe-ai-skill reads no kit file. Its tier for the project is the tier: line of
# .safe-ai-skill/policy.yaml, which apply writes from the tier it records.
echo "[safe-ai-skill's tier]"
PT="$WORK/ptier"; mkdir -p "$PT/.claude/bin"
cp "$REPO_ROOT/.claude/settings.json" "$PT/.claude/settings.json"
cp "$SECURITY" "$PT/.claude/security.json"
cp "$FIREWALL" "$PT/.claude/bin/firewall.sh"
PTP="$PT/.safe-ai-skill/policy.yaml"
fw_pt() { (cd "$PT" && CLAUDE_CONFIG_DIR="$CC" bash .claude/bin/firewall.sh "$@") 2>&1; }
OUT="$(fw_pt apply medium --dry-run)"
assert_contains "$OUT" "dry run: policy: would create .safe-ai-skill/policy.yaml with tier: medium" "a dry run names the policy it would create"
assert_file_not_exists "$PTP" "...and writes none"
OUT="$(fw_pt apply medium)"
assert_contains "$OUT" "created .safe-ai-skill/policy.yaml with tier: medium" "apply creates the policy where it is missing"
assert_file_contains "$PTP" "solana: on" "...with the kit's solana: on"
assert_eq "tier: medium" "$(grep '^tier' "$PTP")" "...and the tier"
cp "$REPO_ROOT/.safe-ai-skill/policy.yaml" "$PTP"
fw_pt apply high >/dev/null
assert_eq "tier: high" "$(grep '^tier' "$PTP")" "apply rewrites the tier line of the kit's policy"
assert_eq "$(grep -v '^tier' "$REPO_ROOT/.safe-ai-skill/policy.yaml")" "$(grep -v '^tier' "$PTP")" "...and nothing else in it"
assert_contains "$(fw_pt show)" "its tier      : high (.safe-ai-skill/policy.yaml)" "show names the tier safe-ai-skill has"
printf 'secrets:\n  env_read: deny\ntier: off\n# mine\ntier: low\n' > "$PTP"
assert_contains "$(fw_pt show)" "drift         : safe-ai-skill does not have the declared tier" "show names a policy whose tier differs"
OUT="$(fw_pt policy --dry-run)"
assert_contains "$OUT" "policy: would write tier: high and solana: on into .safe-ai-skill/policy.yaml" "policy --dry-run names the lines it would write"
OUT="$(fw_pt policy)"
assert_contains "$OUT" "policy: wrote tier: high and solana: on" "policy writes the declared tier, and solana: on where the file sets no solana"
assert_eq "secrets:|  env_read: deny|tier: high|# mine|solana: on" "$(paste -sd'|' "$PTP")" \
  "an edited policy keeps its lines: the tier line is replaced in place, a second one dropped, solana: on added"
assert_eq "policy: .safe-ai-skill/policy.yaml already has tier: high" "$(fw_pt policy)" "a second run changes nothing"
printf 'solana: on\r\n' > "$PTP"
fw_pt apply relaxed >/dev/null
assert_eq "True" "$(python3 -c 'import sys; print(open(sys.argv[1], "rb").read() == b"solana: on\r\ntier: relaxed\r\n")' "$PTP")" \
  "a CRLF policy gets a CRLF tier line"
rm -f "$PTP"; printf 'tier: high\n' > "$WORK/outside-policy.yaml"; ln -s "$WORK/outside-policy.yaml" "$PTP"
OUT="$(fw_pt apply medium)"
assert_contains "$OUT" "WARNING: .safe-ai-skill/policy.yaml or its directory is a link" "a linked policy is not written through"
assert_eq "tier: high" "$(cat "$WORK/outside-policy.yaml")" "...and the file it points to keeps its tier"
rm -f "$PTP"

# What safe-ai-skill reads: its YAML parser drops the whole file over a duplicate key, so
# every written policy is checked with a loader that rejects one (PyYAML when present),
# else by counting top-level keys.
policy_keys() {  # policy_keys <file>: "tier=<v> solana=<v> dup=<keys>" as safe-ai-skill would see them
  python3 - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
try:
    import yaml

    class Unique(yaml.SafeLoader):
        pass

    def mapping(loader, node, deep=False):
        keys = [loader.construct_object(k, deep=deep) for k, _ in node.value]
        dup = sorted({k for k in keys if keys.count(k) > 1})
        if dup:
            raise ValueError("duplicate %s" % dup)
        return yaml.SafeLoader.construct_mapping(loader, node, deep)

    Unique.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, mapping)
    try:
        d = yaml.load(text, Loader=Unique) or {}
        sol = {True: "on", False: "off"}.get(d.get("solana"), d.get("solana"))
        print("tier=%s solana=%s dup=" % (d.get("tier"), sol))
    except ValueError as e:
        print("tier=? solana=? dup=%s" % e)
except ImportError:
    keys = [m.group(1).strip("'\"") for m in re.finditer(r"""^("[^"]*"|'[^']*'|[A-Za-z0-9_][^#:]*?)[ \t]*:""", text, re.M)]
    dup = sorted({k for k in keys if keys.count(k) > 1})
    val = lambda k: next((re.split(r"\s#", l.split(":", 1)[1])[0].strip().strip("'\"") for l in text.splitlines()
                          if re.match(r"""^["']?%s["']?[ \t]*:""" % k, l)), None)
    print("tier=%s solana=%s dup=%s" % (val("tier") if "tier" in keys else None, val("solana") if "solana" in keys else None,
                                         ("duplicate %s" % dup) if dup else ""))
PY
}
echo "[safe-ai-skill's tier: the forms it is written into]"
fw_pt apply high >/dev/null
printf 'solana: on\n"tier": medium\n' > "$PTP"
RC=0; OUT="$(fw_pt policy)" || RC=$?
assert_eq "0 tier=high solana=on dup=" "$RC $(policy_keys "$PTP")" "a quoted tier key is replaced, not joined by a second one"
printf 'solana: on\ntier:\n  medium\n\nsecrets:\n  env_read: deny\n' > "$PTP"
fw_pt policy >/dev/null
assert_eq "solana: on|tier: high||secrets:|  env_read: deny" "$(paste -sd'|' "$PTP")" "a tier value on the next line goes with the line it replaces"
for form in '{"solana": "on", "tier": "medium"}\n' '---\nsolana: on\ntier: medium\n' '- tier: medium\n'; do
  printf -- "$form" > "$PTP"; BEFORE="$(cat "$PTP")"
  RC=0; OUT="$(fw_pt policy)" || RC=$?
  assert_eq "3" "$RC" "policy exits 3 on a form it does not edit line by line: $(printf -- "$form" | head -1)"
  assert_contains "$OUT" "policy: WARNING: .safe-ai-skill/policy.yaml" "...and says why"
  assert_eq "$BEFORE" "$(cat "$PTP")" "...and leaves the file as it was"
  assert_contains "$(fw_pt show)" "drift         : safe-ai-skill does not have the declared tier" "...and show reports it"
done
printf 'solana: off\nsecrets:\n  env_read: deny\n' > "$PTP"
fw_pt policy >/dev/null
assert_eq "tier=high solana=off dup=" "$(policy_keys "$PTP")" "a policy that sets solana keeps its choice"

echo "[safe-ai-skill's tier: off, links, FIFOs, read-only, arguments]"
printf 'solana: on\ntier: high\n' > "$PTP"
OUT="$(fw_pt apply off)"
assert_contains "$OUT" "policy: removed the tier from .safe-ai-skill/policy.yaml" "apply off removes the tier line instead of writing tier: off, which safe-ai-skill ignores with a note every session"
assert_eq "solana: on" "$(cat "$PTP")" "...and nothing else"
assert_eq "" "$(fw_pt show | grep '^drift' || true)" "...and show reports no drift at off"
rm -f "$PTP"; fw_pt apply off >/dev/null
assert_eq "tier=None solana=on dup=" "$(policy_keys "$PTP")" "a policy created at off has solana: on and no tier"
fw_pt apply high >/dev/null
printf 'tier: medium\n' > "$WORK/outside-policy.yaml"; rm -f "$PTP"; ln -s "$WORK/outside-policy.yaml" "$PTP"
RC=0; OUT="$(fw_pt policy)" || RC=$?
assert_eq "3" "$RC" "policy exits 3 on a linked policy"
SHOW="$(fw_pt show | grep '^drift' || true)"
assert_contains "$SHOW" "replace the link with a file" "show tells a linked policy to become a file of the project"
assert_eq "" "$(printf '%s\n' "$SHOW" | grep -E 'run: firewall.sh (apply|policy)' || true)" "...not to run a command that refuses links"
rm -f "$PTP"; mkfifo "$PTP"
RC=0; OUT="$(cd "$PT" && CLAUDE_CONFIG_DIR="$CC" perl -e 'alarm 20; exec @ARGV' bash .claude/bin/firewall.sh policy 2>&1)" || RC=$?
assert_eq "3" "$RC" "policy refuses a FIFO at the policy's path at once (no hang)"
assert_contains "$OUT" "is not a regular file" "...and says why"
RC=0; OUT="$(cd "$PT" && CLAUDE_CONFIG_DIR="$CC" perl -e 'alarm 20; exec @ARGV' bash .claude/bin/firewall.sh show 2>&1)" || RC=$?
assert_eq "0" "$RC" "show does not hang on it either"
rm -f "$PTP"
if [ "$(id -u)" != 0 ]; then
  printf 'solana: on\ntier: high\n' > "$PTP"
  BEFORE_SEC="$(cat "$PT/.claude/security.json")"
  chmod a-w "$PT/.safe-ai-skill"
  RC=0; OUT="$(fw_pt apply medium)" || RC=$?
  chmod u+w "$PT/.safe-ai-skill"
  assert_eq "1" "$RC" "apply refuses when the policy cannot be written"
  assert_eq "$BEFORE_SEC" "$(cat "$PT/.claude/security.json")" "...before writing security.json"
  assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'Traceback' || true)" "...without a Python traceback"
  rm -rf "$PT/.safe-ai-skill"; printf 'x\n' > "$PT/.safe-ai-skill"
  RC=0; OUT="$(fw_pt apply medium)" || RC=$?
  assert_eq "1" "$RC" "apply refuses when a file sits where the policy's directory belongs"
  assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'Traceback' || true)" "...without a Python traceback"
  rm -f "$PT/.safe-ai-skill"
else
  echo "  SKIP: the read-only cases need a user other than root"
fi
mkdir -p "$PT/.safe-ai-skill"; printf 'solana: on\ntier: high\n' > "$PTP"
RC=0; OUT="$(fw_pt policy off)" || RC=$?
assert_eq "2" "$RC" "policy takes no tier argument: it writes the declared one"
assert_eq "tier: high" "$(grep '^tier' "$PTP")" "...and writes nothing"
rm -f "$PTP"

# ── the rule-set history names each number once, and ends at RULE_SET_VERSION ─
# /update re-applies a tier only when the recorded number is behind, so two rule sets
# sharing a number is a set that never reaches the installs already on that number. Two
# branches each wrote an `8 -> 9` entry once; the merge kept both and shipped neither as
# a 10. The history comment is where that shows, so it is read here.
# Claude Code's sandbox refuses a sandboxed command's write to .claude/settings.json; a
# read-only .claude/ stands in for it. The apply says to run it outside, in one line, not
# as a Python traceback, and changes nothing.
echo "[a .claude/ firewall.sh can't write]"
SETTINGS_SUM="$(cksum < "$WORK/proj/.claude/settings.json")"
chmod 555 "$WORK/proj/.claude"
fw medium
chmod 755 "$WORK/proj/.claude"
# Root writes a read-only folder, so there the write failure can't be exercised.
if [ "$(id -u)" != 0 ]; then
  assert_eq "1" "$RC" "apply exits 1 when it can't write .claude/"
  assert_contains "$FW_OUT" "run firewall.sh outside the sandbox" "...and says to run it outside the sandbox"
  assert_eq "0" "$(printf '%s\n' "$FW_OUT" | grep -c 'Traceback' || true)" "...without a traceback"
  assert_eq "$SETTINGS_SUM" "$(cksum < "$WORK/proj/.claude/settings.json")" "...and settings.json is unchanged"
fi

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
