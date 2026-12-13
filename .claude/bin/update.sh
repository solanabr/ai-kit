#!/usr/bin/env bash
set -euo pipefail

# Solana AI Kit — In-Place Update
# Fetches latest from upstream and applies updates.
# Safe: backs up CLAUDE.md, preserves .env, shows diff.
#
# Usage:
#   bash .claude/bin/update.sh              # from project root
#   bash .agents/bin/update.sh              # from project root (agents mode)
#   bash .claude/bin/update.sh --dry-run    # preview changes only
#
# Env: SOLANA_AI_KIT_UPSTREAM / SOLANA_AI_KIT_BRANCH override the source
# (legacy SOLANA_CLAUDE_UPSTREAM / SOLANA_CLAUDE_BRANCH still honored)

REPO_URL="${SOLANA_AI_KIT_UPSTREAM:-${SOLANA_CLAUDE_UPSTREAM:-https://github.com/solanabr/solana-ai-kit.git}}"
BRANCH="${SOLANA_AI_KIT_BRANCH:-${SOLANA_CLAUDE_BRANCH:-main}}"
DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

# Auto-detect config dir from script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_NAME="$(basename "$CONFIG_DIR")"
TARGET_DIR="$(cd "$CONFIG_DIR/.." && pwd)"

# Verify we're in a project with the config dir
if [ ! -d "$TARGET_DIR/$CONFIG_NAME" ]; then
  echo "Error: $CONFIG_NAME/ not found in $TARGET_DIR. Run from your project root."
  exit 1
fi

# Read current version
CURRENT_VERSION="unknown"
[ -f "$TARGET_DIR/$CONFIG_NAME/VERSION" ] && CURRENT_VERSION="$(awk '{print $NF}' "$TARGET_DIR/$CONFIG_NAME/VERSION")"

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT

# Fetch upstream (SOLANA_AI_KIT_LOCAL_SRC for local testing; legacy SOLANA_CLAUDE_LOCAL_SRC honored)
LOCAL_SRC="${SOLANA_AI_KIT_LOCAL_SRC:-${SOLANA_CLAUDE_LOCAL_SRC:-}}"
if [ -n "$LOCAL_SRC" ] && [ -d "$LOCAL_SRC/.claude" ]; then
  echo "Using local source: $LOCAL_SRC"
  mkdir -p "$TEMP_DIR/repo"
  cp -r "$LOCAL_SRC/.claude" "$TEMP_DIR/repo/.claude"
  [ -f "$LOCAL_SRC/CLAUDE-solana.md" ] && cp "$LOCAL_SRC/CLAUDE-solana.md" "$TEMP_DIR/repo/CLAUDE-solana.md"
  [ -f "$LOCAL_SRC/.mcp.json" ] && cp "$LOCAL_SRC/.mcp.json" "$TEMP_DIR/repo/.mcp.json"
  [ -f "$LOCAL_SRC/.env.example" ] && cp "$LOCAL_SRC/.env.example" "$TEMP_DIR/repo/.env.example"
  [ -f "$LOCAL_SRC/.gitmodules" ] && cp "$LOCAL_SRC/.gitmodules" "$TEMP_DIR/repo/.gitmodules"
else
  echo "Fetching latest from upstream..."
  git clone --recurse-submodules --depth 1 --branch "$BRANCH" "$REPO_URL" "$TEMP_DIR/repo" 2>&1 | tail -1 || true
fi

# Read new version
NEW_VERSION="unknown"
[ -f "$TEMP_DIR/repo/.claude/VERSION" ] && NEW_VERSION="$(awk '{print $NF}' "$TEMP_DIR/repo/.claude/VERSION")"

if [ "$CURRENT_VERSION" = "unknown" ]; then
  echo "Installing version tracking (first update)"
else
  echo "Updating v$CURRENT_VERSION → v$NEW_VERSION"
fi
echo ""
echo "Config directory: $CONFIG_NAME/"

# Track changes
CHANGES=""

# Preserved files — never overwrite these
# .env, settings.json, settings.local.json, .mcp.json, MEMORY.md, memory/, CLAUDE.local.md

# Directories to update (full update for both modes)
UPDATE_DIRS="agents skills rules commands bin"
echo "Updating: $UPDATE_DIRS"

for dir in $UPDATE_DIRS; do
  SRC="$TEMP_DIR/repo/.claude/$dir"
  DST="$TARGET_DIR/$CONFIG_NAME/$dir"
  if [ -d "$SRC" ]; then
    if [ "$DRY_RUN" = true ]; then
      if ! diff -rq "$SRC" "$DST" >/dev/null 2>&1; then
        CHANGES="$CHANGES  [would update] $CONFIG_NAME/$dir/\n"
      fi
    else
      if ! diff -rq "$SRC" "$DST" >/dev/null 2>&1; then
        CHANGES="$CHANGES  [updated] $CONFIG_NAME/$dir/\n"
      fi
      cp -r "$SRC" "$TARGET_DIR/$CONFIG_NAME/"
    fi
  fi
done

# NOTE: the loop above just overwrote bin/, i.e. this file. Bash reads a running
# script by byte offset, so an older update.sh carries on with the new code from
# here. Keep every byte above this comment unchanged; add new logic below it.

# A URL safe to print: git keeps credentials out of its own errors, so ours do too.
# Greedy up to the last @ before the first /, so a raw @ in a password goes with it.
redact_url() { printf '%s' "$1" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)[^/]*@#\1#'; }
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
# The frozen region also falls back to the network, silently, when a local source has
# no .claude/. Name the path either way: as the reason a fetch failed, or as a warning
# when the clone worked, since the copy loop above has already applied it by now.
LOCAL_SRC_NOTE=""
if [ -n "$LOCAL_SRC" ] && [ ! -d "$LOCAL_SRC/.claude" ]; then
  LOCAL_SRC_VAR=SOLANA_AI_KIT_LOCAL_SRC
  [ -n "${SOLANA_AI_KIT_LOCAL_SRC:-}" ] || LOCAL_SRC_VAR=SOLANA_CLAUDE_LOCAL_SRC
  LOCAL_SRC_NOTE="$LOCAL_SRC_VAR=$LOCAL_SRC has no .claude/, so the upstream was used instead"
fi
# A failed fetch is invisible above: the frozen clone keeps only git's last line and
# swallows its exit status, so the loop found nothing to copy. Stop before any step
# below writes to the project or reports success. The local-source branch copies a
# .claude/ only when one exists, so a SOLANA_AI_KIT_LOCAL_SRC run always passes this.
# It protects only installs already on this code: a failed fetch overwrote nothing, so
# an older update.sh runs on in its own code.
if [ ! -d "$TEMP_DIR/repo/.claude" ]; then
  if [ -n "$LOCAL_SRC_NOTE" ]; then echo "Error: $LOCAL_SRC_NOTE." >&2; fi
  echo "Error: could not fetch $(redact_url "$REPO_URL") ($BRANCH); nothing was updated." >&2
  exit 1
fi
if [ -n "$LOCAL_SRC_NOTE" ]; then echo "Warning: $LOCAL_SRC_NOTE: $(redact_url "$REPO_URL")." >&2; fi
# /update tracks release tags, as install.sh does (#125), but the frozen region above
# defaults to main, so the tag arrives from the caller: /update passes
# SOLANA_AI_KIT_BRANCH="$(bash bin/kit-ref.sh)". Say so when this run fetched anything
# else. A run with no ref at all is the common case: `bash update.sh` by hand, or an
# install whose /update predates kit-ref.sh, which fetches main once and so receives the
# caller that fetches the tag next time. It is reported, not redone, because the copy
# loop has already applied main by here and a second clone would double the fetch.
# A requested main is not noted: kit-ref.sh prints it on purpose while no release above
# its floor exists, so /update would print the note on every run until one does, and
# this script cannot tell that main from one a user typed, which is just as deliberate.
# Any other ref that is not a release tag (a branch, a sha) still gets the note.
if [ -z "$LOCAL_SRC" ] || [ -n "$LOCAL_SRC_NOTE" ]; then
  if ! grep -qxE 'v[0-9]+\.[0-9]+\.[0-9]+' <<<"$BRANCH"; then
    if [ -z "${SOLANA_AI_KIT_BRANCH:-${SOLANA_CLAUDE_BRANCH:-}}" ]; then
      echo "Note: no ref was requested, so this fetched $BRANCH, not a release. /update fetches the latest release tag; from a shell:" >&2
      echo "  SOLANA_AI_KIT_BRANCH=\"\$(bash $CONFIG_NAME/bin/kit-ref.sh)\" bash $CONFIG_NAME/bin/update.sh" >&2
    elif [ "$BRANCH" != main ]; then
      echo "Note: fetched $BRANCH, which is not a release tag; $CONFIG_NAME/VERSION may not describe what was installed." >&2
    fi
  fi
fi
# A fetched VERSION below the installed one is a downgrade: an install that followed
# main, or a ref chosen by hand, moving back to an older release. The copy loop above
# has already applied it, so this warns rather than refuses, and says what it leaves
# behind: files only the newer version shipped stay on disk, and settings.json keeps
# what it wrote there, since the RULE_SET_VERSION re-apply below runs only when the
# record is behind and the hook migration only appends. Only X.Y.Z on both sides is
# compared; anything else (a first update, a VERSION nobody wrote) says nothing.
version_lt() {  # version_lt <a> <b>: a sorts below b, field by field as numbers
  awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, ".")
    for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 < y[i] + 0)
    exit 1 }'
}
if grep -qvxE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$CURRENT_VERSION
$NEW_VERSION"; then
  :
elif version_lt "$NEW_VERSION" "$CURRENT_VERSION"; then
  if [ "$DRY_RUN" = true ]; then
    echo "Warning: this would downgrade to v$NEW_VERSION from the installed v$CURRENT_VERSION ($BRANCH). Files only v$CURRENT_VERSION shipped would stay on disk, and the permission rules and hook entries it wrote into settings.json would be kept." >&2
  else
    echo "Warning: this fetched v$NEW_VERSION, older than the installed v$CURRENT_VERSION ($BRANCH). Files only v$CURRENT_VERSION shipped stay on disk, and the permission rules and hook entries it wrote into settings.json are kept." >&2
  fi
  echo "  To stay on the newer version: SOLANA_AI_KIT_BRANCH=main bash $CONFIG_NAME/bin/update.sh" >&2
fi

# hooks/ arrived after that frozen UPDATE_DIRS list, which cannot grow. Same
# semantics as the loop: overwrite with upstream, but into a pre-created
# directory so a symlinked hooks/ is followed and merged into, not replaced.
HOOKS_SRC="$TEMP_DIR/repo/.claude/hooks"
HOOKS_DST="$TARGET_DIR/$CONFIG_NAME/hooks"
if [ -d "$HOOKS_SRC" ]; then
  if ! diff -rq "$HOOKS_SRC" "$HOOKS_DST" >/dev/null 2>&1; then
    if [ "$DRY_RUN" = true ]; then
      CHANGES="$CHANGES  [would update] $CONFIG_NAME/hooks/\n"
    else
      CHANGES="$CHANGES  [updated] $CONFIG_NAME/hooks/\n"
    fi
  fi
  if [ "$DRY_RUN" = false ]; then
    mkdir -p "$HOOKS_DST"
    cp -r "$HOOKS_SRC/." "$HOOKS_DST/"
  fi
fi

# safe-ai-skill's state for this project, from Claude Code's install list, an internal
# file read best-effort: "installed" then the install's scope, its shim (empty when its
# path is unknown) and its version (empty when the record has none), "missing" when it
# is enabled but not installed, "disabled" when it is not enabled, and nothing when the
# list cannot be read (High's read fence).
sas_state() {
  python3 - "$TARGET_DIR" "$CONFIG_NAME" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" 2>/dev/null <<'PY' || true
import json, os, sys
target, config, cfg = sys.argv[1:4]
sas = "safe-ai-skill@stbr"
def plugins(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f).get("enabledPlugins") or {}
    except (OSError, ValueError, AttributeError):
        return {}
on = plugins(os.path.join(target, config, "settings.local.json")).get(sas)
if on is None:
    on = plugins(os.path.join(target, config, "settings.json")).get(sas)
if on is not True:
    print("disabled")
    sys.exit(0)
try:
    with open(os.path.join(cfg, "plugins", "installed_plugins.json"), encoding="utf-8") as f:
        recs = (json.load(f).get("plugins") or {}).get(sas, [])
except FileNotFoundError:
    recs = []
except (OSError, ValueError, AttributeError):
    sys.exit(0)
here = os.path.realpath(target)
mine = [r for r in recs if r.get("scope") == "user" or os.path.realpath(r.get("projectPath") or "/nonexistent") == here]
if not mine:
    print("missing")
    sys.exit(0)
rec = sorted(mine, key=lambda r: r.get("scope") == "user")[0]
shim = os.path.join(rec.get("installPath") or "/nonexistent", "bin", "safe-ai-skill")
print("installed\n%s\n%s\n%s" % (rec.get("scope") or "project", shim if os.path.isfile(shim) else "",
                                  str(rec.get("version") or "").strip()))
PY
}

