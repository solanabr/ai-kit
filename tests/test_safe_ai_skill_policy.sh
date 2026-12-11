#!/usr/bin/env bash
set -euo pipefail

# The safe-ai-skill project policy (.safe-ai-skill/policy.yaml): shipped, installed
# once, added by /update when missing and refreshed while it is an unedited copy, never
# written through a link, and gitignored with the rest of the kit config.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

POLICY=".safe-ai-skill/policy.yaml"
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT

echo "[test_safe_ai_skill_policy] safe-ai-skill project policy"
echo ""

yaml_json() {  # yaml_json <file>: the YAML as JSON; status 2 when no YAML parser is installed
  if command -v ruby >/dev/null 2>&1; then
    ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' "$1"
  elif python3 -c 'import yaml' >/dev/null 2>&1; then
    python3 -c 'import json, sys, yaml; print(json.dumps(yaml.safe_load(open(sys.argv[1]))))' "$1"
  else
    return 2
  fi
}
new_project() { mkdir -p "$TEMP_DIR/$1" && git -C "$TEMP_DIR/$1" init -q && echo "$TEMP_DIR/$1"; }
install_kit() { SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" "$@" > "$QUIET_LOG" 2>&1 || quiet_fail "install.sh $*"; }
update_kit() { (cd "$1" && shift && SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/update.sh "$@" 2>&1); }
config_block() { sed -n '/>>> solana-ai-kit config/,/<<< solana-ai-kit config/p' "$1/.gitignore"; }

echo "[template]"
assert_file_exists "$REPO_ROOT/$POLICY" "The kit ships $POLICY"
status=0
JSON="$(yaml_json "$REPO_ROOT/$POLICY")" || status=$?
if [ "$status" -eq 2 ]; then
  echo "  SKIP: no YAML parser (ruby or python3 with PyYAML) to parse $POLICY"
else
  assert_eq "0" "$status" "$POLICY parses as YAML"
  assert_eq "True" "$(printf '%s' "$JSON" | python3 -c 'import json, sys; d = json.load(sys.stdin); print(sorted(d) == ["secrets", "solana", "supply_chain", "tier"] and d["tier"] == "relaxed" and d["supply_chain"] == {"exec_install_scripts": "deny"} and sorted(d["secrets"]) == ["deny_read_globs"])')" \
    "It sets only solana, tier (relaxed, the kit's default), supply_chain.exec_install_scripts, to deny, and secrets.deny_read_globs"
  # The kit turns safe-ai-skill's Solana rules on through this setting, not through
  # safe-ai-skill detecting a kit project. YAML 1.1 reads the bare word as true.
  assert_eq "True" "$(printf '%s' "$JSON" | python3 -c 'import json, sys; print(json.load(sys.stdin)["solana"] in (True, "on"))')" \
    "It turns on safe-ai-skill's Solana rules: solana: on"
  # A project list replaces the default's. safe-ai-skill keeps a default the project
  # leaves out, and says so at every session start, so the two defaults come first.
  DENY="$(printf '%s' "$JSON" | python3 -c 'import json, sys; print("\n".join(json.load(sys.stdin)["secrets"]["deny_read_globs"]))')"
  assert_eq "$(printf '%s\n' '**/*-keypair.json' '~/.superstack/config.json')" "$(printf '%s\n' "$DENY" | head -2)" \
    "secrets.deny_read_globs starts with safe-ai-skill's two defaults"
  for glob in '~/.bash_history' '~/.zsh_history' '~/.ssh/**' '**/*.kdbx' '**/*.ppk' '**/*.p12'; do
    assert_contains "$DENY" "$glob" "...and denies $glob, which safe-ai-skill's defaults do not"
  done
  assert_eq "" "$(printf '%s\n' "$DENY" | grep -F '.asc' || true)" "No deny glob names .asc, which AsciiDoc files and detached signatures use too"
  # An allow list here would replace the default one, which lets the agent read every env
  # template (.env.example, .env.sample, .env.template, .env.dist, .env.schema).
  assert_eq "" "$(printf '%s\n' "$DENY" | grep -F '.env' || true)" "No deny glob names an env file: safe-ai-skill's env classes cover those"
fi
assert_file_not_contains "$REPO_ROOT/$POLICY" "allow_read_globs:" "It sets no secrets.allow_read_globs, so the default list of env templates applies"
assert_file_not_contains "$REPO_ROOT/$POLICY" "verify_ext_submodules:" "verify_ext_submodules stays at its default (false would scan ext/ as one skill)"

echo "[install.sh]"
P1="$(new_project default)"
install_kit "$P1"
assert_file_exists "$P1/$POLICY" "install.sh writes $POLICY"
assert_eq "" "$(diff "$REPO_ROOT/$POLICY" "$P1/$POLICY" 2>&1 || true)" "...as a copy of the kit's template"
assert_contains "$(config_block "$P1")" ".safe-ai-skill/" "The gitignore config block lists .safe-ai-skill/"
printf 'supply_chain:\n  verify_skills_dirs: []\n' > "$P1/$POLICY"
install_kit "$P1"
assert_file_contains "$P1/$POLICY" "verify_skills_dirs: []" "Re-running install.sh keeps the project's own policy"
assert_eq "1" "$(config_block "$P1" | grep -cxF '.safe-ai-skill/')" "...and lists .safe-ai-skill/ once"

echo "[install.sh --agents]"
P2="$(new_project agents)"
install_kit --agents "$P2"
assert_file_not_exists "$P2/$POLICY" "--agents writes no policy (safe-ai-skill's hooks run in Claude Code only)"
assert_eq "" "$(config_block "$P2" | grep -xF '.safe-ai-skill/' || true)" "...and does not gitignore it"

echo "[gitignore backfill]"
P3="$(new_project backfill)"
printf '# >>> solana-ai-kit config — gitignored by default; run /commit-claude-config to version it >>>\n.gitmodules\n.claude/\nCLAUDE.md\n.mcp.json\n# <<< solana-ai-kit config <<<\n' > "$P3/.gitignore"
install_kit "$P3"
assert_contains "$(config_block "$P3")" ".safe-ai-skill/" "install.sh adds .safe-ai-skill/ to a config block written by an older install"

echo "[update.sh]"
P4="$(new_project update)"
install_kit "$P4"
rm -rf "$P4/.safe-ai-skill"
grep -vxF '.safe-ai-skill/' "$P4/.gitignore" > "$TEMP_DIR/gitignore" && cp "$TEMP_DIR/gitignore" "$P4/.gitignore"
DRY="$(update_kit "$P4" --dry-run)"
assert_contains "$DRY" "[would create] $POLICY" "update.sh --dry-run reports the missing policy"
assert_contains "$DRY" "[would update] .gitignore" "...and the gitignore entry it would add"
assert_file_not_exists "$P4/$POLICY" "...and writes nothing"
OUT="$(update_kit "$P4")"
assert_contains "$OUT" "[created] $POLICY" "update.sh adds the policy to an install that lacks it"
assert_eq "" "$(diff "$REPO_ROOT/$POLICY" "$P4/$POLICY" 2>&1 || true)" "...as a copy of the kit's template"
assert_contains "$(config_block "$P4")" ".safe-ai-skill/" "...and gitignores it with the kit config"
printf 'supply_chain:\n  verify_skills_dirs: []\n' > "$P4/$POLICY"
OUT="$(update_kit "$P4")"
assert_file_contains "$P4/$POLICY" "verify_skills_dirs: []" "update.sh keeps an edited policy"
assert_contains "$OUT" "[notice] $POLICY was edited, so it was kept" "...and says so"
assert_contains "$OUT" "lacks the kit's supply_chain.exec_install_scripts: deny or its secrets.deny_read_globs" "...naming the kit settings it lacks"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F '.env.schema' || true)" "...and no .env.schema notice: without an allow list, the default one applies"
assert_contains "$OUT" "[set] $POLICY: tier: relaxed and solana: on, the kit's settings for safe-ai-skill" "...and adds the kit's tier and solana: on, which it lacked"
assert_eq "solana: on" "$(grep '^solana' "$P4/$POLICY")" "...as one solana line"
printf 'solana: on\nsupply_chain:\n  exec_install_scripts: deny\nsecrets:\n  allow_read_globs: ["**/.env.example"]\n  deny_read_globs: ["~/.ssh/**"]\n' > "$P4/$POLICY"
OUT="$(update_kit "$P4")"
assert_contains "$OUT" 'add "**/.env.schema" to it' "An edited allow list without .env.schema gets the .env.schema notice"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F "was edited, so it was kept" || true)" "...and no missing-settings notice: it keeps all three"
printf 'solana: off\nsupply_chain:\n  exec_install_scripts: deny\nsecrets:\n  deny_read_globs: ["~/.ssh/**"]\n' > "$P4/$POLICY"
OUT="$(update_kit "$P4")"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F "[notice] $POLICY" || true)" "An edited policy that keeps the kit's settings, sets solana either way and has no allow list gets no notice"
assert_contains "$OUT" "[set] $POLICY: tier: relaxed" "...but gets the kit's tier line, which it lacked"
assert_eq "tier: relaxed" "$(grep '^tier' "$P4/$POLICY")" "...from security.json"
printf 'supply_chain:\n  exec_install_scripts: deny\nsecrets:\n  deny_read_globs: ["~/.ssh/**"]\n' > "$P4/$POLICY"
OUT="$(update_kit "$P4")"
assert_contains "$OUT" "solana: on, the kit's settings for safe-ai-skill" "An edited policy without solana gets solana: on, and the report says so"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F "[notice] $POLICY" || true)" "...and no notice, when it keeps the other settings"
# An unedited copy of a version the kit shipped earlier is still kit-owned, so /update
# refreshes it: how a later policy change reaches existing installs. Needs the old blob.
if OLD_POLICY="$(git -C "$REPO_ROOT" cat-file -p 636f1003bb0228e11136f8d78c284d8ce3181eec 2>/dev/null)"; then
  printf '%s\n' "$OLD_POLICY" > "$P4/$POLICY"
  DRY="$(update_kit "$P4" --dry-run)"
  assert_contains "$DRY" "[would update] $POLICY (unedited copy" "update.sh --dry-run reports refreshing an unedited old policy"
  OUT="$(update_kit "$P4")"
  assert_contains "$OUT" "[updated] $POLICY (unedited copy" "update.sh refreshes an unedited old policy"
  assert_eq "" "$(diff "$REPO_ROOT/$POLICY" "$P4/$POLICY" 2>&1 || true)" "...to the kit's current template"
  OUT="$(update_kit "$P4")"
  assert_eq "" "$(printf '%s\n' "$OUT" | grep -F "$POLICY" || true)" "...and a current copy is not mentioned again"
  # A symlinked policy points somewhere the project does not own, so even an unedited
  # old copy behind the link is never written through.
  OUTSIDE="$TEMP_DIR/shared-policy.yaml"
  printf '%s\n' "$OLD_POLICY" > "$OUTSIDE"
  rm -f "$P4/$POLICY" && ln -s "$OUTSIDE" "$P4/$POLICY"
  OUT="$(update_kit "$P4")"
  assert_eq "$(printf '%s\n' "$OLD_POLICY")" "$(cat "$OUTSIDE")" "update.sh never writes through a symlinked policy"
  assert_eq "link" "$([ -L "$P4/$POLICY" ] && echo link || echo replaced)" "...leaves the link itself in place"
  assert_contains "$OUT" "[notice] $POLICY or its directory is a link, so it was left alone" "...and says why it kept it"
