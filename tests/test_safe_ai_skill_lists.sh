#!/usr/bin/env bash
set -euo pipefail

# safe-ai-skill's shared lists, vendored at the commit the kit pins the plugin to
# (tests/fixtures/safe-ai-skill-shared/, written by tests/vendor_safe_ai_skill_lists.sh),
# and the kit's firewall rules held to them:
#   * the copy is the pinned one: its PIN names the marketplace's commit and the
#     registry's version, and every list matches its MANIFEST line;
#   * every credentials.list entry is denied by the rules a tier generates, from the
#     tier its `sb` column names up, or, for `sb never`, left to the tools that read it
#     (no Read() deny, which reaches the sandbox) and refused to `cat` at every tier,
#     unless the exceptions below say why the kit differs;
#   * exfil-hosts.list is the sandbox's deniedDomains at each tier, both ways.
# onchain-verbs.list is vendored but not compared: it is a complete spec of neither the
# plugin nor the kit's onchain-guard, which gates spellings it does not list.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/helpers.sh"

echo "[test_safe_ai_skill_lists] the kit's firewall against safe-ai-skill's shared lists"
echo ""

SHARED="$SCRIPT_DIR/fixtures/safe-ai-skill-shared"

echo "[vendored copy]"
for f in MANIFEST credentials.list exfil-hosts.list onchain-verbs.list PIN; do
  assert_file_exists "$SHARED/$f" "the vendored copy has $f"
done
[ -f "$SHARED/PIN" ] && [ -f "$SHARED/MANIFEST" ] || print_summary

PINNED="$(python3 - "$SHARED/PIN" "$REPO_ROOT/.claude-plugin/marketplace.json" "$REPO_ROOT/.claude/skills/skill-registry.json" <<'PY'
import json, sys
sha, version = open(sys.argv[1]).read().split()
market = [p for p in json.load(open(sys.argv[2]))["plugins"] if p["name"] == "safe-ai-skill"][0]["source"]["sha"]
entry = [e for e in json.load(open(sys.argv[3]))["entries"] if e["id"] == "safe-ai-skill"][0]
out = []
if sha != market:
    out.append("PIN names %s, the marketplace pins %s" % (sha[:12], market[:12]))
if sha != entry.get("commit"):
    out.append("PIN names %s, the registry records %s" % (sha[:12], str(entry.get("commit"))[:12]))
if version != entry.get("version"):
    out.append("PIN names version %s, the registry records %s" % (version, entry.get("version")))
print("; ".join(out) or "OK")
PY
)"
assert_eq "OK" "$PINNED" "the vendored lists are the pinned plugin version (run tests/vendor_safe_ai_skill_lists.sh after moving the pin)"

sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }
assert_cmd_success "head -n 1 '$SHARED/MANIFEST' | grep -qE '^contract [0-9]+\.[0-9]+\.[0-9]+\$'" "MANIFEST starts with its contract version"
for f in credentials.list exfil-hosts.list onchain-verbs.list; do
  want="$f $(grep -cvE '^[[:space:]]*(#|\[|$)' "$SHARED/$f" || true) sha256:$(sha256 "$SHARED/$f")"
  assert_cmd_success "grep -qxF '$want' '$SHARED/MANIFEST'" "$f matches its MANIFEST record count and hash"
done
if [ -n "${SAS_SRC:-}" ] && [ -d "$SAS_SRC" ]; then
  SHA="$(awk '{print $1}' "$SHARED/PIN")"
  for f in MANIFEST credentials.list exfil-hosts.list onchain-verbs.list; do
    assert_cmd_success "git -C '$SAS_SRC' show '$SHA:policy/shared/$f' | cmp -s - '$SHARED/$f'" "$f is byte for byte the one at the pin in \$SAS_SRC"
  done
fi

# Each tier, generated from this checkout into a scratch project.
WORK="$(new_tmp)" || exit 1
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/proj/.claude/bin"
cp "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/.claude/security.json" "$WORK/proj/.claude/"
cp "$REPO_ROOT/.claude/bin/firewall.sh" "$WORK/proj/.claude/bin/"
GENERATED=yes
for t in off relaxed medium high; do
  if (cd "$WORK/proj" && CLAUDE_PROJECT_DIR="$WORK/proj" bash .claude/bin/firewall.sh apply "$t") > /dev/null 2>&1; then
    cp "$WORK/proj/.claude/settings.json" "$WORK/gen.$t.json"
  else
    GENERATED=no
  fi
done
assert_eq "yes" "$GENERATED" "every tier generates"
[ "$GENERATED" = yes ] || print_summary

echo "[credentials.list]"
COVERAGE="$(python3 - "$SHARED/credentials.list" "$WORK/gen" <<'PY'
import json, re, sys
TIERS = ["off", "relaxed", "medium", "high"]
SANDBOXED = ["relaxed", "medium", "high"]
# High fences every read outside the project and the toolchain roots, its whole-home
# denyRead, so an "sb never" entry under the home directory is out of its tool there by
# that design; the check that such an entry stays readable stops at Medium.
OPEN_TIERS = ["relaxed", "medium"]
cfg = {t: json.load(open("%s.%s.json" % (sys.argv[2], t))) for t in TIERS}

