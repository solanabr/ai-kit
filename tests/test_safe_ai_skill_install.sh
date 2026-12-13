#!/usr/bin/env bash
set -euo pipefail

# install.sh installs the safe-ai-skill plugin in a full install. settings.json only
# enables it: Claude Code installs a plugin from an external source only when each user
# runs the install. A fake `claude` first on PATH records every call, and an isolated
# CLAUDE_CONFIG_DIR stands in for Claude Code's install list, so no real install runs.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

TEMP_DIR="$(new_tmp)" || exit 1
trap 'rm -rf "$TEMP_DIR"' EXIT

echo "[test_safe_ai_skill_install] install.sh installs the safe-ai-skill plugin"
echo ""

BIN="$TEMP_DIR/bin" && mkdir -p "$BIN"
LOG="$TEMP_DIR/claude.log"
cat > "$BIN/claude" <<'EOF'
#!/bin/sh
printf '%s :: %s\n' "$PWD" "$*" >> "$CLAUDE_FAKE_LOG"
cat >> "$CLAUDE_FAKE_LOG.stdin"
# This machine's copy of the kit's stbr marketplace, as CLAUDE_FAKE_MKT starts it: none,
# stale (registered before it listed safe-ai-skill), old (it lists an older pin, which
# installs without an error) or current. An install records the copy it came from.
MKT="$CLAUDE_FAKE_LOG.mkt"
[ -f "$MKT" ] || echo "${CLAUDE_FAKE_MKT:-current}" > "$MKT"
case "$*" in
  "plugin install safe-ai-skill@stbr --scope project")
    if [ "$(cat "$MKT")" != current ] && [ "$(cat "$MKT")" != old ]; then
      # Claude Code's own shape: progress text, the error on the same line, a blank line.
      printf '%s\n\n' 'Installing plugin "safe-ai-skill@stbr"...✘ Failed to install plugin "safe-ai-skill@stbr": Plugin "safe-ai-skill" not found in marketplace "stbr".' >&2
      exit 1
    fi
    cat "$MKT" > "$CLAUDE_FAKE_LOG.installed"
    echo "Successfully installed plugin: safe-ai-skill@stbr (scope: project)" ;;
  "plugin marketplace add "*)
    # As in Claude Code, add leaves a registered marketplace as it is, stale or not.
    if [ "$(cat "$MKT")" = none ]; then echo current > "$MKT"; fi
    echo "Successfully added marketplace: stbr" ;;
  "plugin marketplace update stbr")
    [ "$(cat "$MKT")" != none ] || { echo "Marketplace 'stbr' not found" >&2; exit 1; }
    [ -z "${CLAUDE_FAKE_FAIL_REFRESH:-}" ] || { echo "Failed to update marketplace(s): network error" >&2; exit 1; }
    echo current > "$MKT"
    echo "Successfully updated marketplace: stbr" ;;
  "plugin update safe-ai-skill@stbr --scope "*)
    [ -z "${CLAUDE_FAKE_FAIL_UPDATE:-}" ] || { echo "EACCES: permission denied" >&2; exit 1; }
    # CLAUDE_FAKE_UPDATE_TO moves the install, as a real update to a new version does:
    # Claude Code records the new folder in its install list.
    if [ -n "${CLAUDE_FAKE_UPDATE_TO:-}" ]; then
      python3 -c 'import json, sys
p, to = sys.argv[1:3]
d = json.load(open(p))
for r in d["plugins"]["safe-ai-skill@stbr"]:
    r["installPath"] = to
json.dump(d, open(p, "w"))' "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" "$CLAUDE_FAKE_UPDATE_TO"
      echo "Plugin \"safe-ai-skill\" updated"
      exit 0
    fi
    echo "safe-ai-skill is already at the latest version (1.3.10)." ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$BIN/claude"
# Git Bash on native Windows, which safe-ai-skill ships a build for, and 32-bit ARM
# Linux, which it does not.
WINBIN="$TEMP_DIR/winbin" && mkdir -p "$WINBIN"
printf '#!/bin/sh\n[ "$1" = -s ] && echo MINGW64_NT-10.0-26100 || echo x86_64\n' > "$WINBIN/uname"
chmod +x "$WINBIN/uname"
ARMBIN="$TEMP_DIR/armbin" && mkdir -p "$ARMBIN"
printf '#!/bin/sh\n[ "$1" = -s ] && echo Linux || echo armv7l\n' > "$ARMBIN/uname"
chmod +x "$ARMBIN/uname"