# Every other safe-ai-skill install Claude Code records on this machine at an older version
# than this kit pins (the registry's core-plugin entry), one shell line per install that
# moves it, or that removes the record of a project directory that is gone. Versions, not
# commits, are compared: the marketplace follows the kit's main branch, so an install
# there may be newer than a release's pin. The install this project uses is left out:
# the block below updates that one. Each line is printf-safe, since CHANGES is printed as
# printf's format. An unreadable list, or a version that does not parse, prints nothing.
sas_others() {
  python3 - "$TARGET_DIR" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$TEMP_DIR/repo/.claude/skills/skill-registry.json" 2>/dev/null <<'PY' || true
import json, os, re, shlex, sys
target, cfg, registry = sys.argv[1:4]
sas = "safe-ai-skill@stbr"
def semver(v):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", str(v or "").strip())
    return tuple(int(x) for x in m.groups()) if m else None
try:
    with open(registry, encoding="utf-8") as f:
        pin = semver([e for e in json.load(f).get("entries", []) if e.get("id") == "safe-ai-skill"][0]["version"])
    with open(os.path.join(cfg, "plugins", "installed_plugins.json"), encoding="utf-8") as f:
        recs = (json.load(f).get("plugins") or {}).get(sas, [])
except (OSError, ValueError, AttributeError, IndexError, KeyError, TypeError):
    sys.exit(0)
if pin is None or not isinstance(recs, list):
    sys.exit(0)
here = os.path.realpath(target)
mine = [r for r in recs if r.get("scope") == "user" or os.path.realpath(r.get("projectPath") or "/nonexistent") == here]
used = sorted(mine, key=lambda r: r.get("scope") == "user")[0] if mine else None
for r in recs:
    have = semver(r.get("version"))
    if r is used or have is None or have >= pin:
        continue
    scope = r.get("scope") or "project"
    where = r.get("projectPath") or ""
    note = "  # %s" % r.get("version")
    if scope == "user" or not where:
        line = "claude plugin marketplace update stbr && claude plugin update %s --scope %s" % (sas, scope)
    elif os.path.isdir(where):
        line = "cd %s && claude plugin marketplace update stbr && claude plugin update %s --scope %s" % (shlex.quote(where), sas, scope)
    else:
        q = shlex.quote(where)
        line = "mkdir -p %s && cd %s && claude plugin uninstall %s --scope %s" % (q, q, sas, scope)
        note += ", project directory gone"
    print((line + note).replace("\\", "\\\\").replace("%", "%%"))
PY
}

# The kit's guard hooks are retired: safe-ai-skill's gates cover what they did, configured
# by .safe-ai-skill/policy.yaml. secrets-guard and fetch-exec-guard went first; onchain-guard
# and egress-guard (with the awk they read, kit-code-size.awk among it) followed in hook
# set 6. The copy above never deletes, so remove each file here while it is byte-identical
# (CRs aside) to a version the kit shipped, as rules/ is below. A copy the user edited
# stays, and the report says so. So does any settings.json entry that runs one: the hook
# migration only appends, and an entry whose script is gone exits 0. Where these hooks are
# live, they go only once safe-ai-skill is enabled and installed for the project: until
# then they are the only guards there, so they stay, still running, and the report says
# why. onchain-guard and egress-guard also wait for safe-ai-skill's Solana rules, which
# only solana: on turns on: they are retired after the policy below is written, and kept
# where Solana is still off then. In an --agents install nothing runs them, unless
# .agents/ is .claude/ under another name. Git blob ids of every version of these files on
# the kit's main branch, as a full install has it and as an --agents install rewrote it to
# .agents/ paths:
RETIRED_HOOK_BLOBS="0721b48b636e61e6535b4380bc6cf34a01a944ae  egress-guard.awk
191e448f9cef5a7a2bc86cee47818163027b01a3  egress-guard.awk
274dae75c8505d37e6aad6ba55407dc51b572870  egress-guard.awk
2aab1f9285385d54820dd3d2fe0f692aeb0cdcb6  egress-guard.awk
3e913c5a2d412a40e711eaa9d7fdd8e75498ded3  egress-guard.awk
45acd10af641e07976b0d8bb6999d1e9c88011ce  egress-guard.awk
5f0ff3404dec1a6932950fea505c18bff34ce476  egress-guard.awk
605f17a1928db040d4ff4ba170e475b0861d8ce9  egress-guard.awk
60eefe731ab27b1e1260a816fdd72cf6203f1b36  egress-guard.awk
68be6692e18b25578bada036b25ac317f8d2a230  egress-guard.awk
6c0f9e1d41129522efff6b7f2f3aab0c3b8aca57  egress-guard.awk
7819216d8aafe4a14e20514ef99720a1a4dfa2b2  egress-guard.awk
7e10106b1be4abb1019841c7c35659273f3fc618  egress-guard.awk
9459ef97889376c0a65e35e69c1003f421f2a7c5  egress-guard.awk
94714b7bc73e347d43f6568f068c179a7b5fed3c  egress-guard.awk
969a5b5508fb5c31cee1c7e2c1c54231d1502551  egress-guard.awk
ae88051efda876642fd34389e28b35e4c9cd802f  egress-guard.awk
b8c4298d85b43b849ac789fcc71086587d3008db  egress-guard.awk
b97f55e80bd9b23efc207f152ee9eb1273e2d933  egress-guard.awk
bfd78dd2ee2bad1c8c8b6fe426fb15e21b98ee14  egress-guard.awk
c6727db7bf1f46bea41d000b18a4b06daa95fc4a  egress-guard.awk
ce0ca8f4986164c1ad798ff2a96815687bb9b66e  egress-guard.awk
d3299d0bdc7ec2c8bdb3c55e58f8f1290b7ae754  egress-guard.awk
e3ce84c8ebfcb3cd771176673a682dedbe68257a  egress-guard.awk
e6fdaa58eced82557b3a58de2f0295d9d2f5bf60  egress-guard.awk
fd1fef22ea61db77172049bd017529bed6168863  egress-guard.awk
fdcd0039630fd0026560ac7c84d795efa3fc1211  egress-guard.awk
10a2efc0171c504bacb84e63910bd28b11b33fb0  egress-guard.sh
169863dc71bc34c7bd27f49a5c31daa4908e3e34  egress-guard.sh
19498f37fcaa29e2c11509df944b7ddd6e36765c  egress-guard.sh
1aac9faa75d2590f15ccdff8c317f41ad4feccec  egress-guard.sh
28d274dadb2f2573b589d083b2fb838823543ada  egress-guard.sh
2ef6def0f96e81cd9786c5940ee38b025498e827  egress-guard.sh
3c6e7896e5531e2d9fb1a622a1c8a87e0c545ed0  egress-guard.sh
55c78e9af9845fc0226952ce9955f21dd8680e82  egress-guard.sh
5a69aff8087c6342bdb5eb8fee1e9f27b1a7197d  egress-guard.sh
5b8b4d33dd253b2bc7cc0d8efc40106a74faf983  egress-guard.sh
605a19f5de6948539c73b76687d513ee058c1372  egress-guard.sh
694112656f3904f293e4e7afbe78d30e1c4ed88b  egress-guard.sh
7317adbe68547823890be3fb32e50aa64308eb7b  egress-guard.sh
732740fae299e7045a115433313ac4e591adad28  egress-guard.sh
74a9bb831bfc99ab729a79e156cc4f7b5db0cb20  egress-guard.sh
7a7c4715a5f75151b0dd661ab6b5fd718cfe4ad7  egress-guard.sh
8127d79f45aab18a7ba37f6799d3029406934f6e  egress-guard.sh
8dd37af8d73795be62970cc86cf6f721dd2d038b  egress-guard.sh
8ee2e2b157740451f541423ecc6ec98aae4e517a  egress-guard.sh
9286e0bc0fd18b108e3c863eb8834ea09a77c6a4  egress-guard.sh
95201772d546212d000930060caa4b1f81fb8f82  egress-guard.sh
966139596befdbc2781f03f5856c5c3b89189724  egress-guard.sh
9f4f087de98c7961fa1908d61c6fcbad83ece5de  egress-guard.sh
a31501cda720a49cf130d6279eccbc87e741f643  egress-guard.sh
b01e90bc8080ef05b61264b9609bd638d247ff34  egress-guard.sh
b57f6065ef7005380ee721db1524c6e1e6188377  egress-guard.sh
b7f05b1e46fdc64af135524530b6daf2c4b88f32  egress-guard.sh
b85ff1f6cff4e7d234663f1478cdc3c681e6e599  egress-guard.sh
bdd1b1ff8756d8aaf5dd2327f157c8967fcfc6db  egress-guard.sh
c18da2cfdc8bee67a1900c852c46beb46ba4d48b  egress-guard.sh
c1fbb9b7fcbf05725e239099a22f16cc89345727  egress-guard.sh
ca2ce79307ab781cb710b78d886c64952a52c1f6  egress-guard.sh
d4e8da956936b41d98c626ab70dfb6460850d5df  egress-guard.sh
e776b6c4db48970de25d2169dd073aabaebff6ad  egress-guard.sh
ec75e5007f2b9086e163c01825bef7941b09471a  egress-guard.sh
f6eedda4d3f6b26ef7cf6c0547307713519c93a9  egress-guard.sh
f72d8944e8b74d483bd121857efb2e74bfc32e17  egress-guard.sh
fa6c114d2ef48e48cea8aa23e7ff6b1c8ba31fbf  egress-guard.sh
2a5ebfb4bccad13937443cb143b685081b8145cb  fetch-exec-guard.awk
489129713251c912963b92696340da54eb31b2c9  fetch-exec-guard.awk
7d6193a3abc44d96c0393c5e52f198e88f665e4c  fetch-exec-guard.awk
8c40dd63f9af393b4bbb86383dcd3beb18027b5c  fetch-exec-guard.awk
a18a857f28b2d3ba82083c4bfd569099e90d7d77  fetch-exec-guard.awk
c729f9f8eeb7f4ea716601a6f056eb6a1ccb293f  fetch-exec-guard.awk
f27a8494e2cc5bb922d3878ff59782a5ca872060  fetch-exec-guard.awk
0fcdae61309f60c5c401496d5eb84aa4895fb5b6  fetch-exec-guard.sh
31c7195c3977c4c931f96ac6ff9c290c71f402b5  fetch-exec-guard.sh
39649172a3a61ea9662d68dfa0f228ada3973039  fetch-exec-guard.sh
3de788de74f1b0be6707faba233a37ae83c898c9  fetch-exec-guard.sh
577b99938d54765386c15fefd51bde0f915b95f6  fetch-exec-guard.sh
591dc9f36fbe50a489094dbb31cfa8103ab231dd  fetch-exec-guard.sh
777461c826b0b2264b2ec2dbde84e66d9dddd693  fetch-exec-guard.sh
843412f229beb13cb4873c77595aceb1ff5d5695  fetch-exec-guard.sh
858850f3b60e549126aaec50dcd7ff01338b8323  fetch-exec-guard.sh
9d3f02776bf4fa4e58a34b8962501a7506965d48  fetch-exec-guard.sh
bdf1e4a3ceced1ee35eb39d39f9710d661c86006  fetch-exec-guard.sh
cdc0840896e4894af0dc7101065a86cf071ef1ef  fetch-exec-guard.sh
d996b5c30eb411cc71e4ce5c8189080a23f7c512  fetch-exec-guard.sh
e6f2abe5d88210cf59a836e000adc88ead1640e9  fetch-exec-guard.sh
049364a4592efe16e24d37e264a484740c7cf4b3  kit-code-size.awk
0a207fde1a03b304249d655bcd185af7a99e21aa  kit-code-size.awk
29a62bb48387b53fbefa6133a9e59442eadb7c1e  kit-code-size.awk
d5c557b8c8ef1d992631712f6bbbbbcfc636f8f4  kit-code-size.awk
f0d12c4156c68271b3fc201ef778c4c4d0d2f8dd  kit-code-size.awk
f7cc2c7bc2dc515f4d1978e14c6017682a90bbf9  kit-code-size.awk
2cd38387fabd5926b09f2ba9ec0a49f78e73b6d4  onchain-cluster.awk
98d38ce40c73193d39ac1ffe1f06d6bb44b50e54  onchain-cluster.awk
b982d4c920b7ad9693c77668074b0077def3967d  onchain-cluster.awk
26922f9614c62afc8f084a95a4b42d298034459b  onchain-guard.awk
3780017bf58107ffcf57aacee10ad2327199fb52  onchain-guard.awk
38403fb0dbbf153c4f41cc1e77377f2ec8a22300  onchain-guard.awk
3dca3b4b2736f076345075ab208559d4f503fca4  onchain-guard.awk
5e6fde8927e7d62530dbad301ee7ab2e68df74a3  onchain-guard.awk
9539c10c72e696a0abaac17d15e0db1fe4795f8c  onchain-guard.awk
a3897841049399d3d3dfa0533fc79e2663a3df15  onchain-guard.awk
ac908b6403154eb03360b9d11ad9858d54506fa1  onchain-guard.awk
afb95dc06af0637f72ef166e758952a213984a97  onchain-guard.awk
b30910871c4a4fb65dd36d0a1f2528d01c4ebdef  onchain-guard.awk
be1a44d124aea3e5d21748997ee0b1b42cc9bf4b  onchain-guard.awk
e6b74ef73eef8476637e7096fad577d59e658e11  onchain-guard.awk
07f5e7b5c512488fca451c4b3043809f2ebcb5c3  onchain-guard.sh
08ba1b6450d0b2b98d1c12bff6f6d03eed4be097  onchain-guard.sh
0915f9de688eaf6652cb3d44107f713e9fe81f38  onchain-guard.sh
12cca2b06b08bed45dad3e45a95a01ba1d441270  onchain-guard.sh
187e47efe36da524ef80e886426dedd3c3391b7c  onchain-guard.sh
1c10d3a508bed6e57bef88ff7816946af7aeb299  onchain-guard.sh
1e088d340afbf61a9b8bffb285459c41385425b7  onchain-guard.sh
1f1334dc237f583ea8f6188bad4b19bee0cceb5a  onchain-guard.sh
2cd7e3d1142fcdded42c1bf8635e85a81a1f5f9c  onchain-guard.sh
34263fdd8312c5835d27db2efc9829b7eb140447  onchain-guard.sh
3884bf6c4a720dd41fce9418d7ebf13cdf79043b  onchain-guard.sh
3ba4e369d30b0fb2e3308c0d92b97f69977ef70d  onchain-guard.sh
480b98b3f3369a4fd1ee0f411aaca777550217cd  onchain-guard.sh
521bb97cc9db1aaa7f79d61088221c99eea838a3  onchain-guard.sh
5bab31b146fe517d58cd3333cb7ad57b1ced67fd  onchain-guard.sh
619f62384c40ce939303f028fa48ca0ca1eea60f  onchain-guard.sh
692f187fe4dd2284f5b0fe60ab32bed31399021a  onchain-guard.sh
699cb0504b076ef53aae74019623bfef8fc87695  onchain-guard.sh
6e5f211accffb44afbb100fe8c4472320a6931aa  onchain-guard.sh
890a51cecc50d4e84fe24d7be649f9d45c10fdce  onchain-guard.sh
89a5622649ac655e4dd74759236bc9db9fef003b  onchain-guard.sh
93f458d07aedb365123df62ff0d47403b9189a40  onchain-guard.sh
96d693741f604bc435eee3560389fbf953a86242  onchain-guard.sh
96ed23b0f5e826e67876657aea2871f23a84c8f4  onchain-guard.sh
9eb96de4662014f479a4aad66ab03dc1083471d8  onchain-guard.sh
a3412f5437612f379857a609c2ea791f59815512  onchain-guard.sh
a9fa63272cd82b368a3f9af97cf8bef00eadd9cc  onchain-guard.sh
b1cd932aa95d68501a54c7ba618e2e05441ae6af  onchain-guard.sh
c4eab7e124be3166e325c5bc66877766071446ca  onchain-guard.sh
c53b906d859da1b2eec159c96c80a2f7bdc1a373  onchain-guard.sh
c76e15f18b85b42712c9c79ccc0739ee1cbc4158  onchain-guard.sh
c79d627cee541a2a6445a6725d25e3f67f34a914  onchain-guard.sh
cc6aac53aa91ba6583e13ce8214d7adc281b9bfa  onchain-guard.sh
d41f021fb17b114eccc9024fda66b0bcf34bdd5a  onchain-guard.sh
e3cafdf916376fc9552007d4e6945a92fcc41ca7  onchain-guard.sh
e6a2598c189bacea9ae09d6c7f82cf60349ad9d3  onchain-guard.sh
f05dfe685f1fea97f32f16ac9d6e730560bae391  onchain-guard.sh
f7b4030a892a399de69319f3be1a6381894cd751  onchain-guard.sh
f9c9e165cd3a226c049b4bb914f45360ddd342c2  onchain-guard.sh
fd9ad96171abfbcd80e9a0961bfee7234d62adf8  onchain-guard.sh
00456ff6860d4cea71d74915b89aa28c5cde9249  secrets-guard.awk
05b8bce5c5c5c80fa81a7f7aacd3c4cff7a5c233  secrets-guard.awk
07e652851b325e30a0cba0ec9662bb7fbe02725d  secrets-guard.awk
0bcb6358508d31b9d9d0071e75520f041c328caa  secrets-guard.awk
1133100b3c550f77fbcb65e38c48b6ab0bf00f26  secrets-guard.awk
1416351fa5bf3bc771f46d6cce00a3323789f26e  secrets-guard.awk
150139765be57e3aecf61be75a7702b6a42f771a  secrets-guard.awk
1c7df1997665aa82c8ded908a0cf44e168d53bf8  secrets-guard.awk
24b5437c5ec6b23741fe6839298f4797baeb3bf9  secrets-guard.awk
2621ed1b4572e2f570f5efd6f8fc6209d0f0244c  secrets-guard.awk
331df4fb39afe91f87a43d4513c157609c18bfef  secrets-guard.awk
384fc77f2a507ad312f733706a216983f96daa95  secrets-guard.awk
3e54f3667fdadd24845e3167ec5c38d74684d9ce  secrets-guard.awk
4bd0c99d14160f29c6942a98b86bc4afa82dd771  secrets-guard.awk
515913b17683b63dfd61afc3127d45a5c15bb6b1  secrets-guard.awk
5ab9d59396ee005832b42051625c1f53d6cef682  secrets-guard.awk
5d40d6aee749a34f441b5cae9c9ef2e0f6108fd1  secrets-guard.awk
6220d05be7941cd8dad019afc169d0d35801bafb  secrets-guard.awk
650b809b7969301c6e16a3edc104d6bef5cc624f  secrets-guard.awk
7b89e89164fd6ff35bb87a1d96be9926d4937055  secrets-guard.awk
80c7bc5e8fafc086d603ee4358e5279d3172e515  secrets-guard.awk
86d41b0af892932776c083e5a9843d69bb2e6d43  secrets-guard.awk
8bc74f66be92814d2fd79d79c546fe0654176558  secrets-guard.awk
8de9a59ad843a3f416ad6df612a2b7a778b044cc  secrets-guard.awk
9b243822cbe3a565ab15b7f18d5971c64555d05a  secrets-guard.awk
9e9c3a75fc367646a4f5eed403e8c46a5ac3c02f  secrets-guard.awk
9fb898ba7373a34bf7245625e92065da45d48d78  secrets-guard.awk
b54b0fe24fc16d23f16b28758300bdd4f6aec948  secrets-guard.awk
bac57a049fd2f074e82408f0f18d1411f39fdabe  secrets-guard.awk
bb047ab8720c80ebfdb087d632198fe28cd26759  secrets-guard.awk
bc840d380e2c28de322f5fdb41d8a3716d575944  secrets-guard.awk
c8eebb92de386c52e669dd25f3d58e213752795c  secrets-guard.awk
cf3460aff58c4d8b1eb789bee5fac6cfc076be0e  secrets-guard.awk
e5629d6a026223b995034dc7789a2d1d0f061f75  secrets-guard.awk
e73f2e1b4d7e01438e48606b4b1e1d2d56ae4801  secrets-guard.awk
05548d9b9637b471ff794028b41c557b9cbd9eda  secrets-guard.sh
0a025e76b6b6a55fb06e8a1818244d99a055979c  secrets-guard.sh
152373c99c43a3f91f36cc9baeede28d3f01da39  secrets-guard.sh
1c59dae237040736150bca5635f1216354028a06  secrets-guard.sh
410ee0eadae8196227ab7eb5f74eec8ffbe8c719  secrets-guard.sh
455e58793ccc03d0a7bc6251ce75c1d7d8635939  secrets-guard.sh
67da8259c3d421932306dc93a4134f76a0bff09d  secrets-guard.sh
7bfe5d6643dc5e3eecf62756fcda24e8305eaaf6  secrets-guard.sh
8f0e539f5748c47d4aa03209585f7d393b23b6b2  secrets-guard.sh
9d7e5367cdb92118060b0a9067fd6623363691e9  secrets-guard.sh
a10a32a7da4015d3b7bbb20c45e2d9511e71760e  secrets-guard.sh
ec89edb5a47b7f858e8353758c10e6c0b0c0395e  secrets-guard.sh
fe152aef853f710a300f39e0c7b67acd7e82981e  secrets-guard.sh"
RETIRE_WHY=""
if [ "$CONFIG_NAME" = ".claude" ] || { [ -d "$TARGET_DIR/.claude" ] && [ "$TARGET_DIR/$CONFIG_NAME" -ef "$TARGET_DIR/.claude" ]; }; then
  case "$(sas_state)" in
    installed*) ;;
    missing)  RETIRE_WHY="safe-ai-skill is enabled but not installed" ;;
    disabled) RETIRE_WHY="safe-ai-skill is not enabled in this project" ;;
    *)        RETIRE_WHY="this update could not confirm that safe-ai-skill is installed" ;;
  esac
