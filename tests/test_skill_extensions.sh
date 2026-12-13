#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

REGISTRY="$REPO_ROOT/.claude/skills/skill-registry.json"
HUB="$REPO_ROOT/.claude/skills/SKILL.md"
SKILLS_SH="$REPO_ROOT/.claude/bin/skills.sh"

TEMP_DIR="$(new_tmp)" || exit 1
trap 'rm -rf "$TEMP_DIR"' EXIT

# One core pack (anthropic-skills) is fetched from its own upstream rather than vendored
# from a kit submodule. helpers.sh points its source at a path that does not exist, so the
# install must warn and carry on, which is asserted below. The success path for that pack
# lives in tests/test_anthropic_skills.sh, which builds a real mirror.

echo "[test_skill_extensions] Core and extension skill packs"
echo ""

# ids of one tier, sorted, space-separated
tier_ids() {
  python3 - "$REGISTRY" "$1" <<'PY'
import json, sys
reg = json.load(open(sys.argv[1]))
print(" ".join(sorted(e["id"] for e in reg["entries"] if e.get("tier") == sys.argv[2])))
PY
}
ext_dirs() { ls "$1" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//'; }
sorted() { printf '%s\n' "$@" | awk 'NF' | sort | tr '\n' ' ' | sed 's/ $//'; }
# the ids a config dir's extensions.txt records, sorted, space-separated
recorded() { grep -v '^#' "$1/skills/extensions.txt" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//' || true; }

CORE="$(tier_ids core)"
EXTENSIONS="$(tier_ids extension)"
# Core packs that land in ext/. A core pack with a "skills" list installs top-level
# instead (skills/<name>/), so comparisons against ext/ must not expect it there.
KIT_CORE="$(python3 - "$REGISTRY" <<'PY2'
import json, sys
reg = json.load(open(sys.argv[1]))
print(" ".join(sorted(e["id"] for e in reg["entries"] if e.get("tier") == "core" and "skills" not in e)))
PY2
)"
# Extensions vendored from a kit submodule into ext/. A pack with a "skills" list is
# fetched from its upstream repo into top-level skill folders instead
# (tests/test_anthropic_skills.sh). Every pack, both kinds, carries a "commit".
KIT_EXTENSIONS="$(python3 - "$REGISTRY" <<'PY'
import json, sys
reg = json.load(open(sys.argv[1]))
print(" ".join(sorted(e["id"] for e in reg["entries"] if e.get("tier") == "extension" and "skills" not in e)))
PY
)"

# --- The registry and .gitmodules describe the same packs ---
echo "[registry]"
assert_json_valid "$REGISTRY" "skill-registry.json is valid JSON"
PROBLEMS="$(python3 - "$REGISTRY" "$REPO_ROOT/.gitmodules" <<'PY'
import json, re, sys
reg = json.load(open(sys.argv[1]))
paths = re.findall(r"^\s*path\s*=\s*(\S+)\s*$", open(sys.argv[2]).read(), re.M)
# A core plugin is not a pack: it is checked against the marketplace in its own block.
kit = [e for e in reg["entries"] if "tier" in e and e["tier"] != "core-plugin"]
ids = [e["id"] for e in kit]
out = []
if len(ids) != len(set(ids)):
    out.append("duplicate pack ids")
for e in kit:
    i = e["id"]
    if e["tier"] not in ("core", "extension"):
        out.append(f"{i}: tier must be core or extension")
    # Two statements of one fact: installers read the tier, humans read the flag.
    if e.get("default_installed") is not (e["tier"] == "core"):
        out.append(f"{i}: default_installed must agree with tier {e['tier']}")
    # The pin a user project carries. validate.sh checks a submodule's against the gitlink;
    # skills.sh asserts an upstream pack's against FETCH_HEAD.
    if not re.fullmatch(r"[0-9a-f]{40}", e.get("commit", "")):
        out.append(f"{i}: needs a 40-character commit")
    if "skills" in e:
        # Either tier may be an upstream pack; skills.sh fetches core ones through
        # wanted_upstream(), since only extensions reach it through "keep".
        if e.get("path") != ".claude/skills":
            out.append(f"{i}: a pack with a skills list must have path .claude/skills")
    elif e.get("path") != f".claude/skills/ext/{i}":
        out.append(f"{i}: path must be .claude/skills/ext/{i}")
    for sub, sha in (e.get("vendored") or {}).items():
        if not re.fullmatch(r"[0-9a-f]{40}", sha):
            out.append(f"{i}: vendored {sub} needs a 40-character commit")
    if e.get("default_installed") is not (e["tier"] == "core"):
        out.append(f"{i}: default_installed must be true for core, false for extensions")
    if (e.get("install") or {}).get("command") != f"bash .claude/bin/skills.sh add {i}":
        out.append(f"{i}: install command must be bash .claude/bin/skills.sh add {i}")
    trig = e.get("triggers") or []
    if not trig or any(("," in t or '"' in t) for t in trig):
        out.append(f"{i}: needs triggers without commas or quotes")
