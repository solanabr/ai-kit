#!/bin/sh
# onchain-guard.sh — PreToolUse(Bash): gate on-chain writes, and hard-block the
# irreversible ones.
#
# Ported from the inline hook that shipped in .claude/settings.json, with three
# changes:
#
#   1. ANCHOR_PROVIDER_URL=... anchor deploy      now counts that URL beside
#      Anchor.toml's cluster, and the worst of the two decides.  `anchor deploy`
#      itself reads Anchor.toml alone (anchor-cli 1.1.2), so the variable never
#      makes a mainnet Anchor.toml devnet.
#   2. solana program deploy -C /tmp/mainnet.yml  now reads that config file.
#      -C / --config was accepted and ignored, so the gate described the
#      machine's default cluster instead of the one being deployed to.
#   3. It is headless-aware.  The old hook returned `ask` for every on-chain
#      write on every cluster, which is an unconditional failure under -p.
#      Now: devnet, testnet and localnet asks go silent with no interactive
#      user, and mainnet — or a cluster the hook cannot identify — denies
#      instead of slipping through.
#
# A write to an identified devnet, testnet or local validator spends test SOL, so Relaxed has
# nothing to ask about.  Medium and High ask on every cluster, and High denies mainnet.
#
# RPC URLs never reach the prompt text — only a cluster name, or a bare host for
# an endpoint that cannot be classified.  Private RPC URLs carry API keys.
#
# What cannot be undone is refused at every tier, Off included: --final, program-v4
# finalize, authorize --disable, anchor idl erase-authority, a burn and a close.  So is a
# transfer of SOL.  Medium and High refuse them on every cluster, with permission rules for
# the plain forms.  A rule cannot see the cluster, so Off and Relaxed carry none: there
# this hook refuses them on mainnet and on a cluster it cannot name, and leaves them alone
# on devnet, testnet and localnet.
#
# stdin: PreToolUse JSON.  Exit 0 = silent, exit 2 = blocked, stdout JSON = ask.

set -u
HOOK_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$HOOK_DIR/lib-headless.sh"

KIT_INPUT=$(cat)
# Cheap pre-filter on the raw JSON.  The last arm is a backslash-newline as JSON
# spells it: the shell deletes that pair before it reads words, so
# `sol\<newline>ana program deploy` is `solana program deploy` and must reach the
# normaliser below, which joins it.
# A quote or backslash inside a word does not hide it from bash either: `a"n"chor
# deploy` is anchor deploy (#297).  So the words are looked for in a copy without
# them as well, and the continuation in the input as it came.  A $'…' word can
# spell any of them in escapes (`$'\x61nchor'` is anchor), so it goes on (#301).
KIT_PRE="$KIT_INPUT
$(kit_unquoted "$KIT_INPUT")"
case $KIT_PRE in *"\$'"* | *solana* | *anchor* | *spl-token* | *'\\\n'*) ;; *) exit 0 ;; esac
kit_parse
[ -n "$KIT_CMD" ] || exit 0

# ---- strip wrapper binaries before matching (issue #110).
#
# The matcher-evading wrappers are denied outright by permissions (spec §2), but
# a deny there does not give this hook an opinion, and the ones spec §2 calls
# "NOT evasions" because the matcher decomposes them (nohup, time, nice,
# timeout, stdbuf, command, builtin, noglob, bare xargs) still reach this hook
# with the wrapper attached.  Since the regex below is position-anchored, every
# one of those made the gate silent — no cluster warning, and no exit 2 on the
# irreversible set, which this hook is the only thing standing in front of.
#
# The normaliser is onchain-guard.awk; its header says why it keeps its own pass
# instead of moving onto the shared tokenizer's split_cmd (#138).
if [ -f "$HOOK_DIR/lib-tokenize.awk" ] && [ -f "$HOOK_DIR/onchain-guard.awk" ]; then
  KIT_NORM=$(printf '%s\n' "$KIT_CMD" |
    awk -f "$HOOK_DIR/lib-tokenize.awk" -f "$HOOK_DIR/onchain-guard.awk" 2>/dev/null) || KIT_NORM=
