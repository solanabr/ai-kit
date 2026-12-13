#!/usr/bin/env bash
set -euo pipefail

# Solana AI Kit Installer
# Usage:
#   curl -fsSL https://aikit.superteam.codes | bash
#   (aikit.superteam.codes redirects to https://raw.githubusercontent.com/solanabr/ai-kit/main/install.sh)
#   bash install.sh /path/to/project
#   bash install.sh --agents /path/to/project   # installs into .agents/ instead of .claude/
#   bash install.sh --with sendai,jupiter /path/to/project   # core skill packs plus these extensions (--with all: every one)
#   bash install.sh --tier=medium /path/to/project   # firewall tier: off, relaxed (default), medium, high
#   bash install.sh --no-safe-ai-skill /path/to/project   # leave the safe-ai-skill plugin uninstalled
# Env: SOLANA_AI_KIT_UPSTREAM overrides the repo cloned (as in update.sh and skills.sh).
#      SOLANA_AI_KIT_SAFE_AI_SKILL=0 skips the safe-ai-skill plugin install; =1 runs it even
#      with a local source or a file:// upstream, which otherwise skip it (tests, offline).

REPO_URL="${SOLANA_AI_KIT_UPSTREAM:-https://github.com/solanabr/ai-kit.git}"
SCRIPT_VERSION="dev"
# Empty in the repo, so the curl | bash route keeps resolving the latest release tag.
# The copy attached to a GitHub release has this line stamped with that release's tag by
# .github/scripts/release-installer.sh (#278), so a downloaded, checksum-verified
# installer installs the version it was released with. SOLANA_AI_KIT_BRANCH still wins.
RELEASE_REF=""

# Parse flags
AGENTS_ONLY=false
TARGET_ARG=""
WITH_SKILLS=""
WITH_NEXT=false
# Firewall tier. TIER_EXPLICIT separates "the user asked for this one" from the
# default: security.json is a protected file, so only an explicit ask re-stamps
# an existing one.
TIER="relaxed"
TIER_EXPLICIT=false
TIER_NEXT=false
SAS_MODE="${SOLANA_AI_KIT_SAFE_AI_SKILL:-auto}"
for arg in "$@"; do
  if [ "$WITH_NEXT" = true ]; then WITH_SKILLS="$WITH_SKILLS,$arg"; WITH_NEXT=false; continue; fi
  if [ "$TIER_NEXT" = true ]; then TIER="$arg"; TIER_EXPLICIT=true; TIER_NEXT=false; continue; fi
  case "$arg" in
    --agents) AGENTS_ONLY=true ;;
    --with) WITH_NEXT=true ;;
    --with=*) WITH_SKILLS="$WITH_SKILLS,${arg#--with=}" ;;
    --tier) TIER_NEXT=true ;;
    --tier=*) TIER="${arg#--tier=}"; TIER_EXPLICIT=true ;;
    --no-safe-ai-skill) SAS_MODE=0 ;;
    *) TARGET_ARG="$arg" ;;
  esac
done
case "$SAS_MODE" in
  0|false|no|off|FALSE|NO|OFF|False|No|Off) SAS_MODE=0 ;;
  1|true|yes|on|TRUE|YES|ON|True|Yes|On) SAS_MODE=1 ;;
  *) SAS_MODE=auto ;;
esac
case "$TIER" in
  off|relaxed|medium|high) ;;
  *) printf 'install.sh: unknown --tier "%s" (expected off, relaxed, medium or high)\n' "$TIER" >&2; exit 1 ;;
esac

# Log helpers — glyph prefixes only; message text stays grep-stable. Progress goes to
# stdout, warnings and refusals to stderr: a caller that silences progress with
# > /dev/null must still see why the install stopped (#246 failed CI with an empty log).
step() { printf '▸ %s\n' "$*"; }
ok()   { printf '✓ %s\n' "$*"; }
warn() { printf '! %s\n' "$*" >&2; }
fail() { printf '✗ %s\n' "$*" >&2; }
# A URL safe to print: git keeps credentials out of its own errors, so ours do too.
# Greedy up to the last @ before the first /, so a raw @ in a password goes with it.
redact_url() { printf '%s' "$1" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)[^/]*@#\1#'; }

# Support local source for testing: SOLANA_AI_KIT_LOCAL_SRC=/path/to/repo
# (SOLANA_CLAUDE_LOCAL_SRC honored as legacy fallback). Checked before the target is
# created, so a refused install leaves nothing behind.
LOCAL_SRC="${SOLANA_AI_KIT_LOCAL_SRC:-${SOLANA_CLAUDE_LOCAL_SRC:-}}"
LOCAL_SRC_VAR=SOLANA_AI_KIT_LOCAL_SRC
[ -n "${SOLANA_AI_KIT_LOCAL_SRC:-}" ] || LOCAL_SRC_VAR=SOLANA_CLAUDE_LOCAL_SRC
if [ -n "$LOCAL_SRC" ] && [ ! -d "$LOCAL_SRC/.claude" ]; then
  fail "$LOCAL_SRC_VAR=$LOCAL_SRC has no .claude/; nothing was installed"
  exit 1
fi

TARGET_DIR="${TARGET_ARG:-.}"
mkdir -p "$TARGET_DIR"
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"

# Set config directory and instruction file based on flag
# (--agents targets AGENTS.md readers such as Codex and opencode)
if [ "$AGENTS_ONLY" = true ]; then
  CONFIG_DIR=".agents"
  INSTR_FILE="AGENTS.md"
else
  CONFIG_DIR=".claude"
  INSTR_FILE="CLAUDE.md"
fi

# ── Branding ──────────────────────────────────────────────────────────────
# Solana gradient (purple → green), only on interactive truecolor terminals.
# NO_COLOR (https://no-color.org) and non-TTY output stay plain.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && printf %s "${COLORTERM:-}" | grep -qiE 'truecolor|24bit'; then
  C1=$'\033[38;2;153;69;255m'; C2=$'\033[38;2;131;98;237m'
  C3=$'\033[38;2;109;126;220m'; C4=$'\033[38;2;86;155;202m'
  C5=$'\033[38;2;64;184;184m'; C6=$'\033[38;2;42;212;167m'
  C7=$'\033[38;2;20;241;149m'
  CDIM=$'\033[2m'; CRST=$'\033[0m'; CSUB=$'\033[2;38;2;100;100;100m'
else
  C1=""; C2=""; C3=""; C4=""; C5=""; C6=""; C7=""; CDIM=""; CRST=""; CSUB=""
fi

# Parallel jobs for submodule fetches (network-bound; floor at 8)
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 8)"
case "$JOBS" in ''|*[!0-9]*) JOBS=8 ;; esac
[ "$JOBS" -ge 8 ] || JOBS=8

print_banner() {
  printf '%s%s%s\n' "$C1" '   _____ ____  __    ___    _   _____' "$CRST"
  printf '%s%s%s\n' "$C2" '  / ___// __ \/ /   /   |  / | / /   |' "$CRST"
  printf '%s%s%s\n' "$C3" '  \__ \/ / / / /   / /| | /  |/ / /| |' "$CRST"
  printf '%s%s%s\n' "$C4" ' ___/ / /_/ / /___/ ___ |/ /|  / ___ |' "$CRST"
  printf '%s%s%s\n\n' "$C5" '/____/\____/_____/_/  |_/_/ |_/_/  |_|' "$CRST"
  printf '%s%s%s\n' "$C6" '           ▄▀█ █   █▄▀ █ ▀█▀' "$CRST"
  printf '%s%s%s\n\n' "$C7" '           █▀█ █   █ █ █  █' "$CRST"
  printf '%s\n\n' "${CSUB}         by @SuperteamBR 🇧🇷${CRST}"
}