N=0
# run_install [VAR=value ...] -- [install.sh args]: installs into a fresh project and sets
# P to it and OUT to the output. stdin carries a line claude must never read: under
# `curl | bash` the script itself is stdin.
run_install() {
  local vars=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift
  N=$((N + 1)); P="$TEMP_DIR/p$N"
  mkdir -p "$P" && git -C "$P" init -q
  rm -f "$LOG" "$LOG.stdin" "$LOG.mkt" "$LOG.installed"
  OUT="$(printf 'NOT-FOR-CLAUDE\n' | env PATH="$BIN:$PATH" CLAUDE_FAKE_LOG="$LOG" CLAUDE_CONFIG_DIR="$TEMP_DIR/cc$N" \
    SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" ${vars[@]+"${vars[@]}"} bash "$REPO_ROOT/install.sh" "$@" "$P" 2>&1)" || true
}
calls() { [ -f "$LOG" ] && cat "$LOG" || true; }
SAS_CMD="claude plugin install safe-ai-skill@stbr --scope project"

echo "[local source: not installed, command printed]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL= --
assert_eq "" "$(calls)" "A local-source install never calls claude (tests and offline runs)"
assert_contains "$OUT" "safe-ai-skill is enabled but not installed" "...and the closing box says the plugin is not installed"
assert_contains "$OUT" "$SAS_CMD" "...with the command that installs it"
assert_contains "$OUT" "claude plugin marketplace update stbr ||" "...after one that refreshes the kit's marketplace, since a stale copy installs the version it lists"
assert_contains "$OUT" "has no sandbox and no guard until it is" "...and says what the project lacks until then"

echo "[installed by default]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 --
assert_eq "$(printf '%s\n' "p$N :: plugin marketplace update stbr" "p$N :: plugin install safe-ai-skill@stbr --scope project")" \
  "$(calls | sed -E 's#^.*/([^/]+) :: #\1 :: #')" \
  "install.sh refreshes the stbr marketplace, then runs claude plugin install safe-ai-skill@stbr --scope project, in the project"
assert_eq "1" "$(calls | grep -c 'plugin install' || true)" "...installing once"
assert_contains "$OUT" "Installed safe-ai-skill" "...reports it"
assert_contains "$OUT" "Security plugin: safe-ai-skill is installed." "...and the closing box says so"
assert_eq "" "$(cat "$LOG.stdin" 2>/dev/null || true)" "claude never reads install.sh's stdin"

echo "[marketplace missing, stale or behind the kit's pin]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_MKT=none --
assert_eq "$(printf '%s\n' "p$N :: plugin marketplace update stbr" "p$N :: plugin install safe-ai-skill@stbr --scope project" \
    "p$N :: plugin marketplace update stbr" "p$N :: plugin marketplace add https://github.com/solanabr/ai-kit.git" \
    "p$N :: plugin install safe-ai-skill@stbr --scope project")" \
  "$(calls | sed -E 's#^.*/([^/]+) :: #\1 :: #')" \
  "With no stbr marketplace, the refresh and the first install fail, so install.sh registers the kit's and installs again"
assert_contains "$OUT" "Security plugin: safe-ai-skill is installed." "...and reports the plugin installed"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_MKT=stale --
assert_eq "$(printf '%s\n' "p$N :: plugin marketplace update stbr" "p$N :: plugin install safe-ai-skill@stbr --scope project")" \
  "$(calls | sed -E 's#^.*/([^/]+) :: #\1 :: #')" \
  "A stale stbr, registered before the kit listed safe-ai-skill, is refreshed before the first install, which then finds it"
assert_contains "$OUT" "Security plugin: safe-ai-skill is installed." "...and reports the plugin installed"
assert_eq "" "$(cat "$LOG.stdin" 2>/dev/null || true)" "...and no claude call reads install.sh's stdin"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_MKT=old --
assert_eq "$(printf '%s\n' "p$N :: plugin marketplace update stbr" "p$N :: plugin install safe-ai-skill@stbr --scope project")" \
  "$(calls | sed -E 's#^.*/([^/]+) :: #\1 :: #')" \
  "A stbr copy that lists an older pin is refreshed before the first install, not only after a failure"