else
  KIT_NORM=
fi
[ -n "$KIT_NORM" ] || KIT_NORM=$KIT_CMD

# Fail closed, like kit_size_cap and at every tier as it is: onchain-guard.awk
# prints only this marker (a control character, so no command's own text matches
# it) when the command's code strings nest deeper than the hooks can read in time.
# Refused before the verb match, so an irreversible action or a mainnet deploy in
# the unread inner code cannot pass.
if [ "$KIT_NORM" = "$(printf '\001KITDEEP')" ]; then
  kit_deny_deep
fi

# Position-anchored: the verb has to start a statement, optionally behind env
# assignments and a path prefix.  Matching the verb anywhere in the string is
# what makes a hook fire on prose about deploying.
#
# The verb is found behind the CLI's global options too (#306): clap takes them
# before the subcommand, so `solana -um transfer`, `solana --url <rpc> transfer`,
# `solana -k kp.json transfer` and `anchor --provider.cluster mainnet idl
# erase-authority` all run, and the old `solana transfer` literal saw none of them.
# GO is any run of options, each followed by any number of value words; a value word
# never starts with `-`.  The normaliser splits words on whitespace without reading
# quotes, so `-k 'my kp.json'` and `-k my\ kp.json` reach this text as `-k my kp.json`:
# one option and two value words, which a one-value GO missed (the verb went unread).
# A value word may carry `(` and `)`: `--url $(cat .rpc)` and `--provider.wallet
# $(pwd)/id.json` are option values, and a GO that stopped at the paren left the verb
# behind them unread.  `;`, `&` and `|` still end it, so it never runs into the next
# statement.
GO='( -[^[:space:];&|()]*( [^-[:space:];&|][^[:space:];&|]*)*)*'
# verbs <GO> — the gated subcommand paths, with <GO> between the words.
verbs() {
  printf '%s' "((solana|anchor)$1 program$1 (deploy|write-buffer|upgrade|extend|migrate|close|set-upgrade-authority|set-buffer-authority)|solana$1 program-v4$1 (deploy|retract|transfer-authority|finalize)|anchor$1 (deploy|upgrade|(legacy-)?idl$1 (erase-authority|set-authority))|solana$1 (transfer|pay|withdraw-stake|withdraw-from-vote-account|withdraw-from-nonce-account|close-vote-account|stake-authorize(-checked)?|vote-authorize-voter(-checked)?|vote-authorize-withdrawer(-checked)?|authorize-nonce-account)|spl-token$1 (transfer|burn|close|authorize|approve))"
}
LEAD='(^|[;&|(]|\$\()[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*([^[:space:];&|()]*/)?'
RE="$LEAD$(verbs "$GO")"'([[:space:]][^;&|]*)?([;&|)]|$)'
# One write per line.  A match consumes the separator that ends it, so with the
# statements left on one line a write right after a `;` or `|` had no separator
# left to start on and was never seen: `deploy -ud a.so; deploy --url <mainnet>
# b.so` was judged by the devnet half alone.  Breaking the line after every
# separator first gives each statement its own start.
#
# Redirections go first.  Their `&` is not a separator (`2>&1`, `>&2`, `<&0`,
# `2>&-`, `&>file`, `&>>file`, and `>|` is not a pipe), and read as one the write
# ended at the redirection: every flag after it was never seen, so `deploy a.so
# 2>&1 -um` resolved to the default cluster and `deploy a.so -ud 2>&1 --final`
# passed the irreversible check.  The redirection decides nothing here, so it is
# removed and the words either side of it stay in the one statement.  `|&` is a
# real pipe and stays a separator.
#
# A backtick is an ordinary character in this text, so a backtick substitution is part of
# the words around it and starts no statement.  The word reading below takes it out of them.
#
# The normaliser also treats `)` as a statement end and drops the space after it, so
# `--url $(cat .rpc) program deploy` reaches here as `$(cat .rpc)program deploy`; the
# space is put back before matching.
SEG=$(printf '%s\n' "$KIT_NORM" | awk '{
    gsub(/[0-9]*[<>]&[0-9]*-?/, " ")
    gsub(/&>>?/, " ")
    gsub(/>\|/, ">")
    gsub(/[;&|]/, "&\n")
    print
  }' | sed 's/)\([^[:space:];&|)]\)/) \1/g' | grep -oE "$RE") || SEG=