print_banner

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT

if [ -n "$LOCAL_SRC" ] && [ -d "$LOCAL_SRC/.claude" ]; then
  step "Using local source: $LOCAL_SRC"
  mkdir -p "$TEMP_DIR/repo"
  # -R, not -r: -r follows source symlinks, so a pack shipping a self-referential one
  # fails the copy with ELOOP, and a pack symlinking outside its tree would have the
  # target's contents copied in. -R keeps links as links. (stripe/ai, which the kit
  # does not pin, has four such LICENSE loops and is how this was found.)
  cp -R "$LOCAL_SRC/.claude" "$TEMP_DIR/repo/.claude"
  cp "$LOCAL_SRC/CLAUDE-solana.md" "$TEMP_DIR/repo/CLAUDE-solana.md"
  [ -f "$LOCAL_SRC/.mcp.json" ] && cp "$LOCAL_SRC/.mcp.json" "$TEMP_DIR/repo/.mcp.json"
  [ -f "$LOCAL_SRC/.env.example" ] && cp "$LOCAL_SRC/.env.example" "$TEMP_DIR/repo/.env.example"
  [ -f "$LOCAL_SRC/.env.schema" ] && cp "$LOCAL_SRC/.env.schema" "$TEMP_DIR/repo/.env.schema"
  [ -f "$LOCAL_SRC/.gitmodules" ] && cp "$LOCAL_SRC/.gitmodules" "$TEMP_DIR/repo/.gitmodules"
  [ -f "$LOCAL_SRC/.claude/VERSION" ] && cp "$LOCAL_SRC/.claude/VERSION" "$TEMP_DIR/repo/.claude/VERSION"
  [ -f "$LOCAL_SRC/.safe-ai-skill/policy.yaml" ] && cp -R "$LOCAL_SRC/.safe-ai-skill" "$TEMP_DIR/repo/.safe-ai-skill"
  # CHANGELOG.md stays in the repo — not shipped to user projects
else
  # The ref: SOLANA_AI_KIT_BRANCH when set, else the latest release tag, else main — the
  # rule .claude/bin/kit-ref.sh applies for /update, so both entry points land on the
  # same ref (#125; tests/test_kit_ref.sh). A release asset's stamped RELEASE_REF sits
  # between the env override and the tag lookup, and is empty everywhere else. It is
  # inline because a curl | bash install has no kit on disk to call yet. Only vX.Y.Z tags above v2.4.0 count: releases up to
  # there ship an /update that fetches main, so landing on one would leave the install
  # flipping between that tag and main on every /update. Keep the two copies in step.
  # A failed lookup must reach the fallback below: under set -e with pipefail a failing
  # git ls-remote made this assignment fatal, so an unreachable upstream exited 128 with
  # nothing on either stream, before the fallback to main could run.
  # The env overrides are update.sh's, legacy SOLANA_CLAUDE_* names included, so the two
  # scripts can be pointed at the same upstream and ref.
  REPO_URL="${SOLANA_AI_KIT_UPSTREAM:-${SOLANA_CLAUDE_UPSTREAM:-$REPO_URL}}"
  BRANCH="${SOLANA_AI_KIT_BRANCH:-${SOLANA_CLAUDE_BRANCH:-$RELEASE_REF}}"
  if [ -z "$BRANCH" ]; then
    BRANCH=$(git ls-remote --tags --refs "$REPO_URL" 'refs/tags/v*' 2>/dev/null \
      | awk -v floor="2.4.0" '
          function newer(a, b,   x, y, i) {
            split(a, x, "."); split(b, y, ".")
            for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) return x[i] + 0 > y[i] + 0
            return 0
          }
          { t = $2; sub(/^refs\/tags\//, "", t) }
          t ~ /^v[0-9]+\.[0-9]+\.[0-9]+$/ && newer(substr(t, 2), floor) {
            if (best == "" || newer(substr(t, 2), substr(best, 2))) best = t
          }
          END { if (best != "") print best }') || BRANCH=""
    BRANCH="${BRANCH:-main}"
  fi
  step "Cloning $(redact_url "$REPO_URL") ($BRANCH)..."
  # No submodules yet: only the skill packs this install keeps are fetched, below.
  # A failed clone stops here with git's whole error, instead of keeping its last line
  # and carrying on into an install with nothing to copy.
  if ! git clone -q --depth 1 --branch "$BRANCH" "$REPO_URL" "$TEMP_DIR/repo" 2>"$TEMP_DIR/clone.err"; then
    fail "Could not clone $(redact_url "$REPO_URL") ($BRANCH)"
    sed 's/^/  /' "$TEMP_DIR/clone.err" >&2
    exit 1
  fi
fi

# Read version from source
[ -f "$TEMP_DIR/repo/.claude/VERSION" ] && SCRIPT_VERSION="$(awk '{print $NF}' "$TEMP_DIR/repo/.claude/VERSION")"

# Claude Code's sandbox refuses a sandboxed command's writes to .claude/agents and
# .claude/commands, in the folder a session starts in and in every folder below it, and
# safe-ai-skill keeps the sandbox on at every tier but Off. Check before the first write
# into the project, so a sandboxed run (/scaffold's install step, say) stops with nothing
# written instead of leaving half an install.
if [ "$CONFIG_DIR" = ".claude" ]; then
  probe_made=()  # the folders the check creates, innermost first, taken out again afterwards
  [ -d "$TARGET_DIR/$CONFIG_DIR" ] || probe_made=("$TARGET_DIR/$CONFIG_DIR")
  for probe_dir in agents commands; do
    [ -d "$TARGET_DIR/$CONFIG_DIR/$probe_dir" ] \
      || probe_made=("$TARGET_DIR/$CONFIG_DIR/$probe_dir" ${probe_made[@]+"${probe_made[@]}"})
    if ! mkdir -p "$TARGET_DIR/$CONFIG_DIR/$probe_dir" 2>/dev/null \
      || ! probe="$(mktemp "$TARGET_DIR/$CONFIG_DIR/$probe_dir/.kit-write-check.XXXXXX" 2>/dev/null)"; then
      # Take out the folders the check made before it failed (agents/ when only commands/
      # is refused, or .claude/ itself), so a refused install leaves the project as it was.
      probe_refused="$probe_dir"
      for probe_dir in ${probe_made[@]+"${probe_made[@]}"}; do rmdir "$probe_dir" 2>/dev/null || true; done
      fail "Can't write $CONFIG_DIR/$probe_refused in $TARGET_DIR, so nothing was installed. Claude Code's sandbox refuses a sandboxed command's writes there: run the installer outside the sandbox."
      exit 1
    fi
    rm -f "$probe"
  done
  for probe_dir in ${probe_made[@]+"${probe_made[@]}"}; do rmdir "$probe_dir" 2>/dev/null || true; done
fi

# Skill packs: keep the core ext/ packs, plus extensions named with --with or recorded
# in this project's skills/extensions.txt (skills/skill-registry.json tiers; no list
# means core-only, as in update.sh's prune). select removes the other ext/
# directories, so a clone then fetches only what is left. Runs before the --agents
# rewrite below, which would point .gitmodules away from the clone's paths.
# Releases without skills.sh have no tiers and vendor every pack.
if [ -f "$TEMP_DIR/repo/.claude/bin/skills.sh" ]; then
  bash "$TEMP_DIR/repo/.claude/bin/skills.sh" select "$TEMP_DIR/repo/.claude" "$TARGET_DIR/$CONFIG_DIR" "$WITH_SKILLS"
fi
if [ -d "$TEMP_DIR/repo/.git" ] && [ -f "$TEMP_DIR/repo/.gitmodules" ]; then
  PACK_PATHS=()
  if [ -f "$TEMP_DIR/repo/.claude/bin/skills.sh" ]; then
    while IFS= read -r p; do PACK_PATHS+=("$p"); done < <(
      cd "$TEMP_DIR/repo" && find .claude/skills/ext -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort
    )
  else
    PACK_PATHS=(.)
  fi
  if [ "${#PACK_PATHS[@]}" -gt 0 ]; then
    step "Fetching skill packs..."
    # Parallel + shallow (pins preserved; far faster than serial). Not --recursive: a
    # pack's own submodules are pinned by that pack's author, not by this kit, and the
    # install vendors what it fetches, so recursing would copy a third-party tree at an
    # unrecorded pin into the project (auditor-skill -> trailofbits, CC-BY-SA-4.0;
    # solana-game -> a second solana-dev at a different commit). The registry records
    # those nested pins so validate.sh notices when they move; the packs that use one
    # test for it and fall back when it is absent.
    if ! git -C "$TEMP_DIR/repo" submodule update -q --init --depth 1 --jobs "$JOBS" -- "${PACK_PATHS[@]}"; then
      fail "Could not fetch the skill packs from $(redact_url "$REPO_URL")"
      exit 1
    fi
  fi
fi

# The packs about to be vendored must sit at the commits skill-registry.json records.
# That record is the only pin the project keeps — the gitfiles go away just below — so a
# checkout that drifted from it would deliver a commit nobody here wrote down. A clone is
# checked where it was fetched; a local source in place. A source with no gitlinks for
# some or all of the packs (a tarball, a mirror, a fork with ext/ as plain files) can
# verify only part of them, or none: that is a warning, not a tick, because the gitlink
# is the only evidence there is — nothing hashes a pack's content. skills.sh leads a
# clean result with ✓ and everything else without one, which is the distinction below.
if [ -f "$TEMP_DIR/repo/.claude/bin/skills.sh" ]; then
  PIN_ROOT="$TEMP_DIR/repo"
  [ -n "$LOCAL_SRC" ] && PIN_ROOT="$LOCAL_SRC"
  if PIN_OUT="$(bash "$TEMP_DIR/repo/.claude/bin/skills.sh" pins "$PIN_ROOT" 2>&1)"; then
    case "$PIN_OUT" in
      "✓ "*) ok "${PIN_OUT#✓ }" ;;
      *)     warn "$PIN_OUT" ;;
    esac
  else
    printf '%s\n' "$PIN_OUT" >&2
    fail "A skill pack is not at the commit skill-registry.json records for it"
    exit 1
  fi