assert_eq "current" "$(cat "$LOG.installed" 2>/dev/null || true)" "...so the install takes the kit's current pin, not the old one"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_MKT=stale CLAUDE_FAKE_FAIL_REFRESH=1 --
assert_contains "$OUT" 'Could not install safe-ai-skill: Failed to install plugin "safe-ai-skill@stbr": Plugin "safe-ai-skill" not found in marketplace "stbr".' \
  "A stale stbr that can't be refreshed leaves the plugin uninstalled, and install.sh gives the CLI's error"
assert_contains "$OUT" "safe-ai-skill is enabled but not installed" "...and the closing box says so"
assert_contains "$OUT" "$SAS_CMD" "...with the command that installs it"

echo "[already installed]"
N1=$((N + 1)); mkdir -p "$TEMP_DIR/cc$N1/plugins" "$TEMP_DIR/p$N1"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s"}]}}\n' "$TEMP_DIR/p$N1" \
  > "$TEMP_DIR/cc$N1/plugins/installed_plugins.json"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 --
assert_eq "$(printf '%s\n' "p$N1 :: plugin marketplace update stbr" "p$N1 :: plugin update safe-ai-skill@stbr --scope project")" \
  "$(calls | sed -E 's#^.*/([^/]+) :: #\1 :: #')" \
  "A plugin Claude Code already records for this project is not installed again, but moved to the kit's pin"
assert_contains "$OUT" "safe-ai-skill is at the version this kit pins" "...and install.sh says so"
assert_contains "$OUT" "Security plugin: safe-ai-skill is installed." "...and is reported installed"
N1=$((N + 1)); mkdir -p "$TEMP_DIR/cc$N1/plugins" "$TEMP_DIR/p$N1"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "user"}]}}\n' > "$TEMP_DIR/cc$N1/plugins/installed_plugins.json"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_FAIL_UPDATE=1 --
assert_contains "$(calls)" "plugin update safe-ai-skill@stbr --scope user" "A user-scope install is updated at user scope"
assert_contains "$OUT" "Could not update safe-ai-skill to the version this kit pins" "...and a failed update says so"
assert_contains "$OUT" "claude plugin update safe-ai-skill@stbr --scope user" "...with the commands to run in a shell"
assert_contains "$OUT" "Security plugin: safe-ai-skill is installed." "...while the plugin is still reported installed"
N1=$((N + 1)); mkdir -p "$TEMP_DIR/cc$N1/plugins"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "user"}]}}\n' > "$TEMP_DIR/cc$N1/plugins/installed_plugins.json"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL= --
assert_eq "" "$(calls)" "A local-source install never calls claude, not even to update an install already recorded"
assert_contains "$OUT" "Security plugin: safe-ai-skill is installed." "...which is still reported installed"

echo "[--no-safe-ai-skill]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 -- --no-safe-ai-skill
assert_eq "" "$(calls)" "--no-safe-ai-skill skips the plugin install"
assert_contains "$OUT" "safe-ai-skill skipped" "...and the closing box says so, with the command"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=0 --
assert_eq "" "$(calls)" "SOLANA_AI_KIT_SAFE_AI_SKILL=0 skips it too"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=false --
assert_eq "" "$(calls)" "...and so does =false"

echo "[platforms]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 PATH="$WINBIN:$BIN:$PATH" --
assert_contains "$(calls)" "plugin install safe-ai-skill@stbr --scope project" "Git Bash on 64-bit Windows gets the plugin: safe-ai-skill ships a Windows build"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 PATH="$ARMBIN:$BIN:$PATH" --
assert_eq "" "$(calls)" "On a CPU it ships no build for (32-bit ARM Linux), it is not installed"
assert_contains "$OUT" "has no engine build for Linux/armv7l, so its gates would not run there" "...and install.sh names the platform and why"

echo "[update.sh moves the plugin to the kit's pin]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL= --
UP="$P" && CC="$TEMP_DIR/cc-update" && mkdir -p "$CC/plugins" "$TEMP_DIR/sas-install/bin"
: > "$TEMP_DIR/sas-install/bin/safe-ai-skill"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "%s"}]}}\n' \
  "$UP" "$TEMP_DIR/sas-install" > "$CC/plugins/installed_plugins.json"