# FACTS — the same command read as words, in the order the shell runs it: the writes in
# it, the cluster each names, and what moves the default under one that names none
# (onchain-cluster.awk).  It sees a write the pattern above does not, such as
# `NODE_OPTIONS='-a -b' anchor deploy`, and a flag the pattern's text lost.
KIT_LF='
'
GOW=$(printf '%s' "$GO" | sed 's/\[:space:\]/ /g')
FACTS=$(printf '%s\n' "$KIT_CMD" | KIT_CWD=$KIT_CWD \
  KIT_VERBS="^$(verbs "$GOW")( |\$)" KIT_CFGSET="^(solana|anchor)$GOW config$GOW set( |\$)" \
  KIT_IRREV=" (--final|--bypass-warning)( |\$)|^solana$GOW program-v4$GOW finalize( |\$)|^spl-token.* authorize .*--disable|idl$GOW erase-authority( |\$)" \
  KIT_LOST="^(spl-token$GOW (burn|close)|solana$GOW close-vote-account)( |\$)" \
  KIT_VALUE="^solana$GOW (transfer|pay|withdraw-from-nonce-account|authorize-nonce-account)( |\$)" \
  LC_ALL=C awk -f "$HOOK_DIR/lib-tokenize.awk" -f "$HOOK_DIR/onchain-cluster.awk" 2>/dev/null) || FACTS=
case "$KIT_LF$FACTS" in *"${KIT_LF}write|"*) ;; *) [ -n "$SEG" ] || exit 0 ;; esac

TIER=$(kit_tier)
HARD="irreversible on-chain action (--final, program close --bypass-warning, program-v4 finalize, authorize --disable or anchor idl erase-authority)"

# ---- irreversible, at Medium and High: deny on every cluster, no env escape.  The user
# runs these.  `anchor idl erase-authority` sets the IDL authority to none; no instruction
# gives it back.  Read on every statement, and before the help exemption below, so no help
# word can quiet these: `solana transfer -h; anchor idl erase-authority …` and `solana
# transfer X 1; solana program deploy --final p.so` each reach this check as two statements.
# At Off and Relaxed the cluster decides, below.
case $TIER in
  medium | high)
    if printf '%s\n' "$SEG" | grep -qE -e '--final|--bypass-warning|program-v4 finalize|spl-token[^;&|]* authorize[^;&|]*--disable|idl[^;&|]* erase-authority' ||
       case "$KIT_LF$FACTS" in *"${KIT_LF}write|hard|"*) ;; *) false ;; esac; then
      kit_deny "$HARD. If the user wants it, they run it themselves outside Claude."
    fi
    ;;
esac

# ---- a help or version call sends nothing.  clap prints and exits on -h, --help, -V
# or --version, so `solana -ud transfer --help` is a read.  The exemption is narrow on
# purpose, because the normalised text above has lost what made a word an argument:
#   - the help word must sit directly after the binary (`solana --help transfer`) or
#     directly after the verb (`spl-token approve --help`), behind options of plain
#     words with at most one value each, so it cannot be an option's value;
#   - the command as written must carry no quote, backslash, `#`, `$`, backtick or
#     redirection, so the word is an argv word of that command, and not a comment
#     (`--final # --help`), a redirection target (`2> -h`), a substitution
#     (`$(: --help)`) or one piece of a quoted value (`--with-memo 'a -h b'`).
# A statement that fails either test is gated as a write, which is the safe reading.
# The test is per statement: only the help call's own line leaves SEG, so the write
# beside it (`spl-token approve --help; anchor deploy …`) is still judged below.
case $KIT_CMD in
  *[\'\"\\#\$\`\<\>]*) ;;
  *)
    GO1='( -[A-Za-z0-9][A-Za-z0-9._:/=-]*( [A-Za-z0-9._:/][A-Za-z0-9._:/=-]*)?)*'
    HW='(-h|--help|-V|--version)([[:space:];&|)]|$)'
    HRE="^$LEAD((solana|anchor|spl-token) $HW|$(verbs "$GO1") $HW)"
    SEG=$(printf '%s\n' "$SEG" | grep -vE "$HRE") || SEG=
    case "$KIT_LF$FACTS" in *"${KIT_LF}write|"*) ;; *) [ -n "$SEG" ] || exit 0 ;; esac
    ;;