fi
RETIRE_KEPT=""
retire_hook() {  # retire_hook <file>: remove a retired guard while it is a copy the kit shipped
  local f="$1" old="$HOOKS_DST/$1" blob
  [ -f "$old" ] || return 0
  if [ -L "$old" ]; then
    CHANGES="$CHANGES  [notice] $CONFIG_NAME/hooks/$f is a link, so it was left alone: /update never writes through one. The kit retired it: safe-ai-skill gates what it did\n"
    return 0
  fi
  if [ -n "$RETIRE_WHY" ]; then
    RETIRE_KEPT="$RETIRE_KEPT $f"
    return 0
  fi
  if ! blob="$(tr -d '\r' < "$old" | git hash-object --stdin 2>/dev/null)" || [ -z "$blob" ]; then
    CHANGES="$CHANGES  [notice] $CONFIG_NAME/hooks/$f was kept: without git this update cannot tell the kit's copy from an edited one. The kit retired it: delete it unless you edited it\n"
    return 0
  fi
  if grep -qxF "$blob  $f" <<<"$RETIRED_HOOK_BLOBS"; then
    if [ "$DRY_RUN" = true ]; then
      CHANGES="$CHANGES  [would remove] $CONFIG_NAME/hooks/$f (retired: safe-ai-skill gates what it did)\n"
    else
      rm "$old"
      CHANGES="$CHANGES  [removed] $CONFIG_NAME/hooks/$f (retired: safe-ai-skill gates what it did)\n"
    fi
  else
    CHANGES="$CHANGES  [notice] $CONFIG_NAME/hooks/$f was edited after install, so it was kept, and a settings.json entry naming it still runs it. The kit retired it: safe-ai-skill gates what it did. Delete it unless you still want it\n"
  fi
}
# onchain-guard and egress-guard, and the awk only they still read (lib-headless.sh's
# kit_size_cap needs kit-code-size.awk): retired below the policy, once Solana is on.
SOLANA_GUARDS="onchain-guard.sh onchain-guard.awk onchain-cluster.awk egress-guard.sh egress-guard.awk kit-code-size.awk"
for f in secrets-guard.sh secrets-guard.awk fetch-exec-guard.sh fetch-exec-guard.awk; do
  retire_hook "$f"
done

# The kit no longer ships rules/. Its old rule files used `globs:`, which Claude Code
# ignores, so they loaded into every session. Remove a copy only when it is
# byte-identical (CRs aside) to a version the kit shipped: a copy the user edited may
# hold their own corrections, so it stays, and the report says how to stop it loading
# everywhere. Rules the user wrote under other names are never touched.
# Git blob ids of every version of these five files on the kit's main branch:
RETIRED_RULE_BLOBS="135d6aa47fa4bb5cf2e044e4d4f8b60a4115b8f5  anchor.md
32e283d1d9b1563621392dd62bfca8244d7120be  anchor.md
9351ed3d061dbef752d92e502706fefd5331e776  anchor.md
b931bb756abd028a6558ffd53c39608d468fb3cd  anchor.md
3c320826944cf435d73620c943404194fac9f7b1  dotnet.md
d9e67d7bbab7c6f2d83ef2ec0d725b64354c78cc  dotnet.md
6ceeac0b95382723df0103b3773094c130610ac7  pinocchio.md
73fc2e574335100d0fa22c605e76163030113fd2  pinocchio.md
790d1256996708f0bef6b321801c67ff40c67a9d  pinocchio.md
5561da5078508953a2f7da6e918ecfde0216a1eb  rust.md
5ac6b12aba6525145c2aadd8ca2b27171cfa7857  rust.md
7f360ec5b348d0900bb838951033a257e5ddf921  rust.md
172c29d66991430fb70c29c03327d51da342da2e  typescript.md
3782341db02b7a2b29679cce41ce2d839b0199eb  typescript.md
428c505173f42a7c587a34ecce2626e7c4deb83d  typescript.md
641730f22240df48dddfe6d6f828387f580328d6  typescript.md"
for f in anchor.md dotnet.md pinocchio.md rust.md typescript.md; do
  OLD="$TARGET_DIR/$CONFIG_NAME/rules/$f"
  [ -f "$OLD" ] || continue
  blob="$(tr -d '\r' < "$OLD" | git hash-object --stdin 2>/dev/null)" || blob=""
  if [ -n "$blob" ] && printf '%s\n' "$RETIRED_RULE_BLOBS" | awk '{print $1}' | grep -qxF "$blob"; then
    if [ "$DRY_RUN" = true ]; then
      CHANGES="$CHANGES  [would remove] $CONFIG_NAME/rules/$f (retired kit rule)\n"
    else
      rm "$OLD"
      CHANGES="$CHANGES  [removed] $CONFIG_NAME/rules/$f (retired kit rule)\n"
    fi
  elif grep -q '^globs:' "$OLD"; then
    CHANGES="$CHANGES  [notice] $CONFIG_NAME/rules/$f was edited after install, so it was kept. Claude Code ignores its globs: key and loads it in every session: rename globs: to paths:, or delete it\n"
  fi
done
[ "$DRY_RUN" = true ] || rmdir "$TARGET_DIR/$CONFIG_NAME/rules" 2>/dev/null || true

# --agents installs: the kit ships .claude/ paths. Point what was just copied at
# .agents/ (same rewrite as install.sh). Left alone: ~/.claude/, the vendored
# ext/ repos, bin/, and lines that already name .agents/ (they handle both modes).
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
# Codex and opencode do not strip HTML comments, so the maintainer notes in
# CLAUDE-solana.md would reach the model as instructions. Strip them once here:
# the later diff/cp both read this file and would otherwise always disagree.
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
INSTR_FILE="CLAUDE.md"
if [ "$CONFIG_NAME" = ".agents" ]; then
  INSTR_FILE="AGENTS.md"
  # The frozen copy loop above just wrote these. A dry run copies nothing, so there
  # only an older install's copy can be present, and it must stay. settings.json is
  # never written by that loop, so for it this is the removal from an older install.
  # Skipped when .agents/ is .claude/ under another name: those are live there.
  SAME_AS_CLAUDE=false
  [ -d "$TARGET_DIR/.claude" ] && [ "$TARGET_DIR/$CONFIG_NAME" -ef "$TARGET_DIR/.claude" ] && SAME_AS_CLAUDE=true
  [ "$SAME_AS_CLAUDE" = false ] || CHANGES="$CHANGES  [kept] $CONFIG_NAME/ is the same directory as .claude/, so its settings.json and firewall files stay\n"
  for f in $AGENTS_SKIP_FILES; do
    [ "$SAME_AS_CLAUDE" = false ] || break
    [ -f "$TARGET_DIR/$CONFIG_NAME/$f" ] || continue
    if [ "$DRY_RUN" = true ]; then
      CHANGES="$CHANGES  [would remove] $CONFIG_NAME/$f (Claude Code only)\n"
    else
      rm -f "$TARGET_DIR/$CONFIG_NAME/$f"
      CHANGES="$CHANGES  [removed] $CONFIG_NAME/$f (Claude Code only)\n"
    fi
  done
  strip_md_comments "$TEMP_DIR/repo/CLAUDE-solana.md"
  agents_paths "$TEMP_DIR/repo/CLAUDE-solana.md" "$TEMP_DIR/repo/.gitmodules"
  if [ "$DRY_RUN" = false ]; then
    while IFS= read -r rel; do agents_paths "$TARGET_DIR/$CONFIG_NAME/$rel"; done < <(
      cd "$TEMP_DIR/repo/.claude" && find agents commands skills hooks -path skills/ext -prune -o -type f -print 2>/dev/null
    )
    # Older --agents installs registered ext/ under .claude/ paths; drop those
    # stale entries unless a regular .claude/ install still uses them.
    if [ -f "$TARGET_DIR/.gitmodules" ] && [ ! -d "$TARGET_DIR/.claude/skills/ext" ]; then
      STALE="$(git config -f "$TARGET_DIR/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null \
        | awk '$2 ~ /^\.claude\/skills\/ext\// { sub(/\.path$/, "", $1); print $1 }' || true)"
      for section in $STALE; do git config -f "$TARGET_DIR/.gitmodules" --remove-section "$section"; done
      if [ -n "$STALE" ]; then
        CHANGES="$CHANGES  [migrated] .gitmodules ext/ entries now point at .agents/skills/ext/\n"
      fi
    fi
  fi