fi

# ext/ skills are vendored copies: drop the fetched checkout's submodule
# gitfiles, whose gitdir points into that checkout and would dangle here.
if [ -d "$TEMP_DIR/repo/.claude/skills/ext" ]; then
  find "$TEMP_DIR/repo/.claude/skills/ext" -name .git -type f -exec rm -f {} +
fi

# …and the surfaces a pack loads into an agent on its own. Stripped here, on the
# staging copy, so they never reach the project — and after the pin check above, which
# reads the gitlinks of the source rather than this tree. The kit's own ext/ checkout
# is never touched: with a local source this tree is a cp -R of it.
# shellcheck source=.claude/bin/_pack_strip.sh
source "$TEMP_DIR/repo/.claude/bin/_pack_strip.sh"
if [ -d "$TEMP_DIR/repo/.claude/skills/ext" ]; then
  strip_pack_load_surfaces "$TEMP_DIR/repo/.claude/skills/ext"/*/ >/dev/null
fi

# --agents: the kit ships .claude/ paths in its docs, skills, settings and
# .gitmodules. Point them at .agents/ so nothing references a directory this
# mode never creates. Left alone: ~/.claude/ (user-global), paths inside the
# vendored ext/ repos, bin/ (scripts resolve their own dir), and lines that
# already name .agents/ (those are written to handle both modes).
# Claude-Code-only files, not installed by --agents. /cleanup turns a fork of the
# kit repo into a project (docs/install.md "Using as a GitHub Template"); its paths
# describe the kit's own repo, so in an .agents/ project every step of it is false.
# Not shipping it beats rewriting it into something plausible but wrong.
# The firewall is the same case, for a sharper reason: nothing reads a permission
# block under .agents/. Codex reads AGENTS.md plus .agents/skills/ and takes its
# hooks from .codex/hooks.json; Cursor, Copilot, Gemini CLI and opencode read
# instructions only. A tier record and a generated rule block there would be dead
# weight that looks like protection, so --agents installs no firewall at all.
# settings.json goes for the same reason (#160): its permission rules, sandbox flag and
# hooks block are Claude Code's, and Grok reads hooks only from .claude/settings.json,
# so under .agents/ the file is 22 KB of policy nothing parses, which reads as if it
# were in force.
AGENTS_SKIP_FILES='commands/cleanup.md commands/firewall.md bin/firewall.sh security.json settings.json'
agents_paths() {
  local f
  for f in "$@"; do
    [ -f "$f" ] && grep -q '\.claude/' "$f" || continue
    sed -E '/\.agents\//!{s#(^|[^[:alnum:]_./~-])\.claude/#\1.agents/#g;s#([$][{]CLAUDE_PROJECT_DIR:-[.][}])/\.claude/#\1/.agents/#g;}' \
      "$f" > "$TEMP_DIR/rewrite.tmp" && cat "$TEMP_DIR/rewrite.tmp" > "$f" && rm -f "$TEMP_DIR/rewrite.tmp"
  done
}
# Claude Code strips HTML comments before the model sees them; Codex and opencode
# do not, so the maintainer notes in CLAUDE-solana.md would reach the model as
# instructions on every request. Strip them from the AGENTS.md source instead.
# Transform once, here: the later cmp/cp both read this file, so a mismatch
# would otherwise make every run look like a user edit.
strip_md_comments() {
  awk '
    { line = $0; cr = ""
      if (sub(/\r$/, "", line)) cr = "\r"
      out = ""; blank = (line ~ /^[ \t]*$/)
      while (1) {
        if (inc) { p = index(line, "-->"); if (p == 0) { line = ""; break }
                   line = substr(line, p + 3); inc = 0 }
        else     { p = index(line, "<!--"); if (p == 0) { out = out line; break }
                   out = out substr(line, 1, p - 1); line = substr(line, p + 4); inc = 1 }
      }
      if (out ~ /[^ \t]/) { print out cr; prev_blank = 0; next }
      if (!blank) next
      if (prev_blank) next
      print cr; prev_blank = 1 }
    END { if (inc) {
            print "strip_md_comments: unterminated <!-- in " FILENAME > "/dev/stderr"
            exit 1 } }
  ' "$1" > "$TEMP_DIR/rewrite.tmp" && cat "$TEMP_DIR/rewrite.tmp" > "$1" && rm -f "$TEMP_DIR/rewrite.tmp"
}
if [ "$AGENTS_ONLY" = true ]; then
  R="$TEMP_DIR/repo"
  for f in $AGENTS_SKIP_FILES; do rm -f "$R/.claude/$f"; done
  strip_md_comments "$R/CLAUDE-solana.md"
  agents_paths "$R/CLAUDE-solana.md" "$R/.gitmodules"
  while IFS= read -r f; do agents_paths "$f"; done < <(
    find "$R/.claude/agents" "$R/.claude/commands" "$R/.claude/skills" \
      "$R/.claude/hooks" -path "$R/.claude/skills/ext" -prune -o -type f -print 2>/dev/null
  )
fi

step "Installing Solana AI Kit v$SCRIPT_VERSION to: $TARGET_DIR ($CONFIG_DIR/)"

# Copy .claude/ as $CONFIG_DIR (selective — protects user files)
step "Copying $CONFIG_DIR/ configuration..."
mkdir -p "$TARGET_DIR/$CONFIG_DIR"

if [ -d "$TARGET_DIR/$CONFIG_DIR/agents" ]; then
  warn "Warning: $CONFIG_DIR/ already exists, merging..."
fi

# Directories: always overwrite with upstream (same as update.sh).
# Copy contents (src/.) into a pre-created destination so an existing symlink
# (e.g. .agents/skills -> ../.claude/skills) is followed and merged into,
# instead of cp failing with "cannot overwrite non-directory". That is the src/.
# form's job and -R does not change it: -R governs source links, not the
# destination path. -R rather than -r so a pack's own symlink is copied as a link
# instead of followed, which -r does and then fails on a self-referential one.
for dir in agents skills commands bin hooks; do
  if [ -d "$TEMP_DIR/repo/.claude/$dir" ]; then
    mkdir -p "$TARGET_DIR/$CONFIG_DIR/$dir"
    cp -R "$TEMP_DIR/repo/.claude/$dir/." "$TARGET_DIR/$CONFIG_DIR/$dir/"
  fi
done

# The copy merges, so it never removes the Claude-Code-only files an older --agents
# install shipped. Remove them here. Not when .agents/ is the same directory as
# .claude/ (a symlink between them): there these are Claude Code's live settings and
# firewall, which nothing here should delete.
if [ "$AGENTS_ONLY" = true ] && [ -d "$TARGET_DIR/.claude" ] && [ "$TARGET_DIR/$CONFIG_DIR" -ef "$TARGET_DIR/.claude" ]; then
  warn "$CONFIG_DIR/ and .claude/ are the same directory, so its settings.json and firewall files were left in place"
elif [ "$AGENTS_ONLY" = true ]; then
  for f in $AGENTS_SKIP_FILES; do
    if [ -f "$TARGET_DIR/$CONFIG_DIR/$f" ]; then
      rm -f "$TARGET_DIR/$CONFIG_DIR/$f"
      ok "Removed $CONFIG_DIR/$f (Claude Code only)"
    fi
  done
fi

# Older installs also copied the ext/ submodule gitfiles. Keep only a gitfile whose
# gitdir lives inside this project (a real submodule the user checked out); a copied
# one points outside, and with a local source it still resolves, so existence alone
# is not enough of a test.
if [ -d "$TARGET_DIR/$CONFIG_DIR/skills/ext" ]; then
  TARGET_ABS="$(cd "$TARGET_DIR" && pwd -P)"
  # A real submodule's gitdir lives under the target's git common dir, which is
  # NOT inside the target when the project is a git worktree or is itself a
  # submodule. Accept both, or reinstalling into a worktree deletes live gitfiles.
  GIT_COMMON="$(cd "$TARGET_DIR" && git rev-parse --git-common-dir 2>/dev/null || true)"
  [ -n "$GIT_COMMON" ] && GIT_COMMON="$(cd "$TARGET_DIR" && cd "$GIT_COMMON" 2>/dev/null && pwd -P || true)"
  while IFS= read -r gitfile; do
    gitdir="$(sed -n 's/^gitdir: //p' "$gitfile" | tr -d '\r')"
    gitdir_abs=""
    [ -n "$gitdir" ] && gitdir_abs="$(cd "$(dirname "$gitfile")" && cd "$gitdir" 2>/dev/null && pwd -P || true)"
    case "$gitdir_abs" in
      "$TARGET_ABS"/*) ;;
      *) if [ -n "$GIT_COMMON" ] && [ "${gitdir_abs#"$GIT_COMMON"/}" != "$gitdir_abs" ]; then :; else rm -f "$gitfile"; fi ;;
    esac
  done < <(find "$TARGET_DIR/$CONFIG_DIR/skills/ext" -name .git -type f)
fi

# And in the target as well as the staging copy: the directory copy above merges, so a
# surface an older kit left in a pack is still there afterwards. Same reason the
# Claude-Code-only --agents files are removed from the target a few lines up.
if [ -d "$TARGET_DIR/$CONFIG_DIR/skills/ext" ]; then
  STRIPPED="$(strip_pack_load_surfaces "$TARGET_DIR/$CONFIG_DIR/skills/ext"/*/)"
  [ "$STRIPPED" = 0 ] || ok "Removed $STRIPPED pack-local instruction file(s) and .claude/ from $CONFIG_DIR/skills/ext/"