esac

# ---- the cluster of each write.
#
# A write goes where its own flags say, else where anchor or the solana CLI finds its
# default.  The facts are walked in order, with the directory and the default as they stand
# at each write.  Every cluster a write may reach is a candidate, `class|source|cluster`,
# with the cluster empty for one nothing names and `?why` for one this hook cannot tell,
# and the worst candidate of a class decides for it.  CLASS is the write's: at Medium and
# High one for all, and below them `lost` for what cannot be undone and `value` for the
# rest of what a permission rule refuses at Medium and High.
CANDS= CLASS=
add() { CANDS="$CANDS$KIT_LF$CLASS|$1"; }
# class <class> — CLASS for a write of that kind at this tier.
class() {
  case $TIER$1 in
    offhard | relaxedhard | offlost | relaxedlost) CLASS=lost ;;
    offvalue | relaxedvalue) CLASS=value ;;
    *) CLASS= ;;
  esac
}
# union <lines> <lines> — U, the lines of both, each once.
union() {
  U=$1
  while IFS= read -r _l; do
    case "$KIT_LF$U$KIT_LF" in *"$KIT_LF$_l$KIT_LF"*) ;; *) U="$U$KIT_LF$_l" ;; esac
  done <<LINES
$2
LINES
}
# holder <dir> <name> — the nearest directory at or above dir that has an entry <name>.
holder() {
  _d=$(CDPATH= cd -- "$1" 2>/dev/null && pwd -P) || return 1
  while :; do
    if [ -e "$_d/$2" ]; then printf '%s' "$_d"; return 0; fi
    case $_d in '' | /) return 1 ;; esac
    _d=${_d%/*}; [ -n "$_d" ] || _d=/
  done
}

# cfg_url <config.yml> — its json_rpc_url, or nothing.  For a machine without the solana
# CLI only: the CLI takes mainnet-beta when it cannot load the file whole, so this reads
# just the plain shape `solana config set` writes, with the three keys it requires.
cfg_url() {
  [ -f "$1" ] && [ -r "$1" ] || return 0
  awk '
    /^json_rpc_url:/ { url++; v = $0; next }
    /^websocket_url:/ { ws++; next }
    /^keypair_path:/ { kp++; next }
    /^(---)?[ \t]*(#.*)?$/ || /^(commitment|address_labels):/ || /^[ \t]+[^ \t]/ { next }
    { bad = 1 }
    END {
      if (bad || url != 1 || ws != 1 || kp != 1) exit
      sub(/^[^:]*:[ \t]*/, "", v); sub(/[ \t]+$/, "", v); gsub(/^["\047]|["\047]$/, "", v); print v
    }' "$1" 2>/dev/null
}
# cli_url [config file] — the RPC URL the solana CLI uses, from the CLI itself: a file it
# cannot parse makes it use mainnet-beta without a word, and only it knows which those are.
cli_url() {
  if command -v solana >/dev/null 2>&1; then
    _u=$(solana config get json_rpc_url ${1:+-C "$1"} 2>/dev/null | awk '{print $NF}')
    if [ -n "$_u" ]; then printf '%s' "$_u"; return 0; fi
  fi
  cfg_url "${1:-$HOME/.config/solana/cli/config.yml}"
}

# The default the solana CLI takes: DEF holds its candidates, `@` standing for the config
# as it is now, read once and only when a write needs it.
DEF=@ DEFWAS= CLINOW=
add_cli() {
  while IFS= read -r _l; do
    if [ "$_l" = @ ]; then
      [ -n "$CLINOW" ] || CLINOW="solana config|$(cli_url)"
      _l=$CLINOW
    fi
    add "$_l"
  done <<LINES
$DEF
LINES
  add_lines "$LOOSE"
}
add_lines() {
  [ -n "$1" ] || return 0
  while IFS= read -r _l; do [ -z "$_l" ] || add "$_l"; done <<LINES
$1
LINES
}