fi

# ext/ skills are vendored copies: drop submodule gitfiles copied from the fetched
# clone. Keep only a gitfile whose gitdir lives inside this project — that one is a
# real submodule the user checked out. "Does the gitdir exist?" is not enough: with
# SOLANA_AI_KIT_LOCAL_SRC the copied path still resolves, into the kit checkout.
if [ "$DRY_RUN" = false ] && [ -d "$TARGET_DIR/$CONFIG_NAME/skills/ext" ]; then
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
  done < <(find "$TARGET_DIR/$CONFIG_NAME/skills/ext" -name .git -type f)
fi

# A pack's own submodules are pinned by that pack's author, not by the kit. install.sh
# does not fetch them, so a project should not receive them here either: the clone at the
# top of this file uses --recurse-submodules and that line is inside the frozen region,
# so the pruning happens after the copy instead of before the fetch. To opt in to one,
# clone it yourself at the commit the registry records.
#
# The list is derived from each pack's own submodule file, which ships inside the pack and
# is that author's own statement of what it vendors. That covers packs the registry's
# hand-kept "vendored" record misses and a pack that gains a submodule upstream, which
# makes the record a review artifact rather than the thing standing between a user and a
# nested third-party tree. The record is still read, as a second source and a backstop,
# but with python3: a "vendored" object spanning several lines is invisible to a
# line-oriented parser, and that is how 16 of the 18 recorded paths went unpruned. The
# per-pack pass needs no python3, so the primary list survives its absence.
if [ "$DRY_RUN" = false ] && [ -d "$TARGET_DIR/$CONFIG_NAME/skills/ext" ]; then
  EXT_DIR="$TARGET_DIR/$CONFIG_NAME/skills/ext"
  REG_FILE="$TARGET_DIR/$CONFIG_NAME/skills/skill-registry.json"
  PRUNE_LIST="$TEMP_DIR/vendored-prune.txt"
  {
    for pack_modules in "$EXT_DIR"/*/.gitmodules; do
      [ -f "$pack_modules" ] || continue
      pack_dir="$(basename "$(dirname "$pack_modules")")"
      sed -n 's/^[[:space:]]*path[[:space:]]*=[[:space:]]*//p' "$pack_modules" | tr -d '\r' \
        | while IFS= read -r rel; do
            [ -n "$rel" ] && printf '%s/%s\n' "$pack_dir" "$rel"
          done
    done
    if [ -f "$REG_FILE" ] && command -v python3 >/dev/null 2>&1; then
      python3 - "$REG_FILE" <<'PY' || true
import json, os, sys

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        entries = json.load(f).get("entries") or []
except (OSError, ValueError):
    sys.exit(0)
for entry in entries:
    if not isinstance(entry, dict):
        continue
    vendored = entry.get("vendored")
    if not isinstance(vendored, dict):
        continue
    path = entry.get("path") or ""
    pack = os.path.basename(path) if "/skills/ext/" in path else (entry.get("id") or "")
    for rel in vendored:
        if pack and rel:
            print("%s/%s" % (pack, rel))
PY
    fi
  } | sort -u > "$PRUNE_LIST" || true
  PRUNED=0
  while IFS= read -r nested; do
    # pack/subpath only, and nothing that could climb out of ext/
    case "$nested" in */*) ;; *) continue ;; esac
    case "$nested" in /*) continue ;; esac
    case "/$nested/" in */../*) continue ;; esac
    [ -e "$EXT_DIR/$nested" ] || continue
    rm -rf "${EXT_DIR:?}/${nested:?}"
    PRUNED=$((PRUNED + 1))
  done < "$PRUNE_LIST"
  if [ "$PRUNED" -gt 0 ]; then
    CHANGES="$CHANGES  [pruned] $PRUNED nested third-party tree(s) under $CONFIG_NAME/skills/ext/ — a pack's own submodules are not part of what the kit pins\n"
  fi
fi

# The packs just copied should be at the commits the registry records. The copy has
# already happened by here, so this reports rather than blocks — a fresh install.sh run
# refuses the same mismatch outright.
if [ "$DRY_RUN" = false ] && [ -f "$TEMP_DIR/repo/.claude/bin/skills.sh" ]; then
  PIN_SRC="$TEMP_DIR/repo"
  [ -n "$LOCAL_SRC" ] && [ -z "$LOCAL_SRC_NOTE" ] && PIN_SRC="$LOCAL_SRC"
  if ! PIN_REPORT="$(bash "$TEMP_DIR/repo/.claude/bin/skills.sh" pins "$PIN_SRC" 2>&1)"; then
    echo "Note: a skill pack is not at the commit skill-registry.json records for it:" >&2
    printf '%s\n' "$PIN_REPORT" | sed 's/^/  /' >&2
  fi
fi

# Merge .gitmodules (don't overwrite — user may have their own submodules)
if [ -f "$TEMP_DIR/repo/.gitmodules" ]; then
  if [ ! -f "$TARGET_DIR/.gitmodules" ]; then
    if ! diff -q "$TEMP_DIR/repo/.gitmodules" "$TARGET_DIR/.gitmodules" >/dev/null 2>&1; then
      CHANGES="$CHANGES  [updated] .gitmodules\n"
    fi
    if [ "$DRY_RUN" = false ]; then
      cp "$TEMP_DIR/repo/.gitmodules" "$TARGET_DIR/.gitmodules"
    fi
  else
    # Append submodule entries that don't already exist in target. One pass with a
    # flag: a nested read loop would swallow the next [submodule] header.
    ADDED_SUBMODS=""
    COPYING=false
    while IFS= read -r line; do
      if [[ "$line" =~ ^\[submodule\ \"(.+)\"\] ]]; then
        COPYING=false
        submod="${BASH_REMATCH[1]}"
        if ! grep -qF "[submodule \"$submod\"]" "$TARGET_DIR/.gitmodules"; then
          ADDED_SUBMODS="$ADDED_SUBMODS $submod"
          COPYING=true
          if [ "$DRY_RUN" = false ]; then
            printf '\n%s\n' "$line" >> "$TARGET_DIR/.gitmodules"
          fi
        fi
      elif [ "$COPYING" = true ] && [ -n "$line" ] && [ "$DRY_RUN" = false ]; then
        printf '%s\n' "$line" >> "$TARGET_DIR/.gitmodules"
      fi
    done < "$TEMP_DIR/repo/.gitmodules"
    if [ -n "$ADDED_SUBMODS" ]; then
      CHANGES="$CHANGES  [merged] .gitmodules (added:$ADDED_SUBMODS)\n"
    fi
  fi
fi

# Skill packs: the copy loop brought every ext/ pack. Keep the core packs and the
# extensions this project installed (skills/extensions.txt); drop the rest.
if [ "$DRY_RUN" = false ] && [ -f "$SCRIPT_DIR/skills.sh" ]; then
  bash "$SCRIPT_DIR/skills.sh" prune
fi

# Update VERSION
if [ -f "$TEMP_DIR/repo/.claude/VERSION" ]; then
  if [ "$DRY_RUN" = false ]; then
    cp "$TEMP_DIR/repo/.claude/VERSION" "$TARGET_DIR/$CONFIG_NAME/VERSION"
  fi
  CHANGES="$CHANGES  [updated] $CONFIG_NAME/VERSION → $NEW_VERSION\n"
fi

# Retired kit defaults. This script never overwrites settings.json or .mcp.json, so
# installs from kit <= 2.1.0 keep the overrides the kit no longer sets. Remove each one
# only while it still holds the kit's own value; anything the user changed stays.
case "$CURRENT_VERSION" in
  unknown|1.*|2.0.*|2.1.0)
    if command -v python3 >/dev/null 2>&1; then
      cat > "$TEMP_DIR/retire_kit_defaults.py" <<'PY'
import json, sys

dry_run, target, config = sys.argv[1] == "true", sys.argv[2], sys.argv[3]
OLD_ENV = {
    "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": ["1"],
    "CLAUDE_CODE_COORDINATOR_MODE": ["1"],
    "CLAUDE_CODE_EFFORT_LEVEL": ["max", "auto"],
    "BASH_MAX_OUTPUT_LENGTH": ["30000"],
    "MAX_MCP_OUTPUT_TOKENS": ["25000"],
}
OLD_KEYS = {
    "enableAllProjectMcpServers": True,
    "defaultMode": "default",
    "modelDefaults": {"agent": "opus", "command": "sonnet"},
}
OLD_PLUGINS = ["rust-analyzer-lsp", "typescript-lsp", "csharp-lsp"]
# context-mode is deliberately absent: it is a default server again, so stripping it here
# would delete it from .mcp.json on the same run that installed it.
OLD_SERVERS = {
    "playwright": {"command": "npx", "args": ["-y", "@playwright/mcp@latest", "--headless"]},
    "memsearch": {"command": "npx", "args": ["-y", "memsearch-mcp@latest"]},
    "surfpool": {"command": "surfpool", "args": ["mcp"]},
}


def same(a, b):  # exact match: 1 does not count as true
    return type(a) is type(b) and a == b


def strip_settings(d):
    gone = []
    env = d.get("env")
    if isinstance(env, dict):
        for key, olds in OLD_ENV.items():
            if any(same(env.get(key), v) for v in olds):
                del env[key]
                gone.append("env." + key)
        if gone and not env:
            del d["env"]
    for key, old in OLD_KEYS.items():
        if key in d and same(d[key], old):
            del d[key]
            gone.append(key)
    plugins = d.get("enabledPlugins")
    if isinstance(plugins, dict):
        before = len(gone)
        for name in OLD_PLUGINS:
            if plugins.get(name + "@claude-plugins-official") is True:
                del plugins[name + "@claude-plugins-official"]
                gone.append("enabledPlugins." + name)
        if len(gone) > before and not plugins:
            del d["enabledPlugins"]
    return gone


def strip_servers(d):
    servers = d.get("mcpServers")
    if not isinstance(servers, dict):
        return []
    gone = [name for name, old in OLD_SERVERS.items() if same(servers.get(name), old)]
    for name in gone:
        del servers[name]
    return ["mcpServers." + name for name in gone]


removed = False
for rel, strip in ((config + "/settings.json", strip_settings), (".mcp.json", strip_servers)):
    path = target + "/" + rel
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        continue  # missing, or not plain JSON: leave it alone
    gone = strip(data) if isinstance(data, dict) else []
    if not gone:
        continue
    if not dry_run:
        try:
            with open(path, "w", encoding="utf-8") as f:
                f.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
        except OSError as e:
            print("  [skipped] %s: could not write (%s)" % (rel, e.strerror))
            continue
    removed = True
    print("  [%s] %s: %s" % ("would remove" if dry_run else "removed", rel, ", ".join(gone)))
if removed:
    print("  [notice] Retired kit defaults. To keep one, set it in %s/settings.local.json;"
          " re-add an MCP server with: claude mcp add <name> -- <command>" % config)
PY
      RETIRED="$(python3 "$TEMP_DIR/retire_kit_defaults.py" "$DRY_RUN" "$TARGET_DIR" "$CONFIG_NAME")" || RETIRED=""
      [ -z "$RETIRED" ] || CHANGES="$CHANGES$RETIRED\n"
    else
      CHANGES="$CHANGES  [skipped] retired kit defaults left in place (python3 not found)\n"
    fi
    ;;
esac

# ── Agentic firewall: adopt a tier on installs made before it existed ───────
# Gated on the file, not a version: security.json is what records the tier, and
# install.sh writes one for every new install, so its absence means a pre-firewall
# install. Like retire_kit_defaults.py above, this mutates a protected file in place
# — the whole-file copy is the thing update.sh never does. Two rules keep it safe:
#
#   * The tier block only ever replaces permissions the kit itself wrote. If
#     permissions or sandbox differ from every settings.json the kit shipped in
#     2.x, that is a policy someone tuned: adopt `off`, keep their version, say so.
#     Whole-block comparison is why no per-rule conflict list is needed — a user
#     who deleted one kit rule lands in that branch and nothing is rewritten.
#   * bin/firewall.sh is the only writer of the rule block, and the copy loop above
#     just updated it. So this writes security.json and nothing else: it resolves
#     the tier, deliberately records no `enforced` block, and hands the generation
#     to `firewall.sh apply`. With no enforced.ruleSetVersion to go on, that apply
#     takes its bootstrap path and removes every rule the kit could have written
#     before the record existed — the subtraction, from the one component that
#     knows the legacy set. Duplicating it here would be a second writer and a
#     second copy of the rule corpus to keep in step.
#
# --agents installs get no firewall at all (see AGENTS_SKIP_FILES above): nothing
# reads a permission block under .agents/, so there is no tier to migrate there.
if [ "$CONFIG_NAME" != ".claude" ]; then
  :
elif command -v python3 >/dev/null 2>&1 && [ -n "${TEMP_DIR:-}" ] && [ -d "$TEMP_DIR" ]; then
  cat > "$TEMP_DIR/firewall_migrate.py" <<'PY'
import hashlib, json, os, sys, tempfile


def write_text(path, text):
    # mkstemp creates the scratch file itself (O_EXCL, random name), so a link a cloned
    # repo plants at a fixed name beside the target cannot redirect the write. The new
    # file keeps the target's mode, and a failed write leaves no scratch file behind.
    try:
        mode = os.stat(path).st_mode & 0o7777
    except OSError:
        um = os.umask(0)
        os.umask(um)
        mode = 0o666 & ~um
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix="." + os.path.basename(path) + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)  # atomic: same directory
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

dry_run = sys.argv[1] == "true"
target, config, upstream, temp = sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
can_apply = sys.argv[6] == "true"

CONFIG_PATH = os.path.join(target, config)
SETTINGS = os.path.join(CONFIG_PATH, "settings.json")
SECURITY = os.path.join(CONFIG_PATH, "security.json")

# Hash of the permissions + sandbox block of every settings.json the kit shipped in
# 2.x before the firewall. A match means the policy is still the kit's own.
# Regenerate one with:
#   git show <ref>:.claude/settings.json | python3 -c 'import hashlib,json,sys;d=json.load(sys.stdin);print(hashlib.sha256(json.dumps({"permissions":d.get("permissions"),"sandbox":d.get("sandbox")},sort_keys=True,separators=(",",":"),ensure_ascii=False).replace(".agents/",".claude/").encode()).hexdigest()[:16])'
BASELINES = {
    "7788a4944b97d723": "2.0.0",
    "86b53470f39214d1": "2.0.1",
    "841633698e42d1db": "2.0.2 and 2.1.0",
    "036fd95c5bd945a8": "2.1.0 main",
}


def report(tag, msg):
    print("  [%s] %s" % (tag, msg))


def give_up(msg):
    report("skipped", "firewall tier: " + msg)
    sys.exit(0)


def block_hash(d):
    s = json.dumps({"permissions": d.get("permissions"), "sandbox": d.get("sandbox")},
                   sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    # --agents installs have .claude/ rewritten in their rules; compare the shipped form.
    return hashlib.sha256(s.replace(".agents/", ".claude/").encode("utf-8")).hexdigest()[:16]


if os.path.exists(SECURITY):
    sys.exit(0)  # tier already recorded; /firewall owns it from here
if os.path.islink(CONFIG_PATH) or os.path.islink(SETTINGS):
    give_up("%s/ or its settings.json is a symlink; left alone" % config)

settings = None
if os.path.exists(SETTINGS):
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            settings = json.load(f)
    except (OSError, ValueError):
        give_up("%s/settings.json is not plain JSON; left alone" % config)
    if not isinstance(settings, dict):
        give_up("%s/settings.json is not a JSON object; left alone" % config)

found = block_hash(settings) if settings is not None else ""
pristine = settings is None or found in BASELINES
tier = "relaxed" if pristine else "off"

# Seed from the upstream file so the tier documentation lands with it. Its `enforced`
# record describes the kit's own repo, not this install, and a record carrying a
# ruleSetVersion would tell firewall.sh to subtract rules that were never here while
# leaving the legacy ones behind. Drop it: "never applied" is the truth, and it is
# what makes the next apply remove the legacy set.
doc = {}
try:
    with open(upstream, encoding="utf-8") as f:
        base = json.load(f)
    if isinstance(base, dict):
        doc = base
except (OSError, ValueError):
    pass
doc.pop("enforced", None)
doc["tier"] = tier
doc["_migrated"] = "tier adopted by update.sh for a pre-firewall install"

verb = "would set" if dry_run else "set"
if pristine:
    report(verb, "%s/security.json: tier %s on a pre-firewall install" % (config, tier))
    if can_apply:
        # Only the dry run reports settings.json from here. In a real run the caller
        # reports what firewall.sh actually wrote, so a failed apply cannot leave a
        # "[set]" line standing over a file nothing touched.
        if dry_run:
            report(verb, "%s/settings.json: %s firewall rules, replacing the kit's own" % (config, tier))
    else:
        report("notice", "firewall rules not generated: %s/bin/firewall.sh is missing."
                         " Run /firewall %s once it is there." % (config, tier))
else:
    report(verb, "%s/security.json: tier off (permissions were tuned here)" % config)
    report("notice", "%s/settings.json carries permission rules the kit did not write, so"
                     " the firewall stays off and your rules are untouched."
                     " Run /firewall relaxed to adopt the kit set." % config)

if not dry_run:
    write_text(SECURITY, json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
    if pristine and can_apply:
        with open(os.path.join(temp, "firewall-apply"), "w", encoding="utf-8") as f:
            f.write(tier)
PY
  # firewall.sh generates the rules; without it only the tier is recorded, and the
  # kit's own rules stay exactly where they are.
  FW_APPLY=false
  FW_SH="$TARGET_DIR/$CONFIG_NAME/bin/firewall.sh"
  if [ -f "$FW_SH" ]; then
    FW_APPLY=true
  fi
  MIGRATED="$(python3 "$TEMP_DIR/firewall_migrate.py" "$DRY_RUN" "$TARGET_DIR" "$CONFIG_NAME" \
    "$TEMP_DIR/repo/.claude/security.json" "$TEMP_DIR" "$FW_APPLY")" || MIGRATED=""
  [ -z "$MIGRATED" ] || CHANGES="$CHANGES$MIGRATED\n"
  if [ -f "$TEMP_DIR/firewall-apply" ]; then
    FW_TIER="$(cat "$TEMP_DIR/firewall-apply")"
    # Contract: `firewall.sh apply [<tier>]`, resolving its own paths from bin/.
    # The tier is recorded either way, so the bare form is equivalent.
    # --no-policy: the policy block below writes the tier into the policy, after it has
    # refreshed an unedited copy, and reports it.
    if (bash "$FW_SH" apply "$FW_TIER" --no-policy >/dev/null 2>&1) || (bash "$FW_SH" apply --no-policy >/dev/null 2>&1); then
      CHANGES="$CHANGES  [set] $CONFIG_NAME/settings.json: $FW_TIER rules generated by firewall.sh\n"
    else
      # Nothing was written here, so settings.json still holds the policy it had.
      CHANGES="$CHANGES  [skipped] firewall rules: firewall.sh apply failed, settings.json unchanged. Run /firewall $FW_TIER\n"
    fi
  fi
elif [ ! -f "$TARGET_DIR/$CONFIG_NAME/security.json" ]; then
  CHANGES="$CHANGES  [skipped] firewall tier left unset (python3 or a writable temp dir not found)\n"
fi

# ── Rule-set and hook-set catch-up: what an existing install cannot get otherwise ──
#
# `firewall.sh apply` owns the permission block, and install.sh copies settings.json only
# when it is absent, so an install that already has a security.json needs both of these:
#
#   1. The rule-set catch-up. firewall_migrate.py above skips an install that already has
#      a security.json (correctly -- /firewall owns the tier from then on), so a change to
#      the generated corpus never lands. enforced.ruleSetVersion is the record of which
#      corpus was written; when it is behind the shipped one, re-apply the declared tier.
#   2. The kit hooks: a hook the kit added after a project was installed (below).
#
# Both are gated on content rather than a version window, so they are idempotent and a
# user who edited either part is left alone.
#
# --agents installs are skipped for the same reason the tier migration skips them:
# nothing under .agents/ reads a settings.json, so a rule block there would be weight
# that looks like protection. Codex takes its hooks from .codex/hooks.json.
if [ "$CONFIG_NAME" != ".claude" ]; then
  :
elif command -v python3 >/dev/null 2>&1 && [ -n "${TEMP_DIR:-}" ] && [ -d "$TEMP_DIR" ]; then
  # Rule-set catch-up. Reads the shipped version out of the firewall.sh just copied in,
  # so there is one source for it and no literal here to drift.
  #
  # The mechanism is version-generic, so a bump needs no edit here. Worth naming once:
  # `firewall.sh apply` subtracts exactly the strings in enforced.ruleIds before writing
  # the new block, so a bump that DROPS a rule works the same way as one that adds — and
  # the hook halves of a bump do not come through here at all. They arrive with the
  # hooks/ copy above, which is why a hook gate reaches an install whose ruleSetVersion
  # is already current (rule set 5 shipped four of those).
  #
  # Rule set 10 is the reason this matters most: it both ADDS and DROPS corpus rules, and
  # the catch-up is the only route either half reaches an install that already has a
  # security.json. The apply subtracts the recorded enforced.ruleIds before writing the
  # new block, so the drops (`Bash(git -C *)`, the `rm -rf /*` globs, `git branch -D`, the
  # `Bash(claude *)` blanket, and kill/docker and `bash -c` leaving the every-tier set)
  # land exactly as the adds do (the `-C` twins, the policy-weakening claude flags,
  # `~/.config/gh/hosts.yml` at Medium and High, the decisions.sh and report-page.sh
  # allows). Its hook halves -- the rm/kill floor, the nested-claude launchers, the
  # branch-`-D` High ask -- do NOT come through here; they arrive with the hooks/ copy
  # above. HOOK_SET_VERSION gates only registering a hook an install is not yet running,
  # which is how secrets-guard.sh's new Read and Grep entry arrives (hook set 3, below).
  FW_SH="$TARGET_DIR/$CONFIG_NAME/bin/firewall.sh"
  SEC_JSON="$TARGET_DIR/$CONFIG_NAME/security.json"
  if [ -f "$FW_SH" ] && [ -f "$SEC_JSON" ]; then
    WANT_RS="$(awk -F= '/^RULE_SET_VERSION[[:space:]]*=/{gsub(/[^0-9]/,"",$2); print $2; exit}' "$FW_SH" 2>/dev/null)"
    # Parsed as JSON, not by line: on a security.json rewritten onto one line (json.dump,
    # jq -c) a line match took enforced.tier for the declared one and glued every digit
    # on the line into the rule set (#308). The declared tier is the top-level key, with
    # firewall.sh's declared.tier alias; the rule set is enforced.ruleSetVersion. The
    # line match stays only for a machine without python3, where the apply cannot run.
    if command -v python3 >/dev/null 2>&1; then
      HAVE_RS="" DECL_TIER=""
      _fw_read="$(python3 - "$SEC_JSON" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    d = {}
if not isinstance(d, dict):
    d = {}
t = d.get("tier")
if d.get("maintainer") is True and t in (None, "", "relaxed"):
    t = "maintainer"  # firewall.sh writes it as relaxed plus this marker
if not t and isinstance(d.get("declared"), dict):
    t = d["declared"].get("tier")
e = d.get("enforced") if isinstance(d.get("enforced"), dict) else {}
rs = e.get("ruleSetVersion")
print("%s %s" % (t if isinstance(t, str) and t.isalpha() else "",
                 rs if isinstance(rs, int) and not isinstance(rs, bool) else ""))
PY
)" || _fw_read=""
      DECL_TIER="${_fw_read%% *}"
      HAVE_RS="${_fw_read#* }"
    else
      HAVE_RS="$(awk '/"ruleSetVersion"[[:space:]]*:/{gsub(/[^0-9]/,""); print; exit}' "$SEC_JSON" 2>/dev/null)"
      DECL_TIER="$(awk '/"tier"[[:space:]]*:/{t=$0; sub(/.*"tier"[^"]*"/,"",t); sub(/".*/,"",t); print t; exit}' "$SEC_JSON" 2>/dev/null)"
    fi
    if [ "$DECL_TIER" = maintainer ]; then
      # The maintainer tier is for the kit's own repository, which never runs /update.
      # firewall.sh refuses it outside a kit checkout anyway; saying so here names the
      # real fix instead of reporting a failed apply. Nothing is re-applied or rewritten.
      CHANGES="$CHANGES  [skipped] firewall: $CONFIG_NAME/security.json declares the maintainer tier, which is only for working on the kit itself. Run /firewall relaxed\n"
    elif [ -n "$WANT_RS" ] && [ -n "$HAVE_RS" ] && [ "$HAVE_RS" -lt "$WANT_RS" ] 2>/dev/null; then
      if [ "$DRY_RUN" = true ]; then
        CHANGES="$CHANGES  [would update] $CONFIG_NAME/settings.json: firewall rule set v$HAVE_RS -> v$WANT_RS (re-applying ${DECL_TIER:-the declared tier})\n"
      elif bash "$FW_SH" apply --no-policy >/dev/null 2>&1; then
        CHANGES="$CHANGES  [updated] $CONFIG_NAME/settings.json: firewall rule set v$HAVE_RS -> v$WANT_RS (${DECL_TIER:-declared tier} re-applied)\n"
      else
        CHANGES="$CHANGES  [skipped] firewall rule set still v$HAVE_RS: firewall.sh apply failed, settings.json unchanged. Run /firewall ${DECL_TIER:-relaxed}\n"
      fi
    fi
  fi

  # A read deny over target/deploy/*-keypair.json makes a sandboxed anchor overwrite the
  # program keypair. No tier writes one, so one that is there is the user's: firewall.sh
  # names it, and nothing here removes it. CHANGES is a printf format, so escape the rule.
  if [ -f "$FW_SH" ]; then
    KP_WARN="$(bash "$FW_SH" show 2>/dev/null \
      | sed -n 's/^WARNING  *: \(.* keeps sandboxed commands from reading .*-keypair\.json.*\)$/\1/p' \
      | sed 's/\\/\\\\/g; s/%/%%/g; s/^/  [notice] /')" || KP_WARN=""
    [ -z "$KP_WARN" ] || CHANGES="$CHANGES$KP_WARN\n"
  fi

  # ── Kit hooks: the enforcement an existing install could not otherwise get ──
  #
  # install.sh copies settings.json only when absent, and nothing above rewrites the
  # `hooks` block: the matcher patch edits an entry that is already there, and
  # firewall.sh owns permissions and sandbox and nothing else. So a guard the kit added
  # after a project was installed has its script on disk — the hooks/ copy near the top
  # delivers that — and no line in settings.json running it. That is issue #91, and it
  # is the structural reason a correction can land upstream and reach nobody.
  #
  # What this does: append a kit hook entry the project does not already run. Never
  # rewrite, reorder or remove one — an entry the user wrote, or edited, is theirs. A
  # shipped entry counts as already run when a live entry names the same kit script and
  # its matcher selects at least one tool the shipped matcher names, whatever its shape:
  # so a guard the user narrowed or rewrote is left alone, while a second registration of
  # a script the project already runs, on tools its entry does not cover (secrets-guard.sh
  # on Read and Grep beside its Bash entry, until it was retired), is still added. "A kit
  # hook" means the command names a file the kit ships in hooks/, so a guard added later is
  # carried over by this same code with no edit here; the SessionStart banner names no such
  # file and is deliberately left out, being cosmetic and having no identity stable enough
  # to avoid appending a second copy of it.
  #
  # Gate: HOOK_SET_VERSION below, bumped when the kit's hook set changes, compared with
  # what the last run recorded — the same shape as the rule-set catch-up above. It is
  # paired with a fingerprint of the shipped hooks block so a forgotten bump is caught
  # too, because a missed bump here reproduces exactly the defect this fixes. Both are
  # recorded in security.json, which firewall.sh carries through untouched. The work is
  # also idempotent on content alone: a second run finds every script present and
  # appends nothing, so a lost record costs a no-op, not a duplicate.
  # 1 -> 2: egress-guard grew the GITEXEC pass (git config keys that make git run a
  # command later). The guard SCRIPT reaches every install through the hooks/ copy near
  # the top of this file regardless of this number — the bump forces one more
  # registration pass, which matters for a project whose settings.json is missing a kit
  # guard entry, since the fingerprint beside this gate would otherwise match and skip.
  # 2 -> 3: secrets-guard.sh is also registered on the Read and Grep tools, matcher
  # `Read|Grep`, to keep gh's host file from them. The entry names a script every older
  # install already runs on Bash, which is why "already run" now also asks whether the
  # live entry's matcher selects the shipped entry's tools: on the script alone, this
  # entry would never be added.
  # 3 -> 4: the decision-record hooks. decisions-inject.sh on SessionStart and
  # SubagentStart, decisions-push.sh on PreToolUse for every tool,
  # decisions-report-check.sh on SubagentStop, and decisions-guard.sh on PreToolUse for
  # Bash, the file tools and context-mode. Two of those events are new to the block,
  # and the loop below creates an event list a project lacks, so each arrives as an
  # appended entry like any guard.
  # 4 -> 5: secrets-guard.sh and fetch-exec-guard.sh are retired, since safe-ai-skill gates
  # what they did. Nothing is appended: the shipped block only loses their three entries.
  # An install keeps the ones it has, because this only appends; the retire step after the
  # hooks/ copy removes their unmodified scripts, so those entries exit 0.
  # 5 -> 6: onchain-guard.sh and egress-guard.sh are retired the same way: safe-ai-skill's
  # gates, with its Solana rules on through the kit's policy (solana: on), cover what they did. The shipped block
  # loses their two PreToolUse entries; the retire step removes their unmodified scripts.
  HOOK_SET_VERSION=6
  cat > "$TEMP_DIR/kit_hooks.py" <<'PY'