for p in paths:
    if p not in [e.get("path") for e in kit]:
        out.append(f".gitmodules path {p} has no registry entry with a tier")
for e in kit:
    if "skills" not in e and e.get("path") not in paths:
        out.append(f"{e['id']}: not a submodule in .gitmodules")
print("\n".join(out) or "OK")
PY
)"
assert_eq "OK" "$PROBLEMS" "Every submodule has one registry entry (tier, path, triggers, install command) and vice versa"
# A core plugin carries the same pin as the marketplace that installs it, or the registry
# would describe a commit no install receives.
CORE_PLUGINS="$(python3 - "$REGISTRY" "$REPO_ROOT/.claude-plugin/marketplace.json" <<'PY'
import json, re, sys
reg = json.load(open(sys.argv[1]))
market = {p["name"]: p for p in json.load(open(sys.argv[2]))["plugins"]}
out, seen = [], 0
for e in reg["entries"]:
    if e.get("tier") != "core-plugin":
        continue
    seen += 1
    i = e["id"]
    if e.get("type") != "plugin" or e.get("default_installed") is not True or "path" in e:
        out.append(f"{i}: a core plugin is type plugin, default_installed true, and has no path")
    if (e.get("install") or {}).get("command") != f"claude plugin install {i}@stbr --scope project":
        out.append(f"{i}: install command must be claude plugin install {i}@stbr --scope project")
    sha = ((market.get(i) or {}).get("source") or {}).get("sha", "")
    if not re.fullmatch(r"[0-9a-f]{40}", e.get("commit", "")) or e.get("commit") != sha:
        out.append(f"{i}: commit {e.get('commit', '')[:12]} is not the marketplace's pin {sha[:12] or '(none)'}")
    # /update and /doctor compare the version of every install with this one.
    if not re.fullmatch(r"\d+\.\d+\.\d+", e.get("version", "")):
        out.append(f"{i}: version must be the plugin's x.y.z at its commit, not {e.get('version')!r}")
print("\n".join(out) or ("OK" if seen else "no core-plugin entry"))
PY
)"
assert_eq "OK" "$CORE_PLUGINS" "Every core-plugin entry matches the marketplace's pin and installs as a plugin"
# A renamed upstream keeps working through GitHub's redirect until the old name is reused,
# so .gitmodules must clone the repo the registry names, not a redirect to it.
URL_DRIFT="$(python3 - "$REGISTRY" "$REPO_ROOT/.gitmodules" <<'PY'
import json, re, sys
reg = json.load(open(sys.argv[1]))
src = {e.get("path"): e.get("source", "") for e in reg["entries"] if "tier" in e}
norm = lambda u: re.sub(r"(\.git)?/*$", "", u.strip()).lower()
out = []
for sec in re.split(r"^\[submodule ", open(sys.argv[2]).read(), flags=re.M)[1:]:
    path = re.search(r"^\s*path\s*=\s*(\S+)", sec, re.M)
    url = re.search(r"^\s*url\s*=\s*(\S+)", sec, re.M)
    if path and url and path.group(1) in src and norm(url.group(1)) != norm(src[path.group(1)]):
        out.append(f"{path.group(1)}: .gitmodules url {url.group(1)} != registry source {src[path.group(1)]}")
print("\n".join(out) or "OK")
PY
)"
assert_eq "OK" "$URL_DRIFT" "Every .gitmodules url matches its registry source (ignoring .git and trailing /)"
TOTAL=$((TOTAL + 1))
if [ -n "$CORE" ] && [ -n "$EXTENSIONS" ]; then
  echo "  PASS: registry has core packs ($CORE) and extensions"
  PASS=$((PASS + 1))
else
  echo "  FAIL: registry needs both core packs and extensions"
  FAIL=$((FAIL + 1))
fi

