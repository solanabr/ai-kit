# onchain-cluster.awk — the on-chain writes in a command, and what it says about the
# cluster of each.
#
#   LC_ALL=C awk -f lib-tokenize.awk -f onchain-cluster.awk              the facts
#   KIT_JUDGE=1 LC_ALL=C awk -f lib-tokenize.awk -f onchain-cluster.awk  the worst cluster
#
# onchain-guard.sh matches a write with a pattern over text whose quotes are gone, and
# read that text for the cluster as well.  So `--with-memo "rent & food" -um` ended at
# the `&` and lost its mainnet flag, `--with-memo "paid -ud"` read as a devnet flag, and
# `-vum` as no flag at all.  This file reads the same command as words, the way the CLI
# gets them, and in the order the shell runs it, since a `cd`, a `solana config set` or an
# edit to Anchor.toml moves the cluster of what follows.
#
# stdin: raw command text.  stdout: facts in order, `kind|note|value`, then `ok`, so a
# caller can tell "nothing found" from an awk that died part way.
#   write|<class>|          an on-chain write; the lines after it are its clusters.  <class>
#                           is `hard` for --final and what onchain-guard.sh lists with it,
#                           `lost` for a burn or a close, `value` for a transfer or a nonce
#                           account's funds or authority, and empty for the rest
#   url|<source>|<cluster>  a cluster it names: `?url` for one it does not spell out,
#                           `?args` when its arguments come from "$@"
#   config||<path>          the -C/--config file it names
#   cli||, anchor||         it names none: the solana config, or Anchor.toml, decides
#   open||, close||         a subshell begins and ends, and what it changed ends with it:
#                           `( … )`, `$(…)`, and the code of a `sh -c`
#   cd|<how>|<dir>          it changes directory: `?` when the text does not say where,
#                           `?git` and `?git/dir` for the repository's top level and under
#                           it.  <how> is `maybe` for one that may not run, `and` for one
#                           behind a `&&`
#   back||                  `cd -` or popd
#   set||<cluster>          `solana config set` writes this URL, and setc|| the same to the
#                           file a -C names
#   seq||                   the `&&` chain is over: what follows runs if it failed, too
#   home||                  HOME is set, so the solana CLI reads another config
#   toml||<cluster>         `anchor config set` writes this cluster to Anchor.toml
#   provider||mainnet       ANCHOR_PROVIDER_URL is set to mainnet.  Another value is no
#                           fact: `anchor deploy` does not read the variable
#   file||anchor, file||cli it writes Anchor.toml, or the solana CLI config
#   loose||<cluster>        a cluster flag kept in a variable or an array for later

# The hosts that serve one test cluster and nothing else, matched whole.  Add a devnet or
# testnet RPC provider's host here (docs/firewall.md, "Adding a devnet or testnet RPC provider").
BEGIN {
  DEVNET_HOSTS = "api.devnet.solana.com devnet.helius-rpc.com"
  TESTNET_HOSTS = "api.testnet.solana.com"
  LOCAL_HOSTS = "localhost 127.0.0.1 ::1 0.0.0.0"
}
# among — h is one of the hosts in list.
function among(h, list) { return index(" " list " ", " " h " ") }