import hashlib, json, os, re, sys, tempfile

dry_run = sys.argv[1] == "true"
target, config, upstream, security_path = sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
want_version = int(sys.argv[6])

SETTINGS = os.path.join(target, config, "settings.json")


def report(tag, msg):
    print("  [%s] %s" % (tag, msg))


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def write_text(path, text):
    # mkstemp creates the scratch file itself (O_EXCL, random name), so a link a cloned
    # repo plants at a fixed name beside the target cannot redirect the write. The new
    # file keeps the target's mode, and a failed write leaves no scratch file behind.
    try:
        mode = os.stat(path).st_mode & 0o7777
    except OSError:
        um = os.umask(0)
        os.umask(um)
        mode = 0o666 & ~um
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix="." + os.path.basename(path) + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)  # atomic: same directory
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def write_json(path, data):
    write_text(path, json.dumps(data, indent=2, ensure_ascii=False) + "\n")


upstream_settings = load(upstream)
if not isinstance(upstream_settings, dict):
    sys.exit(0)
shipped = upstream_settings.get("hooks")
if not isinstance(shipped, dict) or not shipped:
    sys.exit(0)

fingerprint = hashlib.sha256(
    json.dumps(shipped, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
).hexdigest()[:16]

security = load(security_path)
if not isinstance(security, dict):
    security = None
have_version, have_fingerprint = 0, ""
if security is not None:
    try:
        have_version = int(security.get("hookSetVersion") or 0)
    except (TypeError, ValueError):
        have_version = 0
    have_fingerprint = security.get("hookSetFingerprint") or ""
if have_version >= want_version and have_fingerprint == fingerprint:
    sys.exit(0)

# The kit's own hook scripts, read from the hooks/ directory just copied in rather than
# listed here, so this never drifts from what ships.
try:
    kit_scripts = set(
        name for name in os.listdir(os.path.join(os.path.dirname(upstream), "hooks"))
        if name.endswith((".sh", ".awk", ".py"))
    )
except OSError:
    kit_scripts = set()
if not kit_scripts:
    sys.exit(0)


def scripts_of(entry):
    """Kit scripts an entry's commands name. Empty means it is not a kit hook."""
    found = set()
    if isinstance(entry, dict):
        for hook in entry.get("hooks") or []:
            if isinstance(hook, dict):
                command = hook.get("command") or ""
                found |= set(name for name in kit_scripts if name in command)
    return found


def named_tools(entry):
    """The plain tool names a matcher lists: `Read|Grep` gives Read and Grep. A regex
    alternative such as `mcp__context-mode__.*` names no single tool and is left out."""
    matcher = entry.get("matcher") if isinstance(entry, dict) else None
    if not isinstance(matcher, str):
        return set()
    return set(a for a in (p.strip() for p in matcher.split("|"))
               if re.fullmatch(r"[A-Za-z0-9_]+", a))


def selects(matcher, tool):
    """Whether a matcher selects a tool, read as Claude Code reads one: none, "" or "*"
    is every tool; a name, or a list of names separated by `|` or `,` with optional
    surrounding whitespace, is exact; anything else is an unanchored regex. The exact
    set is Claude Code's: letters, digits, `_`, `-`, spaces, `,` and `|`."""
    if not isinstance(matcher, str) or matcher.strip() in ("", "*"):
        return True
    if re.fullmatch(r"[A-Za-z0-9_\-, |]+", matcher):
        return tool in [a.strip() for a in re.split(r"[|,]", matcher)]
    try:
        return re.search(matcher, tool) is not None
    except re.error:
        return False


# The tool names a shipped matcher's regex half is tested against, so a live entry
# narrowed to that half (context-mode only) still counts as running the shipped entry.
# named_tools reads only a plain `|` alternative, so without these a matcher like
# `Bash|mcp__context-mode__.*` offered only `Bash`, and a user entry on the MCP tools
# alone was read as not running it and a second full copy appended (the CHANGELOG
# promises a guard the user narrowed is left alone).
PROBES = ("Bash", "Read", "Grep", "Glob", "Write", "Edit", "MultiEdit", "NotebookEdit",
          "WebFetch", "mcp__context-mode__ctx_execute", "mcp__context-mode__ctx_execute_file",
          "mcp__context-mode__ctx_batch_execute", "mcp__context-mode__ctx_index",
          "mcp__context-mode__ctx_fetch_and_index")


def runs(live_entry, entry, wanted):
    """A live entry already runs a shipped one: it names one of the same kit scripts and
    its matcher selects a tool the shipped matcher selects. Coverage is judged over a
    probe set, not the plain names alone, so the shipped matcher's regex half counts; a
    shipped matcher that selects everything is matched on the script alone."""
    if not isinstance(live_entry, dict) or not (scripts_of(live_entry) & wanted):
        return False
    matcher = entry.get("matcher")
    if not isinstance(matcher, str) or matcher.strip() in ("", "*"):
        return True
    probes = named_tools(entry) | set(PROBES)
    shipped = [t for t in probes if selects(matcher, t)]
    return not shipped or any(selects(live_entry.get("matcher"), t) for t in shipped)


if os.path.islink(SETTINGS):
    sys.exit(0)
settings = load(SETTINGS)
if settings is None:
    report("skipped", "%s/settings.json is missing or not plain JSON, so the kit's"
                      " PreToolUse guards are not registered in this project. Re-run"
                      " install.sh here, or copy the hooks block from the kit." % config)
    sys.exit(0)
if not isinstance(settings, dict):
    sys.exit(0)

hooks = settings.get("hooks")
if hooks is None:
    hooks = {}
elif not isinstance(hooks, dict):
    sys.exit(0)

added = []
for event, shipped_entries in shipped.items():
    if not isinstance(shipped_entries, list):
        continue
    live = hooks.get(event)
    if live is not None and not isinstance(live, list):
        continue
    for entry in shipped_entries:
        wanted = scripts_of(entry)
        if not wanted or any(runs(l, entry, wanted) for l in live or []):
            continue  # not a kit hook, or this project already runs it on those tools
        if live is None:
            live = []
            hooks[event] = live
        live.append(json.loads(json.dumps(entry)))
        on = entry.get("matcher") if isinstance(entry.get("matcher"), str) else ""
        added.extend("%s/%s%s" % (event, name, " (%s)" % on if on else "")
                     for name in sorted(wanted))

if added and not dry_run:
    settings["hooks"] = hooks
    try:
        write_json(SETTINGS, settings)
    except OSError as exc:
        report("skipped", "%s/settings.json: could not write (%s)" % (config, exc.strerror))
        sys.exit(0)
if added:
    report("would register" if dry_run else "registered",
           "%s/settings.json: %d kit hook(s) an older install never got — %s"
           % (config, len(added), ", ".join(added)))

# The rest of what the kit puts in settings.json still reaches fresh installs only:
# enabling a plugin fetches and runs a third-party binary, which is the user's call and
# not something an update should make for them. Say so rather than let the absence read
# as a choice already made.
pending = [
    key for key in ("extraKnownMarketplaces", "enabledPlugins")
    if isinstance(upstream_settings.get(key), dict) and not settings.get(key)
]
if pending:
    report("notice", "%s/settings.json has no %s: the kit's security plugin is not"
                     " enabled here. Add it with /plugin, or copy those keys from the"
                     " kit — an update will not enable a plugin for you."
                     % (config, " or ".join(pending)))

if dry_run:
    sys.exit(0)
if security is None:
    sys.exit(0)  # no record to write; the content check keeps the next run a no-op
security["hookSetVersion"] = want_version
security["hookSetFingerprint"] = fingerprint
try:
    write_json(security_path, security)
except OSError:
    pass  # the merge already happened; re-running it costs nothing
PY
  KIT_HOOKS="$(python3 "$TEMP_DIR/kit_hooks.py" "$DRY_RUN" "$TARGET_DIR" "$CONFIG_NAME" \
    "$TEMP_DIR/repo/.claude/settings.json" "$TARGET_DIR/$CONFIG_NAME/security.json" \
    "$HOOK_SET_VERSION")" || KIT_HOOKS=""
  [ -z "$KIT_HOOKS" ] || CHANGES="$CHANGES$KIT_HOOKS\n"
fi

# CHANGELOG.md stays in source repo — not shipped to user projects

# Merge .env.example — append new vars without overwriting user edits
# shellcheck source=_env_merge.sh
source "$SCRIPT_DIR/_env_merge.sh"
if [ -f "$TEMP_DIR/repo/.env.example" ]; then
  if [ "$DRY_RUN" = true ]; then
    # Check if there would be new vars
    if [ -f "$TARGET_DIR/.env.example" ]; then
      local_keys=$(grep -oE '^[A-Z_][A-Z0-9_]*=' "$TARGET_DIR/.env.example" 2>/dev/null || true)
      new_keys=""
      while IFS= read -r line; do
        if [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)= ]]; then
          key="${BASH_REMATCH[1]}"
          if ! echo "$local_keys" | grep -q "^${key}=$"; then
            new_keys="$new_keys $key"
          fi
        fi
      done < "$TEMP_DIR/repo/.env.example"
      if [ -n "$new_keys" ]; then
        CHANGES="$CHANGES  [would add] New env vars in .env.example:$new_keys\n"
      fi
    else
      CHANGES="$CHANGES  [would create] .env.example\n"
    fi
  else
    merge_env_file "$TEMP_DIR/repo/.env.example" "$TARGET_DIR/.env.example"
    if [ -f "$TARGET_DIR/.env" ]; then
      merge_env_file "$TEMP_DIR/repo/.env.example" "$TARGET_DIR/.env"
    fi
    CHANGES="$CHANGES  [merged] .env.example (new vars appended)\n"
  fi