fi

# Codex cuts every skill description once too many are registered (#212). Counted here,
# after the copy, because --with packs and the user's own skills only meet at this point.
if [ "$AGENTS_ONLY" = true ] && [ -f "$TARGET_DIR/$CONFIG_DIR/bin/skills.sh" ]; then
  bash "$TARGET_DIR/$CONFIG_DIR/bin/skills.sh" budget || true
fi

# VERSION: always overwrite (CHANGELOG stays in source repo only)
[ -f "$TEMP_DIR/repo/.claude/VERSION" ] && cp "$TEMP_DIR/repo/.claude/VERSION" "$TARGET_DIR/$CONFIG_DIR/VERSION"

# Protected files: only copy if target doesn't exist yet
SETTINGS_FRESH=false
if [ -f "$TEMP_DIR/repo/.claude/settings.json" ] && [ ! -f "$TARGET_DIR/$CONFIG_DIR/settings.json" ]; then
  cp "$TEMP_DIR/repo/.claude/settings.json" "$TARGET_DIR/$CONFIG_DIR/settings.json"
  SETTINGS_FRESH=true
fi

# safe-ai-skill project policy: its Solana rules on, the project's tier, and the kit's
# extra denies (download-and-run from unlisted hosts; reads of shell history, ~/.ssh and
# key containers). Written once, never overwritten, and before the firewall below, whose
# apply writes the tier into it. Claude Code only: its hooks don't run under --agents.
POLICY=".safe-ai-skill/policy.yaml"
if [ "$AGENTS_ONLY" = false ] && [ -f "$TEMP_DIR/repo/$POLICY" ] && [ ! -f "$TARGET_DIR/$POLICY" ]; then
  mkdir -p "$TARGET_DIR/.safe-ai-skill"
  cp "$TEMP_DIR/repo/$POLICY" "$TARGET_DIR/$POLICY"
  ok "Created $POLICY (safe-ai-skill's Solana rules, the tier, the kit's extra denies)"
fi

# ── Agentic firewall (Claude Code only — see AGENTS_SKIP_FILES above) ───────
# security.json records the tier; bin/firewall.sh turns it into the permissions
# and sandbox block in settings.json. Protected like settings.json, and a
# root-level file: the directory loop above copies only directories, so without
# this branch it would never be installed. ($CONFIG_DIR/ in the gitignore config
# block below already covers it — no entry of its own needed.)
if [ "$AGENTS_ONLY" = true ]; then
  [ "$TIER_EXPLICIT" = false ] || warn "--tier is ignored with --agents: no firewall is installed there"
else
SECURITY_JSON="$TARGET_DIR/$CONFIG_DIR/security.json"
FIREWALL_SH="$TARGET_DIR/$CONFIG_DIR/bin/firewall.sh"