# run_update [VAR=value ...] -- [update.sh args]: runs the project's update.sh against this checkout.
run_update() {
  local vars=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift
  rm -f "$LOG" "$LOG.stdin" "$LOG.mkt" "$LOG.installed"
  OUT="$(cd "$UP" && printf 'NOT-FOR-CLAUDE\n' | env PATH="$BIN:$PATH" CLAUDE_FAKE_LOG="$LOG" CLAUDE_CONFIG_DIR="$CC" \
    SOLANA_AI_KIT_LOCAL_SRC="$REPO_ROOT" ${vars[@]+"${vars[@]}"} bash .claude/bin/update.sh "$@" 2>&1)" || true
}
SHIM_CMD="\"$TEMP_DIR/sas-install/bin/safe-ai-skill\" verify approve"
run_update --
assert_eq "" "$(calls)" "A local-source update never calls claude"
assert_contains "$OUT" "safe-ai-skill was not updated to the version this kit pins" "...and says the plugin was not updated"
assert_contains "$OUT" "claude plugin marketplace update stbr && claude plugin update safe-ai-skill@stbr --scope project" "...with the commands to run in a shell"
assert_contains "$OUT" "If your next session start lists blocked packs" "A first update, with no earlier pack checksums, says how to approve a changed pack"
assert_contains "$OUT" "$SHIM_CMD .claude/skills/ext/<pack>" "...with the plugin's own shim, since the CLI is not on PATH in a plugin-only install"
assert_file_exists "$UP/.claude/.ext-pack-sums" "...and records each pack's checksum for the next update"
assert_eq "1" "$(grep -cxF '.claude/.ext-pack-sums' "$UP/.gitignore")" "...which stays on this machine: .gitignore lists it once"
grep -vxF '.claude/.ext-pack-sums' "$UP/.gitignore" > "$TEMP_DIR/gitignore" && cp "$TEMP_DIR/gitignore" "$UP/.gitignore"
run_update -- --dry-run
assert_contains "$OUT" "[would run] claude plugin marketplace update stbr && claude plugin update safe-ai-skill@stbr --scope project" "--dry-run names the commands it would run"
run_update SOLANA_AI_KIT_SAFE_AI_SKILL=1 --
assert_eq "$(printf '%s\n' "$(basename "$UP") :: plugin marketplace update stbr" "$(basename "$UP") :: plugin update safe-ai-skill@stbr --scope project")" \
  "$(calls | sed -E 's#^.*/([^/]+) :: #\1 :: #')" "update.sh refreshes the stbr marketplace, then updates the plugin at its scope, in the project"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'safe-ai-skill was not updated' || true)" "...and a plugin already at the pin gets no notice"
assert_eq "" "$(cat "$LOG.stdin" 2>/dev/null || true)" "...and claude never reads update.sh's stdin"
assert_eq "1" "$(grep -cxF '.claude/.ext-pack-sums' "$UP/.gitignore")" "update.sh gitignores the pack checksums in an install whose .gitignore predates them"
run_update SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_FAIL_UPDATE=1 --
assert_contains "$OUT" "safe-ai-skill was not updated to the version this kit pins" "A failed plugin update (a sandboxed session) is reported"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'skill pack' || true)" "An update that changed no pack names none"
# An install record already at the pin needs no update: no claude call, no notice.
PIN_VER="$(python3 -c 'import json,sys; print([e for e in json.load(open(sys.argv[1]))["entries"] if e["id"] == "safe-ai-skill"][0]["version"])' \
  "$REPO_ROOT/.claude/skills/skill-registry.json")"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "%s", "version": "%s"}]}}\n' \
  "$UP" "$TEMP_DIR/sas-install" "$PIN_VER" > "$CC/plugins/installed_plugins.json"
run_update SOLANA_AI_KIT_SAFE_AI_SKILL=1 --
assert_eq "" "$(calls)" "An install already at the kit's pin is not updated"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'safe-ai-skill was not updated' || true)" "...and gets no notice that it was not updated"
run_update --
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'safe-ai-skill was not updated' || true)" "...nor from a local-source update without claude"
# An update that moves the install: Claude Code records a new folder for it, and the line
# that approves a changed pack names the shim there, not the one the record held before.
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "%s"}]}}\n' \
  "$UP" "$TEMP_DIR/sas-install" > "$CC/plugins/installed_plugins.json"
mkdir -p "$TEMP_DIR/sas-install-new/bin" && : > "$TEMP_DIR/sas-install-new/bin/safe-ai-skill"
rm -f "$UP/.claude/.ext-pack-sums"
run_update SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_UPDATE_TO="$TEMP_DIR/sas-install-new" --
assert_contains "$OUT" "[updated] safe-ai-skill plugin" "An update that moves the install is reported"
assert_contains "$OUT" "\"$TEMP_DIR/sas-install-new/bin/safe-ai-skill\" verify approve" "...and the approve line names the shim of the updated install"
# A new folder with no shim in it yet: the line keeps the shim it read before the update.
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "%s"}]}}\n' \
  "$UP" "$TEMP_DIR/sas-install" > "$CC/plugins/installed_plugins.json"