fi

# varlock schema (.env.schema), in both modes: added when missing, as install.sh does.
# A schema that exists gets the kit's missing key blocks appended: .env above receives
# every kit key, and varlock treats a key its schema does not declare as required, so
# leaving one out is what breaks `varlock load` and `varlock run`. Each block carries
# its own @sensitive and @optional, so it keeps its meaning under the project's root
# defaults. A symlinked schema is never written through. The frozen local-source copy
# above predates the file, hence the fallback.
SCHEMA_SRC="$TEMP_DIR/repo/.env.schema"
[ -f "$SCHEMA_SRC" ] || [ -n "$LOCAL_SRC_NOTE" ] || SCHEMA_SRC="${LOCAL_SRC:+$LOCAL_SRC/.env.schema}"
if [ -n "$SCHEMA_SRC" ] && [ -f "$SCHEMA_SRC" ] && [ ! -L "$TARGET_DIR/.env.schema" ]; then
  if [ ! -e "$TARGET_DIR/.env.schema" ]; then
    if [ "$DRY_RUN" = true ]; then
      CHANGES="$CHANGES  [would create] .env.schema\n"
    else
      cp "$SCHEMA_SRC" "$TARGET_DIR/.env.schema"
      CHANGES="$CHANGES  [created] .env.schema\n"
    fi
  elif [ -f "$TARGET_DIR/.env.schema" ] && [ ! -r "$TARGET_DIR/.env.schema" ]; then
    CHANGES="$CHANGES  [skipped] .env.schema is not readable, so it was not checked for the kit's keys\n"
  elif [ -f "$TARGET_DIR/.env.schema" ]; then
    SCHEMA_ADD="$(missing_schema_blocks "$SCHEMA_SRC" "$TARGET_DIR/.env.schema")"
    if [ -n "$SCHEMA_ADD" ]; then
      SCHEMA_KEYS="$(printf '%s\n' "$SCHEMA_ADD" | grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' | tr -d '=' | tr '\n' ' ')"
      if [ ! -w "$TARGET_DIR/.env.schema" ]; then
        CHANGES="$CHANGES  [skipped] .env.schema is not writable — kit keys missing: ${SCHEMA_KEYS% }\n"
      elif [ "$DRY_RUN" = true ]; then
        CHANGES="$CHANGES  [would update] .env.schema — kit keys added: ${SCHEMA_KEYS% }\n"
      else
        end_with_newline "$TARGET_DIR/.env.schema"
        printf '%s\n' "$SCHEMA_ADD" >> "$TARGET_DIR/.env.schema"
        CHANGES="$CHANGES  [updated] .env.schema — kit keys added: ${SCHEMA_KEYS% }\n"
      fi
    fi
  fi
fi