else
  echo "  SKIP: the old-policy refresh needs the kit's git history (shallow clone)"
fi
# Nor does it write through a link to create the file: a dangling link would put the
# kit's policy wherever it points, and a linked .safe-ai-skill/ would fill another
# directory.
rm -rf "$P4/.safe-ai-skill" && mkdir -p "$P4/.safe-ai-skill" "$TEMP_DIR/elsewhere"
ln -s "$TEMP_DIR/elsewhere/policy.yaml" "$P4/$POLICY"
OUT="$(update_kit "$P4")"
assert_file_not_exists "$TEMP_DIR/elsewhere/policy.yaml" "update.sh does not create the policy through a dangling link"
assert_contains "$OUT" "[notice] $POLICY or its directory is a link, so it was left alone" "...and says so"
rm -rf "$P4/.safe-ai-skill" && mkdir -p "$TEMP_DIR/shared-dir" && ln -s "$TEMP_DIR/shared-dir" "$P4/.safe-ai-skill"
DRY="$(update_kit "$P4" --dry-run)"
assert_eq "" "$(printf '%s\n' "$DRY" | grep -F "[would create] $POLICY" || true)" "update.sh --dry-run does not offer to create the policy inside a linked .safe-ai-skill/"
OUT="$(update_kit "$P4")"
assert_file_not_exists "$TEMP_DIR/shared-dir/policy.yaml" "update.sh does not create the policy inside a linked .safe-ai-skill/"
assert_contains "$OUT" "[notice] $POLICY or its directory is a link, so it was left alone" "...and says so"
rm -f "$P4/.safe-ai-skill"