mkdir -p "$TEMP_DIR/sas-install-empty"
rm -f "$UP/.claude/.ext-pack-sums"
run_update SOLANA_AI_KIT_SAFE_AI_SKILL=1 CLAUDE_FAKE_UPDATE_TO="$TEMP_DIR/sas-install-empty" --
assert_contains "$OUT" "\"$TEMP_DIR/sas-install/bin/safe-ai-skill\" verify approve" "...and keeps the earlier shim when the updated install has none yet"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "%s"}]}}\n' \
  "$UP" "$TEMP_DIR/sas-install" > "$CC/plugins/installed_plugins.json"
PACK="$(awk 'NR == 1 { print $1 }' "$UP/.claude/.ext-pack-sums")"
if [ -n "$PACK" ]; then
  awk 'NR == 1 { $2 = "0000000000000000000000000000000000000000" } { print }' "$UP/.claude/.ext-pack-sums" > "$TEMP_DIR/sums" \
    && cp "$TEMP_DIR/sums" "$UP/.claude/.ext-pack-sums"
  run_update --
  assert_contains "$OUT" "This update changed these skill packs" "An update that changed a pack says safe-ai-skill blocks it until approved"
  assert_contains "$OUT" "$SHIM_CMD .claude/skills/ext/$PACK" "...with one approve line for that pack"
  assert_eq "1" "$(printf '%s\n' "$OUT" | grep -cF "$SHIM_CMD" || true)" "...and none for the packs it left alone"
else
  echo "  SKIP: no ext/ pack in this install to change"
fi
# update.sh prints its changes with the list as printf's format, and a Windows install
# path holds \b: an install path with \ and % in it must still print as itself.
ODD="$TEMP_DIR/sas-100%d-\\bin"
mkdir -p "$ODD/bin" && : > "$ODD/bin/safe-ai-skill"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "installPath": "%s"}]}}\n' \
  "$UP" "$(printf '%s' "$ODD" | sed 's/\\/\\\\/g')" > "$CC/plugins/installed_plugins.json"
rm -f "$UP/.claude/.ext-pack-sums"
run_update --
assert_contains "$OUT" "\"$ODD/bin/safe-ai-skill\" verify approve .claude/skills/ext/<pack>" "An install path with a backslash and % in it prints as itself"
run_update CLAUDE_CONFIG_DIR="$TEMP_DIR/cc-missing" --
assert_contains "$OUT" "safe-ai-skill is enabled but not installed, so none of its gates run. In your shell, in this directory: claude plugin marketplace update stbr || claude plugin marketplace add https://github.com/solanabr/ai-kit.git; claude plugin install safe-ai-skill@stbr --scope project" \
  "A plugin enabled but not installed is named, with commands that refresh or register the kit's marketplace before installing"

echo "[update.sh names the other projects' older installs]"
# Claude Code keeps one install per project and moves none of them by itself, so a
# project updated long ago still runs what it got then. Versions are compared, not
# commits: the marketplace follows the kit's main branch, which can be ahead of a release.
PIN_VERSION="$(python3 -c "import json,sys; print([e for e in json.load(open(sys.argv[1]))['entries'] if e['id'] == 'safe-ai-skill'][0]['version'])" "$REPO_ROOT/.claude/skills/skill-registry.json")"
OTHER="$TEMP_DIR/other proj" && mkdir -p "$OTHER"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [%s, %s, %s, %s, %s]}}\n' \
  "{\"scope\": \"project\", \"projectPath\": \"$UP\", \"version\": \"0.0.1\"}" \
  "{\"scope\": \"project\", \"projectPath\": \"$OTHER\", \"version\": \"1.0.0\"}" \
  "{\"scope\": \"project\", \"projectPath\": \"$TEMP_DIR/gone\", \"version\": \"1.2.0\"}" \
  "{\"scope\": \"project\", \"projectPath\": \"$TEMP_DIR/ahead\", \"version\": \"99.0.0\"}" \
  "{\"scope\": \"project\", \"projectPath\": \"$TEMP_DIR/at-pin\", \"version\": \"$PIN_VERSION\"}" \
  > "$CC/plugins/installed_plugins.json"
run_update --
assert_contains "$OUT" "Other safe-ai-skill installs on this machine, each for another project or for every project at user scope, are older than this kit pins" \
  "An older install recorded for another project is named"