# Instruction file (CLAUDE.md, or AGENTS.md for --agents) — don't overwrite,
# offer the upstream version for manual merge
if [ -f "$TEMP_DIR/repo/CLAUDE-solana.md" ]; then
  if [ -f "$TARGET_DIR/$INSTR_FILE" ]; then
    if ! diff -q "$TEMP_DIR/repo/CLAUDE-solana.md" "$TARGET_DIR/$INSTR_FILE" >/dev/null 2>&1; then
      if [ "$DRY_RUN" = false ]; then
        cp "$TEMP_DIR/repo/CLAUDE-solana.md" "$TARGET_DIR/$INSTR_FILE.upstream"
      fi
      CHANGES="$CHANGES  [notice] New upstream $INSTR_FILE available at $INSTR_FILE.upstream — review and merge manually\n"
    fi
  else
    if [ "$DRY_RUN" = false ]; then
      cp "$TEMP_DIR/repo/CLAUDE-solana.md" "$TARGET_DIR/$INSTR_FILE"
    fi
    CHANGES="$CHANGES  [created] $INSTR_FILE\n"
    if [ "$INSTR_FILE" = "AGENTS.md" ] && [ -f "$TARGET_DIR/CLAUDE.md" ]; then
      CHANGES="$CHANGES  [notice] --agents installs now use AGENTS.md; CLAUDE.md is no longer updated\n"
    fi
  fi
fi

GITIGNORE="$TARGET_DIR/.gitignore"

# Ignores added after an install may already exist: install.sh writes them for fresh
# installs, so without this an existing project never gets them. Appended outside the
# kit config block, since a user may have removed that block with /commit-claude-config.
# reports/ holds the pages bin/report-page.sh writes, which can hold private decisions.
# context/ holds the commands' hand-offs (/crew's stage file, /rundown --handoff with the
# record's export appended); install.sh has ignored it since 2.0.0, so a 1.x install lacks it.
# .ext-pack-sums holds the pack checksums this machine's last update left (see below).
if [ "$DRY_RUN" = false ] && [ -f "$GITIGNORE" ]; then
  PACK_SUMS_IGNORE=""
  [ "$CONFIG_NAME" != ".claude" ] || PACK_SUMS_IGNORE="$CONFIG_NAME/.ext-pack-sums"
  for ignore in ".memsearch/" "$CONFIG_NAME/worktrees/" "$CONFIG_NAME/reports/" "$CONFIG_NAME/context/" $PACK_SUMS_IGNORE; do
    # Git for Windows checks a tracked .gitignore out with CRLF: match without the CR,
    # or the line is appended a second time. Two patterns rather than `tr | grep -q`:
    # under pipefail an early match kills `tr` with SIGPIPE, and a large file then
    # reads as "not found".
    grep -qxF -e "$ignore" -e "$ignore"$'\r' "$GITIGNORE" && continue
    end_with_newline "$GITIGNORE"
    printf '%s\n' "$ignore" >> "$GITIGNORE"
    CHANGES="$CHANGES  [updated] .gitignore — $ignore added\n"
  done
fi
# Installs no longer gitignore the instruction file (CLAUDE.md, or AGENTS.md for
# --agents): Grok Build reads both and skips one that .gitignore lists, so every install
# made before that change gave Grok no house rules. Take it out of the kit's marked
# block, and only out of a terminated one: past a lost end marker the kit's lines and
# the user's cannot be told apart. A line the user wrote outside the block stays. awk
# exits 0 only when it dropped a line, so a second run writes and reports nothing.
# install.sh does the same.
if [ -f "$GITIGNORE" ] && awk -v f="$INSTR_FILE" '
    !inblk && /^# >>> solana-ai-kit config/ { inblk = 1; n = 0; print; next }
    inblk && /^# <<< solana-ai-kit config/ {
      for (i = 1; i <= n; i++) { l = buf[i]; sub(/\r$/, "", l); if (l == f) gone++; else print buf[i] }
      inblk = 0; print; next }
    inblk { buf[++n] = $0; next }
    { print }
    END { if (inblk) { for (i = 1; i <= n; i++) print buf[i] }; exit !gone }
  ' "$GITIGNORE" > "$TEMP_DIR/gitignore.unignored"; then
  if [ "$DRY_RUN" = true ]; then
    CHANGES="$CHANGES  [would update] .gitignore — $INSTR_FILE removed from the kit config block\n"
  else
    cat "$TEMP_DIR/gitignore.unignored" > "$GITIGNORE"
    CHANGES="$CHANGES  [updated] .gitignore — $INSTR_FILE removed from the kit config block\n"
  fi
fi

# Which ext/ packs this update changed: a checksum of each pack's files (name and
# content), against the list the previous update left in .ext-pack-sums. "?" when there
# is no earlier list. The safe-ai-skill block below names them. cksum, not git: a pack
# may hold a submodule's .git file whose repository is gone. Best effort: a failure here
# never stops the update, it only leaves the packs unnamed.
CHANGED_PACKS=""
EXT_PACKS="$TARGET_DIR/$CONFIG_NAME/skills/ext"
PACK_SUMS="$TARGET_DIR/$CONFIG_NAME/.ext-pack-sums"
if [ "$DRY_RUN" = false ] && [ "$CONFIG_NAME" = ".claude" ] && [ -d "$EXT_PACKS" ] && [ ! -L "$PACK_SUMS" ]; then
  NEW_SUMS="$(for d in "$EXT_PACKS"/*/; do
    [ -d "$d" ] || continue
    sum="$(cd "$d" && find . -type f ! -name .git ! -path './.git/*' | LC_ALL=C sort | tr '\n' '\0' \
      | xargs -0 cksum | cksum)" || continue
    printf '%s %s\n' "$(basename "$d")" "$(printf '%s' "$sum" | tr ' ' '-')"
  done)" || NEW_SUMS=""
  if [ -f "$PACK_SUMS" ]; then
    CHANGED_PACKS="$(printf '%s\n' "$NEW_SUMS" | grep -vxF -f "$PACK_SUMS" | awk 'NF { printf "%s ", $1 }' || true)"
  else
    CHANGED_PACKS="?"
  fi
  printf '%s\n' "$NEW_SUMS" > "$PACK_SUMS" 2>/dev/null || true
fi

POLICY_SOLANA_PLANNED=false
# A refresh keeps the project's tier: the tier: line the old copy had, else the tier
# security.json declares, read by line. In shell, so a machine without python3, where
# firewall.sh cannot run, keeps that tier through the refresh instead of the template's
# relaxed. Off, and a word safe-ai-skill does not know, leave no line: safe-ai-skill never
# goes below relaxed. The file is the template just copied, so a line edit is safe.
policy_keep_tier() {  # policy_keep_tier <the old copy's tier: line, or "">: prints the tier kept
  local t out
  t="$(printf '%s' "${1#*:}" | sed 's/#.*//' | tr -d " \t'\"" | tr '[:upper:]' '[:lower:]')"
  case "$t" in
    relaxed | medium | high | strict | autopilot | paranoid | maintainer) ;;
    *) t="$(awk '/"tier"[[:space:]]*:/{t=$0; sub(/.*"tier"[^"]*"/,"",t); sub(/".*/,"",t); print t; exit}' \
         "$TARGET_DIR/$CONFIG_NAME/security.json" 2>/dev/null)" || t="" ;;
  esac
  case "$t" in
    strict | autopilot | maintainer) t=relaxed ;;
    paranoid) t=high ;;
    relaxed | medium | high) ;;
    *) t="" ;;
  esac
  out="$(awk -v line="${t:+tier: $t}" '/^tier[[:space:]]*:/ { if (!done && line != "") print line; done = 1; next }
    { print } END { if (!done && line != "") print line }' "$TARGET_DIR/$POLICY")" \
    && printf '%s\n' "$out" > "$TARGET_DIR/$POLICY" && printf '%s' "$t" || true
}
# One report line for what `firewall.sh policy` did, or a notice for what it could not do,
# naming the tier safe-ai-skill is left with and the fix. CHANGES is printf's format, so
# each \ and % in the text is doubled.
policy_report() {  # policy_report <exit status> <its output> <set|would set>
  local line what tail why left msg
  line="$(printf '%s\n' "$2" | grep -m1 -E '^policy: ' || true)"
  if [ "$1" = 0 ]; then
    case "$line" in
      "policy: wrote "* | "policy: created "* | "policy: removed "* | "policy: would "*) ;;
      *) return 0 ;;
    esac
    what="$(printf '%s' "$line" | grep -oE 'tier: (relaxed|medium|high)|solana: on' | paste -sd, - | sed 's/,/ and /g' || true)"
    case "$what" in
      *"solana: on"*)
        POLICY_SOLANA_PLANNED=true
        tail=", the kit's settings for safe-ai-skill (solana: on turns on its Solana rules: mainnet asks, spend caps, grants)" ;;
      *) tail=", the kit's tier, for safe-ai-skill" ;;
    esac
    case "$line" in
      *remove* | *"without a tier"*)
        what="${what:+$what and }no tier: line"
        tail="$tail (the kit's tier is off: safe-ai-skill keeps its own, relaxed or above)"
        [ "$what" != "no tier: line" ] || tail=" (the kit's tier is off: safe-ai-skill keeps its own, relaxed or above)" ;;
    esac
    msg="  [$3] $POLICY: $what$tail"
  else
    case "$line" in
      "policy: WARNING: "*) why="${line#policy: WARNING: }" ;;
      *)
        if printf '%s' "$2" | grep -q 'python3 not found'; then
          why="firewall.sh needs python3, which is not installed here, so this update could not write the kit's tier into $POLICY: install python3, then run: bash $CONFIG_NAME/bin/firewall.sh policy"
        else
          why="firewall.sh policy failed ($(printf '%s' "$2" | tail -1)): run it again to write the kit's tier into $POLICY: bash $CONFIG_NAME/bin/firewall.sh policy"
        fi ;;
    esac
    left=""
    if [ -f "$TARGET_DIR/$POLICY" ]; then
      left="$(tr -d '\r' < "$TARGET_DIR/$POLICY" 2>/dev/null | grep -m1 -E "^[\"']?tier[\"']?[[:space:]]*:" \
        | sed -E "s/^[\"']?tier[\"']?[[:space:]]*:[[:space:]]*//; s/[[:space:]]*#.*//; s/[\"']//g" || true)"
    fi
    if [ -n "$left" ]; then
      left="safe-ai-skill takes tier: $left from the file as it is"
    else
      left="safe-ai-skill takes no tier from it, so it stays at its own (relaxed unless you raised it)"
    fi
    msg="  [notice] $why. $left"
  fi
  msg="$(printf '%s' "$msg" | sed 's/\\/\\\\/g; s/%/%%/g')"
  CHANGES="$CHANGES$msg\n"
}

