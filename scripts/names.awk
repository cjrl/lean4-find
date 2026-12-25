# List the declarations in Lean source files, one per line:
#   KEY <TAB> MASK <TAB> NAME <TAB> KIND <TAB> FILE:LINE <TAB> START-OF-TYPE
# KEY is the name in lower case without dots and underscores, and MASK has a
# letter for each character of KEY: L starts the last part of the name, c
# another part, s a word (after _ or at a capital), and . is anything else.
# Run it with LC_ALL=C.  Works with mawk, gawk and the BSD awk; needs no built
# project.

function mods(s) {        # drop attributes and modifiers in front of a keyword
  while (match(s, /^[ \t]*(@\[[^]]*\]|(public|meta|local|scoped|protected|private|noncomputable|nonrec|unsafe|partial)[ \t])/))
    s = substr(s, RLENGTH + 1)
  sub(/^[ \t]+/, "", s)
  return s
}
function qualify(name,   i, p) {
  if (name ~ /^_root_\./) return substr(name, 8)
  for (i = 1; i <= depth; i++) if (stack[i] != "") p = p stack[i] "."
  return p name
}
# Print a declaration, or hold it while its type continues on the next lines.
function emit(name, kind, sig) {
  flush()
  name = qualify(name)
  held = keys(name) "\t" name "\t" kind "\t" FILENAME ":" FNR "\t" tidy(sig)
  more = (kind == "alias" || ended(sig)) ? 0 : 5
  if (!more) flush()
}
function keys(name,   i, n, c, prev, start, last, key, mask, up, prevup) {
  n = length(name)
  for (last = n; last > 0 && substr(name, last, 1) != "."; last--);
  start = last ? "c" : "L"
  for (i = 1; i <= n; i++) {
    c = substr(name, i, 1)
    if (c == ".") { start = (i == last) ? "L" : "c"; prevup = 0; continue }
    if (c == "_") { if (start == "") start = "s"; prevup = 0; continue }
    up = (c >= "A" && c <= "Z")
    if (up && start == "" && (!prevup || substr(name, i + 1, 1) ~ /[a-z]/)) start = "s"
    key = key c
    mask = mask (start == "" ? "." : start)
    start = ""
    prevup = up
  }
  return tolower(key) "\t" mask
}
function flush() {
  if (held != "") print substr(held, 1, 600)
  held = ""
}
function ended(sig) { return sig ~ /:=|[ \t]where([ \t]|$)/ }
function tidy(sig) { gsub(/[ \t]+/, " ", sig); return sig }

# With -v listed=1, the input is the output of generated.lean instead.
listed {
  if (split($0, w, "\t") >= 3) print substr(keys(w[1]) "\t" $0, 1, 600)
  next
}

FNR == 1 { flush(); depth = 0; comment = 0 }
END { flush() }

held != "" {
  if (more-- <= 0 || !/^[ \t]+[^ \t]/ || /^[ \t]*\|/) flush()
  else {
    held = held tidy(" " $0)
    if (ended($0)) flush()
  }
}

# Block comments and docstrings.
comment { if (index($0, "-/")) comment = 0; next }
/^[ \t]*\/-/ {
  if (!index(substr($0, index($0, "/-") + 2), "-/")) comment = 1
  if (comment || !match($0, /-\/[ \t]*[^ \t]/)) next
  $0 = substr($0, index($0, "-/") + 2)
}

!/^[ \t]*(@|[a-z])/ { next }
{ line = mods($0) }
line ~ /^namespace[ \t]/ { split(line, w, /[ \t]+/); stack[++depth] = w[2]; next }
line ~ /^(section|mutual)([ \t]|$)/ { stack[++depth] = ""; next }
line ~ /^end([ \t]|$)/ { if (depth) depth--; next }
line ~ /^(theorem|lemma|def|abbrev|instance|structure|class|inductive|axiom|opaque|alias)[ \t]/ {
  match(line, /^[a-z]+/)
  kind = substr(line, 1, RLENGTH)
  line = substr(line, RLENGTH + 1)
  sub(/^[ \t]+/, "", line)
  if (kind == "class") sub(/^inductive[ \t]+/, "", line)
  if (kind == "instance") sub(/^\(priority[^)]*\)[ \t]*/, "", line)
  if (kind == "alias" && index(line, "⟨") == 1) {
    # alias ⟨mp, mpr⟩ := iff_theorem
    line = substr(line, length("⟨") + 1)
    if (!(i = index(line, "⟩"))) next
    sig = substr(line, i + length("⟩"))
    n = split(substr(line, 1, i - 1), w, /,[ \t]*/)
    for (i = 1; i <= n; i++) if (w[i] != "_" && w[i] != "") emit(w[i], kind, sig)
    next
  }
  if (!match(line, /^[^ \t:(){}[]+/)) next
  name = substr(line, 1, RLENGTH)
  if (i = index(name, "⦃")) name = substr(name, 1, i - 1)
  if (name == "" || name == "where" || index(name, "$")) next
  emit(name, kind, substr(line, length(name) + 1))
}