echo "[the tier line]"
# safe-ai-skill reads no kit file: the kit's tier reaches it as the tier: line of the
# policy, which firewall.sh writes and /update keeps in step with security.json.
P5="$(new_project tierline)"
install_kit --tier=medium "$P5"
assert_eq "tier: medium" "$(grep '^tier' "$P5/$POLICY")" "install.sh --tier=medium writes the tier into the policy"
assert_eq "$(grep -v '^tier' "$REPO_ROOT/$POLICY")" "$(grep -v '^tier' "$P5/$POLICY")" "...which is otherwise the kit's template"
OUT="$(update_kit "$P5")"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F "$POLICY" || true)" "update.sh leaves the kit's current policy with the project's tier alone"
if OLD_POLICY="$(git -C "$REPO_ROOT" cat-file -p 636f1003bb0228e11136f8d78c284d8ce3181eec 2>/dev/null)"; then
  # An install from before the tier line: an unedited old policy, the tier in security.json alone.
  printf '%s\n' "$OLD_POLICY" > "$P5/$POLICY"
  DRY="$(update_kit "$P5" --dry-run)"
  assert_contains "$DRY" "[would update] $POLICY (unedited copy" "update.sh --dry-run refreshes an old policy without the tier line"
  OUT="$(update_kit "$P5")"
  assert_contains "$OUT" "[updated] $POLICY (unedited copy" "update.sh refreshes it"
  assert_contains "$OUT" "keeping tier: medium" "...keeping the project's tier, from security.json"
  assert_eq "tier: medium" "$(grep '^tier' "$P5/$POLICY")" "...from security.json"
  # The same old copy with the line a newer firewall.sh added is still the kit's copy.
  printf '%s\ntier: medium\n' "$OLD_POLICY" > "$P5/$POLICY"
  OUT="$(update_kit "$P5")"
  assert_contains "$OUT" "[updated] $POLICY (unedited copy" "an old policy with a tier line is still the kit's copy"
  assert_eq "tier: medium" "$(grep '^tier' "$P5/$POLICY")" "...and keeps its tier"
