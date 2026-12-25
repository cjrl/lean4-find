# Rank lines written by names.awk against the words in $LEAN4_FIND_WORDS.
# LEAN4_FIND_LITERAL has those that were typed with dots or underscores, as
# they were typed but in lower case.  Prints COST <TAB> LINE; lower is better.  Words are in lower case, without
# dots and underscores, and separated by spaces.  Lines that lack one of the
# words, even approximately, are left out.

BEGIN {
  FS = "\t"
  words = split(ENVIRON["LEAN4_FIND_WORDS"], word, / +/)
  literals = split(ENVIRON["LEAN4_FIND_LITERAL"], literal, / +/)
  typos = ENVIRON["LEAN4_FIND_TYPOS"]
  for (i = 1; i <= words; i++) {
    size[i] = length(word[i])
    if (typos) variants(i)
  }
}

# The word with one character left out, or two neighbours swapped, or one
# character replaced (a pattern).
function variants(i,   j, w, n) {
  w = word[i]; n = size[i]
  for (j = 1; j <= n; j++) {
    drop[i, j] = substr(w, 1, j - 1) substr(w, j + 1)
    if (j < n) swap[i, j] = substr(w, 1, j - 1) substr(w, j + 1, 1) substr(w, j, 1) substr(w, j + 2)
    if (w !~ /[^a-z0-9]/) other[i, j] = substr(w, 1, j - 1) "." substr(w, j + 1)
  }
}

# Cost of finding a piece of LEN characters at P: cheapest when it is made of
# whole words, and reaches into the last part of the name.
function place(p, len,   c, e) {
  c = substr(mask, p, 1)
  e = p + len
  return (c == "." ? 25 : c == "s" ? 2 : c == "c" ? 1 : 0) \
    + ((e > n || substr(mask, e, 1) != ".") ? 0 : 4) + (e <= last ? 2 : 0)
}

# Best place of the word W; sets AT.
function whole(w, len,   p, from, c, best) {
  best = 1000
  from = 1
  while (p = index(substr(key, from), w)) {
    p += from - 1
    c = place(p, len)
    if (c < best) { best = c; at = p }
    from = p + 1
  }
  return best
}

# Characters of W in order, but not next to each other.  With EDGES, a jump
# goes to the start of a word where possible.
function scattered(w, len, from, edges,   i, ch, p, q, c) {
  p = from - 1
  for (i = 1; i <= len; i++) {
    ch = substr(w, i, 1)
    if (i > 1 && substr(key, p + 1, 1) == ch) { p++; continue }
    q = 0
    if (edges) for (q = p + 1; q <= n && !(substr(key, q, 1) == ch && substr(mask, q, 1) != "."); q++);
    if (!edges || q > n) {
      q = index(substr(key, p + 1), ch)
      if (!q) return 1000
      q += p
    }
    if (i == 1) at = q
    # Too far apart to be what was meant.
    if (c > 40) return 1000
    c += (substr(mask, q, 1) == "." ? 9 : 4) + (i > 1 ? (q - p) * 0.2 : 0)
    p = q
  }
  return 30 + c
}

function fuzzy(w, len,   a, b, c, here) {
  a = scattered(w, len, 1, 1)
  here = at
  b = scattered(w, len, 1, 0)
  if (a <= b) at = here
  c = (a <= b) ? a : b
  if (last > 1) {
    b = scattered(w, len, last, 1)
    if (b <= c + 4) return b
    at = here
  }
  return c
}

function mistyped(i,   j, c, best, here) {
  best = 1000
  for (j = 1; j <= size[i]; j++) {
    c = whole(drop[i, j], size[i] - 1)
    if (c < best) { best = c; here = at }
    if (j < size[i]) {
      c = whole(swap[i, j], size[i]) - 2
      if (c < best) { best = c; here = at }
    }
    if (((i, j) in other) && match(key, other[i, j])) {
      c = place(RSTART, size[i])
      if (c < best) { best = c; here = RSTART }
    }
  }
  at = here
  return 60 + best
}

{
  key = $1; mask = $2
  n = length(key)
  last = index(mask, "L")
  cost = 0
  inlast = 0
  before = 0
  reached = 0
  for (i = 1; i <= words; i++) {
    c = whole(word[i], size[i])
    if (c >= 1000) c = fuzzy(word[i], size[i])
    if (c >= 1000 && typos) c = mistyped(i)
    if (c >= 1000) next
    cost += c
    if (at + size[i] > last) {
      reached = 1
      inlast += (at >= last) ? size[i] : at + size[i] - last
    }
    if (at < before) cost += 3
    before = at
  }
  rest = n - last + 1 - inlast
  if (rest < 0) rest = 0
  cost += rest + (last - 1) * ($4 == "file" ? 0.1 : 0.3) + (reached ? 0 : 12)
  if (literals) {
    name = tolower($3)
    for (i = 1; i <= literals; i++) if (!index(name, literal[i])) cost += 8
  }
  # Lean's own machinery, and files that can't be imported.
  if ($4 == "file") {
    if ($3 ~ /^(Lean|Lake|Std|Init)\./) cost += 4
  }
  else if ($3 ~ /^(Lean|Lake|Std|Aesop|Batteries|Mathlib|Qq|Plausible|ProofWidgets|ImportGraph|Cli)\./) cost += 12
  if ($5 ~ /\/(MathlibTest|Archive|Counterexamples|DownstreamTest|[Tt]ests?)\//) cost += 20
  if ($4 == "instance" || $4 == "constructor" || substr(key, last, 4) == "inst") cost += 6
  printf "%.1f\t%s\n", cost, $0
}
