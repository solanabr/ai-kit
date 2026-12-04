#!/usr/bin/env bash
set -euo pipefail

# Vendors safe-ai-skill's shared lists (policy/shared/: credentials.list, exfil-hosts.list,
# onchain-verbs.list and their MANIFEST) at the commit the kit pins the plugin to, into
# tests/fixtures/safe-ai-skill-shared/, with a PIN file holding that commit and the
# plugin's version there. tests/test_safe_ai_skill_lists.sh holds the copy to the pin and
# the kit's firewall rules to the lists. Run it after moving the pin.
#
#   bash tests/vendor_safe_ai_skill_lists.sh [<safe-ai-skill clone>]
#
# With a clone, the files come from `git show <pin>:<path>` there (fetch first if the
# commit is new to it); without one, from raw.githubusercontent.com at the pin.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DEST="$SCRIPT_DIR/fixtures/safe-ai-skill-shared"
CLONE="${1:-}"

PIN="$(python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))
print([p for p in m["plugins"] if p["name"] == "safe-ai-skill"][0]["source"]["sha"])' "$REPO_ROOT/.claude-plugin/marketplace.json")"
case "$PIN" in
  *[!0-9a-f]* | "") echo "vendor: no 40-hex safe-ai-skill sha in .claude-plugin/marketplace.json" >&2; exit 1 ;;
esac
[ "${#PIN}" = 40 ] || { echo "vendor: the pin is not a full commit: $PIN" >&2; exit 1; }

fetch() { # fetch <path in the safe-ai-skill repo> <output file>
  if [ -n "$CLONE" ]; then
    git -C "$CLONE" show "$PIN:$1" > "$2"
  else
    curl -fsSL "https://raw.githubusercontent.com/solanabr/safe-ai-skill/$PIN/$1" -o "$2"
  fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
for f in MANIFEST credentials.list exfil-hosts.list onchain-verbs.list; do
  fetch "policy/shared/$f" "$TMP/$f"
done
fetch "plugins/safe-ai-skill/.claude-plugin/plugin.json" "$TMP/plugin.json"
VERSION="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$TMP/plugin.json")"

# The MANIFEST's own counts and hashes, checked the way safe-ai-skill's
# scripts/check-shared-lists.sh does, so a truncated download never lands.
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }
for f in credentials.list exfil-hosts.list onchain-verbs.list; do
  want="$f $(grep -cvE '^[[:space:]]*(#|\[|$)' "$TMP/$f" || true) sha256:$(sha256 "$TMP/$f")"
  grep -qxF "$want" "$TMP/MANIFEST" || { echo "vendor: $f does not match its MANIFEST line" >&2; exit 1; }
done

mkdir -p "$DEST"
for f in MANIFEST credentials.list exfil-hosts.list onchain-verbs.list; do
  cp "$TMP/$f" "$DEST/$f"
done
printf '%s %s\n' "$PIN" "$VERSION" > "$DEST/PIN"
echo "vendored safe-ai-skill $VERSION (${PIN:0:7}) shared lists into tests/fixtures/safe-ai-skill-shared/"