else
  echo "  SKIP: the old-policy tier cases need the kit's git history (shallow clone)"
fi
rm -f "$P5/$POLICY"
(cd "$P5" && bash .claude/bin/firewall.sh policy >/dev/null 2>&1)
assert_file_contains "$P5/$POLICY" "/firewall wrote it because the kit's copy was missing" "firewall.sh writes a policy where it is missing"
OUT="$(update_kit "$P5")"
assert_contains "$OUT" "[updated] $POLICY (unedited copy" "update.sh takes that file for the kit's and puts the full copy back"
assert_eq "$(grep -v '^tier' "$REPO_ROOT/$POLICY")" "$(grep -v '^tier' "$P5/$POLICY")" "...the kit's template"
assert_eq "tier: medium" "$(grep '^tier' "$P5/$POLICY")" "...with the project's tier"
printf 'supply_chain:\n  exec_install_scripts: deny\n' > "$P5/$POLICY"
DRY="$(update_kit "$P5" --dry-run)"
assert_contains "$DRY" "[would set] $POLICY: tier: medium" "update.sh --dry-run names the tier line an edited policy lacks"
assert_eq "" "$(grep '^tier' "$P5/$POLICY" || true)" "...and writes nothing"
OUT="$(update_kit "$P5")"
assert_contains "$OUT" "[set] $POLICY: tier: medium" "update.sh writes the tier line into an edited policy"
assert_file_contains "$P5/$POLICY" "exec_install_scripts: deny" "...and keeps the rest of it"