# safe-ai-skill project policy (Claude Code installs only; its hooks don't run under
# --agents): add it when missing, refresh it while it is still a copy the kit shipped,
# and gitignore it with the kit config while that block is present. An edited policy is
# the user's and is left alone, but for its tier: line and a solana: on where it sets no
# solana, and so is a link: it points somewhere this project does not own, so /update never
# writes through one, not even to create the file. The tier: line is the kit's: firewall.sh
# writes the tier from security.json there, safe-ai-skill's own setting, so it is left out
# of the comparison and kept through a refresh (policy_keep_tier, then firewall.sh policy).
POLICY=".safe-ai-skill/policy.yaml"
POLICY_SRC="$TEMP_DIR/repo/$POLICY"
[ -f "$POLICY_SRC" ] || [ -n "$LOCAL_SRC_NOTE" ] || POLICY_SRC="${LOCAL_SRC:+$LOCAL_SRC/$POLICY}"
if [ "$CONFIG_NAME" = ".claude" ] && [ -n "$POLICY_SRC" ] && [ -f "$POLICY_SRC" ]; then
  if [ -L "$TARGET_DIR/$POLICY" ] || [ -L "$TARGET_DIR/.safe-ai-skill" ]; then
    cmp -s "$POLICY_SRC" "$TARGET_DIR/$POLICY" \
      || CHANGES="$CHANGES  [notice] $POLICY or its directory is a link, so it was left alone: /update never writes through one\n"
  elif [ ! -e "$TARGET_DIR/$POLICY" ]; then
    if [ "$DRY_RUN" = true ]; then
      POLICY_SOLANA_PLANNED=true
      CHANGES="$CHANGES  [would create] $POLICY\n"
    else
      mkdir -p "$TARGET_DIR/.safe-ai-skill" && cp "$POLICY_SRC" "$TARGET_DIR/$POLICY"
      CHANGES="$CHANGES  [created] $POLICY\n"
    fi
  elif [ ! -f "$TARGET_DIR/$POLICY" ]; then
    CHANGES="$CHANGES  [notice] $POLICY is not a regular file, so it was left alone\n"
  elif ! cmp -s "$POLICY_SRC" "$TARGET_DIR/$POLICY"; then
    # Git blob ids, CRs stripped and top-level tier: lines left out, of every version of
    # the policy in the kit's history, PR branches included, and of the file firewall.sh
    # writes where it was missing (13c3a36). A match is still kit-owned, so it takes this
    # version. tests/test_safe_ai_skill_policy.sh fails when a version is missing here.
    SHIPPED_POLICY_BLOBS="190fceae262b77cd0429aa9132c204149ecc3475 636f1003bb0228e11136f8d78c284d8ce3181eec d6d72c40dc66d94aa9c6e2178c6fea35bedf49e7 2e5f558930f7f30b4f46b061ee34c6e3e91d7afe 2dae448693aac81d0caf55fd7bab13d67ada44bf dfa45c9f2e00c2eba85847cbe09310a615de29a5 f10583ec3a5ef2c897dd2497353b93f6a539e44a e72b7f1e0e7dd1721e89d20691a3a2f8c3622a45 13c3a36a1e776caeb7098059c465669b8c6ba30b"
    pblob="$(tr -d '\r' < "$TARGET_DIR/$POLICY" | grep -vE '^tier[[:space:]]*:' | git hash-object --stdin 2>/dev/null)" || pblob=""
    sblob="$(tr -d '\r' < "$POLICY_SRC" | grep -vE '^tier[[:space:]]*:' | git hash-object --stdin 2>/dev/null)" || sblob=""
    if [ -n "$pblob" ] && [ "$pblob" = "$sblob" ]; then
      :  # The kit's current copy with another tier: line: nothing to refresh; the line is set below.
    else
      case " $SHIPPED_POLICY_BLOBS " in
        *" ${pblob:-none} "*)
          if [ "$DRY_RUN" = true ]; then
            POLICY_SOLANA_PLANNED=true
            CHANGES="$CHANGES  [would update] $POLICY (unedited copy, refreshed to this version)\n"
          else
            old_tier="$(tr -d '\r' < "$TARGET_DIR/$POLICY" | grep -m1 -E '^tier[[:space:]]*:' || true)"
            cp "$POLICY_SRC" "$TARGET_DIR/$POLICY"
            kept_tier="$(policy_keep_tier "$old_tier")"
            CHANGES="$CHANGES  [updated] $POLICY (unedited copy, refreshed to this version${kept_tier:+, keeping tier: $kept_tier})\n"
          fi ;;
        *)
          # An edited policy keeps none of what the kit's copy adds; say which settings it
          # lacks. An allow list there replaces safe-ai-skill's default one, which names the
          # env templates, varlock's .env.schema among them.
          grep -qE '^[[:space:]]*exec_install_scripts:[[:space:]]*deny' "$TARGET_DIR/$POLICY" \
            && grep -qE '^[[:space:]]*deny_read_globs:' "$TARGET_DIR/$POLICY" \
            || CHANGES="$CHANGES  [notice] $POLICY was edited, so it was kept. It lacks the kit's supply_chain.exec_install_scripts: deny or its secrets.deny_read_globs (shell history, ~/.ssh, key containers): copy them from https://github.com/solanabr/ai-kit/blob/main/$POLICY\n"
          # The kit turns safe-ai-skill's Solana rules on through this file: firewall.sh
          # policy below adds solana: on where it sets no solana, and says so. A policy that
          # sets solana either way has made its choice.
          if grep -qE '^[[:space:]]*allow_read_globs:' "$TARGET_DIR/$POLICY" && ! grep -qF '**/.env.schema' "$TARGET_DIR/$POLICY"; then
            CHANGES="$CHANGES  [notice] $POLICY sets secrets.allow_read_globs without varlock's .env.schema, which holds key names and never values: add \"**/.env.schema\" to it, or delete the list to use safe-ai-skill's default\n"
          fi ;;
      esac
    fi
  fi
  # The kit's settings in safe-ai-skill's own file: the tier security.json declares, and
  # solana: on where the file sets no solana (firewall.sh policy). Up to kit rule set 16
  # the tier lived only in security.json, which safe-ai-skill read; it reads no kit file
  # now. firewall.sh refuses a link and a file it cannot edit line by line, and says why.
  FW_SH="$TARGET_DIR/$CONFIG_NAME/bin/firewall.sh"
  if [ -f "$FW_SH" ] && [ -f "$TARGET_DIR/$CONFIG_NAME/security.json" ]; then
    fw_rc=0
    if [ "$DRY_RUN" = true ]; then
      # A missing policy is created from the template above, which has both settings.
      if [ -e "$TARGET_DIR/$POLICY" ] || [ -L "$TARGET_DIR/$POLICY" ] || [ -L "$TARGET_DIR/.safe-ai-skill" ]; then
        fw_out="$(bash "$FW_SH" policy --dry-run 2>&1)" || fw_rc=$?
        policy_report "$fw_rc" "$fw_out" "would set"
      fi
    else
      fw_out="$(bash "$FW_SH" policy 2>&1)" || fw_rc=$?
      policy_report "$fw_rc" "$fw_out" set
    fi
  fi
  # Enabled is not installed: Claude Code fetches a plugin from an external source only
  # when each user runs the install, so say so on every update until it is. An
  # unreadable install list (High's read fence) is silent. The command refreshes the kit's
  # marketplace first, as install.sh does: a copy registered before the kit listed
  # safe-ai-skill never finds it. It adds the marketplace where none is registered.
  SAS_STATE="$(sas_state)"
  case "$SAS_STATE" in
    missing)
      CHANGES="$CHANGES  [notice] safe-ai-skill is enabled but not installed, so none of its gates run. In your shell, in this directory: claude plugin marketplace update stbr || claude plugin marketplace add https://github.com/solanabr/ai-kit.git; claude plugin install safe-ai-skill@stbr --scope project\n" ;;
    installed*)
      SAS_SCOPE="$(printf '%s\n' "$SAS_STATE" | sed -n 2p)"
      SAS_SHIM="$(printf '%s\n' "$SAS_STATE" | sed -n 3p)"
      # Move the plugin to the commit this kit's stbr marketplace pins. Inside a sandboxed
      # session Claude Code's plugin dir is not writable, so on any failure print the
      # commands to run in a shell instead. A local source is a test or an offline run:
      # it calls claude only when SOLANA_AI_KIT_SAFE_AI_SKILL=1 asks, as in install.sh.
      SAS_UPDATE="claude plugin marketplace update stbr && claude plugin update safe-ai-skill@stbr --scope $SAS_SCOPE"
      # An install already at (or past) the version this kit pins needs no update, and
      # saying it "was not updated" would send the user to move a plugin that is current.
      # Versions, not commits, are compared, as for the other installs below; a record
      # without a version that parses goes on to the update as before.
      SAS_AT_PIN="$(python3 - "$(printf '%s\n' "$SAS_STATE" | sed -n 4p)" \
        "$TEMP_DIR/repo/.claude/skills/skill-registry.json" 2>/dev/null <<'PY' || true
import json, re, sys
def semver(v):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", str(v or "").strip())
    return tuple(int(x) for x in m.groups()) if m else None
have = semver(sys.argv[1])
try:
    with open(sys.argv[2], encoding="utf-8") as f:
        pin = semver([e for e in json.load(f).get("entries", []) if e.get("id") == "safe-ai-skill"][0]["version"])
except (OSError, ValueError, AttributeError, IndexError, KeyError, TypeError):
    pin = None
print("yes" if have and pin and have >= pin else "")
PY
)"
      if [ -n "$SAS_AT_PIN" ]; then
        :
      elif [ "$DRY_RUN" = true ]; then
        CHANGES="$CHANGES  [would run] $SAS_UPDATE\n"
      elif { [ -z "$LOCAL_SRC" ] || [ "${SOLANA_AI_KIT_SAFE_AI_SKILL:-}" = 1 ]; } \
          && command -v claude >/dev/null 2>&1 && (cd "$TARGET_DIR" && claude plugin marketplace update stbr \
          && claude plugin update safe-ai-skill@stbr --scope "$SAS_SCOPE") < /dev/null > "$TEMP_DIR/sas-update.log" 2>&1; then
        grep -q "already at the latest version" "$TEMP_DIR/sas-update.log" \
          || CHANGES="$CHANGES  [updated] safe-ai-skill plugin, to the version this kit pins (it loads in your next session)\n"
        # An update installs the new version in a folder of its own and records that one,
        # so the approve line below names the shim there, not the one read before it ran.
        # A record that names no shim yet keeps the earlier one, as before this re-read.
        SAS_SHIM_NOW="$(sas_state | sed -n 3p)"
        [ -z "$SAS_SHIM_NOW" ] || SAS_SHIM="$SAS_SHIM_NOW"
      else
        CHANGES="$CHANGES  [notice] safe-ai-skill was not updated to the version this kit pins. In your shell, in this directory: $SAS_UPDATE\n"
      fi
      # safe-ai-skill blocks a skill pack whose files changed since it pinned them, until
      # you approve it from a terminal: the agent may not. Name the packs this update
      # changed, against the checksums the previous update recorded. CHANGES is printed as
      # printf's format, so the shim's path has each \ and % doubled: a Windows install
      # path holds \b.
      SAS_CLI="safe-ai-skill"
      [ -z "$SAS_SHIM" ] || SAS_CLI="\"$(printf '%s' "$SAS_SHIM" | sed -e 's/\\/\\\\/g' -e 's/%/%%/g')\""
      if [ "$CHANGED_PACKS" = "?" ]; then
        CHANGES="$CHANGES  [notice] safe-ai-skill blocks a skill pack whose files changed until you approve it. If your next session start lists blocked packs, run this in your own terminal, in this directory, for each one: $SAS_CLI verify approve $CONFIG_NAME/skills/ext/<pack>\n"
      elif [ -n "$CHANGED_PACKS" ]; then
        CHANGES="$CHANGES  [notice] This update changed these skill packs, and safe-ai-skill blocks each until you approve it. Run in your own terminal, in this directory:\n"
        for pack in $CHANGED_PACKS; do
          CHANGES="$CHANGES      $SAS_CLI verify approve $CONFIG_NAME/skills/ext/$pack\n"
        done
      fi ;;
  esac
  # The other installs on this machine, each recorded for its own project: Claude Code
  # never moves one by itself, so a project the kit was updated in long ago still runs
  # the copy it got then. They are the user's to move, so this only names them.
  case "$SAS_STATE" in
    missing | installed*)
      SAS_OTHERS="$(sas_others)"
      if [ -n "$SAS_OTHERS" ]; then
        CHANGES="$CHANGES  [notice] Other safe-ai-skill installs on this machine, each for another project or for every project at user scope, are older than this kit pins, and each still runs that copy. To move them, in your shell:\n"
        while IFS= read -r line; do
          CHANGES="$CHANGES      $line\n"
        done <<SAS_EOF
$SAS_OTHERS
SAS_EOF
      fi ;;
  esac
  if [ -f "$GITIGNORE" ] && grep -qF ">>> solana-ai-kit config" "$GITIGNORE" \
    && ! sed -n '/>>> solana-ai-kit config/,/<<< solana-ai-kit config/p' "$GITIGNORE" | tr -d '\r' | grep -qxF ".safe-ai-skill/"; then
    if [ "$DRY_RUN" = true ]; then
      CHANGES="$CHANGES  [would update] .gitignore — .safe-ai-skill/ added to the kit config block\n"
    else
      awk '/^# <<< solana-ai-kit config <<</ { print ".safe-ai-skill/" } { print }' "$GITIGNORE" > "$TEMP_DIR/gitignore.tmp" \
        && cat "$TEMP_DIR/gitignore.tmp" > "$GITIGNORE" && rm -f "$TEMP_DIR/gitignore.tmp"
      CHANGES="$CHANGES  [updated] .gitignore — .safe-ai-skill/ added to the kit config block\n"
    fi
  fi
fi

# CLAUDE.local.md is created organically by Claude when needed (gitignored)

# Update submodules
# onchain-guard and egress-guard go once safe-ai-skill's Solana rules are on here, after the
# policy above: solana: on (or true, yes, 1) at the top of the project's policy or of the
# user's ~/.safe-ai-skill/policy.yaml. Where neither says so they are this project's only
# on-chain gate, so they stay, and the report says why.
solana_on_in() {  # solana_on_in <policy file>
  [ -f "$1" ] || return 1
  tr -d '\r' < "$1" 2>/dev/null \
    | grep -qiE "^[\"']?solana[\"']?[[:space:]]*:[[:space:]]*[\"']?(on|true|yes|1)[\"']?[[:space:]]*(#.*)?\$"
}
SOLANA_OFF_WHY=""
if [ "$CONFIG_NAME" = ".claude" ] || { [ -d "$TARGET_DIR/.claude" ] && [ "$TARGET_DIR/$CONFIG_NAME" -ef "$TARGET_DIR/.claude" ]; }; then
  if { [ "$DRY_RUN" = true ] && [ "$POLICY_SOLANA_PLANNED" = true ]; } \
     || solana_on_in "$TARGET_DIR/.safe-ai-skill/policy.yaml" || solana_on_in "$HOME/.safe-ai-skill/policy.yaml"; then
    :
  elif [ -f "$TARGET_DIR/.safe-ai-skill/policy.yaml" ] \
     && tr -d '\r' < "$TARGET_DIR/.safe-ai-skill/policy.yaml" | grep -qE "^[\"']?solana[\"']?[[:space:]]*:"; then
    SOLANA_OFF_WHY=".safe-ai-skill/policy.yaml sets solana to something other than on, so safe-ai-skill's Solana rules are off"
  else
    SOLANA_OFF_WHY="safe-ai-skill's Solana rules are off: .safe-ai-skill/policy.yaml does not say solana: on (see above)"
  fi
fi
SOLANA_KEPT=""
for f in $SOLANA_GUARDS; do
  if [ -n "$SOLANA_OFF_WHY" ] && [ -z "$RETIRE_WHY" ] && [ -f "$HOOKS_DST/$f" ] && [ ! -L "$HOOKS_DST/$f" ]; then
    SOLANA_KEPT="$SOLANA_KEPT $f"
    continue
  fi
  retire_hook "$f"
done
[ -z "$SOLANA_KEPT" ] || CHANGES="$CHANGES  [notice] kept $CONFIG_NAME/hooks/:$SOLANA_KEPT, still run from settings.json: $SOLANA_OFF_WHY, and these are this project's only on-chain gate. Once the policy says solana: on, run the update again and they go\n"
[ -z "$RETIRE_KEPT" ] || CHANGES="$CHANGES  [notice] kept $CONFIG_NAME/hooks/:$RETIRE_KEPT, still run from settings.json: $RETIRE_WHY, and until it runs these are the only guards here. The kit retired them for safe-ai-skill: once it is installed and enabled, run the update again (from your own shell at High) and they go\n"

if [ "$DRY_RUN" = false ]; then
  echo "Updating submodules..."
  (cd "$TARGET_DIR" && git submodule update --init --recursive 2>/dev/null) || echo "Note: Submodule update skipped" >&2
fi

echo ""
if [ "$DRY_RUN" = true ]; then
  echo "=== DRY RUN — no changes written ==="
  echo ""
fi

if [ -n "$CHANGES" ]; then
  echo "Changes:"
  printf "$CHANGES"
else
  echo "Already up to date."
fi

echo ""
echo "Update complete!"

# The standard plugins are installed by the user from inside Claude Code, so no
# install or update step can place them. Print the commands rather than assume
# an older install ever saw them. Claude Code only: an --agents install has no
# /plugin.
if [ "$CONFIG_NAME" = ".claude" ]; then
  echo ""
  echo "Standard plugins (skip any you already have):"
  echo "  /plugin marketplace add zilliztech/memsearch"
  echo "  /plugin install memsearch"
  echo "  /plugin install rust-analyzer-lsp@claude-plugins-official"
  echo "Also typescript-lsp and csharp-lsp for those languages. Install the"
  echo "language server first; memsearch needs a restart to activate."
fi