# skills.sh parses the registry with awk (no jq or python on user machines), so its view
# must match a JSON parser's. A reformatted registry (keys not one per line) fails here.
LISTED="$(bash "$SKILLS_SH" list | awk '$2 == "core" || $2 == "extension" || $2 == "core-plugin" { print $1 "/" $2 }' | sort | tr '\n' ' ' | sed 's/ $//')"
EXPECTED="$(python3 - "$REGISTRY" <<'PY'
import json, sys
reg = json.load(open(sys.argv[1]))
print(" ".join(sorted(f'{e["id"]}/{e["tier"]}' for e in reg["entries"] if "tier" in e)))
PY
)"
assert_eq "$EXPECTED" "$LISTED" "skills.sh list reads the same packs and tiers as a JSON parser"
NO_TRIGGERS="$(bash "$SKILLS_SH" list | awk '($2 == "core" || $2 == "extension") && NF < 4 { print $1 }')"
assert_eq "" "$NO_TRIGGERS" "skills.sh list shows each pack's triggers"

# update.sh copies skills/ over the project's copy, so shipping the list would erase it
assert_file_not_exists "$REPO_ROOT/.claude/skills/extensions.txt" "The kit ships no skills/extensions.txt (it is per-project state)"
assert_file_not_exists "$REPO_ROOT/.claude/skills/kit-packs.txt" "The kit ships no skills/kit-packs.txt (it is per-project state)"

# --- The hub tells an agent when and how to install each extension ---
echo "[hub]"
for id in $EXTENSIONS; do
  assert_file_contains "$HUB" "| $id |" "Hub Extensions table has a row for $id"
  assert_file_contains "$HUB" "bash .claude/bin/skills.sh add $id\`" "Hub gives the install command for $id"
done
for id in $CORE; do
  assert_file_contains "$HUB" "$id" "Hub names core pack $id"
done

# --- Default install: core packs only ---
echo "[default install]"
P1="$TEMP_DIR/core-only"
mkdir -p "$P1" && (cd "$P1" && git init -q)
OUT="$(SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" "$P1" 2>&1)"
assert_eq "$KIT_CORE" "$(ext_dirs "$P1/.claude/skills/ext")" "Default install carries only the core packs"
assert_file_exists "$P1/.claude/skills/extensions.txt" "Install writes the project's extension list"
assert_eq "" "$(grep -v '^#' "$P1/.claude/skills/extensions.txt" || true)" "No extensions recorded by default"
assert_contains "$OUT" "skills.sh add <id>" "Install output says how to add an extension"
assert_contains "$OUT" "anthropic-skills was not installed" "An unreachable core upstream pack warns..."
assert_contains "$OUT" "Installation complete!" "...and the install still finishes, unlike a core submodule pack that fails to fetch"

# A core-only install must not leave dead references: every ext/ link in the installed
# kit markdown resolves, or its line gives the install command for that pack.
DEAD="$(python3 - "$P1" <<'PY'
import glob, os, re, sys
root = sys.argv[1]
cfg = os.path.join(root, ".claude")
files = [os.path.join(root, "CLAUDE.md")]
for pattern in ("agents/*.md", "commands/*.md", "skills/*.md", "skills/*/SKILL.md"):
    files += glob.glob(os.path.join(cfg, pattern))
checked, uninit, dead = 0, 0, []

def not_checked_out(resolved):
    """A pack folder that is present but empty: the submodule was never checked out, so
    the install vendored nothing. A pack that IS there with the file missing is not this
    case and stays dead."""
    m = re.match(r"(.*/skills/ext/[^/]+)(?:/|$)", resolved)
    return bool(m) and os.path.isdir(m.group(1)) and not os.listdir(m.group(1))

for f in files:
    for n, line in enumerate(open(f, encoding="utf-8"), 1):
        given = set()
        for ids in re.findall(r"skills\.sh add ((?:[a-z0-9-]+ ?)+)", line):
            given |= set(ids.split())
        for link in re.findall(r"\]\(([^)\s]*ext/[^)\s]*)\)", line):
            if link.startswith("http"):
                continue
            resolved = os.path.normpath(os.path.join(os.path.dirname(f), link.split("#")[0]))
            if os.path.exists(resolved):
                checked += 1
                continue
            if not_checked_out(resolved):
                uninit += 1
                continue
            checked += 1
            pack = re.search(r"ext/([a-z0-9-]+)", link).group(1)
            if pack not in given:
                dead.append(f"{os.path.relpath(f, root)}:{n} -> {link}")