echo "[the tier line: what /update and install.sh cannot write]"
# Without python3, firewall.sh cannot run: a refresh keeps the project's tier in shell, and
# the report says the sync did not run and what safe-ai-skill is left with.
P6="$(new_project nopython)"
install_kit --tier=high "$P6"
if OLD_POLICY="$(git -C "$REPO_ROOT" cat-file -p 636f1003bb0228e11136f8d78c284d8ce3181eec 2>/dev/null)"; then
  printf '%s\n' "$OLD_POLICY" > "$P6/$POLICY"
  NOPY="$TEMP_DIR/nopy"; mkdir -p "$NOPY"
  for d in /usr/bin /bin /usr/sbin /sbin; do
    for f in "$d"/*; do
      b="$(basename "$f")"
      case "$b" in python*) continue ;; esac
      # -L too: a broken link is already there, and where /bin is /usr/bin it comes twice.
      [ -e "$NOPY/$b" ] || [ -L "$NOPY/$b" ] || ln -s "$f" "$NOPY/$b"
    done
  done
  OUT="$(cd "$P6" && PATH="$NOPY" SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash .claude/bin/update.sh 2>&1)"
  assert_contains "$OUT" "[updated] $POLICY (unedited copy, refreshed to this version, keeping tier: high)" "without python3, a refresh keeps the project's tier"
  assert_eq "tier: high" "$(grep '^tier' "$P6/$POLICY")" "...in the file"
  assert_contains "$OUT" "firewall.sh needs python3" "...and the report says the sync could not run"
  assert_contains "$OUT" "safe-ai-skill takes tier: high from the file as it is" "...naming the tier safe-ai-skill is left with"
else
  echo "  SKIP: the no-python3 refresh needs the kit's git history (shallow clone)"
fi
# A linked policy is never written through, and install.sh and /update both say that
# safe-ai-skill does not get the kit's tier from it.
P7="$(new_project linked)"
mkdir -p "$P7/.safe-ai-skill"
cp "$REPO_ROOT/$POLICY" "$TEMP_DIR/team-policy.yaml"
ln -s "$TEMP_DIR/team-policy.yaml" "$P7/$POLICY"
SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" --tier=high "$P7" > "$TEMP_DIR/linked.log" 2>&1 || true
assert_contains "$(cat "$TEMP_DIR/linked.log")" "safe-ai-skill does not have the kit's tier (high)" "install.sh says a linked policy did not get the kit's tier"
assert_eq "$(cat "$REPO_ROOT/$POLICY")" "$(cat "$TEMP_DIR/team-policy.yaml")" "...and wrote nothing through the link"
OUT="$(update_kit "$P7")"
assert_contains "$OUT" "is a link, which the kit never writes through" "update.sh says so too"
assert_contains "$OUT" "safe-ai-skill takes tier: relaxed from the file as it is" "...naming the tier safe-ai-skill is left with"
rm -f "$P7/$POLICY"
# At kit tier off the policy holds no tier: line; safe-ai-skill never goes below relaxed and
# would note an ignored `tier: off` at every session start.
P8="$(new_project offtier)"
install_kit --tier=off "$P8"
assert_eq "" "$(grep '^tier' "$P8/$POLICY" || true)" "install.sh --tier=off leaves the policy without a tier line"
assert_file_contains "$P8/$POLICY" "solana: on" "...and keeps solana: on"
printf '%s\ntier: off\n' "$(grep -v '^tier' "$REPO_ROOT/$POLICY")" > "$P8/$POLICY"
OUT="$(update_kit "$P8")"
assert_eq "" "$(grep '^tier' "$P8/$POLICY" || true)" "update.sh removes a tier: off a kit copy carries"
# A form firewall.sh does not edit line by line: the file is left alone and the report says why.
printf '{"solana": "on", "tier": "medium"}\n' > "$P8/$POLICY"
OUT="$(update_kit "$P8")"
assert_contains "$OUT" "is not in the block form the kit edits" "update.sh names a policy form it cannot write into"
assert_eq '{"solana": "on", "tier": "medium"}' "$(cat "$P8/$POLICY")" "...and leaves it as it was"

echo "[the tier line: only /firewall <tier> lowers it]"
# install.sh, /update and a bare apply keep a higher tier the policy names (a team's, one
# set by hand, or one a security.json lowered behind the user's back would drop): only an
# apply that names its tier moves the line down.
sec_tier() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["tier"])' "$1/.claude/security.json"; }
set_sec_tier() {
  python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["tier"] = sys.argv[2]; open(p, "w").write(json.dumps(d, indent=2) + "\n")' \
    "$1/.claude/security.json" "$2"
}
P9="$(new_project teamhigh)"
mkdir -p "$P9/.safe-ai-skill" && printf '# our team policy\ntier: high\nsolana: on\n' > "$P9/$POLICY"
SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" --no-safe-ai-skill "$P9" > "$TEMP_DIR/teamhigh.log" 2>&1 || true
assert_eq "high" "$(sec_tier "$P9")" "install.sh into a project whose policy says tier: high starts the kit at high"
assert_eq "$(printf '# our team policy\ntier: high\nsolana: on')" "$(cat "$P9/$POLICY")" "...and leaves the team's policy as it was"
assert_contains "$(cat "$TEMP_DIR/teamhigh.log")" "Firewall tier high, the tier $POLICY already names" "...and says so"
P10="$(new_project teamhigh-explicit)"
mkdir -p "$P10/.safe-ai-skill" && printf '# our team policy\ntier: high\nsolana: on\n' > "$P10/$POLICY"
SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" bash "$REPO_ROOT/install.sh" --no-safe-ai-skill --tier=relaxed "$P10" > "$TEMP_DIR/teamhigh2.log" 2>&1 || true
assert_eq "relaxed" "$(sec_tier "$P10")" "install.sh --tier=relaxed there gives the kit relaxed"
assert_eq "tier: high" "$(grep '^tier' "$P10/$POLICY")" "...and keeps the policy's tier: high"
assert_contains "$(cat "$TEMP_DIR/teamhigh2.log")" "$POLICY keeps tier high, above the kit's relaxed" "...and says how to lower it"
OUT="$(update_kit "$P10")"
assert_eq "tier: high" "$(grep '^tier' "$P10/$POLICY")" "update.sh keeps a tier: high above the kit's relaxed"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F "[set] $POLICY" || true)" "...and reports no tier set"
OUT="$(cd "$P10" && bash .claude/bin/firewall.sh policy 2>&1)"; rc=$?
assert_eq "0" "$rc" "firewall.sh policy keeps it too, with status 0"
assert_contains "$OUT" "keeps tier high, above the kit's relaxed. Only firewall.sh apply relaxed lowers it" "...and says so"
OUT="$(cd "$P10" && bash .claude/bin/firewall.sh apply 2>&1)"
assert_eq "tier: high" "$(grep '^tier' "$P10/$POLICY")" "a bare firewall.sh apply keeps it"
OUT="$(cd "$P10" && bash .claude/bin/firewall.sh show 2>&1)"
assert_contains "$OUT" "note          : $POLICY keeps tier high" "firewall.sh show notes it, not as drift"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'drift' || true)" "...with no drift line"
OUT="$(cd "$P10" && bash .claude/bin/firewall.sh apply relaxed 2>&1)"
assert_eq "tier: relaxed" "$(grep '^tier' "$P10/$POLICY")" "firewall.sh apply relaxed, naming its tier, lowers it"
# A security.json lowered by hand or by a script: /update does not carry that into the policy.
P11="$(new_project lowered)"
install_kit --tier=high "$P11"
set_sec_tier "$P11" off
OUT="$(update_kit "$P11")"
assert_eq "tier: high" "$(grep '^tier' "$P11/$POLICY")" "update.sh does not lower the policy after security.json was lowered to off"
# Raising still works: a policy at medium under a kit at high goes to high.
sed -i.bak 's/^tier:.*/tier: medium/' "$P11/$POLICY" && rm -f "$P11/$POLICY.bak"
set_sec_tier "$P11" high
OUT="$(update_kit "$P11")"
assert_eq "tier: high" "$(grep '^tier' "$P11/$POLICY")" "update.sh raises a policy at medium to the kit's high"
assert_contains "$OUT" "[set] $POLICY: tier: high" "...and says so"