# add_config <path> — the cluster of a write that names a -C file.  The CLI takes
# mainnet-beta for a file that is not there.  A path that is no regular file is not opened.
CFGSEEN=
add_config() {
  case $1 in '?') add 'solana config file|?url'; return 0 ;; esac
  while IFS= read -r _b; do
    case $1 in /*) _f=$1 ;; *) _f=$_b/$1 ;; esac
    case "$CFGSEEN" in
      *"$KIT_LF$_f	"*) _u=${CFGSEEN#*"$KIT_LF$_f	"}; _u=${_u%%"$KIT_LF"*} ;;
      *)
        if [ -f "$_f" ]; then _u=$(cli_url "$_f")
        elif [ -e "$_f" ]; then _u='?url'
        else _u=mainnet-beta; fi
        CFGSEEN="$CFGSEEN$KIT_LF$_f	$_u$KIT_LF"
        ;;
    esac
    add "solana config file|$_u"
  done <<LINES
$DIRS
LINES
  case $1 in /*) ;; *) [ -z "$DOUBT" ] || add 'solana config file|?dir' ;; esac
  [ -z "$SETS" ] || add_lines "$SETS"
}

# toml_clusters <file> — every `cluster` key's value in it, whichever table holds it, and
# `?url` for one that is not a plain string.  anchor reads [provider]'s alone, but an
# unrelated key can stand first in the file, and the table can be written inline.
toml_clusters() {
  LC_ALL=C awk '
    /\\[uU]/ { print "?url"; next }
    {
      out = ""; q = ""; n = 0
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (q != "") {
          if (c != q) S[n] = S[n] c
          else { q = ""; out = out (S[n] == "cluster" ? S[n] : "\002" n "\003") }
        } else if (c == "#") break
        else if (c == "\"" || c == "\047") { q = c; S[++n] = "" }
        else out = out c
      }
      while (match(out, /(^|[^A-Za-z0-9_-])cluster[ \t]*=[ \t]*/)) {
        out = substr(out, RSTART + RLENGTH)
        if (match(out, /^\002[0-9]+\003/)) print S[substr(out, 2, RLENGTH - 2)]
        else print "?url"
      }
    }' "$1" 2>/dev/null
}

# add_anchor — the cluster of an anchor write that names none: the Anchor.toml nearest at
# or above its directory, or the solana CLI config where there is none.  `anchor deploy`
# does not read ANCHOR_PROVIDER_URL (anchor-cli 1.1.2), though the scripts anchor runs do:
# a mainnet one counts here, and no value of it replaces the file's.
ADFOR= AD=
add_anchor() {
  if [ "$ADFOR" != "=$DIRS" ]; then
    ADFOR="=$DIRS" AD= _seen=$KIT_LF _none=
    while IFS= read -r _b; do
      _f=$(holder "$_b" Anchor.toml) || { _none=1; continue; }
      case $_seen in *"$KIT_LF$_f$KIT_LF"*) continue ;; esac
      _seen=$_seen$_f$KIT_LF
      _u=$(toml_clusters "$_f/Anchor.toml")
      AD="$AD$KIT_LF$(printf '%s\n' "$_u" | sed 's/^/Anchor.toml|/')"
    done <<LINES
$DIRS
LINES
    [ -z "$_none" ] || AD="$AD$KIT_LF@"
  fi
  case "$KIT_LF$AD$KIT_LF" in *"$KIT_LF@$KIT_LF"*) add_cli ;; esac
  while IFS= read -r _l; do case $_l in '' | @) ;; *) add "$_l" ;; esac; done <<LINES
$AD
LINES
  add_lines "$ADDED"
  add_lines "$LOOSE"
  case ${ANCHOR_PROVIDER_URL-} in m | *mainnet*) add 'ANCHOR_PROVIDER_URL|mainnet' ;; esac
  [ -z "$DOUBT" ] || add 'Anchor.toml|?dir'
}