print(f"checked={checked} not-checked-out={uninit}")
print("\n".join(dead) or "OK")
PY
)"
assert_eq "OK" "$(printf '%s\n' "$DEAD" | tail -n +2)" "Core-only install: every ext/ link resolves or its line gives the install command ($(printf '%s\n' "$DEAD" | head -1))"

# --- A reformatted registry is refused rather than read as zero packs ---
# This block builds its own fixture — a reformatted registry and an empty ext/ — so it
# needs no pack content and runs whether or not the submodules are checked out.
echo "[registry layout]"
P5="$TEMP_DIR/reformatted"
mkdir -p "$P5/.claude/bin" "$P5/.claude/skills/ext"
# _pack_strip.sh travels with it: skills.sh sources its sibling, as update.sh does
# _env_merge.sh, and a bin/ holding one of the two is an install that cannot exist.
cp "$SKILLS_SH" "$REPO_ROOT/.claude/bin/_pack_strip.sh" "$P5/.claude/bin/"
python3 -c 'import json, sys; json.dump(json.load(open(sys.argv[1])), open(sys.argv[2], "w"), indent=4)' "$REGISTRY" "$P5/.claude/skills/skill-registry.json"
for cmd in list prune uninstalled "add jupiter"; do
  assert_cmd_fails_with "(cd \"$P5\" && bash .claude/bin/skills.sh $cmd)" "lost the layout" \
    "skills.sh $cmd refuses a reformatted registry and says why"
done
P6="$TEMP_DIR/reformatted-kit"
mkdir -p "$P6/kit/skills/ext/jupiter" "$P6/project"
cp "$P5/.claude/skills/skill-registry.json" "$P6/kit/skills/"
assert_cmd_fails "bash \"$SKILLS_SH\" select \"$P6/kit\" \"$P6/project/.claude\"" \
  "skills.sh select refuses a kit registry it cannot read"

# --- A skills folder skills.sh can't write -------------------------------------------
# Claude Code's sandbox refuses a sandboxed command's writes to .claude/skills; a read-only
# folder stands in for it. add and prune stop before fetching or copying, and say to run
# skills.sh outside the sandbox, instead of failing at the first file. Needs no pack
# content, so it runs whether or not the submodules are checked out.
echo "[a skills folder skills.sh can't write]"
RO_DIR="$P1/.claude/skills/ext"; [ -d "$RO_DIR" ] || RO_DIR="$P1/.claude/skills"
chmod 555 "$RO_DIR"
RO_ADD="$(cd "$P1" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/skills.sh add solana-fuzz 2>&1)" && RO_ADD_RC=0 || RO_ADD_RC=$?
RO_PRUNE="$(cd "$P1" && bash .claude/bin/skills.sh prune 2>&1)" && RO_PRUNE_RC=0 || RO_PRUNE_RC=$?
chmod 755 "$RO_DIR"
# Root writes a read-only folder, so there the check can't be exercised.
if [ "$(id -u)" != 0 ]; then
  assert_eq "1" "$RO_ADD_RC" "skills.sh add exits 1 when it can't write the skills folder"
  assert_contains "$RO_ADD" "run skills.sh outside the sandbox" "...and says to run it outside the sandbox"
  assert_eq "0" "$(printf '%s\n' "$RO_ADD" | grep -c 'Fetching' || true)" "...before fetching anything"
  assert_eq "1" "$RO_PRUNE_RC" "skills.sh prune exits 1 there too"
  assert_contains "$RO_PRUNE" "run skills.sh outside the sandbox" "...with the same advice"
fi

# --- From here on every check needs the ext/ packs checked out -----------------------
#
# These blocks copy real pack content, and skills.sh refuses an empty pack outright
# ("<id> is empty in <repo> (run: git submodule update --init there)"), so without a
# checkout their setup steps can only report that setup state. The setup is therefore
# not run, and every check goes through pack_check, which records it as skipped under
# the same message. The region's own control flow then emits exactly one skip per check
# it would have run — loop iterations included — so an uninitialised tree reports the
# same total as a checked-out one, and there is no count to keep in step by hand.
#
# A pack_check call's arguments are expanded before pack_check runs, so every command
# substitution in one executes even on the skipped path. Today's all tolerate the fixture
# paths being absent (ext_dirs and the greps redirect stderr or end in `|| true`); one that
# does not would run real commands against missing paths and fold their noise into the
# check. It would not abort the suite — a failing substitution in an argument position is
# not a `set -e` failure — but a bare assignment is, which is why the outputs captured
# below are pre-set to "" and filled only inside `if packs_ready`.
if ext_packs_uninitialized; then PACKS_READY=0; else PACKS_READY=1; fi
packs_ready() { [ "$PACKS_READY" = 1 ]; }