read_tier() {  # read_tier <file> — empty when there is no tier to read
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    d = None
print((d.get("tier") or "") if isinstance(d, dict) else "")' "$1" 2>/dev/null
  else
    sed -n 's/.*"tier"[[:space:]]*:[[:space:]]*"\([a-z]*\)".*/\1/p' "$1" 2>/dev/null | head -1
  fi
}

# Stamp the tier without disturbing the rest of the file. A file that does not
# parse as JSON is left alone rather than replaced: it may be the shipped policy
# with comments, and overwriting it would drop the whole firewall config.
write_tier() {  # write_tier <file> <tier>
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
if not isinstance(d, dict):
    raise SystemExit(1)
d["tier"] = sys.argv[2]
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(json.dumps(d, indent=2, ensure_ascii=False) + "\n")' "$1" "$2" 2>/dev/null; then
    return 0
  fi
  if grep -q '"tier"' "$1" 2>/dev/null; then
    sed "s/\"tier\"[[:space:]]*:[[:space:]]*\"[a-z]*\"/\"tier\": \"$2\"/" "$1" > "$TEMP_DIR/rewrite.tmp" \
      && cat "$TEMP_DIR/rewrite.tmp" > "$1" && rm -f "$TEMP_DIR/rewrite.tmp"
    return 0
  fi
  return 1
}

# Contract: `firewall.sh apply [<tier>]` regenerates the block in settings.json.
# The tier is already recorded, so the bare form is equivalent; both spellings are
# tried rather than letting a naming difference leave a fresh install unprotected.
# --no-policy: an apply that names its tier may lower safe-ai-skill's, and install never
# does; firewall.sh policy below writes it, keeping a higher tier the file names.
run_firewall_apply() {
  (cd "$TARGET_DIR" && CLAUDE_PROJECT_DIR="$TARGET_DIR" bash "$FIREWALL_SH" apply "$TIER" --no-policy >/dev/null 2>&1) \
    || (cd "$TARGET_DIR" && CLAUDE_PROJECT_DIR="$TARGET_DIR" bash "$FIREWALL_SH" apply --no-policy >/dev/null 2>&1) \
    || (cd "$TARGET_DIR" && CLAUDE_PROJECT_DIR="$TARGET_DIR" bash "$FIREWALL_SH" set "$TIER" --no-policy >/dev/null 2>&1)
}

tier_rank() { case "$1" in medium) echo 2 ;; high) echo 3 ;; *) echo 1 ;; esac; }  # safe-ai-skill never runs below relaxed
# The tier the project's safe-ai-skill policy already names (a team's, or one set by hand),
# as firewall.sh reads it; empty for none.
POLICY_TIER=""
if [ -f "$FIREWALL_SH" ]; then
  POLICY_TIER="$(cd "$TARGET_DIR" && bash "$FIREWALL_SH" show 2>/dev/null \
    | sed -nE 's/^its tier +: (relaxed|medium|high) .*/\1/p' | head -1)" || POLICY_TIER=""
fi

APPLY_FIREWALL=false
if [ ! -f "$SECURITY_JSON" ]; then
  # A project whose policy names a higher tier starts the kit there.
  if [ "$TIER_EXPLICIT" = false ] && [ "$(tier_rank "$POLICY_TIER")" -gt "$(tier_rank "$TIER")" ]; then
    TIER="$POLICY_TIER"
    ok "Firewall tier $TIER, the tier $POLICY already names"
  fi
  if [ -f "$TEMP_DIR/repo/.claude/security.json" ]; then
    cp "$TEMP_DIR/repo/.claude/security.json" "$SECURITY_JSON"
  else
    printf '{\n  "tier": "%s"\n}\n' "$TIER" > "$SECURITY_JSON"
  fi
  write_tier "$SECURITY_JSON" "$TIER" || warn "Could not record the tier in $CONFIG_DIR/security.json"
  APPLY_FIREWALL=true
elif [ "$TIER_EXPLICIT" = true ] && [ "$(read_tier "$SECURITY_JSON")" != "$TIER" ]; then
  write_tier "$SECURITY_JSON" "$TIER" || warn "Could not record the tier in $CONFIG_DIR/security.json"
  APPLY_FIREWALL=true
else
  # Report the tier that is actually in force, not the default this run assumed.
  EXISTING_TIER="$(read_tier "$SECURITY_JSON")"
  [ -z "$EXISTING_TIER" ] || TIER="$EXISTING_TIER"
fi

# Generate the rule block — but only over a settings.json this run wrote, or when
# the user asked for a different tier. Rewriting a settings.json someone else
# tuned is update.sh's migration, which first checks whether it is still the
# kit's own.
if [ "$APPLY_FIREWALL" = false ]; then
  :
elif [ ! -f "$FIREWALL_SH" ]; then
  warn "Firewall tier recorded as $TIER, but $CONFIG_DIR/bin/firewall.sh is missing"
elif [ "$SETTINGS_FRESH" = false ] && [ "$TIER_EXPLICIT" = false ]; then
  ok "Firewall tier recorded as $TIER — run /firewall $TIER to apply it to your settings.json"
elif run_firewall_apply; then
  ok "Firewall tier: $TIER (rules written to $CONFIG_DIR/settings.json)"
else
  warn "Firewall tier recorded as $TIER, but firewall.sh apply failed — run /firewall $TIER"
fi
# The tier in safe-ai-skill's own setting, also where no apply ran above (an apply writes
# it too). safe-ai-skill reads no kit file.
# firewall.sh policy exits non-zero, saying why, when it cannot write the file (a link,
# a form it does not edit, no python3): pass that on, since safe-ai-skill then runs without
# the kit's tier.
if [ -f "$FIREWALL_SH" ] && [ -f "$SECURITY_JSON" ]; then
  if ! POLICY_OUT="$(cd "$TARGET_DIR" && bash "$FIREWALL_SH" policy 2>&1)"; then
    POLICY_WHY="$(printf '%s\n' "$POLICY_OUT" | sed -n 's/^policy: WARNING: //p' | head -1)"
    warn "safe-ai-skill does not have the kit's tier ($TIER): ${POLICY_WHY:-firewall.sh could not write it into $POLICY (python3 missing?). Run /firewall $TIER}"
  elif [ "$(tier_rank "$POLICY_TIER")" -gt "$(tier_rank "$TIER")" ]; then
    warn "$POLICY keeps tier $POLICY_TIER, above the kit's $TIER: install never lowers safe-ai-skill's tier. To lower it too: /firewall $TIER"
  fi
fi
fi  # AGENTS_ONLY

# MCP config: lives at project root as .mcp.json (Claude Code only reads this path)
if [ -f "$TEMP_DIR/repo/.mcp.json" ] && [ ! -f "$TARGET_DIR/.mcp.json" ]; then
  cp "$TEMP_DIR/repo/.mcp.json" "$TARGET_DIR/.mcp.json"
fi

