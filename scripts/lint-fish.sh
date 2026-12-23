#!/usr/bin/env bash
# Lint fish files for errors `fish -n` misses:
# assigning read-only vars (version, status, hostname...) via set/read/for.
# Usage: lint-fish.sh FILE...   (FISH env var overrides the fish binary)
set -euo pipefail

fish=${FISH:-fish}
rc=0

# Ask fish itself which vars can't be set as locals
# shellcheck disable=SC2016 # fish code, expanded by fish
readonly_vars=$("$fish" --no-config -c 'for v in (set -n); set -l $v x 2>/dev/null; or echo $v; end' | tr '\n' ' ')

for f in "$@"; do
  if ! "$fish" --no-execute "$f"; then
    rc=1
  fi
done

awk -v ro="$readonly_vars" '
BEGIN {
  n = split(ro, a, " "); for (i = 1; i <= n; i++) RO[a[i]] = 1
  split("; | ( and or not while if begin else command builtin && ||", s, " ")
  for (i in s) SEP[s[i]] = 1
  # read flags taking a separate argument
  split("-p -P -c -n -d -R --prompt --prompt-str --command --nchars --delimiter --right-prompt", r, " ")
  for (i in r) RARG[r[i]] = 1
}
function bad(name) {
  sub(/\[.*/, "", name)
  if (name in RO) { printf "%s:%d: assigns read-only fish variable $%s\n", FILENAME, FNR, name; err = 1 }
}
{
  line = $0
  sub(/(^|[ \t])#.*/, "", line)
  gsub(/[;|()]/, " & ", line)
  nt = split(line, t, /[ \t]+/)
  prev = ";"
  for (i = 1; i <= nt; i++) {
    w = t[i]; if (w == "") continue
    if (prev in SEP && (w == "set" || w == "read" || w == "for")) {
      j = i + 1
      if (w == "for") { bad(t[j]); prev = w; continue }
      query = 0
      while (j <= nt && t[j] ~ /^-/) {
        if (w == "set" && t[j] ~ /^-[a-zA-Z]*[qenS]|^--(query|erase|names|show)/) query = 1
        if (w == "read" && t[j] in RARG) j++
        j++
      }
      if (w == "set") { if (!query) bad(t[j]) }
      else while (j <= nt && !(t[j] in SEP) && t[j] !~ /^[0-9]*[<>]/) bad(t[j++])
    }
    prev = w
  }
}
END { exit err }
' "$@" || rc=1

exit $rc