# update.sh's list of earlier policy versions is pasted by hand. Every version the file
# has had in the kit's history must be on it, or an unedited copy of the missing one
# would be kept as if the user had edited it. Extra entries are harmless: a squash merge
# drops a PR branch's versions from main's history. Needs full history.
if [ "$(git -C "$REPO_ROOT" rev-parse --is-shallow-repository 2>/dev/null)" = false ]; then
  LISTED=" $(grep -E '^ *SHIPPED_POLICY_BLOBS="' "$REPO_ROOT/.claude/bin/update.sh" | grep -oE '[0-9a-f]{40}' | tr '\n' ' ')"
  MISSING=""
  # As update.sh compares them: CRs stripped and top-level tier: lines left out.
  CURRENT="$(tr -d '\r' < "$REPO_ROOT/$POLICY" | grep -vE '^tier[[:space:]]*:' | git hash-object --stdin)"
  for c in $(git -C "$REPO_ROOT" rev-list HEAD -- "$POLICY"); do
    git -C "$REPO_ROOT" cat-file -e "$c:$POLICY" 2>/dev/null || continue
    b="$(git -C "$REPO_ROOT" show "$c:$POLICY" | tr -d '\r' | grep -vE '^tier[[:space:]]*:' | git hash-object --stdin)"
    [ "$b" = "$CURRENT" ] && continue
    case "$LISTED" in *" $b "*) ;; *) MISSING="$MISSING $b" ;; esac
  done
  assert_eq "" "$MISSING" "update.sh's SHIPPED_POLICY_BLOBS lists every earlier version of $POLICY, as it compares them"
else
  echo "  SKIP: the shipped-policy list check needs full git history (shallow clone)"
fi

print_summary