# The safe-ai-skill plugin itself. settings.json enables it, but Claude Code installs a
# plugin from an external source only when each user runs the install, so a full install
# runs it here. Skipped where its engine has no build: its gates would not run there. The
# platforms below mirror its launcher's: macOS and Linux (static builds, any libc) on x64
# and arm64, and Git Bash, MSYS2 or Cygwin on 64-bit Windows.
SAS_ID="safe-ai-skill@stbr"
SAS_CMD="claude plugin install $SAS_ID --scope project"
SAS_STATE=""
# Whether Claude Code already records it as installed for this project. That list is an
# internal file (format 2 in Claude Code 2.1), read best-effort: any surprise reads as
# "not installed", and the CLI install below settles it. `sas_installed <dir> scope`
# also prints that install's scope, the project's own first.
sas_installed() {
  python3 - "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" "$1" "$SAS_ID" "${2:-}" 2>/dev/null <<'PY'
import json, os, sys
try:
    target = os.path.realpath(sys.argv[2])
    mine = [e for e in json.load(open(sys.argv[1])).get("plugins", {}).get(sys.argv[3], [])
            if e.get("scope") == "user" or os.path.realpath(e.get("projectPath") or "/nonexistent") == target]
    if mine:
        if sys.argv[4] == "scope":
            print(sorted(mine, key=lambda e: e.get("scope") == "user")[0].get("scope") or "project")
        sys.exit(0)
except Exception:
    pass
sys.exit(1)
PY
}
if [ "$AGENTS_ONLY" = false ]; then
  SAS_OS="$(uname -s 2>/dev/null || echo unknown)"
  SAS_PLATFORM="$SAS_OS/$(uname -m 2>/dev/null || echo unknown)"
  case "$SAS_OS" in
    Darwin|Linux|MINGW*|MSYS*|CYGWIN*)
      case "${SAS_PLATFORM#*/}" in x86_64|amd64|aarch64|arm64) SAS_PLATFORM=ok ;; esac ;;
  esac
  if [ "$SAS_MODE" = 0 ]; then
    SAS_STATE=skipped
  elif [ "$SAS_PLATFORM" != ok ]; then
    SAS_STATE=unsupported
    warn "safe-ai-skill has no engine build for $SAS_PLATFORM, so its gates would not run there: it was not installed"
  elif sas_installed "$TARGET_DIR"; then
    SAS_STATE=installed
    # Move it to the commit this kit's stbr marketplace pins. Best effort, like the install
    # below: a local source or upstream is a test or an offline run.
    if command -v claude >/dev/null 2>&1 \
      && { [ "$SAS_MODE" = 1 ] || { [ -z "$LOCAL_SRC" ] && case "$REPO_URL" in file://*|/*|./*|../*) false ;; *) true ;; esac; }; }; then
      SAS_SCOPE="$(sas_installed "$TARGET_DIR" scope)"
      if (cd "$TARGET_DIR" && claude plugin marketplace update stbr && claude plugin update "$SAS_ID" --scope "${SAS_SCOPE:-project}") \
          < /dev/null > "$TEMP_DIR/sas.log" 2>&1; then
        ok "safe-ai-skill is at the version this kit pins"
      else
        warn "Could not update safe-ai-skill to the version this kit pins. In your shell, in this directory: claude plugin marketplace update stbr && claude plugin update $SAS_ID --scope ${SAS_SCOPE:-project}"
      fi
    fi
  elif { [ -n "$LOCAL_SRC" ] || case "$REPO_URL" in file://*|/*|./*|../*) true ;; *) false ;; esac; } \
    && [ "$SAS_MODE" != 1 ]; then
    # A local source or a local upstream is a test or an offline run.
    SAS_STATE=manual
  elif ! command -v claude >/dev/null 2>&1; then
    SAS_STATE=manual
    warn "The claude CLI is not on PATH, so safe-ai-skill was not installed"
  else
    step "Installing the safe-ai-skill plugin ($SAS_ID)..."
    # Claude Code leaves auto-update off for a third-party marketplace, so this machine's
    # copy of the kit's may be stale. One that lists an older pin installs that version
    # without an error, so refresh it before the first install, not only after a failure.
    # Where none is registered the refresh fails, and so does the install. A failure means
    # the copy is missing, or predates the kit listing safe-ai-skill and still could not be
    # refreshed: `marketplace add` leaves a registered one as it is. So refresh stbr again,
    # add it where none is registered, and retry. stdin is /dev/null: under `curl | bash`
    # the script itself is stdin.
    (cd "$TARGET_DIR" && claude plugin marketplace update stbr) < /dev/null > "$TEMP_DIR/sas.log" 2>&1 || true
    if (cd "$TARGET_DIR" && claude plugin install "$SAS_ID" --scope project) < /dev/null >> "$TEMP_DIR/sas.log" 2>&1 \
      || { (cd "$TARGET_DIR" && { claude plugin marketplace update stbr || claude plugin marketplace add "$REPO_URL"; }) \
             < /dev/null >> "$TEMP_DIR/sas.log" 2>&1 \
           && (cd "$TARGET_DIR" && claude plugin install "$SAS_ID" --scope project) < /dev/null >> "$TEMP_DIR/sas.log" 2>&1; }; then
      SAS_STATE=installed
      ok "Installed safe-ai-skill: its gates load with your next Claude Code session"
    else
      SAS_STATE=manual
      # The CLI's last word, without its progress text: its output ends with a blank line.
      warn "Could not install safe-ai-skill: $(tr '\r' '\n' < "$TEMP_DIR/sas.log" | grep -v '^[[:space:]]*$' | tail -1 \
        | sed -E -e 's/^.*✘ //' -e 's#://[^/@ ]*@#://#g')"
    fi
  fi
fi

# Copy CLAUDE-solana.md as the instruction file (CLAUDE.md, or AGENTS.md with --agents).
# Back up only real edits: re-running the installer must not overwrite an earlier
# backup of the user's own file with the kit's copy.
step "Copying $INSTR_FILE..."
if [ -f "$TARGET_DIR/$INSTR_FILE" ] && ! cmp -s "$TEMP_DIR/repo/CLAUDE-solana.md" "$TARGET_DIR/$INSTR_FILE"; then
  warn "Warning: $INSTR_FILE already exists, backing up to $INSTR_FILE.bak"
  cp "$TARGET_DIR/$INSTR_FILE" "$TARGET_DIR/$INSTR_FILE.bak"
fi
cp "$TEMP_DIR/repo/CLAUDE-solana.md" "$TARGET_DIR/$INSTR_FILE"

# Older --agents installs registered the ext/ skills under .claude/ paths; drop
# those stale entries unless a regular .claude/ install still uses them.
if [ "$AGENTS_ONLY" = true ] && [ -f "$TARGET_DIR/.gitmodules" ] && [ ! -d "$TARGET_DIR/.claude/skills/ext" ]; then
  git config -f "$TARGET_DIR/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null \
    | awk '$2 ~ /^\.claude\/skills\/ext\// { sub(/\.path$/, "", $1); print $1 }' \
    | while IFS= read -r section; do git config -f "$TARGET_DIR/.gitmodules" --remove-section "$section"; done || true
fi

# Merge .gitmodules (don't overwrite — user may have their own submodules)
if [ -f "$TEMP_DIR/repo/.gitmodules" ]; then
  if [ ! -f "$TARGET_DIR/.gitmodules" ]; then
    cp "$TEMP_DIR/repo/.gitmodules" "$TARGET_DIR/.gitmodules"
  else
    # Append submodule entries that don't already exist in target. One pass with a
    # flag: a nested read loop would swallow the next [submodule] header.
    COPYING=false
    while IFS= read -r line; do
      if [[ "$line" =~ ^\[submodule\ \"(.+)\"\] ]]; then
        COPYING=false
        if ! grep -qF "[submodule \"${BASH_REMATCH[1]}\"]" "$TARGET_DIR/.gitmodules"; then
          COPYING=true
          printf '\n%s\n' "$line" >> "$TARGET_DIR/.gitmodules"
        fi
      elif [ "$COPYING" = true ] && [ -n "$line" ]; then
        printf '%s\n' "$line" >> "$TARGET_DIR/.gitmodules"
      fi
    done < "$TEMP_DIR/repo/.gitmodules"
  fi
fi

# Initialize submodules in target
step "Initializing submodules..."
(cd "$TARGET_DIR" && git submodule update --init --recursive --jobs "$JOBS" 2>/dev/null) || warn "Note: Submodule init skipped (not a git repo or submodules already set up)"

# ── .gitignore: keep the kit out of the user's repo by default ──────────────
# Three sections so /commit-claude-config can surgically un-ignore the config.
GITIGNORE="$TARGET_DIR/.gitignore"
[ -f "$GITIGNORE" ] || : > "$GITIGNORE"

# A last line without a newline would swallow the next append: `.env.local` followed
# by `.memsearch/` becomes `.env.local.memsearch/`, and .env.local stops being ignored.
end_with_newline() { [ ! -s "$1" ] || [ -z "$(tail -c1 "$1")" ] || printf '\n' >> "$1"; }
# The kit schema's key blocks (comment lines plus KEY=) whose key the project's own
# .env.schema does not declare, each after a blank line. The kit's header, its root
# decorators and `# ---`, is never copied. A project key counts in every spelling
# varlock accepts (`export KEY=`, indented, `KEY = v`); missing one would append a
# second declaration, and varlock lets the later one win.
missing_schema_blocks() {  # <kit-schema> <project-schema>
  awk '
    function flush() { if (key != "" && !(key in have)) printf "\n%s", blk; blk = ""; key = "" }
    FILENAME == ARGV[1] { l = $0; sub(/\r$/, "", l); sub(/^[ \t]*(export[ \t]+)?/, "", l)
      if (l ~ /^[A-Za-z_][A-Za-z0-9_]*[ \t]*=/) { sub(/[ \t]*=.*/, "", l); have[l] = 1 }; next }
    !body { if ($0 ~ /^# ---/) body = 1; next }
    /^[[:space:]]*$/ { flush(); next }
    { blk = blk $0 "\n"; if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { key = $0; sub(/=.*/, "", key) } }
    END { flush() }
  ' "$2" "$1"
}
append_ignore() {  # append a pattern once (exact-line match; Git for Windows' CRs ignored)
  # Two patterns rather than `tr | grep -q`: under pipefail, grep stopping at an early
  # match kills tr with SIGPIPE, and a large file then reads as "not found".
  grep -qxF -e "$1" -e "$1"$'\r' "$GITIGNORE" && return 0
  end_with_newline "$GITIGNORE"
  printf '%s\n' "$1" >> "$GITIGNORE"
}

# 1) External skill submodules — always ignored (re-fetched via submodule update)
if ! grep -qF "$CONFIG_DIR/skills/ext/" "$GITIGNORE"; then
  printf '\n# External Claude skill submodules (re-fetched via: git submodule update --init)\n' >> "$GITIGNORE"
  append_ignore "$CONFIG_DIR/skills/ext/"
  ok "Added $CONFIG_DIR/skills/ext/ to .gitignore"
fi

# 2) Kit config — gitignored by default; /commit-claude-config versions it.
# Not the instruction file (CLAUDE.md, or AGENTS.md with --agents): Grok Build reads
# both and skips one that .gitignore lists, so an install that ignored it gave Grok no
# house rules.
if ! grep -qF ">>> solana-ai-kit config" "$GITIGNORE"; then
  {
    printf '\n# >>> solana-ai-kit config — gitignored by default; run /commit-claude-config to version it >>>\n'
    printf '.gitmodules\n'
    printf '%s/\n' "$CONFIG_DIR"
    printf '.mcp.json\n'
    [ "$AGENTS_ONLY" = true ] || printf '.safe-ai-skill/\n'
    printf '# <<< solana-ai-kit config <<<\n'
  } >> "$GITIGNORE"
  ok "Kit config gitignored by default — run /commit-claude-config to version it"
else
  # A block written by an earlier install can be missing this mode's entries: a second
  # install in the other mode (--agents next to .claude/, or the reverse) left its config
  # dir untracked (.agents/ alone is 60MB of vendored trees), and blocks from before the
  # safe-ai-skill policy lack .safe-ai-skill/. Ignore CRs when matching: Git for Windows
  # checks a tracked .gitignore out with CRLF endings.
  ADDED_IGNORE=""
  IGNORE_ENTRIES="$CONFIG_DIR/"
  [ "$AGENTS_ONLY" = true ] || IGNORE_ENTRIES="$IGNORE_ENTRIES .safe-ai-skill/"
  for entry in $IGNORE_ENTRIES; do
    if sed -n '/>>> solana-ai-kit config/,/<<< solana-ai-kit config/p' "$GITIGNORE" | tr -d '\r' | grep -qxF "$entry"; then
      continue
    fi
    awk -v f="$entry" '/^# <<< solana-ai-kit config <<</ { print f } { print }' "$GITIGNORE" > "$TEMP_DIR/gitignore.tmp" \
      && cat "$TEMP_DIR/gitignore.tmp" > "$GITIGNORE" && rm -f "$TEMP_DIR/gitignore.tmp"
    ADDED_IGNORE="$ADDED_IGNORE $entry"
  done
  if [ -n "$ADDED_IGNORE" ]; then
    ok "Added to the gitignore config block:$ADDED_IGNORE"
  fi
  # Installs made before the instruction file left the block list it there; take it out.
  # Only from a terminated block: past a lost end marker the kit's lines and the user's
  # cannot be told apart, so that tail is printed back untouched. A line the user wrote
  # outside the block stays. Each mode takes out its own file only: a CLAUDE.md an older
  # --agents install listed is a copy the kit stopped updating, and a default install
  # next to it takes the line out itself. awk exits 0 only when it dropped a line.
  # bin/update.sh does the same.
  if awk -v f="$INSTR_FILE" '
    !inblk && /^# >>> solana-ai-kit config/ { inblk = 1; n = 0; print; next }
    inblk && /^# <<< solana-ai-kit config/ {
      for (i = 1; i <= n; i++) { l = buf[i]; sub(/\r$/, "", l); if (l == f) gone++; else print buf[i] }
      inblk = 0; print; next }
    inblk { buf[++n] = $0; next }
    { print }
    END { if (inblk) { for (i = 1; i <= n; i++) print buf[i] }; exit !gone }
  ' "$GITIGNORE" > "$TEMP_DIR/gitignore.tmp"; then
    cat "$TEMP_DIR/gitignore.tmp" > "$GITIGNORE"
    ok "Removed $INSTR_FILE from the gitignore config block (Grok Build skips an ignored instruction file)"
  fi
  rm -f "$TEMP_DIR/gitignore.tmp"
fi

# 3) Local-only — never committed (.env holds API keys once filled; .env.example and
#    .env.schema stay tracked, so nothing here may match them: no .env.* line)
if ! grep -qF "# solana-ai-kit local-only" "$GITIGNORE"; then
  printf '\n# solana-ai-kit local-only (never committed)\n' >> "$GITIGNORE"
fi
append_ignore "CLAUDE.local.md"
append_ignore "$CONFIG_DIR/context/"
# The pages bin/report-page.sh writes for /report and /decide, which can hold private
# decisions. The folder also ignores itself, for projects that predate this line.
append_ignore "$CONFIG_DIR/reports/"
append_ignore ".env"
append_ignore ".env.local"
# memsearch's local store: a Milvus Lite DB plus a ~558 MB ONNX model, rebuilt from the
# markdown it indexes. Agent worktrees: transient checkouts that `git add -A` would
# otherwise stage as embedded gitlinks, which then breaks every `git submodule` call.
append_ignore ".memsearch/"
append_ignore "$CONFIG_DIR/worktrees/"
# The pack checksums /update keeps, to name the packs it changed: this machine's state.
[ "$AGENTS_ONLY" = true ] || append_ignore "$CONFIG_DIR/.ext-pack-sums"

# Merge .env.example (append-only — preserves user edits on reinstall)
# shellcheck source=.claude/bin/_env_merge.sh
source "$TEMP_DIR/repo/.claude/bin/_env_merge.sh"
if [ -f "$TEMP_DIR/repo/.env.example" ]; then
  merge_env_file "$TEMP_DIR/repo/.env.example" "$TARGET_DIR/.env.example"
  if [ ! -f "$TARGET_DIR/.env" ]; then
    cp "$TARGET_DIR/.env.example" "$TARGET_DIR/.env"
    ok "Created .env from .env.example"
  else
    # Append new keys (with empty values) to existing .env
    merge_env_file "$TEMP_DIR/repo/.env.example" "$TARGET_DIR/.env"
  fi
fi

# varlock schema: key names, types and which are secret, no values. Both modes, since
# varlock is harness-agnostic. Copied when nothing is there. A project's own schema gets
# the kit's missing key blocks appended: .env above just received every kit key, and
# varlock treats a key its schema does not declare as required, so leaving one out is
# what breaks `varlock load`. Each block carries its own @sensitive and @optional, so it
# keeps its meaning under the project's root defaults. A symlinked schema is not touched.
SCHEMA_SRC="$TEMP_DIR/repo/.env.schema"
if [ -f "$SCHEMA_SRC" ] && [ ! -L "$TARGET_DIR/.env.schema" ]; then
  if [ ! -e "$TARGET_DIR/.env.schema" ]; then
    cp "$SCHEMA_SRC" "$TARGET_DIR/.env.schema"
    ok "Created .env.schema (varlock: key names and which are secret, no values; commit it)"
  elif [ -f "$TARGET_DIR/.env.schema" ] && [ ! -r "$TARGET_DIR/.env.schema" ]; then
    warn "Your .env.schema is not readable, so it was not checked for the kit's keys"
  elif [ -f "$TARGET_DIR/.env.schema" ]; then
    SCHEMA_ADD="$(missing_schema_blocks "$SCHEMA_SRC" "$TARGET_DIR/.env.schema")"
    if [ -n "$SCHEMA_ADD" ]; then
      SCHEMA_KEYS="$(printf '%s\n' "$SCHEMA_ADD" | grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' | tr -d '=' | tr '\n' ' ')"
      if [ -w "$TARGET_DIR/.env.schema" ]; then
        end_with_newline "$TARGET_DIR/.env.schema"
        printf '%s\n' "$SCHEMA_ADD" >> "$TARGET_DIR/.env.schema"
        ok "Added the kit's keys to your .env.schema: ${SCHEMA_KEYS% }"
      else
        warn "Your .env.schema is not writable, so the kit's keys were not added: ${SCHEMA_KEYS% }"
      fi
    fi
  fi
fi

echo ""
BOX_LINES=(
  "Installation complete!"
  ""
  "Next steps:"
  "  1. cd $TARGET_DIR"
  "  2. Edit .env to add your API keys (Helius, RPC, etc.)"
  "     The core colosseum skill signs in separately, once per"
  "     machine (Node 20+), and has nothing to query until then:"
  "       npx @colosseum-org/copilot-connect login"
  "     /doctor reports whether that connection is in place."
)
if [ "$AGENTS_ONLY" = true ]; then
  BOX_LINES+=(
    "  3. Start Codex, opencode or another AGENTS.md-aware agent here;"
    "     it reads AGENTS.md and the skills in $CONFIG_DIR/skills/"
  )
else
  BOX_LINES+=(
    "  3. Run 'claude' to start Claude Code with Solana config"
    "  4. Add the standard plugins: memory and code intelligence"
    "       /plugin marketplace add zilliztech/memsearch"
    "       /plugin install memsearch"
    "       /plugin install rust-analyzer-lsp@claude-plugins-official"
    "     Also typescript-lsp and csharp-lsp for those languages."
    "     Install the language server first; memsearch needs a restart."
    "  5. Try /build-program or /audit-solana commands"
    ""
    "This is the full install. If you also enable the solana-ai-kit"
    "plugin, prefer one path — both double-load commands/hooks/MCP"
    "(run /doctor to check)."
  )
fi
BOX_LINES+=("")
if [ "$AGENTS_ONLY" = true ]; then
  BOX_LINES+=("No firewall and no settings.json are installed here: no")
  BOX_LINES+=("harness reads permission rules or hooks under $CONFIG_DIR/, so")
  BOX_LINES+=("nothing the kit ships is enforced. Use a full install for tiers.")
else
  BOX_LINES+=("Firewall tier: $TIER. Switch any time with /firewall <tier>")
  BOX_LINES+=("(off, relaxed, medium, high).")
  case "$SAS_STATE" in
    installed) BOX_LINES+=("Security plugin: safe-ai-skill is installed.") ;;
    # The marketplace line first: a stale stbr copy installs the version it lists, and a
    # machine without one can't resolve the plugin. The trailing || joins the next line.
    manual) BOX_LINES+=("Security plugin: safe-ai-skill is enabled but not installed, so this" \
                        "project has no sandbox and no guard until it is. Install it once," \
                        "in this directory:" "  claude plugin marketplace update stbr ||" \
                        "    claude plugin marketplace add $REPO_URL" "  $SAS_CMD") ;;
    skipped) BOX_LINES+=("Security plugin: safe-ai-skill skipped, so this project has no" \
                         "sandbox and no guard until it is installed. In this directory:" \
                         "  claude plugin marketplace update stbr ||" \
                         "    claude plugin marketplace add $REPO_URL" "  $SAS_CMD") ;;
    unsupported) BOX_LINES+=("Security plugin: safe-ai-skill has no build for this platform.") ;;
  esac
fi
IGNORED_LIST="$CONFIG_DIR/, .mcp.json and .gitmodules are"
[ "$AGENTS_ONLY" = true ] || IGNORED_LIST="$CONFIG_DIR/, .mcp.json, .gitmodules and .safe-ai-skill/ are"
BOX_LINES+=(
  ""
  "$IGNORED_LIST gitignored by default to"
  "keep your repo clean. $INSTR_FILE is not: Grok Build skips an"
  "instruction file that .gitignore lists. To version the kit config,"
  "run /commit-claude-config (or edit .gitignore)."
)
if [ "$AGENTS_ONLY" = true ]; then
  BOX_LINES+=("")
  BOX_LINES+=("Note: Installed into $CONFIG_DIR/ (--agents mode). $CONFIG_DIR/agents/,")
  BOX_LINES+=("$CONFIG_DIR/commands/ and .mcp.json keep Claude Code's format; other tools")
  BOX_LINES+=("can use them as prompts or context.")
fi
BOX_W=0
for line in "${BOX_LINES[@]}"; do
  if [ "${#line}" -gt "$BOX_W" ]; then BOX_W="${#line}"; fi
done
BOX_BORDER=""
i=0
while [ "$i" -lt $((BOX_W + 2)) ]; do BOX_BORDER="${BOX_BORDER}─"; i=$((i + 1)); done
printf '%s╭%s╮%s\n' "$C1" "$BOX_BORDER" "$CRST"
for line in "${BOX_LINES[@]}"; do
  printf '%s│%s %-*s %s│%s\n' "$CDIM" "$CRST" "$BOX_W" "$line" "$CDIM" "$CRST"
done
printf '%s╰%s╯%s\n' "$C7" "$BOX_BORDER" "$CRST"