function kit_wrapper(b) { return (is_wrapper(b) || is_shell(b) || b == "ash") }
# As in onchain-guard.awk: the string an interpreter runs is read as a command.
function hd_interp_line(w, l) { gsub(/["\047]/, "", l); gsub(/[][,]/, " ", l); return l }

function fact(kind, note, val) { print kind "|" note "|" val }

# ---------------------------------------------------------------- the text

# lift — s from i as the shell reads it, up to the `)` that closes it when inner is set:
# without comments, and with one word, $__X<n>__, where a `$(…)`, a `…` or a `<(…)` stood,
# so the words behind one stay in the command.  split_cmd makes it a stage of its own, and
# `solana transfer "$(cat to | head -1)" 1 -um` lost its flag.  What stood there is
# BODY[n].  Parentheses and `&&` `||` become statements of their own, for walk().
function lift(s, i, inner,   out, L, c, c2, q, p, j, b, K) {
  out = ""; L = length(s); q = 0; p = "\n"; K = ""
  for (; i <= L; i++) {
    c = substr(s, i, 1); c2 = substr(s, i, 2)
    if (c == "\\") { out = out c2; i++; p = "x"; continue }
    if (c2 == "$(" || (!q && (c2 == "<(" || c2 == ">("))) {
      b = lift(s, i + 2, 1); BODY[++NB] = b; i = LEND; out = out "$__X" NB "__"; p = "x"; continue
    }
    if (c == "`") {
      j = kit_bt_end(s, i); b = lift(kit_bt_body(substr(s, i + 1, j - i - 1)), 1, 0)
      BODY[++NB] = b; i = j; out = out "$__X" NB "__"; p = "x"; continue
    }
    if (c == "\"") { q = !q; out = out c; p = "x"; continue }
    if (q) { out = out c; continue }
    if (c2 == "$" SQ) { kit_ansi_end(s, i + 1); out = out substr(s, i, KA_END - i + 1); i = KA_END; p = "x"; continue }
    if (c == SQ) {
      j = index(substr(s, i + 1), SQ); if (!j) j = L - i
      out = out substr(s, i, j + 1); i += j; p = "x"; continue
    }
    if (c == "#" && index(" \t\n;&|()", p)) {
      j = index(substr(s, i), "\n"); if (!j) { i = L; break }
      i += j - 2; continue
    }
    if (c == "(") {
      # NAME=( … ) is an array's words, not a subshell.
      if (p == "=") { K = K "a"; out = out "\001" ARR "\001" } else { K = K "g"; out = out "\001" OPEN "\001" }
      p = c; continue
    }
    if (c == ")") {
      if (K == "" && inner) { LEND = i; return out }
      out = out "\001" ((K ~ /a$/) ? "" : CLOSE "\001"); K = substr(K, 1, length(K) - 1); p = c; continue
    }
    if (c2 == "&&" || c2 == "||") { out = out "\001" ((c == "&") ? AND : OR) "\001"; i++; p = c; continue }
    out = out c; p = c
  }
  LEND = i; return out
}

# ---------------------------------------------------------------- words

# expand — w with each variable the command itself set to plain text, once, read as its
# value, $HOME, $PWD and $CLAUDE_PROJECT_DIR as the hook's own, which the shell shares, and
# `$(pwd)` and `$(git rev-parse --show-toplevel)` as what they print.
function expand(w,   o, v) {
  o = ""
  while (match(w, /\$__X[0-9]+__/)) {
    v = BODY[substr(w, RSTART + 4, RLENGTH - 6) + 0]; gsub(/^[ \t\n]+|[ \t\n]+$/, "", v)
    v = (v == "git rev-parse --show-toplevel") ? "?git" : (v == "pwd" && !MOVED) ? ENVIRON["KIT_CWD"] : ""
    if (v == "") return o w
    o = o substr(w, 1, RSTART - 1) v; w = substr(w, RSTART + RLENGTH)
  }
  w = o w; o = ""
  while (match(w, /\$([A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\})/)) {
    v = substr(w, RSTART + 1, RLENGTH - 1); gsub(/[{}]/, "", v)
    if (v in VAR) v = VAR[v]
    else if (v == "HOME" || v == "CLAUDE_PROJECT_DIR") v = ENVIRON[v]
    else v = (v == "PWD" && !MOVED) ? ENVIRON["KIT_CWD"] : ""
    if (v == "") return o w
    o = o substr(w, 1, RSTART - 1) v; w = substr(w, RSTART + RLENGTH)
  }
  return o w
}
# cluster — a cluster word the gate can classify, or `?url` for one it cannot read: an
# expansion, an escape, or a character that ends the host early for a URL parser and not
# for this one.  Only the scheme and the host of a URL are kept, so an API key behind the
# host is never passed on, and one in a variable there, `…/?api-key=$KEY`, changes nothing.
# Mainnet anywhere in the word is mainnet, whatever is around it.
function cluster(w,   x) {
  w = tolower(expand(unmark(w))); sub(/^=/, "", w)
  if (index(w, "mainnet")) return "mainnet"
  if (match(w, /^[a-z][a-z0-9+.-]*:\/\/[^\/?]*[\/?]/)) w = substr(w, 1, RLENGTH - 1)
  x = w; gsub(/[][]/, "", x)
  return (x == "" || x ~ /[^a-z0-9:\/._=%~@-]/) ? "?url" : w
}
# path — a file or directory word, or `?` for one the shell builds.  Only an unquoted `~`
# at its start is the home directory: `--config=~/x` and "~/x" reach the program as written.
function path(w, quoted) {
  w = expand(unmark(w))
  if (!quoted && w ~ /^~(\/|$)/) w = ENVIRON["HOME"] substr(w, 2)
  if (w == "" || w ~ /[$`*{|\n]/ || index(w, "[")) return "?"
  return (w !~ /\?/ || w ~ /^\?git(\/[^?]*)?$/) ? w : "?"
}
# family — the CLI a word names, `~/.avm/bin/anchor-1.1.2` and "$SOLANA" included.
function family(w) {
  w = base(expand(unmark(w))); sub(/-v?[0-9][0-9.]*$/, "", w)
  return (w == "solana" || w == "spl-token" || w == "anchor") ? w : ""
}

# cflags — the cluster flags in T[i..n], up to a `--` unless all is set: U from -u and
# --url, P from --provider.cluster, C from -C and --config, with CQ set for a quoted or
# attached one.  clap takes boolean shorts in front of one with a value: -vum is -v -u m.
function cflags(T, Q, i, n, all,   w, v, k) {
  NU = NP = NC = 0
  for (; i <= n; i++) {
    w = T[i]; k = 1
    if (w == "--" && !all) return
    if (w ~ /^--(url|cluster|provider\.cluster|config)(=|$)/) {
      if (w ~ /=/) { v = w; sub(/^[^=]*=/, "", v); sub(/=.*$/, "", w) } else { v = (i < n) ? T[++i] : ""; k = Q[i] }
      if (w == "--config") { C[++NC] = v; CQ[NC] = k }
      else if (w == "--provider.cluster") P[++NP] = v
      else U[++NU] = v
    } else if (w ~ /^-[vhV]*[uC]/) {
      v = w; sub(/^-[vhV]*/, "", v); w = substr(v, 1, 1); v = substr(v, 2)
      if (v == "") { v = (i < n) ? T[++i] : ""; k = Q[i] }
      if (w == "u") U[++NU] = v; else { C[++NC] = v; CQ[NC] = k }
    }
  }
}
# loose — `C="--url mainnet-beta"; solana transfer X 1 $C`, or the same in an array.
function loose(T, i, n,   k, Q) {
  cflags(T, Q, i, n, 1)
  for (k = 1; k <= NU; k++) fact("loose", "", cluster(U[k]))
  for (k = 1; k <= NP; k++) fact("loose", "", cluster(P[k]))
  if (NC) fact("loose", "", "?url")
}

# assigned — what one NAME=value word changes for the writes after it.  A name the command
# sets twice, or builds, stands for nothing this file can read.
function assigned(w,   v, x, n, W, name) {
  v = w; sub(/^[^=]*=/, "", v); name = w; sub(/\+?=.*$/, "", name)
  # Looked up before VAR[name] is assigned: mawk creates the element first, and then every
  # name is in VAR.
  x = (name in VAR || w ~ /^[A-Za-z0-9_]*\+=/) ? "" : expand(unmark(v))
  VAR[name] = (x ~ /[$`]/) ? "" : x
  if (name == "HOME" || name == "XDG_CONFIG_HOME") fact("home", "", "")
  else if (name == "ANCHOR_PROVIDER_URL") { if (cluster(v) ~ /^m/) fact("provider", "", "mainnet") }
  else if (v ~ /(^|[ \t])-/) { n = split(v, W, /[ \t]+/); loose(W, 1, n) }
}

# edits — does command c, its words in T[ci..n], write or remove a file whose name ends as
# re says: by a redirection, or as a program that edits, copies or checks out what it names?
# Code an interpreter runs names the file inside a longer word.
function edits(c, T, ci, n, re,   i, w, any) {
  for (i = 1; i <= n; i++) if (T[i] ~ /^([0-9]+|&)?(>>|>\||<>|>)/ && T[i] !~ /^[0-9]*>&[0-9-]/) {
    w = T[i]; sub(/^([0-9]+|&)?(>>|>\||<>|>)/, "", w); if (w == "" && i < n) w = T[i + 1]
    if (expand(unmark(w)) ~ (re "$")) return 1
  }
  if (c ~ /^(sed|gsed|awk|gawk|perl)$/ && tested(T, ci, n)) return 0
  if (c ~ /^(sed|gsed|awk|gawk)$/) {
    for (i = ci + 1; i <= n; i++) if (T[i] ~ /^-[A-Za-z0-9]*i|^--in-place/) any = 1
    if (!any) return 0
  } else if (c == "git") {
    if (T[ci + 1] !~ /^(checkout|restore|reset|switch|stash|apply|mv|rm)$/) return 0
  } else if (c ~ INTERP) {
    for (i = ci + 1; i <= n; i++) if (unmark(T[i]) ~ re) return 1
    return 0
  } else if (c ~ /^(cp|ln|install|rsync)$/) {
    # These write their last word: `cp Anchor.toml Anchor.toml.bak` only reads the first.
    return (expand(unmark(T[n])) ~ (re "$"))
  } else if (c !~ /^(tee|mv|rm|dd|truncate|patch|ed|ex|sponge|curl|wget|tar|unzip|yq|tomlq|dasel)$/) return 0
  for (i = ci + 1; i <= n; i++) if (expand(unmark(T[i])) ~ (re "$")) return 1
  return 0
}

# tested — a sed or perl edit in T[ci..n] that can only leave a test cluster where it
# writes: `s/cluster = "localnet"/cluster = "devnet"/`, one substitution whose replacement
# is the name and what stands around it.  What it does not touch is read from the file.
function tested(T, ci, n,   i, d, p, w) {
  for (i = ci + 1; i <= n; i++) {
    w = tolower(T[i]); if (w !~ /^s[^a-z0-9 \\]/) continue
    d = substr(w, 2, 1); w = substr(w, 3)
    p = index(w, d); if (!p) return 0
    w = substr(w, p + 1); p = index(w, d); if (!p || substr(w, p + 1) !~ /^[gi0-9]*$/) return 0
    return (substr(w, 1, p - 1) ~ /^(\\[0-9])?(cluster *= *)?["\047]?(devnet|testnet|localnet)["\047]?(\\[0-9])?$/)
  }
  return 0
}

# ---------------------------------------------------------------- one command

# run — code this command runs, in a shell of its own unless it is eval's.
function run(code, eval) {
  if (DEPTH >= KIT_MAXDEPTH || (LEFT -= length(code)) < 0) { KIT_DEEP = 1; return }
  DEPTH++
  if (!eval) fact("open", "", "")
  walk(code)
  if (!eval) fact("close", "", "")
  DEPTH--
}

# stage — one command of the text: what it changes for those after it, and its clusters
# when it is an on-chain write.  how is the `cd` note.
function stage(st, how,   n, T, Q, c, ci, i, w, k, prog, apu, own, home, dir, s, ended, args) {
  # The substitutions in its words run first.
  w = st
  while (match(w, /\$__X[0-9]+__/)) { k = substr(w, RSTART + 4, RLENGTH - 6) + 0; w = substr(w, RSTART + RLENGTH); run(BODY[k], 0) }
  n = tokenize(st, T, Q); if (n == 0) return
  # A code string is a text of its own, under the same reading.
  if (kit_code_hint(st) && (k = kit_inline_code(T, n)) > 0) {
    w = unmark((KIC_CODE == "") ? T[k] : KIC_CODE)
    run(lift(hd_strip(kit_shell_text(w, 0), 0), 1, 0), base(T[first_word(T, n)]) == "eval")
  }
  CWI = 0; c = cmdword_x(T, n, 1, 1); ci = (c == "") ? n + 1 : CWI
  # An assignment in front of a command is that command's alone, unless the command is a
  # code string, which is read later and on its own.
  own = (c != "")
  for (i = 1; i < ci; i++) if (is_shell(base(T[i])) || base(T[i]) == "eval") own = 0
  for (i = 1; i < ci; i++) {
    if (T[i] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/) {
      if (!own) assigned(T[i])
      else if (T[i] ~ /^(HOME|XDG_CONFIG_HOME)=/) home = 1
      else if (T[i] ~ /^ANCHOR_PROVIDER_URL=/) apu = (cluster(substr(T[i], 21)) ~ /^m/)
    } else if (T[i] ~ /^(-C.*|--chdir(=.*)?)$/) dir = 1   # env -C dir
  }
  # An interpreter's heredoc follows its command line as text of its own.
  if (CODE && c !~ DATA && st ~ /Anchor\.toml/) fact("file", "", "anchor")
  if (c == "") return
  if (c == "trap" && ci < n && T[ci + 1] !~ /^-/) run(lift(hd_strip(kit_shell_text(unmark(T[ci + 1]), 0), 0), 1, 0), 0)

  # The CLI itself, or behind a runner this file does not know: `varlock run -- anchor
  # deploy`, `retry solana …`.  Never in the words of a command that only names one.
  # A variable this file cannot read is the CLI when its words are a solana write's.
  prog = family(T[ci])
  if (prog == "" && c ~ /^\$/) {
    k = "solana"; for (i = ci + 1; i <= n; i++) k = k " " unmark(T[i])
    if (k ~ VERBS) prog = "solana"
  }
  if (prog == "" && c !~ DATA && c !~ INTERP)
    for (i = ci + 1; i <= n; i++)
      if ((c !~ RUNNER || T[i - 1] == "--") && (prog = family(T[i])) != "") { ci = i; break }
  if (prog != "") {
    s = prog
    for (i = ci + 1; i <= n; i++) {
      # A redirection's target is no word of the command: `… finalize PID 2> -h`.
      if ((k = kit_redir(T, n, i)) > 0) { i += k - 1; continue }
      k = unmark(T[i])
      if (k == "--") ended = 1
      # clap prints and exits on a help or version word, so this one is a read.
      if (!ended && k ~ /^(-h|--help|-V|--version)$/) return
      if (k ~ /\$(@|\*|\{[@*]\})/) args = 1
      gsub(/[^A-Za-z0-9_.\/:=@%+,~?-]/, "_", k)
      s = s " " (k == "" ? "_" : k)
    }
    if (s ~ VERBS) {
      # subprocess.run(["anchor", "deploy"], cwd="../app"), in code an interpreter runs.
      for (i = ci + 1; i <= n; i++) if (T[i] ~ /^cwd[=:]/) fact("cd", "maybe", (T[i] ~ /^cwd.$/) ? "?" : path(substr(T[i], 5), 1))
      fact("write", (s ~ IRREV) ? "hard" : (s ~ LOST) ? "lost" : (s ~ VALUE) ? "value" : "", "")
      if (args) fact("url", "command flag", "?args")
      cflags(T, Q, ci + 1, n, 0)
      if (prog == "anchor") {
        for (k = 1; k <= NP; k++) fact("url", "command flag", cluster(P[k]))
        if (!NP) {
          fact("anchor", "", "")
          if (apu) fact("url", "ANCHOR_PROVIDER_URL", "mainnet")
          if (dir) fact("url", "Anchor.toml", "?dir")
        }
        # anchor's own commands take no --url.  One after a `--` goes to solana, or
        # nowhere: it counts against the write and never for it.
        cflags(T, Q, ci + 1, n, 1)
        for (k = 1; k <= NU; k++) fact("url", "command flag", cluster(U[k]))
      } else {
        for (k = 1; k <= NU; k++) fact("url", "command flag", cluster(U[k]))
        if (!NU) for (k = 1; k <= NC; k++) fact("config", dir ? "maybe" : "", path(C[k], CQ[k]))
        if (!NU && !NC) { fact("cli", "", ""); if (home) fact("url", "solana config", "?home") }
      }
    } else if (s ~ CFGSET) {
      cflags(T, Q, ci + 1, n, 1)
      for (k = 1; k <= NU; k++) fact((prog == "anchor") ? "toml" : NC ? "setc" : "set", "", cluster(U[k]))
      for (k = 1; k <= NP; k++) fact("toml", "", cluster(P[k]))
      if (prog == "solana") CHAIN = 1
    }
    return
  }

  if (c ~ /^(export|declare|typeset|readonly|local)$/) {
    for (i = ci + 1; i <= n; i++) if (T[i] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/) assigned(T[i])
  } else if (c == "popd") { fact("back", "", ""); MOVED = 1 }
  else if (c == "cd" || c == "pushd") {
    for (i = ci + 1; i <= n && T[i] ~ /^-[A-Za-z@-]/; i++) ;
    w = (i > n) ? "~" : T[i]; k = (i > n) ? 0 : Q[i]
    if (w == "-") fact("back", "", "")
    else { w = (w ~ /^[-+]/) ? "?" : path(w, k); fact("cd", how, w); if (w ~ /solana\/cli/) INCLI = 1 }
    MOVED = 1; if (how == "and") CHAIN = 1
  } else if (c ~ INTERP) CODE = 1
  if (edits(c, T, ci, n, "Anchor\\.toml")) fact("file", "", "anchor")
  if (edits(c, T, ci, n, INCLI ? "(config/solana/?|solana/cli.*|config\\.ya?ml)" : "(config/solana/?|solana/cli.*)")) fact("file", "", "cli")
}

# walk — the statements of one text, in order.
function walk(s,   nst, ST, q, t, ng, G, g, live, join, arr, n, T, how, chain) {
  chain = CHAIN; CHAIN = 0
  nst = split(split_cmd(s), ST, /\001/); join = ""; arr = 0
  for (q = 1; q <= nst; q++) {
    t = ST[q]; gsub(/[ \t\n\002]+/, "", t)
    if (t == "") continue
    if (t == OPEN) { fact("open", "", ""); continue }
    if (t == CLOSE) { fact("close", "", ""); continue }
    if (t == ARR) { arr = 1; continue }
    if (t == AND || t == OR) { join = t; continue }
    if (join != AND && CHAIN) { fact("seq", "", ""); CHAIN = 0 }
    if (arr) { n = tokenize(ST[q], T); loose(T, 1, n); arr = 0; join = ""; continue }
    ng = split(ST[q], G, /\002/); live = 0
    for (g = 1; g <= ng; g++) if (G[g] ~ /[^ \t\n]/) live++
    # A `cd` in a pipeline, behind `||`, or under an `if`, may not move what follows.
    how = (join == AND) ? "and" : ""
    if (live > 1 || join == OR || ST[q] ~ /^[ \t\n\002]*(if|then|elif|else|do|while|until)[ \t]/) how = "maybe"
    for (g = 1; g <= ng; g++) stage(G[g], how)
    join = ""
  }
  if (CHAIN) fact("seq", "", "")
  CHAIN = chain
}

# ---------------------------------------------------------------- the worst cluster

# level — 4 mainnet, 3 one this gate cannot name, 2 devnet or testnet, 1 localnet.  Sets NAME
# to what to call it: the cluster, a bare host or a `?why`.  EXACT names and hosts: a
# mainnet endpoint with `?devnet` in it is not devnet (#307), and localhost.attacker.example
# is not local.  `*mainnet*` errs the other way, towards the strict branch.
function level(raw,   w, h) {
  NAME = raw
  if (raw == "" || raw ~ /^\?(home|dir|file|args|url)?$/) return 3
  w = cluster(raw); NAME = w
  if (w == "m" || w == "mainnet") { NAME = "mainnet"; return 4 }
  if (w == "?url") return 3
  if (w == "d" || w == "devnet") { NAME = "devnet"; return 2 }
  if (w == "t" || w == "testnet") { NAME = "testnet"; return 2 }
  if (w == "l" || w == "localnet") { NAME = "localnet"; return 1 }
  h = w; sub(/^[a-z][a-z0-9+.-]*:\/\//, "", h); sub(/[\/?].*$/, "", h); sub(/^.*@/, "", h)
  if (h ~ /^\[/) { sub(/^\[/, "", h); sub(/\].*$/, "", h) } else sub(/:[0-9]*$/, "", h)
  if (h !~ /^[a-z0-9.:-]+$/) { NAME = "?url"; return 3 }
  NAME = h
  if (among(h, LOCAL_HOSTS)) { NAME = "localnet"; return 1 }
  if (among(h, DEVNET_HOSTS)) { NAME = "devnet"; return 2 }
  if (among(h, TESTNET_HOSTS)) { NAME = "testnet"; return 2 }
  return 3
}

{ KIT_RAW[NR] = $0 }
END {
  # Candidates `class|source|cluster` in, the worst of each class out, as
  # `class|level|source|name`.
  if (ENVIRON["KIT_JUDGE"] != "") {
    for (q = 1; q <= NR; q++) {
      s = KIT_RAW[q]; if (s == "") continue
      i = index(s, "|"); c = substr(s, 1, i - 1); s = substr(s, i + 1)
      i = index(s, "|"); k = level(substr(s, i + 1))
      if (k > MAX[c] + 0) { MAX[c] = k; FROM[c] = substr(s, 1, i - 1); WHO[c] = NAME }
    }
    for (c in MAX) print c "|" MAX[c] "|" FROM[c] "|" WHO[c]
    exit
  }

  OPEN = "\016"; CLOSE = "\017"; AND = "\020"; OR = "\021"; ARR = "\022"
  VERBS = ENVIRON["KIT_VERBS"]; IRREV = ENVIRON["KIT_IRREV"]; CFGSET = ENVIRON["KIT_CFGSET"]
  LOST = ENVIRON["KIT_LOST"]; VALUE = ENVIRON["KIT_VALUE"]
  INTERP = "^(python[0-9.]*|node|deno|bun|ruby|perl|php)$"
  # Commands whose words are data, so a CLI named among them does not run here.
  DATA = "^(echo|printf|cat|grep|egrep|fgrep|rg|ag|ack|sed|gsed|awk|gawk|git|gh|hub|man|tldr|which|type|whereis|brew|apt|apt-get|port|rustup|avm|pip|pip3|alias|unalias|test|\\[|\\[\\[|export|declare|typeset|local|readonly|read|find|fd|ls|rm|cp|mv|mkdir|touch|jq|yq|head|tail|less|more|open|code|vim|nvim|vi|nano|tee|diff|wc|sort|uniq|cut|tr|xxd|strings|file|stat|chmod|chown|ln|docker|podman|ssh|scp|rsync|kubectl|curl|wget|say|osascript|pbcopy|tmux|screen|history|cd|pushd|popd|set|trap|case|for|select|exit|return|source|\\.)$"
  RUNNER = "^(npm|pnpm|yarn|cargo|make|just)$"
  raw = kit_raw(); gsub(/[\001-\006\016-\022]/, " ", raw)
  # Nested code is read where it runs, and bounded as onchain-guard.awk's normaliser bounds
  # it, which refuses the command past that.  A `$(…)` inside another counts as a level.
  KIT_MAXDEPTH += 4; LEFT = 8 * length(raw) + 4096
  walk(lift(hd_strip(kit_shell_text(raw, 0), 0), 1, 0))
  if (!KIT_DEEP) print "ok"
}