# DIRS holds the directories a write may run in, SEEN every one the command has been in.
# DOUBT is set when there may be one this hook cannot follow: an expansion, `cd -` with
# nothing before it, or a directory that is not there yet.
DIRS=$KIT_CWD DOUBT= STACK= PREV= WAS= MOVES=0
# An MCP server runs code in its own directory, the project's, and not the session's.
if [ -n "${KIT_MCP-}" ] && [ -n "${CLAUDE_PROJECT_DIR-}" ]; then union "$DIRS" "$CLAUDE_PROJECT_DIR"; DIRS=$U; fi
SEEN=$DIRS EVER= ADDED= LOOSE= SETS=
RS=$(printf '\036')
# moved <how> <dir> — a `cd`.
moved() {
  MOVES=$((MOVES + 1))
  _new=
  [ "$2" = '?' ] || [ "$MOVES" -gt 32 ] || while IFS= read -r _b; do
    case $2 in
      '?git'*) _d=$(holder "$_b" .git) && _d=$(CDPATH= cd -- "$_d${2#'?git'}" 2>/dev/null && pwd -P) || continue ;;
      /*) _d=$(CDPATH= cd -- "$2" 2>/dev/null && pwd -P) || break ;;
      *) _d=$(CDPATH= cd -- "$_b/$2" 2>/dev/null && pwd -P) || continue ;;
    esac
    if [ -n "$_new" ]; then union "$_new" "$_d"; _new=$U; else _new=$_d; fi
  done <<LINES
$DIRS
LINES
  if [ -z "$_new" ]; then DOUBT=1 EVER=1; return 0; fi
  PREV="$DOUBT$RS$DIRS"
  [ "$1" != and ] || [ -n "$WAS" ] || WAS=$DIRS
  if [ "$1" = maybe ]; then union "$DIRS" "$_new"; DIRS=$U
  else
    DIRS=$_new
    case $2 in /* | '?git'*) DOUBT= ;; esac
  fi
  union "$SEEN" "$_new"; SEEN=$U
}

# One fact a line, in order: what it changes, or the clusters of a write.
WRITES=0
while IFS= read -r f; do
  kind=${f%%|*}; f=${f#*|}; note=${f%%|*}; v=${f#*|}
  case $kind in
    write) WRITES=$((WRITES + 1)); class "$note" ;;
    url) add "$note|$v" ;;
    cli) add_cli ;;
    anchor) add_anchor ;;
    config) [ -z "$note" ] || DOUBT=1 EVER=1; add_config "$v" ;;
    cd) moved "$note" "$v" ;;
    back) if [ -n "$PREV" ]; then f=$PREV; PREV="$DOUBT$RS$DIRS"; DOUBT=${f%%"$RS"*}; DIRS=${f#*"$RS"}; else DOUBT=1 EVER=1; fi ;;
    open) STACK="$DOUBT$RS$DIRS$RS$STACK" ;;
    close)
      case $STACK in
        *"$RS"*"$RS"*) DOUBT=${STACK%%"$RS"*}; STACK=${STACK#*"$RS"}; DIRS=${STACK%%"$RS"*}; STACK=${STACK#*"$RS"} ;;
      esac
      ;;
    set) DEFWAS=$DEF DEF="solana config set|$v" ;;
    setc) SETS="$SETS${KIT_LF}solana config set|$v" ;;
    seq)
      if [ -n "$DEFWAS" ]; then union "$DEFWAS" "$DEF"; DEF=$U DEFWAS=; fi
      if [ -n "$WAS" ]; then union "$WAS" "$DIRS"; DIRS=$U WAS=; fi
      ;;
    home) DEF='solana config|?home' ;;
    toml) ADDED="$ADDED${KIT_LF}anchor config set|$v" ;;
    provider) ADDED="$ADDED${KIT_LF}ANCHOR_PROVIDER_URL|$v" ;;
    loose) LOOSE="$LOOSE${KIT_LF}a flag kept in a variable|$v" ;;
    file) if [ "$v" = cli ]; then DEF="$DEF${KIT_LF}solana config|?file"; else ADDED="$ADDED${KIT_LF}Anchor.toml|?file"; fi ;;
  esac
done <<EOF
$FACTS
EOF

# The matched text names clusters too, and every flag in it counts: the reading above is
# the closer one, so this one only adds.  Which repeat a CLI honours is its parser's
# business, so `--provider.cluster devnet --provider.cluster mainnet` is judged by the
# worst.  Where the words showed no write at all, as in a language this hook does not read,
# the text is all there is, and the defaults count for it as well.
LESS=; [ "$WRITES" -gt 0 ] || LESS=1
DIRS=$SEEN DOUBT=$EVER
while IFS= read -r s; do
  [ -n "$s" ] || continue
  named= prev= prog= inq=
  case " $s " in
    *--final* | *--bypass-warning* | *' program-v4 '*finalize* | *'spl-token'*' authorize'*--disable* | *'idl'*' erase-authority'*) class hard ;;
    *spl-token*' burn '* | *spl-token*' close '* | *' close-vote-account '*) class lost ;;
    *solana*' transfer '* | *solana*' pay '* | *' withdraw-from-nonce-account '* | *' authorize-nonce-account '*) class value ;;
    *) class '' ;;
  esac
  set -f
  for w in $s; do
    # A word of a comment or of a longer quoted one names nothing, unless it is all there is.
    case $w in '#'*) [ -n "$LESS" ] || break ;; esac
    f=$w n=$inq
    while :; do case $f in *[\"\']*) f=${f#*[\"\']}; if [ -n "$n" ]; then n=; else n=1; fi ;; *) break ;; esac; done
    if [ -n "$inq" ] && [ -z "$LESS" ]; then inq=$n prev=; continue; fi
    inq=$n
    case $w in
      *[\"\'\`\;\&\|\(\)]*)
        while :; do case $w in *[\"\'\`]*) w=${w%%[\"\'\`]*}${w#*[\"\'\`]} ;; *) break ;; esac; done
        while :; do case $w in *[\;\&\|\)]) w=${w%?} ;; *) break ;; esac; done
        ;;
    esac
    [ -n "$prog" ] || case ${w##*[/(]} in solana | anchor | spl-token) prog=${w##*[/(]} ;; esac
    f=
    case $prev in --url | -u | --provider.cluster) f=$w ;; esac
    case $w in
      --url=* | --provider.cluster=*) f=${w#*=} ;;
      # Any other long option. Must precede -u?* or --upgrade-authority reads as
      # `-u pgrade-authority`, which is how the inline hook mislabelled it.
      --*) ;;
      -u?*) f=${w#-u} ;;
      -C* ) [ -z "$LESS" ] || { named=1; add 'solana config file|?url'; } ;;
    esac
    prev=$w
    case $f in
      '') ;;
      *\$*) [ -z "$LESS" ] || { named=1; add 'command flag|?url'; } ;;
      *) named=1; add "command flag|$f" ;;
    esac
  done
  set +f
  if [ -n "$LESS" ] && [ -z "$named" ]; then
    case $prog in anchor) add_anchor ;; *) add_cli ;; esac
  fi
done <<EOF
$SEG
EOF

# ---- the verdict.  4 mainnet, 3 a cluster nothing above could name, 2 devnet or testnet,
# 1 localnet.  A command is approved or refused whole, so a devnet deploy beside a mainnet
# one is a mainnet command.  A word reading that died part way, which does not end in `ok`,
# leaves clusters nobody read.
case "$KIT_LF$FACTS" in
  *"${KIT_LF}ok") ;;
  *) for CLASS in lost value ''; do case "$CANDS" in *"$KIT_LF$CLASS|"*) add '|?' ;; esac; done ;;
esac
JUDGED=$(printf '%s\n' "$CANDS" | KIT_JUDGE=1 LC_ALL=C awk -f "$HOOK_DIR/lib-tokenize.awk" -f "$HOOK_DIR/onchain-cluster.awk" 2>/dev/null) || JUDGED=
# worst <class> — LEVEL and WMSG for it: 0 when the command has no such write.
worst() {
  LEVEL=0 SRC= NAME= why=
  case "$CANDS" in *"$KIT_LF$1|"*) LEVEL=3 NAME='?' ;; esac
  while IFS= read -r _l; do
    case $_l in
      "$1|"[1-4]"|"*) _l=${_l#*|}; LEVEL=${_l%%|*}; _l=${_l#*|}; SRC=${_l%%|*}; NAME=${_l#*|} ;;
    esac
  done <<LINES
$JUDGED
LINES
  case $LEVEL in
    4)
      WMSG="MAINNET (from $SRC): spends real SOL or changes a live program. Approve only if the user asked for mainnet."
      WHERE="on MAINNET (from $SRC)."
      ;;
    3)
      WHERE="on a cluster that may be mainnet${SRC:+ (from $SRC)}. On devnet, testnet or localnet it runs: name the cluster in the command."
      case $NAME in
        '') WMSG="On-chain write to an unknown cluster (no --url, -C config, Anchor.toml or solana config found). Check the target before approving." ;;
        '?home') why="this command sets HOME, so the solana CLI reads another config. Name the cluster with --url." ;;
        '?dir') why="this command changes to a directory this hook cannot follow. Name the cluster with --url or --provider.cluster." ;;
        '?file') why="this command also writes the file that names it. Run the write on its own, or name the cluster with --url or --provider.cluster." ;;
        '?args') why="its arguments come from \"\$@\". Run the write on its own, with its arguments." ;;
        '?url') why="its name is not spelled out. Write the cluster or its URL in the command." ;;
        '?') why="this hook could not read the command in full. Run the write on its own." ;;
        *) WMSG="On-chain write to the RPC host $NAME (from $SRC). That host is not a known Solana cluster endpoint, so it may well be mainnet — check before approving." ;;
      esac
      if [ -n "$why" ]; then
        WMSG="On-chain write to a cluster this hook cannot tell${SRC:+ (from $SRC)}: $why It may well be mainnet."
        WHERE="on a cluster this hook cannot tell${SRC:+ (from $SRC)}: $why"
      fi
      ;;
    *) WMSG="On-chain write to $NAME (from $SRC)." ;;
  esac
}

# Off and Relaxed: what cannot be undone is refused on mainnet, and where the cluster is
# not known, with no env escape.  So is a transfer of SOL, except in a headless run that
# sets CONFIRM_MAINNET=1, as other mainnet writes are.  On a test cluster neither is a matter
# for this hook.
case $TIER in
  off | relaxed)
    worst lost
    [ "$LEVEL" -lt 3 ] ||
      kit_deny "$HARD, burn or close $WHERE If the user wants it, they run it themselves outside Claude."
    worst value
    [ "$LEVEL" -lt 3 ] || { kit_known_headless && kit_confirmed mainnet; } ||
      kit_deny "transfer of SOL, or of a nonce account's funds or authority, $WHERE If the user wants it, they run it themselves outside Claude."
    [ "$TIER" = "relaxed" ] || exit 0
    ;;
esac

worst ''
case $LEVEL in
  4)
    if [ "$TIER" = "high" ]; then
      kit_deny "$WMSG At the High firewall tier mainnet writes are denied; drop to Medium or run it yourself."
    fi
    kit_gate mainnet "$WMSG"
    ;;
  3)
    # A cluster nobody could name.  Interactive, an ask.  Known to be headless, the
    # ask would go silent and the write would run on what may well be mainnet, so
    # it takes mainnet's path: denied at High, below High unless CONFIRM_MAINNET=1
    # (#307).  When headless cannot be established, kit_gate asks — which a real
    # headless run treats as a refusal, so it never runs unprompted either.
    if [ "$TIER" = "high" ] && kit_known_headless; then
      kit_deny "$WMSG At the High firewall tier a write to a cluster that may be mainnet is denied with no interactive user; drop to Medium or run it yourself."
    fi
    kit_gate mainnet "$WMSG"
    ;;
  # Devnet, testnet or a local validator: test SOL, so day-to-day work, and Relaxed says
  # nothing.  Medium and High ask.
  1 | 2) [ "$TIER" = "relaxed" ] || kit_ask "$WMSG" ;;
esac
exit 0
