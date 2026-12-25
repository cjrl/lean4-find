/-
List the declarations of a compiled library that its sources don't spell out,
such as the additive versions `@[to_additive]` makes, and structure fields.

  lake env lean --run generated.lean MODULE KNOWN OUT

KNOWN has a name on each line, which are left out.  Each line of OUT is
  NAME <TAB> KIND <TAB> MODULE:LINE <TAB> TYPE
-/
import Lean
open Lean Meta

def kindOf (env : Environment) (name : Name) (info : ConstantInfo) : MetaM String := do
  if env.isProjectionFn name then return "field"
  match info with
  | .thmInfo _ => return "theorem"
  | .ctorInfo _ => return "constructor"
  | .inductInfo _ => return if isStructure env name then "structure" else "inductive"
  | .axiomInfo _ => return "axiom"
  | .opaqueInfo _ => return "opaque"
  | _ => return if ← isInstance name then "instance" else "def"

/-- `text` without its first `n` characters and the universes after them, on one line. -/
def tidy (text : String) (n : Nat) : String := Id.run do
  let mut out := ""
  let mut skip := n
  let mut universes := false
  let mut start := true
  let mut space := false
  let mut last := ' '
  for c in text.toList do
    if skip > 0 then skip := skip - 1; continue
    if start && c == '.' then universes := true; start := false; continue
    start := false
    if universes then
      if c == '}' then universes := false
      continue
    if c.isWhitespace then space := true; continue
    if space && last != ' ' then out := out.push ' '
    space := false
    last := c
    out := out.push c
  return out

def signature (name : Name) : MetaM String := do
  try
    let text := (← PrettyPrinter.ppSignature name).fmt.pretty (width := 100000)
    return tidy text (toString name).length
  catch _ => return ""

/-- Names every type gets, which nobody looks for. -/
def isBoilerplate : Name → Bool
  | .str _ s => ["casesOn", "recOn", "rec", "brecOn", "below", "binductionOn", "ibelow",
      "noConfusion", "noConfusionType", "ctorIdx", "ctorElim", "ctorElimType", "toCtorIdx", "ofNat_ctorIdx",
      "sizeOf_spec", "injEq", "inj", "eq_def", "congr_simp", "hcongr"].contains s
  | _ => false

def list (known : Std.HashSet String) (out : String) : MetaM Unit := do
  let env ← getEnv
  let mut seen : NameSet := {}
  let mut todo : Array (Name × ConstantInfo × Name × Nat) := #[]
  for module in env.header.moduleNames, data in env.header.moduleData do
    for name in data.constNames do
      if name.isInternalDetail || isBoilerplate name || isPrivateName name || seen.contains name
          || known.contains (toString name) then continue
      seen := seen.insert name
      let some info := env.find? name | continue
      let some ranges ← findDeclarationRanges? name | continue
      todo := todo.push (name, info, module, ranges.selectionRange.pos.line)
  IO.eprintln s!"{todo.size} declarations"
  let file ← IO.FS.Handle.mk out .write
  for (name, info, module, line) in todo do
    let kind ← kindOf env name info
    let type ← signature name
    file.putStrLn s!"{name}\t{kind}\t{module}:{line}\t{type}"

unsafe def main (args : List String) : IO Unit := do
  let [module, known, out] := args | throw <| IO.userError "usage: MODULE KNOWN OUT"
  initSearchPath (← findSysroot)
  let known := Std.HashSet.ofArray (← IO.FS.lines known)
  enableInitializersExecution
  let env ← importModules #[{ module := module.toName }] {} (loadExts := true)
  let ctx : Core.Context := { fileName := "", fileMap := default, maxHeartbeats := 0 }
  discard <| ((list known out).run' {} {}).toIO ctx { env }