# Where the kit differs from the list on purpose, by glob, with the reason.
EXCEPT = {
    "~/.config/solana/id.json": "the kit keeps the default wallet from the sandbox too, at Relaxed, Medium and High, so signing with it runs outside the sandbox",
    "~/.config/solana/": "the kit leaves the directory readable, so solana config get works, and keeps its *.json files from the sandbox at Medium and High",
    "~/.superstack/config.json": "the kit adds no rule of its own: safe-ai-skill refuses the reads, and the kit policy repeats that default",
}
# Readable in the list, denied in the kit on purpose: all of ~/.ssh is, since config can
# name a ProxyCommand.
STRICTER = {"~/.ssh/config", "~/.ssh/known_hosts", "~/.ssh/*.pub"}

def rx(glob):
    out, i = "", 0
    while i < len(glob):
        if glob.startswith("**/", i):
            out += "(?:.*/)?"; i += 3
        elif glob.startswith("/**", i) and i + 3 == len(glob):
            out += "(?:/.*)?"; i += 3
        elif glob.startswith("**", i):
            out += ".*"; i += 2
        elif glob[i] == "*":
            out += "[^/]*"; i += 1
        elif glob[i] == "?":
            out += "[^/]"; i += 1
        else:
            out += re.escape(glob[i]); i += 1
    return out

# A path the glob names. An anywhere glob (**/) is sampled under the home directory,
# where the stores it names live and where the kit anchors its rules (~/**/...).
def example(glob):
    g = glob.replace("${CLAUDE_CONFIG_DIR:-~/.claude}", "~/.claude")
    if g.startswith("**/"):
        g = "~/proj/" + g[3:]
    g = g.replace("**/", "x/").replace("*", "x")
    return g + "x" if g.endswith("/") else g

def read_denied(t, path):
    rules = [r[5:-1] for r in cfg[t]["permissions"]["deny"] if r.startswith("Read(") and r.endswith(")")]
    return any(re.fullmatch(rx(r), path) for r in rules)

def sandbox_denied(t, path):
    entries = ((cfg[t].get("sandbox") or {}).get("filesystem") or {}).get("denyRead") or []
    return any(re.fullmatch(rx(e.rstrip("/") or e) + "(?:/.*)?", path) for e in entries)

def denied(t, path):
    return read_denied(t, path) or sandbox_denied(t, path)

def cat_denied(t, path):
    rules = [r[5:-1] for r in cfg[t]["permissions"]["deny"] if r.startswith("Bash(cat ") and r.endswith(")")]
    return any(re.fullmatch(re.escape(r).replace(r"\*", ".*"), "cat " + path) for r in rules)

bad, checked = [], 0
for line in open(sys.argv[1]):
    line = line.rstrip("\n")
    if not line.strip() or line.lstrip().startswith(("#", "[")):
        continue
    cls, osname, sb, glob = line.split(" ", 3)
    path = example(glob)
    checked += 1
    if cls.startswith("!"):
        hit = [t for t in TIERS if read_denied(t, path)] + [t for t in OPEN_TIERS if sandbox_denied(t, path)]
        if hit and glob not in STRICTER:
            bad.append("%s is readable in the list, but the kit denies it at %s" % (glob, ",".join(hit)))
        continue
    if glob in EXCEPT:
        continue
    if sb == "never":
        hit = [t for t in TIERS if read_denied(t, path)] + [t for t in OPEN_TIERS if sandbox_denied(t, path)]
        if hit:
            bad.append("%s is for its own tool to read (sb never), but a kit rule denies it, which reaches the sandbox, at %s" % (glob, ",".join(sorted(set(hit)))))
        missing = [t for t in TIERS if not cat_denied(t, path)]
        if missing:
            bad.append("%s (sb never): no Bash(cat ...) deny covers it at %s" % (glob, ",".join(missing)))
        continue
    need = SANDBOXED[SANDBOXED.index(sb):]
    missing = [t for t in need if not denied(t, path)]
    if missing:
        bad.append("%s (sb %s): no Read() or sandbox deny at %s" % (glob, sb, ",".join(missing)))
print("\n".join(bad) or "OK %d" % checked)
PY
)"
assert_eq "OK" "${COVERAGE%% *}" "every credentials.list entry is denied from the tier its sb column names, or left to its tool and refused to cat"
[ "${COVERAGE%% *}" = OK ] || printf '%s\n' "$COVERAGE" | sed 's/^/      /'
assert_cmd_success "[ '${COVERAGE#OK }' -ge 60 ] 2>/dev/null" "...over the whole list (${COVERAGE#OK } entries read)"

echo "[exfil-hosts.list]"
EXFIL="$(python3 - "$SHARED/exfil-hosts.list" "$WORK/gen" <<'PY'
import json, sys
order = ["relaxed", "medium", "high"]
recs = [l.split() for l in open(sys.argv[1]) if l.strip() and not l.lstrip().startswith(("#", "["))]
bad = []
for t in order:
    have = set(((json.load(open("%s.%s.json" % (sys.argv[2], t))).get("sandbox") or {}).get("network") or {}).get("deniedDomains") or [])
    want = {h for tier, h in recs if order.index(tier) <= order.index(t)}
    if want - have:
        bad.append("%s lacks %s" % (t, ", ".join(sorted(want - have))))
    if have - want:
        bad.append("%s denies hosts the list does not have: %s" % (t, ", ".join(sorted(have - want))))
print("\n".join(bad) or "OK")
PY
)"
assert_eq "OK" "$EXFIL" "each sandboxed tier denies exactly the exfil-hosts.list hosts for that tier"

print_summary