# pack_check <assert_*> <args...> — run one check of the region, or record it as skipped.
# The skip text is the last argument, which is the message every assert_* helper takes
# last. A helper called without its optional message would report its last argument
# instead — still one skip, but the text would be a path rather than a sentence.
pack_check() {
  if packs_ready; then
    "$@"
  else
    skip "${*: -1} (its ext/ pack is not checked out)"
  fi
}

# vendor_ext <ext-dir> — copy this repo's whole ext/ tree into a fixture the way a
# pre-split install looked, minus the nested submodule content the registry records, which
# is what update.sh drops after its own copy. install.sh never fetches a pack's submodules
# (they are pinned by that pack's author, not here), so a fixture built from a developer's
# --recursive checkout must not hand one back: a nested pack carrying a symlink where the
# copy expects a directory makes BSD cp refuse it ("Not a directory"), which killed this
# suite on macOS while GNU cp let CI pass. The google pack's nested tree did exactly that,
# with three symlinks named `skills`, before the pack was dropped from the kit.
vendor_ext() {
  cp -R "$REPO_ROOT/.claude/skills/ext/." "${1:?}/"
  local nested
  while IFS= read -r nested; do
    [ -n "$nested" ] || continue
    rm -rf "${1:?}/${nested:?}"
  done < <(python3 - "$REGISTRY" <<'PY'
import json, sys
for e in json.load(open(sys.argv[1]))["entries"]:
    for sub in e.get("vendored") or {}:
        print(f"{e['id']}/{sub}")
PY
  )
}

