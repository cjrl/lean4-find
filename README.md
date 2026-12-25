[![test](https://github.com/cjrl/lean4-find/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/cjrl/lean4-find/actions/workflows/test.yml)
[![Emacs](https://img.shields.io/badge/Emacs-29.4%20%7C%2030.2%20%7C%2031.1%20%7C%20snapshot-7F5AB6?logo=gnuemacs&logoColor=white)](https://github.com/cjrl/lean4-find/actions/workflows/test.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue)](LICENSE)

# lean4-find

Fuzzy search for [Lean 4](https://lean-lang.org) theorems, definitions and files
in Emacs.

Half remember a lemma's name? Type any parts of it. The list covers your project,
its packages (such as Mathlib) and Lean itself, and follows what you type.

![A tour: typing "add sin" lists Real.sin_add first, and RET opens it; "crdbiun" finds Finset.card_biUnion; "trig deriv" finds the file Trigonometric/Deriv.lean; M-l searches with Loogle for declarations that mention Real.sin and tsum](doc/images/tour.gif)

| You type                                | Found first                       |
|-----------------------------------------|-----------------------------------|
| `add sin`                               | `Real.sin_add`                    |
| `cardbiunion`, `crdbiun`, `cardbiunoin` | `Finset.card_biUnion`             |
| `finset card` (files)                   | `Mathlib/Data/Finset/Card.lean`   |

Words match in any order. Case, dots, underscores, left out letters and single
typing mistakes don't matter. Names are read from the source files, so it needs no
Lean server, works offline, and finds a lemma as soon as you save it. Searching
Mathlib's names takes a fraction of a second.

It works in any of the Lean 4 major modes:
[leanprover-community/lean4-mode](https://github.com/leanprover-community/lean4-mode),
[cjrl/lean4-mode](https://github.com/cjrl/lean4-mode) and
[nael](https://codeberg.org/mekeor/nael).

> An unofficial package, not affiliated with the Lean, Mathlib, Loogle,
> LeanSearch or lean4-mode projects. Please report issues here rather than to
> them.

## Setup

You need Emacs 29.1 or newer, and a POSIX shell with `awk`, `find`, `grep`, `sort`
and `xargs`, as Linux and macOS have. With straight.el:

```elisp
(use-package lean4-find
  :straight (lean4-find :type git :host github :repo "cjrl/lean4-find"
                        :files ("*.el" "scripts"))
  :bind (("C-c l s" . lean4-find)
         ("C-c l o" . lean4-find-file)))
```

It uses [ivy](https://github.com/abo-abo/swiper) if `ivy-mode` is on. Otherwise it
uses `completing-read`, and lists results as you type with
[vertico](https://github.com/minad/vertico) or `fido-vertical-mode`. With Emacs's
own completion, press TAB to list them. Set `lean4-find-interface` to choose.

## Commands

| Command                  | Finds                                                         |
|--------------------------|---------------------------------------------------------------|
| `lean4-find`             | theorems, definitions, structures and so on, by name          |
| `lean4-find-file`        | Lean files, by path                                           |
| `lean4-find-loogle`      | declarations by shape or type, with [Loogle](https://loogle.lean-lang.org), such as `Real.sin, tsum` |
| `lean4-find-leansearch`  | Mathlib results by meaning, with [LeanSearch](https://leansearch.net), in plain English |

While choosing a name or file:

| Key            | Does                                                     |
|----------------|----------------------------------------------------------|
| `RET`          | opens the source                                         |
| `M-o j`        | opens it in another window                               |
| `M-o i`        | inserts the name                                         |
| `M-o m`        | adds the `import` of its module to your file             |
| `M-o d`        | opens its Mathlib documentation in a browser             |
| `M-l`          | searches for the text with Loogle instead                |
| `M-n`          | searches for the text with LeanSearch instead            |
| `TAB`          | (ivy) completes the text to the selected name            |
| `S-SPC`        | (ivy) keeps these results, to narrow them down by typing |

Abbreviations such as `\alpha` and `\le` become `α` and `≤` in every prompt, as they do
in your Lean mode.

Ivy shows what Loogle and LeanSearch find in the same list; otherwise they open a
buffer of results, where `RET` and `next-error` go to the source.

## What is sent online

Finding names and files happens on your computer. These send the text you search
for to an online service, and only when you ask for them:

- **LeanSearch** (`M-n`, `lean4-find-leansearch`) is always online. Its site says it
  collects search terms to improve its results.
- **Loogle** (`M-l`, `lean4-find-loogle`) is online unless you build it as below.
  The prompt says which one it uses. Set `lean4-find-loogle-online` to nil to never
  use the online one.

`M-o d` opens a page of the online Mathlib documentation.

## Loogle on your computer

`M-x lean4-find-setup-loogle` downloads [Loogle](https://github.com/nomeata/loogle)
and builds it with your project's version of Lean. Run it again when that version
changes; until then the online one is used. It also makes an index
of a few hundred megabytes, which takes some minutes.

Loogle reads Mathlib's compiled files, which must all come from one version of Lean.
If you work on Mathlib itself they may not, so you can point it at another checkout:

```elisp
(setq lean4-find-loogle-project "~/some/built/mathlib4")
```

## Names that aren't in the sources

Some names are made by attributes, such as `add_comm` by `@[to_additive]`, and
structure fields have no declaration of their own. If Mathlib is compiled, these are
listed too. That runs in the background, for a few minutes each time the compiled
Mathlib changes. Set `lean4-find-generated-names` to nil to leave them out.

## Limits

- The sources are read line by line, not by Lean's parser. Declarations made by
  macros are missing unless they are in the compiled library.
- The lists live in `~/.cache/lean4-find`, and take over 100 MB for Mathlib.
- Windows needs an environment with the tools above, and is untested.

## Development

`make` compiles with warnings as errors, runs checkdoc, and runs the tests with each
of the three major modes. `make lint` runs package-lint, and `make lean` checks the
script that lists generated names.

`scripts/names.awk` lists declarations and `scripts/rank.awk` orders what matches.
`doc/demo/record.sh` records the tour above, on a virtual display.

## License

GPL-3.0-or-later.