assert_contains "$OUT" "cd '$OTHER' && claude plugin marketplace update stbr && claude plugin update safe-ai-skill@stbr --scope project  # 1.0.0" \
  "...with the line that moves it, its directory quoted"
assert_contains "$OUT" "mkdir -p $TEMP_DIR/gone && cd $TEMP_DIR/gone && claude plugin uninstall safe-ai-skill@stbr --scope project  # 1.2.0, project directory gone" \
  "...and, for a project directory that is gone, the line that removes its record"
assert_eq "" "$(printf '%s\n' "$OUT" | grep -e '# 0\.0\.1' -e '# 99\.0\.0' -e "# $PIN_VERSION\$" || true)" \
  "...but not this project's own install, which the update above moves, nor one at or past the pin"
run_update -- --dry-run
assert_contains "$OUT" "cd '$OTHER' && claude plugin marketplace update stbr" "--dry-run names them too: it only reads the list"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "version": "1.0.0"}]}}\n' \
  "$(printf '%s' "$ODD" | sed 's/\\/\\\\/g')" > "$CC/plugins/installed_plugins.json"
run_update --
assert_contains "$OUT" "cd '$ODD' && claude plugin marketplace update stbr" "A project directory with a backslash and % in it prints as itself"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "version": "%s"}, {"scope": "user", "version": "%s"}]}}\n' \
  "$OTHER" "$PIN_VERSION" "$PIN_VERSION" > "$CC/plugins/installed_plugins.json"
run_update --
assert_eq "" "$(printf '%s\n' "$OUT" | grep -F 'Other safe-ai-skill installs on this machine' || true)" "Installs at the pin get no notice"

echo "[/doctor check 11 compares every install with the pin]"
# The check's own snippet, as the command runs it in a project.
awk '/^\*\*11\. safe-ai-skill/ { f = 1 } f && /^python3 - <</ { p = 1 } p { print } p && /^PY$/ { exit }' \
  "$REPO_ROOT/.claude/commands/doctor.md" > "$TEMP_DIR/doctor11.sh"
assert_contains "$(head -1 "$TEMP_DIR/doctor11.sh")" "python3 - <<'PY'" "check 11's snippet is found in doctor.md"
DOC_CC="$TEMP_DIR/cc-doctor" && mkdir -p "$DOC_CC/plugins"
doctor11() { (cd "$UP" && CLAUDE_CONFIG_DIR="$DOC_CC" bash "$TEMP_DIR/doctor11.sh" 2>&1) || true; }
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [%s, %s, %s]}}\n' \
  "{\"scope\": \"project\", \"projectPath\": \"$UP\", \"version\": \"$PIN_VERSION\", \"gitCommitSha\": \"$(printf '%040d' 0)\"}" \
  "{\"scope\": \"project\", \"projectPath\": \"$OTHER\", \"version\": \"1.0.0\"}" \
  "{\"scope\": \"project\", \"projectPath\": \"$TEMP_DIR/ahead\", \"version\": \"99.0.0\"}" > "$DOC_CC/plugins/installed_plugins.json"
D="$(doctor11)"
assert_contains "$D" "pinned: $PIN_VERSION@" "/doctor reads the pin from the registry the install copied in"
assert_contains "$D" "behind_pin: none" "...an install at the pin is not behind it"
assert_contains "$D" "older_elsewhere: 1.0.0 project $OTHER" "...and another project's older install is named"
assert_eq "" "$(printf '%s\n' "$D" | grep -F '99.0.0' || true)" "...but not one past the pin"
printf '{"version": 2, "plugins": {"safe-ai-skill@stbr": [{"scope": "project", "projectPath": "%s", "version": "1.0.0"}]}}\n' "$UP" \
  > "$DOC_CC/plugins/installed_plugins.json"
D="$(doctor11)"
assert_contains "$D" "behind_pin: project 1.0.0" "/doctor reports this project's install behind the pin, with its scope"
assert_contains "$D" "older_elsewhere: none" "...and names nothing elsewhere"

echo "[--agents]"
run_install SOLANA_AI_KIT_SAFE_AI_SKILL=1 -- --agents
assert_eq "" "$(calls)" "An --agents install never installs it: its hooks are Claude Code only"
assert_eq "0" "$(printf '%s\n' "$OUT" | grep -c 'Security plugin:' || true)" "...and its closing box does not mention it"

print_summary