# run_update <log> <project> — run update.sh, keeping its output and its exit code.
# That output went to /dev/null, which also swallowed a `set -x` trace: a non-zero exit
# here showed up only as a suite that stopped mid-section with no failing command named.
# UPDATE_NOTE carries the log tail into the assertion message, since $TEMP_DIR is gone by
# the time anyone reads the failure.
UPDATE_RC=0
UPDATE_NOTE=""
# A third argument names the config dir (.agents for an --agents install).
run_update() {
  local log="$TEMP_DIR/$1.log" cfg="${3:-.claude}"
  UPDATE_RC=0
  UPDATE_NOTE=""
  (cd "${2:?}" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$cfg/bin/update.sh") \
    > "$log" 2>&1 || UPDATE_RC=$?
  # `|| true` inside the substitution, not outside: an assignment carries its
  # substitution's exit status, so a missing log would abort the suite here under set -e.
  # A failing update.sh dies early and its last lines are the reason, 8 of them in the
  # case this guards against.
  [ "$UPDATE_RC" = 0 ] || UPDATE_NOTE=" — $(tail -6 "$log" 2>/dev/null \
    | grep -v '^[[:space:]]*$' | tr '\n' '|' || true)"
}

# --- Installing an extension on demand ---
echo "[add]"
LIST_OUT=""
AGAIN=""
if packs_ready; then
  (cd "$P1" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/skills.sh add solana-game) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
  LIST_OUT="$(cd "$P1" && bash .claude/bin/skills.sh list)"
  AGAIN="$(cd "$P1" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/skills.sh add solana-game 2>&1)"
fi
pack_check assert_file_exists "$P1/.claude/skills/ext/solana-game/skill/SKILL.md" "skills.sh add installs an extension"
pack_check assert_file_contains "$P1/.claude/skills/extensions.txt" "solana-game" "The added extension is recorded"
pack_check assert_eq "0" "$(find "$P1/.claude/skills/ext/solana-game" -name .git 2>/dev/null | wc -l | tr -d ' ')" "Added pack carries no submodule gitfiles"
pack_check assert_contains "$(printf '%s\n' "$LIST_OUT" | grep '^solana-game ' || true)" "installed" "skills.sh list shows solana-game installed"
pack_check assert_contains "$AGAIN" "already installed" "skills.sh add skips a pack that is already installed"
pack_check assert_cmd_fails "(cd \"$P1\" && SOLANA_AI_KIT_LOCAL_SRC=\"$REPO_ROOT\" bash .claude/bin/skills.sh add no-such-pack)" "skills.sh add rejects an unknown pack"

# A partial pack counts as installed; add --force reinstalls it
if packs_ready; then
  rm -f "$P1/.claude/skills/ext/solana-game/skill/SKILL.md"
  (cd "$P1" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/skills.sh add --force solana-game) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
fi
pack_check assert_file_exists "$P1/.claude/skills/ext/solana-game/skill/SKILL.md" "skills.sh add --force restores a truncated pack"
pack_check assert_eq "1" "$(grep -cx solana-game "$P1/.claude/skills/extensions.txt" || true)" "...and records it once"

# The copy goes through a staging folder: a failed or killed copy leaves no ext/<id>
SHIM="$TEMP_DIR/shim"
mkdir -p "$SHIM"
printf '#!/bin/sh\n/bin/cp "$@"\nexit 1\n' > "$SHIM/cp"
chmod +x "$SHIM/cp"
# A function, not a command string: PATH has to be expanded when it runs, not when the
# string is built.
add_sendai_through_shim() {
  (cd "$P1" && PATH="$SHIM:$PATH" SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/skills.sh add sendai) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
}
pack_check assert_cmd_fails add_sendai_through_shim "skills.sh add fails when its copy fails"
pack_check assert_dir_not_exists "$P1/.claude/skills/ext/sendai" "A failed copy leaves no ext/sendai"
pack_check assert_eq "" "$(ls -A "$P1/.claude/skills/ext" 2>/dev/null | grep partial || true)" "A failed copy leaves no staging folder"
pack_check assert_file_not_contains "$P1/.claude/skills/extensions.txt" "sendai" "A failed copy is not recorded"
# SIGKILL mid-copy: no trap runs, so the staging folder stays, but ext/sendai does not exist
if packs_ready; then
  printf '#!/bin/sh\n/bin/cp "$@"\nkill -9 $PPID\n' > "$SHIM/cp"
  add_sendai_through_shim || true
fi
pack_check assert_dir_not_exists "$P1/.claude/skills/ext/sendai" "A killed copy leaves no ext/sendai"
if packs_ready; then
  (cd "$P1" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/skills.sh add sendai) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
fi
pack_check assert_dir_exists "$P1/.claude/skills/ext/sendai" "The next add installs the pack a killed copy left out"
pack_check assert_eq "" "$(ls -A "$P1/.claude/skills/ext" 2>/dev/null | grep partial || true)" "...and removes the staging folder the kill left"
if packs_ready; then
  rm -rf "$P1/.claude/skills/ext/sendai"
  grep -vx sendai "$P1/.claude/skills/extensions.txt" > "$TEMP_DIR/ext.txt" && mv "$TEMP_DIR/ext.txt" "$P1/.claude/skills/extensions.txt"
fi

# --- update.sh keeps what the project has, adds no other extensions ---
echo "[update]"
if packs_ready; then
  run_update update "$P1"
fi
pack_check assert_eq "0" "$UPDATE_RC" "update.sh exits 0$UPDATE_NOTE"
pack_check assert_eq "$(sorted $KIT_CORE solana-game)" "$(ext_dirs "$P1/.claude/skills/ext")" "update.sh keeps core packs and installed extensions, adds none"
# The copy loop put every pack on disk before prune ran; a list naming one of them must
# come out naming exactly that one, not whatever the updater just wrote (#112).
pack_check assert_eq "solana-game" "$(recorded "$P1/.claude")" "...and extensions.txt still lists exactly the one it listed"

# An install from before the split (v2.1.0's shape): every pack vendored, and neither
# extensions.txt nor kit-packs.txt. No list means no extension was chosen, so update
# moves it to core-only and writes the list that says so (#112). Under the old fallback
# this fixture kept every pack, so each check below fails on that code.
echo "[legacy install]"
if packs_ready; then
  vendor_ext "$P1/.claude/skills/ext"
  rm -f "$P1/.claude/skills/extensions.txt" "$P1/.claude/skills/kit-packs.txt"
  run_update legacy "$P1"
fi
pack_check assert_eq "0" "$UPDATE_RC" "update.sh exits 0 on a pre-split install$UPDATE_NOTE"
pack_check assert_eq "$KIT_CORE" "$(ext_dirs "$P1/.claude/skills/ext")" "Update moves a pre-split install with every pack to the core packs"
pack_check assert_file_exists "$P1/.claude/skills/extensions.txt" "...writes its extensions.txt"
pack_check assert_eq "" "$(recorded "$P1/.claude")" "...recording no extension"
pack_check assert_eq "$(sorted $CORE)" "$(grep -v '^#' "$P1/.claude/skills/kit-packs.txt" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')" "...and kit-packs.txt names only the core packs"
# A list-less install holding only some extensions is not adopted either: what is on disk
# is never read as a choice, whatever the copy loop did or did not write.
if packs_ready; then
  cp -R "$REPO_ROOT/.claude/skills/ext/jupiter" "$P1/.claude/skills/ext/jupiter"
  rm -f "$P1/.claude/skills/extensions.txt" "$P1/.claude/skills/kit-packs.txt"
  (cd "$P1" && bash .claude/bin/skills.sh prune) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
fi
pack_check assert_eq "$KIT_CORE" "$(ext_dirs "$P1/.claude/skills/ext")" "prune with no list drops an extension that is on disk"
pack_check assert_eq "" "$(recorded "$P1/.claude")" "...and records none"
# A second update on the migrated install changes nothing.
if packs_ready; then
  run_update legacy-again "$P1"
fi
pack_check assert_eq "$KIT_CORE" "$(ext_dirs "$P1/.claude/skills/ext")" "A second update keeps the migrated install core-only$UPDATE_NOTE"

# --- install.sh --with ---
echo "[--with]"
P2="$TEMP_DIR/with"
if packs_ready; then
  mkdir -p "$P2" && (cd "$P2" && git init -q)
  SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" --with sendai,jupiter "$P2" > "$QUIET_LOG" 2>&1 || quiet_fail "install.sh"
fi
pack_check assert_eq "$(sorted $KIT_CORE sendai jupiter)" "$(ext_dirs "$P2/.claude/skills/ext")" "install.sh --with a,b adds those extensions"
pack_check assert_cmd_fails "SOLANA_AI_KIT_LOCAL_SRC=\"$REPO_ROOT\" bash \"$REPO_ROOT/install.sh\" --with no-such-pack \"$TEMP_DIR/bad\"" "install.sh rejects an unknown --with pack"

# --- A pack the registry no longer lists goes; folders the user made stay ---
echo "[orphans]"
pack_check assert_eq "$(sorted $CORE sendai jupiter)" "$(grep -v '^#' "$P2/.claude/skills/kit-packs.txt" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')" "Install records the packs it put in the project"
PRUNE_OUT=""
if packs_ready; then
  mkdir -p "$P2/.claude/skills/ext/old-core/x" "$P2/.claude/skills/ext/old-ext/x" "$P2/.claude/skills/ext/my-pack/x" "$P2/.claude/skills/ext/jupiter.partial.AbC123/x"
  echo old-core >> "$P2/.claude/skills/kit-packs.txt"
  echo old-ext >> "$P2/.claude/skills/extensions.txt"
  mkdir -p "$P2/.claude/skills/old-skill" "$P2/.claude/skills/my-skill"
  printf '# old-up: skill folders bin/skills.sh copied unchanged\n# from x at the commit below. skills.sh and update.sh manage this file.\ncommit %s\nskill old-skill\n' "$(printf '0%.0s' $(seq 40))" > "$P2/.claude/skills/old-up.lock"
  printf 'commit 1\nskill my-skill\n' > "$P2/.claude/skills/mine.lock"
  PRUNE_OUT="$(cd "$P2" && bash .claude/bin/skills.sh prune 2>&1)"
fi
pack_check assert_dir_not_exists "$P2/.claude/skills/ext/old-core" "prune removes a pack kit-packs.txt lists and the registry dropped"
pack_check assert_dir_not_exists "$P2/.claude/skills/ext/old-ext" "prune removes an extension extensions.txt lists and the registry dropped"
pack_check assert_dir_not_exists "$P2/.claude/skills/ext/jupiter.partial.AbC123" "prune removes the staging folder a killed add left"
pack_check assert_dir_exists "$P2/.claude/skills/ext/my-pack" "prune keeps an ext/ folder the kit did not install"
pack_check assert_dir_not_exists "$P2/.claude/skills/old-skill" "prune removes an upstream pack the registry dropped, by its lock"
pack_check assert_file_not_exists "$P2/.claude/skills/old-up.lock" "...and its lock"
pack_check assert_dir_exists "$P2/.claude/skills/my-skill" "prune leaves a .lock the kit did not write alone"
pack_check assert_contains "$PRUNE_OUT" "Removed old-core" "prune says which packs it removed"
pack_check assert_eq "$(sorted $KIT_CORE sendai jupiter my-pack)" "$(ext_dirs "$P2/.claude/skills/ext")" "prune keeps the core packs and recorded extensions"

# --- A hand-edited extensions.txt is cleaned, not glob-expanded or propagated ---
echo "[extensions.txt]"
# A project-root folder named like a pack: an unquoted '*' would turn it into a recorded
# extension, and the next update would keep that pack (#112, #117).
HOSTILE_OUT=""
if packs_ready; then
  mkdir -p "$P2/cloudflare"
  printf '# mine\n  jupiter  \nJUPITER\nSendAI\r\n*\nno-such-pack\n\n' > "$P2/.claude/skills/extensions.txt"
  vendor_ext "$P2/.claude/skills/ext"
  HOSTILE_OUT="$(cd "$P2" && bash .claude/bin/skills.sh prune 2>&1)"
fi
pack_check assert_eq "jupiter sendai" "$(grep -v '^#' "$P2/.claude/skills/extensions.txt" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')" "prune trims, lowercases and dedupes extensions.txt, and drops '*' and unknown ids"
pack_check assert_contains "$HOSTILE_OUT" "ignoring 'no-such-pack'" "prune warns about an id that is not an extension"
pack_check assert_contains "$HOSTILE_OUT" "ignoring '*'" "prune warns about a glob line instead of expanding it"
pack_check assert_eq "$(sorted $KIT_CORE sendai jupiter my-pack)" "$(ext_dirs "$P2/.claude/skills/ext")" "A glob in extensions.txt adds no pack, even with a project folder named like one"
if packs_ready; then
  vendor_ext "$P2/.claude/skills/ext"
  (cd "$P2" && bash .claude/bin/skills.sh prune) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
fi
pack_check assert_eq "$(sorted $KIT_CORE sendai jupiter my-pack)" "$(ext_dirs "$P2/.claude/skills/ext")" "...and the next update keeps the same subset"
if packs_ready; then
  printf 'jupiter\n*\n' > "$P2/.claude/skills/extensions.txt"
  SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" "$P2" > "$QUIET_LOG" 2>&1 || quiet_fail "install.sh"
fi
pack_check assert_eq "jupiter" "$(grep -v '^#' "$P2/.claude/skills/extensions.txt" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')" "install.sh re-run (select) drops a glob line too"
ADD_GLOB=""
if packs_ready; then
  ADD_GLOB="$(cd "$P2" && bash .claude/bin/skills.sh add '*' 2>&1 || true)"
  rmdir "$P2/cloudflare"
fi
pack_check assert_contains "$ADD_GLOB" "unknown skill pack '*'" "skills.sh add '*' names the '*', not a file it expanded to"

# --- --agents installs use .agents/bin/skills.sh and .agents/skills/ext ---
echo "[--agents]"
P3="$TEMP_DIR/agents"
if packs_ready; then
  mkdir -p "$P3" && (cd "$P3" && git init -q)
  SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" --agents --with=solana-mobile "$P3" > "$QUIET_LOG" 2>&1 || quiet_fail "install.sh"
fi
pack_check assert_eq "$(sorted $KIT_CORE solana-mobile)" "$(ext_dirs "$P3/.agents/skills/ext")" "--agents install carries core packs plus --with"
if packs_ready; then
  (cd "$P3" && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .agents/bin/skills.sh add metaplex) > "$QUIET_LOG" 2>&1 || quiet_fail "skills.sh"
fi
pack_check assert_dir_exists "$P3/.agents/skills/ext/metaplex" ".agents/bin/skills.sh add installs into .agents/skills/ext"
pack_check assert_dir_not_exists "$P3/.claude" "--agents skills.sh writes nothing under .claude/"
# The pre-split migration is the same under .agents/: no list means core-only.
if packs_ready; then
  vendor_ext "$P3/.agents/skills/ext"
  rm -f "$P3/.agents/skills/extensions.txt" "$P3/.agents/skills/kit-packs.txt"
  run_update agents-legacy "$P3" .agents
fi
pack_check assert_eq "0" "$UPDATE_RC" "--agents update.sh exits 0 on a pre-split install$UPDATE_NOTE"
pack_check assert_eq "$KIT_CORE" "$(ext_dirs "$P3/.agents/skills/ext")" "--agents update moves a pre-split install to the core packs"
pack_check assert_eq "" "$(recorded "$P3/.agents")" "...and records no extension"
pack_check assert_dir_not_exists "$P3/.claude" "...writing nothing under .claude/"

print_summary
