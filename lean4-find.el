;;; lean4-find.el --- Fuzzy search for Lean 4 names and files -*- lexical-binding: t -*-

;; Copyright (C) 2026 Christopher J. R. Lloyd

;; Author: Christopher J. R. Lloyd
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: languages, matching, tools
;; URL: https://github.com/cjrl/lean4-find
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `M-x lean4-find' is a fuzzy search over the names of all theorems and
;; definitions in your Lean 4 project, its packages (such as Mathlib) and
;; Lean, updated as you type.  Words match in any order, and case, dots,
;; underscores, left out letters and single typing mistakes don't matter.
;; `M-x lean4-find-file' finds files in the same way.
;;
;; `M-x lean4-find-loogle' searches by shape or type with Loogle, and
;; `M-x lean4-find-leansearch' by meaning with LeanSearch.  LeanSearch,
;; and Loogle unless you build it locally, are online services: they
;; receive the text you search for, and only when you ask for them.
;;
;; It works from the source files, with ivy or any completion interface
;; that uses `completing-read', and in any Lean 4 major mode.  It needs a
;; POSIX shell with awk, find, grep, sort and xargs.  README.md lists the
;; keys.

;;; Code:

(require 'cl-lib)
(require 'compile)
(require 'seq)
(require 'subr-x)
(require 'url)
(require 'url-util)
(require 'xref)

(defgroup lean4-find nil
  "Fuzzy search for Lean 4 names and files."
  :group 'tools
  :prefix "lean4-find-")

(defcustom lean4-find-cache-directory
  (expand-file-name "lean4-find" (or (getenv "XDG_CACHE_HOME") "~/.cache"))
  "Directory for the lists of names and files, and Loogle's index."
  :type 'directory)

(defcustom lean4-find-loogle-dir
  (expand-file-name "lean4-find/loogle" (or (getenv "XDG_DATA_HOME") "~/.local/share"))
  "Where `lean4-find-setup-loogle' builds Loogle."
  :type 'directory)

(defcustom lean4-find-loogle-module "Mathlib"
  "Root module of the library that Loogle searches."
  :type 'string)

(defcustom lean4-find-loogle-project nil
  "Built project whose library Loogle reads, or nil for the current one.
Loogle needs every file of `lean4-find-loogle-module' compiled with one
version of Lean.  A checkout you are working in often isn't, so this can
name another checkout of Mathlib."
  :type '(choice (const :tag "Current project" nil) directory))

(defcustom lean4-find-loogle-url "https://loogle.lean-lang.org/json"
  "JSON address of the online Loogle."
  :type 'string)

(defcustom lean4-find-loogle-online t
  "Whether to use the online Loogle when the local one can't be used."
  :type 'boolean)

(defcustom lean4-find-timeout 60
  "Seconds to wait for an online search."
  :type 'integer)

(defcustom lean4-find-max-results 50
  "Maximum number of results to ask Loogle and LeanSearch for."
  :type 'integer)

(defcustom lean4-find-doc-lines 4
  "Maximum number of docstring lines shown for each result."
  :type 'integer)

(defcustom lean4-find-leansearch-url "https://leansearch.net/search"
  "Address of LeanSearch's search interface."
  :type 'string)

(defface lean4-find-name '((t :inherit font-lock-function-name-face :weight bold))
  "Face for declaration names in the results buffer.")

(defcustom lean4-find-min-chars 2
  "Number of characters to type before anything is listed."
  :type 'integer)

(defcustom lean4-find-interface 'auto
  "How to list results as you type.
With `auto', use ivy if `ivy-mode' is on, and `completing-read' otherwise."
  :type '(choice (const :tag "Ivy if it is on" auto)
                 (const :tag "Ivy" ivy)
                 (const :tag "completing-read" default)))

(defvar lean4-find-history nil
  "Texts searched for in names, or with Loogle or LeanSearch.")
(defvar lean4-find-file-history nil
  "Texts searched for in file names.")

(defconst lean4-find--dir
  (file-name-directory (or load-file-name buffer-file-name default-directory))
  "Directory of this package.")

;;;; Locating source

(defvar lean4-find--last-root nil
  "Project that was searched last.")

(defun lean4-find--root ()
  "Project whose names and files to search from here.
In a file of a package that is the project using the package, and in a file
of Lean itself the project searched last."
  (let* ((here (expand-file-name default-directory))
         (dir (cond ((string-match "/\\.lake/packages/" here)
                     (substring here 0 (match-beginning 0)))
                    ((locate-dominating-file here "lean-toolchain"))
                    (lean4-find--last-root)
                    (lean4-find-loogle-project))))
    ;; Without this, a search from the home directory would read all of it.
    (unless dir (user-error "Not in a Lean project"))
    (setq lean4-find--last-root (file-name-as-directory (expand-file-name dir)))))

(defun lean4-find--file-string (file)
  "Trimmed contents of FILE, or nil if it doesn't exist."
  (when (file-readable-p file)
    (with-temp-buffer
      (insert-file-contents file)
      (string-trim (buffer-string)))))

(defvar lean4-find--toolchain-src-cache (make-hash-table :test 'equal)
  "Source directory of Lean by (ROOT . VERSION).")

(defun lean4-find--toolchain-src (root)
  "Lean core source directory (Init, Std, Lean) for the toolchain used in ROOT."
  (let* ((key (cons root (lean4-find--file-string (expand-file-name "lean-toolchain" root))))
         (hit (gethash key lean4-find--toolchain-src-cache 'none)))
    (if (not (eq hit 'none))
        hit
      (puthash key
               (let* ((default-directory root)
                      (prefix (ignore-errors
                                (car (process-lines "lean" "--print-prefix"))))
                      (src (and prefix (expand-file-name "src/lean" prefix))))
                 (and src (file-directory-p src) src))
               lean4-find--toolchain-src-cache))))

(defun lean4-find--source-roots (root)
  "Directories under which module files may live for project ROOT."
  (let ((pkgs (expand-file-name ".lake/packages" root)))
    (append (list root)
            (and (file-directory-p pkgs)
                 (cl-remove-if-not #'file-directory-p
                                   (directory-files pkgs t "\\`[^.]")))
            (let ((src (lean4-find--toolchain-src root))) (and src (list src))))))

(defun lean4-find--module-file (module root)
  "Source file of MODULE, such as \"Mathlib.Data.Nat.Basic\", seen from ROOT."
  (when module
    (let ((rel (concat (replace-regexp-in-string "\\." "/" module) ".lean")))
      (cl-some (lambda (dir)
                 (let ((f (expand-file-name rel dir)))
                   (and (file-exists-p f) f)))
               (lean4-find--source-roots root)))))

(defconst lean4-find--decl-regexp
  (concat "[ \t]*\\(?:@\\[[^]\n]*\\][ \t]*\\)*"
          "\\(?:\\(?:public\\|meta\\|local\\|protected\\|private\\|noncomputable\\|nonrec\\|unsafe\\|partial\\|scoped\\)[ \t]+\\)*"
          "\\(?:theorem\\|lemma\\|def\\|abbrev\\|instance\\|structure\\|class\\(?:[ \t]+inductive\\)?"
          "\\|inductive\\|axiom\\|opaque\\)[ \t]+"
          "\\([^][ \t\n:(){⦃]+\\)")
  "Matches a declaration line; group 1 is the (possibly relative) name.")

(defconst lean4-find--kind-regexp
  (concat "\\_<\\(theorem\\|lemma\\|def\\|abbrev\\|instance\\|structure\\|class"
          "\\|inductive\\|axiom\\|opaque\\)\\_>")
  "Matches the declaration keyword; group 1 is the kind.")

(defvar lean4-find--file-cache (make-hash-table :test 'equal)
  "FILE -> (MTIME . TABLES), TABLES from `lean4-find--scan-file'.")

(defun lean4-find--scan-file (file)
  "Return (NAME->LINE LINE->NAME LINE->KIND) hash tables for FILE.
Tracks `namespace'/`section'/`end' so relative names get qualified."
  (let ((table (make-hash-table :test 'equal))
        (rev (make-hash-table))
        (kinds (make-hash-table))
        (stack nil)
        (line 1))
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (while (not (eobp))
        (cond
         ((looking-at "[ \t]*namespace[ \t]+\\([^ \t\n]+\\)")
          (push (match-string 1) stack))
         ((looking-at (concat "[ \t]*\\(?:@\\[[^]\n]*\\][ \t]*\\)*"
                             "\\(?:\\(?:public\\|meta\\|noncomputable\\)[ \t]+\\)*"
                             "\\(?:section\\|mutual\\)\\_>"))
          (push "" stack))
         ((looking-at "[ \t]*end\\_>")
          (pop stack))
         ((looking-at lean4-find--decl-regexp)
          (let* ((name (match-string 1))
                 (full (if (string-prefix-p "_root_." name)
                           (substring name 7)
                         (string-join
                          (append (reverse (delete "" (copy-sequence stack)))
                                  (list name))
                          "."))))
            (puthash line full rev)
            (puthash line (save-excursion
                            (goto-char (match-beginning 0))
                            (when (re-search-forward lean4-find--kind-regexp
                                                     (match-beginning 1) t)
                              (match-string 1)))
                     kinds)
            (unless (gethash full table)
              (puthash full line table)))))
        (forward-line 1)
        (cl-incf line)))
    (list table rev kinds)))

(defun lean4-find--file-table (file)
  "What `lean4-find--scan-file' returns for FILE, scanned once."
  (let* ((mtime (file-attribute-modification-time (file-attributes file)))
         (cached (gethash file lean4-find--file-cache)))
    (if (and cached (equal (car cached) mtime))
        (cdr cached)
      (let ((table (lean4-find--scan-file file)))
        (puthash file (cons mtime table) lean4-find--file-cache)
        table))))

(defun lean4-find--find-line (file name)
  "Line in FILE where NAME is declared.
Falls back to the enclosing declaration (for structure fields, constructors,
generated names) and finally to line 1."
  (let ((table (car (lean4-find--file-table file)))
        (n name)
        line)
    (while (and n (not (setq line (gethash n table))))
      (setq n (and (string-match "\\.[^.]+\\'" n)
                   (substring n 0 (match-beginning 0)))))
    (or line 1)))

;;;; Kind tags

(defface lean4-find-kind-proof
  '((t :inherit font-lock-string-face :box (:line-width -1)))
  "Tag face for theorems and lemmas.")
(defface lean4-find-kind-def
  '((t :inherit font-lock-function-name-face :box (:line-width -1)))
  "Tag face for definitions (def, abbrev, opaque).")
(defface lean4-find-kind-type
  '((t :inherit font-lock-type-face :box (:line-width -1)))
  "Tag face for structure, class and inductive.")
(defface lean4-find-kind-other
  '((t :inherit font-lock-keyword-face :box (:line-width -1)))
  "Tag face for instance, axiom and anything else.")

(defun lean4-find--decl-kind (file line name)
  "Declaration keyword of NAME at LINE of FILE, or nil if not exactly known."
  (let ((tabs (lean4-find--file-table file)))
    (and (equal (gethash line (nth 1 tabs)) name)
         (gethash line (nth 2 tabs)))))

(defun lean4-find--kind-tag (kind)
  "Right-aligned, boxed tag for declaration KIND."
  (let* ((text (format "%s" kind))
         (face (cond ((member text '("theorem" "lemma")) 'lean4-find-kind-proof)
                     ((member text '("def" "abbrev" "opaque")) 'lean4-find-kind-def)
                     ((member text '("structure" "class" "inductive")) 'lean4-find-kind-type)
                     (t 'lean4-find-kind-other))))
    (concat (propertize " " 'display `(space :align-to (- right ,(+ 2 (length text)))))
            (propertize text 'face face))))

;;;; Backends

(defun lean4-find--parse-json-here ()
  "Parse the first JSON object at or after point in the current buffer."
  (when (re-search-forward "^{" nil t)
    (goto-char (match-beginning 0))
    (json-parse-buffer :object-type 'alist :array-type 'list
                       :null-object nil :false-object nil)))

(defun lean4-find--loogle-bin ()
  "The Loogle program that `lean4-find-setup-loogle' builds."
  (expand-file-name ".lake/build/bin/loogle" lean4-find-loogle-dir))

(defun lean4-find--loogle-hits (json)
  "Hits in Loogle's answer JSON."
  (mapcar (lambda (h)
            (list :name (alist-get 'name h)
                  :module (alist-get 'module h)
                  :type (alist-get 'type h)
                  :doc (alist-get 'doc h)))
          (alist-get 'hits json)))

;; The setup script records which Lean the binary was built with.  The checkout's
;; own lean-toolchain file changes before a build, which may then fail.
(defun lean4-find--loogle-toolchain ()
  "Version of Lean the local Loogle was built with, or nil if not known."
  (lean4-find--file-string
   (expand-file-name ".lake/built-toolchain" lean4-find-loogle-dir)))

(defun lean4-find--loogle-root (root)
  "Project the local Loogle reads when searching from ROOT."
  (file-name-as-directory
   (expand-file-name (or lean4-find-loogle-project root))))

(defun lean4-find--loogle-problem (root)
  "Why the local Loogle can't search from ROOT, or nil if it looks usable."
  (let* ((root (lean4-find--loogle-root root))
         (built (lean4-find--loogle-toolchain))
         (wanted (lean4-find--file-string (expand-file-name "lean-toolchain" root))))
    (cond
     ((not (file-executable-p (lean4-find--loogle-bin)))
      "not built (M-x lean4-find-setup-loogle)")
     ((and built wanted (not (equal built wanted)))
      (format "built for Lean %s, the project uses %s (M-x lean4-find-setup-loogle)"
              (lean4-find--lean-version built) (lean4-find--lean-version wanted))))))

(defun lean4-find--lean-version (toolchain)
  "Short version in the TOOLCHAIN string."
  (replace-regexp-in-string "\\`.*:v?" "" toolchain))

(defun lean4-find--loogle-index (project)
  "File in which the local Loogle keeps its index of PROJECT."
  (expand-file-name (concat (md5 (file-truename project)) ".loogle-index")
                    lean4-find-cache-directory))

(defun lean4-find--loogle-args (query index)
  "Arguments that make the local Loogle search for QUERY with the file INDEX."
  (append (list "--json" "--module" lean4-find-loogle-module
                "--max-results" (number-to-string lean4-find-max-results))
          (list "--index-file" index query)))

(defun lean4-find--run-loogle (root query callback)
  "Run local Loogle for QUERY in ROOT; call CALLBACK with (HITS ERROR-STRING).
Return the process."
  (let ((out (generate-new-buffer " *lean4-find-loogle*"))
        (default-directory (lean4-find--loogle-root root)))
    (make-process
     :name "lean4-find-loogle" :buffer out :noquery t :connection-type 'pipe
     :command (append (list "lake" "env" (lean4-find--loogle-bin))
                      (lean4-find--loogle-args
                       query (lean4-find--loogle-index default-directory)))
     :sentinel
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (let* ((json (with-current-buffer out
                        (goto-char (point-min))
                        (ignore-errors (lean4-find--parse-json-here))))
                (raw (with-current-buffer out (string-trim (buffer-string)))))
           (kill-buffer out)
           (funcall callback
                    (and json (not (alist-get 'error json))
                         (lean4-find--loogle-hits json))
                    (cond ((alist-get 'error json))
                          ((null json) (if (string-empty-p raw) "no output from loogle" raw))))))))))

(defun lean4-find--url-error (err)
  "Readable text for ERR, the `:error' that `url-retrieve' reports."
  (pcase err
    (`(error http ,code) (format "the server answered with error %s" code))
    (`(error . ,rest) (format "%s" (string-join (mapcar (lambda (x) (format "%s" x)) rest) " ")))
    (_ (format "%s" err))))

(defun lean4-find--fetch (url data parse callback)
  "Get URL, or post the JSON string DATA to it, and call CALLBACK once.
CALLBACK gets (HITS ERROR-STRING); PARSE turns the JSON answer into hits
or signals an error.  Return a function that abandons the request."
  (let* ((url-request-method (if data "POST" "GET"))
         (url-request-extra-headers (and data '(("Content-Type" . "application/json"))))
         (url-request-data (and data (encode-coding-string data 'utf-8)))
         (url-show-status nil)
         ;; No version, system or address.
         (url-user-agent "lean4-find")
         (url-privacy-level 'high)
         timer buffer finished
         (finish (lambda (hits err)
                   (unless finished
                     (setq finished t)
                     (when timer (cancel-timer timer))
                     (when (buffer-live-p buffer)
                       (let ((proc (get-buffer-process buffer))
                             (kill-buffer-query-functions nil))
                         (when proc
                           (set-process-query-on-exit-flag proc nil)
                           (delete-process proc))
                         (when (buffer-live-p buffer) (kill-buffer buffer))))
                     (when callback (funcall callback hits err))))))
    (setq timer (run-at-time lean4-find-timeout nil finish nil
                             (format "no answer after %d seconds" lean4-find-timeout)))
    (condition-case err
        (setq buffer
              (url-retrieve
               url
               (lambda (status)
                 (setq buffer (current-buffer))
                 (let (hits err)
                   (if (plist-get status :error)
                       (setq err (lean4-find--url-error (plist-get status :error)))
                     (condition-case e
                         (progn
                           (goto-char (point-min))
                           (re-search-forward "\r?\n\r?\n")
                           (let ((start (point)))
                             (decode-coding-region start (point-max) 'utf-8)
                             (goto-char start)
                             (setq hits (funcall parse
                                                 (json-parse-buffer
                                                  :object-type 'alist :array-type 'list
                                                  :null-object nil :false-object nil)))))
                       (error (setq err (error-message-string e)))))
                   (funcall finish hits err)))
               nil t t))
      (error (funcall finish nil (error-message-string err))))
    (lambda ()
      (setq callback nil)
      (funcall finish nil nil))))

(defun lean4-find--run-loogle-online (query callback)
  "Send QUERY to the online Loogle; call CALLBACK with (HITS ERROR-STRING).
Return a function that abandons the request."
  (lean4-find--fetch
   (concat lean4-find-loogle-url "?q=" (url-hexify-string query)) nil
   (lambda (json)
     (when (alist-get 'error json) (error "%s" (alist-get 'error json)))
     (let ((hits (lean4-find--loogle-hits json)))
       (seq-take hits lean4-find-max-results)))
   callback))

(defun lean4-find--leansearch-hits (json)
  "Hits in LeanSearch's answer JSON."
  (let ((items (car json)))
    (delq nil
          (mapcar
           (lambda (item)
             (let ((r (alist-get 'result item)))
               (when r
                 (let ((name (alist-get 'name r))
                       (module (alist-get 'module_name r)))
                   (list :name (if (listp name) (string-join name ".") name)
                         :module (if (listp module) (string-join module ".") module)
                         :kind (alist-get 'kind r)
                         :type (or (alist-get 'type r) (alist-get 'signature r))
                         :doc (or (alist-get 'docstring r)
                                  (alist-get 'informal_description r)))))))
           items))))

(defun lean4-find--run-leansearch (query callback)
  "Send QUERY to LeanSearch; call CALLBACK with (HITS ERROR-STRING).
Return a function that abandons the request."
  (lean4-find--fetch
   lean4-find-leansearch-url
   (json-serialize `((query . ,(vector query))
                     (num_results . ,lean4-find-max-results)))
   #'lean4-find--leansearch-hits callback))

;;;; Declaration names

(defcustom lean4-find-names-limit 300
  "Maximum number of names listed at a time."
  :type 'integer)

(defun lean4-find--names-file (root)
  "File listing the declarations visible from project ROOT."
  (expand-file-name (concat (md5 (file-truename root)) ".tsv")
                    lean4-find-cache-directory))

(defcustom lean4-find-generated-names t
  "Whether to list names that aren't spelled out in the sources, too.
These are the ones attributes such as `@[to_additive]' make, and the fields
of structures.  Listing them needs a compiled library, the one Loogle reads
\(see `lean4-find-loogle-project'), and takes a few minutes in the
background each time that library is replaced."
  :type 'boolean)

(defun lean4-find--generated-file (root)
  "File listing the generated names for project ROOT."
  (expand-file-name (concat (md5 (file-truename (lean4-find--loogle-root root)))
                            "-generated.tsv")
                    lean4-find-cache-directory))

(defconst lean4-find--names-script
  "out=$1; awk=$2; shift 2
if [ -s \"$out\" ] && [ ! \"$awk\" -nt \"$out\" ] &&
   [ -z \"$(find \"$@\" -name '[!.]*.lean' -newer \"$out\" -print 2>/dev/null | head -n 1)\" ]
then exit 0; fi
work=$(mktemp -d \"$out.XXXXXX\") || exit 1
trap 'rm -rf \"$work\"' EXIT
mkdir \"$work/parts\" || exit 1
export LC_ALL=C
for dir; do
  find \"$dir\" -name .lake ! -path \"$dir\" -prune -o -name '[!.]*.lean' -type f -print0
done |
  xargs -0 -P \"${JOBS:-4}\" -n 500 sh -c 'awk=$1; parts=$2; shift 2
    exec awk -f \"$awk\" \"$@\" > \"$parts/$$\"' sh \"$awk\" \"$work/parts\" || exit 1
cat \"$work\"/parts/* > \"$work/all\" && mv \"$work/all\" \"$out\""
  "Shell script that lists declarations: OUT AWK-SCRIPT DIR...
Each awk writes a file of its own, so that lines can't get mixed up.")

(defconst lean4-find--generated-script
  "out=$1; awk=$2; lean=$3; names=$4; module=$5
work=$(mktemp -d \"$out.XXXXXX\") || exit 1
trap 'rm -rf \"$work\"' EXIT
cut -f 3 \"$names\" > \"$work/known\" &&
nice lake env lean --run \"$lean\" \"$module\" \"$work/known\" \"$work/raw\" >\"$work/log\" 2>&1 ||
  { head -n 3 \"$work/log\"; exit 1; }
LC_ALL=C awk -v listed=1 -f \"$awk\" \"$work/raw\" > \"$work/all\" && mv \"$work/all\" \"$out\""
  "Shell script that lists generated names: OUT AWK LEAN NAMES MODULE.")

(defun lean4-find--run-script (name script args callback)
  "Run the shell SCRIPT called NAME with ARGS, then call CALLBACK.
CALLBACK gets nil, or an error string.  Return the process."
  (let ((output (generate-new-buffer (format " *%s*" name))))
    (make-directory lean4-find-cache-directory t)
    (unless (executable-find "sh") (user-error "This needs a POSIX shell"))
    (make-process
     :name name :buffer output :noquery t :connection-type 'pipe
     :command (append (list "env" (format "JOBS=%d" (max 1 (num-processors)))
                            "sh" "-c" script name)
                      args)
     :sentinel
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (let ((text (with-current-buffer output (string-trim (buffer-string)))))
           (kill-buffer output)
           (funcall callback
                    (unless (and (eq (process-status proc) 'exit)
                                 (zerop (process-exit-status proc)))
                      (if (string-empty-p text) "can't list the declarations" text)))))))))

(defun lean4-find--script (name)
  "File NAME among the scripts of this package."
  (expand-file-name (concat "scripts/" name) lean4-find--dir))

(defun lean4-find--list-names (root callback)
  "Bring the list of declarations visible from ROOT up to date.
Then call CALLBACK with nil, or an error string.  Return the process."
  (lean4-find--run-script
   "lean4-find-names" lean4-find--names-script
   (append (list (lean4-find--names-file root) (lean4-find--script "names.awk"))
           (mapcar #'directory-file-name
                   (mapcar #'expand-file-name (lean4-find--source-roots root))))
   (lambda (err)
     (unless err (lean4-find--list-generated root))
     (funcall callback err))))

(defvar lean4-find--generated-tried nil
  "Files of generated names that this Emacs has tried to make.")

(defun lean4-find--library-file (project)
  "Compiled file of `lean4-find-loogle-module' in PROJECT or its packages."
  (let ((name (concat ".lake/build/lib/lean/"
                      (string-replace "." "/" lean4-find-loogle-module) ".olean")))
    (seq-find #'file-exists-p
              (mapcar (lambda (dir) (expand-file-name name dir))
                      (lean4-find--source-roots project)))))

(defun lean4-find--list-generated (root)
  "List the generated names for ROOT in the background if that is due."
  (let* ((project (lean4-find--loogle-root root))
         (out (lean4-find--generated-file root))
         (olean (lean4-find--library-file project)))
    (when (and lean4-find-generated-names
               (not (member out lean4-find--generated-tried))
               olean
               (file-newer-than-file-p olean out))
      (push out lean4-find--generated-tried)
      (message "lean4-find: listing generated names in the background…")
      (let ((default-directory project))
        (lean4-find--run-script
         "lean4-find-generated" lean4-find--generated-script
         (list out (lean4-find--script "names.awk") (lean4-find--script "generated.lean")
               (lean4-find--names-file root) lean4-find-loogle-module)
         (lambda (err)
           (message (if err "lean4-find: no generated names (%s)"
                      "lean4-find: generated names are listed now")
                    err)))))))

(defun lean4-find--normalize (word)
  "WORD as names.awk writes keys: lower case, without dots and underscores."
  (let ((case-fold-search nil))
    ;; Only ASCII letters, as awk does.
    (replace-regexp-in-string
     "[A-Z]+" #'downcase (replace-regexp-in-string "[._]" "" word) t t)))

(defun lean4-find--words (input)
  "Words of INPUT to look for in names."
  (delete "" (mapcar #'lean4-find--normalize (split-string input))))

(defun lean4-find--quote (text)
  "Extended regular expression for TEXT."
  (replace-regexp-in-string "[][.^$*+?(){}|\\\\]" "\\\\\\&" text))

(defun lean4-find--scattered-pattern (word)
  "Regular expression for the characters of WORD in order."
  (mapconcat (lambda (c) (lean4-find--quote (string c))) word "[^\t]*"))

(defun lean4-find--typo-pattern (word)
  "Regular expression for WORD with at most one mistake."
  (let ((n (length word))
        (forms (list (lean4-find--scattered-pattern word))))
    (when (>= n 5)
      (dotimes (i n)
        (let ((before (lean4-find--quote (substring word 0 i)))
              (after (lean4-find--quote (substring word (1+ i)))))
          (push (concat before "[^\t]?" after) forms)
          (when (< (1+ i) n)
            (push (concat before
                          (lean4-find--quote (string (aref word (1+ i)) (aref word i)))
                          (lean4-find--quote (substring word (+ i 2))))
                  forms)))))
    (concat "(" (string-join forms "|") ")")))

(defun lean4-find--rank (files input pattern typos callback)
  "Find the best lines of FILES for INPUT, whose keys match PATTERN of each word.
TYPOS says that a word may have a mistake.  Call CALLBACK with a list of
\(COST NAME KIND PLACE TYPE), and return the process."
  (let* ((words (lean4-find--words input))
         (files (mapconcat #'shell-quote-argument files " "))
         (output (generate-new-buffer " *lean4-find-rank*"))
         (process-environment
          ;; Bytes are several times faster to match than characters.
          (append (list "LC_ALL=C"
                        (concat "LEAN4_FIND_WORDS=" (string-join words " "))
                        (concat "LEAN4_FIND_LITERAL="
                                (string-join (seq-filter
                                              (lambda (w) (string-match-p ".[._]." w))
                                              (split-string (downcase input)))
                                             " "))
                        (concat "LEAN4_FIND_TYPOS=" (if typos "1" "")))
                  process-environment))
         (locale-coding-system 'utf-8))
    (make-process
     :name "lean4-find-rank" :buffer output :noquery t :connection-type 'pipe
     :coding 'utf-8
     :command
     (list
      "sh" "-c"
      (concat
       (mapconcat (lambda (word)
                    (prog1 (concat "grep -a -h -E -e "
                                   (shell-quote-argument (concat "^[^\t]*" (funcall pattern word)))
                                   " " files)
                      (setq files "")))
                  words " | ")
       " | awk -f " (shell-quote-argument (lean4-find--script "rank.awk"))
       " | sort -s -n -k 1,1 | head -n "
       (number-to-string (* 2 lean4-find-names-limit))))
     :sentinel
     (lambda (proc _event)
       (pcase (process-status proc)
         ('exit
          (let (rows)
            (with-current-buffer output
              (goto-char (point-min))
              (while (not (eobp))
                (let ((fields (split-string (buffer-substring (point) (line-end-position))
                                            "\t")))
                  (when (nth 5 fields)
                    (push (cons (string-to-number (car fields)) (nthcdr 3 fields)) rows)))
                (forward-line 1)))
            (kill-buffer output)
            (funcall callback (nreverse rows))))
         ('signal (kill-buffer output)))))))

(defun lean4-find--find-in (files input callback)
  "Call CALLBACK with the hits in the lists FILES that match INPUT, best first.
Each word of INPUT is looked for in any order; case, dots and underscores
don't matter.  When few names have the words as they are, names that have
their letters in order follow, and then names that differ in one letter.
Return a function that abandons the search."
  (let* ((words (lean4-find--words input))
         (letters (apply #'+ (mapcar #'length words)))
         process)
    (cl-labels
        ((run (pattern typos then)
           (setq process (lean4-find--rank files input pattern typos then)))
         (scattered (rows)
           (if (and (< (length rows) 40) (>= letters 3))
               (run #'lean4-find--scattered-pattern nil
                    (lambda (more) (mistyped (together rows more))))
             (mistyped rows)))
         (together (rows more)
           ;; MORE includes ROWS.  Next to those, only good ones are of use.
           (if (null rows)
               more
             (let ((good (+ (caar rows) 42)))
               (seq-filter (lambda (row) (or (<= (car row) good) (member row rows)))
                           more))))
         (mistyped (rows)
           (if (and (>= letters 5) (or (null rows) (> (caar rows) 60)))
               (run #'lean4-find--typo-pattern t #'finish)
             (finish rows)))
         (finish (rows)
           (let ((seen (make-hash-table :test 'equal)) hits)
             (dolist (row rows)
               (unless (gethash (nth 1 row) seen)
                 (puthash (nth 1 row) t seen)
                 (push (append (lean4-find--name-hit (cdr row)) (list :cost (car row)))
                       hits)))
             (funcall callback (seq-take (nreverse hits) lean4-find-names-limit)))))
      (if (and words files)
          (run #'lean4-find--quote nil #'scattered)
        (funcall callback nil)))
    (lambda () (when (process-live-p process) (delete-process process)))))

(defun lean4-find--find-names (root input callback)
  "Call CALLBACK with the declarations seen from ROOT whose name matches INPUT.
Return a function that abandons the search."
  (lean4-find--find-in (cl-remove-if-not #'file-exists-p
                                          (list (lean4-find--names-file root)
                                                (lean4-find--generated-file root)))
                        input callback))

(defun lean4-find--name-hit (fields)
  "Hit for FIELDS: name, kind, place and type."
  (let* ((place (nth 2 fields))
         (colon (string-match ":[0-9]+\\'" place))
         (where (substring place 0 colon))
         (line (string-to-number (substring place (1+ colon)))))
    (append
     (list :name (nth 0 fields) :kind (nth 1 fields)
           :type (string-trim
                  (replace-regexp-in-string
                   "[ \t]*\\(?::=.*\\|\\_<where\\)\\'" "" (or (nth 3 fields) ""))))
     (if (string-suffix-p ".lean" where)
         (list :file where :line line)
       ;; A generated name; the line is that of the compiled library.
       (list :module where :built-line line)))))

;;;; Files

(defun lean4-find--files-file (root)
  "File listing the Lean files visible from project ROOT."
  (expand-file-name (concat (md5 (file-truename root)) "-files.tsv")
                    lean4-find-cache-directory))

(defconst lean4-find--files-script
  "out=$1; awk=$2; shift 2
export LC_ALL=C
work=$(mktemp \"$out.XXXXXX\") || exit 1
trap 'rm -f \"$work\"' EXIT
for dir; do
  find \"$dir\" -name '.?*' ! -path \"$dir\" -prune -o -name '[!.]*.lean' -type f -print |
    DIR=$dir awk '{
      name = substr($0, length(ENVIRON[\"DIR\"]) + 2)
      sub(/\\.lean$/, \"\", name)
      gsub(\"/\", \".\", name)
      print name \"\\tfile\\t\" $0 \":1\\t\" }'
done | awk -v listed=1 -f \"$awk\" > \"$work\" && mv \"$work\" \"$out\""
  "Shell script that lists files, named as modules: OUT AWK-SCRIPT DIR...")

(defun lean4-find--list-files (root callback)
  "List the Lean files of project ROOT, its packages and Lean.
Then call CALLBACK with nil, or an error string.  Return the process."
  (lean4-find--run-script
   "lean4-find-ivy-file" lean4-find--files-script
   (append (list (lean4-find--files-file root) (lean4-find--script "names.awk"))
           (mapcar #'directory-file-name
                   (mapcar #'expand-file-name (lean4-find--source-roots root))))
   callback))

(defun lean4-find--find-files (root input callback)
  "Call CALLBACK with the files seen from ROOT whose path matches INPUT.
Return a function that abandons the search."
  (lean4-find--find-in
   (cl-remove-if-not #'file-exists-p (list (lean4-find--files-file root)))
   (mapconcat (lambda (word)
                (string-replace "/" "." (string-remove-suffix ".lean" word)))
              (split-string input) " ")
   callback))

;;;; Acting on a hit

(defface lean4-find-kind '((t :inherit font-lock-keyword-face))
  "Face for the kind of a declaration in completion lists.")

(defface lean4-find-match '((t :inherit (font-lock-warning-face bold)))
  "Face for the parts of a name that match what was typed.")

(defun lean4-find--short-kind (kind)
  "KIND in at most four letters."
  (or (cdr (assoc kind '(("theorem" . "thm") ("lemma" . "thm") ("abbrev" . "def")
                         ("opaque" . "def") ("instance" . "inst") ("structure" . "str")
                         ("class" . "cls") ("inductive" . "ind") ("axiom" . "ax")
                         ("constructor" . "ctor") ("field" . "fld") ("definition" . "def"))))
      (and (stringp kind) (substring kind 0 (min 4 (length kind))))
      ""))

(defun lean4-find--highlight (name words)
  "NAME with the parts that match WORDS highlighted."
  (let ((name (copy-sequence name)) (case-fold-search t))
    (dolist (word words name)
      (let* ((letters (mapcar (lambda (c) (regexp-quote (string c))) word))
             (joined (string-join letters "[._/]*"))
             (last (or (string-match "[^./]*\\'" (string-remove-suffix ".lean" name)) 0)))
        (if (or (string-match joined name last) (string-match joined name))
            (put-text-property (match-beginning 0) (match-end 0) 'face 'lean4-find-match name)
          (let* ((all (string-join letters ".*?"))
                 (at (if (string-match all name last) last 0)))
            (when (string-match all name at)
              (dolist (letter letters)
                (when (string-match letter name at)
                  (put-text-property (match-beginning 0) (match-end 0)
                                     'face 'lean4-find-match name)
                  (setq at (match-end 0)))))))))))

(defun lean4-find--format-hits (hits width &optional words)
  "Lines of at most WIDTH columns that describe HITS, for completion lists.
WORDS are highlighted in the names."
  (let ((column (min (/ (* width 3) 5)
                     (apply #'max 24 (mapcar (lambda (h) (length (plist-get h :name)))
                                             (seq-take hits 12))))))
    (mapcar
     (lambda (hit)
      (if (equal (plist-get hit :kind) "file")
          (truncate-string-to-width
           (lean4-find--highlight (lean4-find--hit-path hit) words) width nil nil "…")
       (let ((name (lean4-find--highlight (or (plist-get hit :name) "?") words))
             (type (replace-regexp-in-string
                    "[ \t\n]+" " " (string-trim (or (plist-get hit :type) "")))))
         (truncate-string-to-width
          (concat (propertize (format "%-5s" (lean4-find--short-kind (plist-get hit :kind)))
                              'face 'lean4-find-kind)
                  name
                  (make-string (max 0 (- column (length name))) ?\s)
                  "  "
                  (propertize type 'face 'shadow))
          width nil nil "…"))))
     hits)))

(defun lean4-find--hit-path (hit)
  "Path of the file HIT inside its package."
  (concat (string-replace "." "/" (plist-get hit :name)) ".lean"))

(defun lean4-find--hit-place (hit root)
  "Return (FILE . LINE) of HIT as seen from ROOT, or nil."
  (let* ((module (plist-get hit :module))
         (built (and lean4-find-loogle-project module
                     (lean4-find--module-file module (lean4-find--loogle-root root))))
         (file (or (plist-get hit :file) (lean4-find--module-file module root) built)))
    (and file
         (cons file
               (or (plist-get hit :line)
                   (and (plist-get hit :built-line)
                        (lean4-find--same-line (or built file) (plist-get hit :built-line) file))
                   (lean4-find--find-line file (plist-get hit :name)))))))

(defun lean4-find--same-line (from line to)
  "Line of file TO with the text that LINE has in FROM, the nearest if several."
  (if (equal from to)
      line
    (let ((text (with-temp-buffer
                  (insert-file-contents from)
                  (forward-line (1- line))
                  (buffer-substring (point) (line-end-position))))
          (best nil))
      (with-temp-buffer
        (insert-file-contents to)
        (let ((n 0))
          (while (not (eobp))
            (setq n (1+ n))
            (when (and (equal text (buffer-substring (point) (line-end-position)))
                       (or (null best) (< (abs (- n line)) (abs (- best line)))))
              (setq best n))
            (forward-line 1))
          (or best (min line (max n 1))))))))

(defun lean4-find--hit-module (hit root)
  "Module that declares HIT, as seen from ROOT."
  (or (plist-get hit :module)
      (let* ((file (plist-get hit :file))
             (dir (and file
                       (car (sort (cl-remove-if-not
                                   (lambda (dir) (file-in-directory-p file dir))
                                   (lean4-find--source-roots root))
                                  (lambda (a b) (> (length a) (length b))))))))
        (and dir (string-replace
                  "/" "." (file-name-sans-extension (file-relative-name file dir)))))))

(declare-function evil-set-jump "evil-jumps")

(defun lean4-find-visit (hit root &optional open)
  "Open the source of HIT, found from ROOT.
OPEN is the function that visits the file, by default `find-file'."
  (let ((place (lean4-find--hit-place hit root)))
    (unless place
      (user-error "No source here for %s (%s)" (plist-get hit :name) (plist-get hit :module)))
    (if (fboundp 'evil-set-jump)
        (evil-set-jump)
      (push-mark nil t))
    (xref-push-marker-stack)
    (funcall (or open #'find-file) (car place))
    ;; A file that is open already stays where it was.
    (unless (equal (plist-get hit :kind) "file")
      (widen)
      (goto-char (point-min))
      (forward-line (1- (cdr place)))
      (recenter))))

(defun lean4-find-visit-other-window (hit root)
  "Open the source of HIT, found from ROOT, in another window."
  (lean4-find-visit hit root #'find-file-other-window))

(defun lean4-find-insert-name (hit _root)
  "Insert the name of HIT."
  (insert (plist-get hit :name)))

(defun lean4-find-add-import (hit root)
  "Import the module of HIT, found from ROOT, in the current buffer."
  (let ((module (lean4-find--hit-module hit root)))
    (unless module (user-error "Don't know the module of %s" (plist-get hit :name)))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (let ((header (lean4-find--header-end)))
          (cond
           ((and buffer-file-name
                 (equal module (lean4-find--hit-module (list :file buffer-file-name) root)))
            (message "%s is declared in this file" (plist-get hit :name)))
           ((re-search-forward (format "^\\(?:public +\\)?\\(?:meta +\\)?import +\\(?:all +\\)?%s[ \t]*$"
                                       (regexp-quote module))
                               header t)
            (message "%s is already imported" module))
           (t
            (let ((public (re-search-forward "^public +import " header t)))
              (goto-char header)
              (unless (bolp) (insert "\n"))
              (insert (if public "public " "") "import " module "\n")
              (message "Added import %s" module)))))))))

(defun lean4-find--header-end ()
  "Position where another import can go in the current Lean buffer."
  (save-excursion
    (goto-char (point-min))
    (let ((end (point)) (go t))
      (while go
        (skip-chars-forward " \t\n")
        (cond
         ((looking-at "/-[^-!]\\|/-$")
          (if (search-forward "-/" nil t)
              (progn (forward-line 1) (setq end (point)))
            (setq go nil)))
         ((looking-at "--") (forward-line 1))
         ((looking-at "module[ \t]*$\\|\\(?:public +\\)?\\(?:meta +\\)?import ")
          (forward-line 1)
          (setq end (point)))
         (t (setq go nil))))
      end)))

(defun lean4-find-browse-docs (hit root)
  "Open the online documentation of HIT, found from ROOT, in a browser."
  (let ((module (lean4-find--hit-module hit root)))
    (unless module (user-error "Don't know the module of %s" (plist-get hit :name)))
    (browse-url (concat "https://leanprover-community.github.io/mathlib4_docs/"
                        (string-replace "." "/" module) ".html"
                        (if (equal (plist-get hit :kind) "file")
                            ""
                          (concat "#" (url-hexify-string (plist-get hit :name))))))))

;;;; Results buffer

(defvar compilation-error-regexp-alist-alist)
(add-to-list 'compilation-error-regexp-alist-alist
             '(lean4-find "^\\([^ \n:]+\\.lean\\):\\([0-9]+\\): " 1 2))

(defvar lean4-find-results-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map "g" #'lean4-find-refresh)
    map)
  "Keys in the buffer of results.")

(declare-function evil-local-set-key "evil-core")

(define-derived-mode lean4-find-results-mode compilation-mode "Lean4-Find"
  "Major mode for results of Loogle and LeanSearch.
\\<lean4-find-results-mode-map>RET opens the declaration.
\\[lean4-find-refresh] searches again."
  (setq-local compilation-error-regexp-alist '(lean4-find))
  (setq-local compilation-error-screen-columns nil)
  ;; `g' is a prefix in evil.
  (when (fboundp 'evil-local-set-key)
    (evil-local-set-key 'motion "gr" #'lean4-find-refresh)
    (evil-local-set-key 'normal "gr" #'lean4-find-refresh)))

(defvar-local lean4-find--request nil
  "Search that filled this buffer, as (SOURCE . QUERY).")

(defun lean4-find--indent (text)
  "TEXT with its lines indented."
  (replace-regexp-in-string "^" "    " (string-trim text)))

(defun lean4-find--truncate-lines (text n)
  "The first N lines of TEXT."
  (let ((lines (split-string (string-trim text) "\n")))
    (string-join (if (> (length lines) n)
                     (append (seq-take lines n) '("…"))
                   lines)
                 "\n")))

(defun lean4-find--insert-hit (hit root)
  "Insert HIT, found from ROOT."
  (let* ((name (or (plist-get hit :name) "?"))
         (place (lean4-find--hit-place hit root))
         (file (car place))
         (kind (or (and place (lean4-find--decl-kind file (cdr place) name))
                   (plist-get hit :kind)))
         (type (plist-get hit :type))
         (doc (plist-get hit :doc)))
    (if place
        (insert (format "%s:%d: "
                        (if (file-in-directory-p file root) (file-relative-name file root) file)
                        (cdr place)))
      (insert (format "%s (source not found): " (or (plist-get hit :module) "?"))))
    (insert (propertize name 'face 'lean4-find-name))
    (when (and (stringp kind) (not (string-empty-p kind)))
      (insert (lean4-find--kind-tag kind)))
    (insert "\n")
    (when (and type (not (string-blank-p type)))
      (insert (lean4-find--indent type) "\n"))
    (when (and doc (not (string-blank-p doc)))
      (insert (propertize (lean4-find--indent
                           (lean4-find--truncate-lines doc lean4-find-doc-lines))
                          'face 'font-lock-doc-face)
              "\n"))
    (insert "\n")))

(defun lean4-find--show (root request label hits err)
  "Show what REQUEST found from ROOT: HITS, or the text ERR.
LABEL names the service."
  (let ((buffer (get-buffer-create "*lean4-find*")))
    (with-current-buffer buffer
      (lean4-find-results-mode)
      (setq default-directory root
            lean4-find--request request)
      (setq-local compilation-directory root)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "%s: %s — %s\n\n" label (cdr request)
                        (cond (err (car (split-string err "\n")))
                              ((= 1 (length hits)) "1 result")
                              (t (format "%d results" (length hits))))))
        (dolist (hit hits) (lean4-find--insert-hit hit root))
        (goto-char (point-min))
        (set-buffer-modified-p nil))
      (when hits (ignore-errors (compilation-next-error 1))))
    (pop-to-buffer buffer)))

;;;; Typing symbols

;; Prompts turn \\alpha into α with what the Lean modes have for it.

(declare-function lean4-abbrev-convert-string "ext:lean4-abbrev")
(declare-function lean4-abbrev-expansion "ext:lean4-abbrev")
(declare-function lean4-abbrev-mode "ext:lean4-abbrev")
(defvar nael-abbrev-singleton-table)

(defun lean4-find--convert-symbol (&optional finish)
  "Replace the abbreviation before point in the prompt if it is complete.
With FINISH, also if it could be the start of a longer one."
  (let* ((input (buffer-substring-no-properties (minibuffer-prompt-end) (point)))
         (start (string-match "\\\\[^\\]*\\'" input))
         (text (and start (substring input start)))
         (new (and text (lean4-abbrev-convert-string text finish))))
    (unless (equal text new)
      ;; A pair of brackets says where point goes: "⟨$CURSOR⟩".
      (let* ((whole (lean4-abbrev-expansion (substring text 1)))
             (pair (or whole (lean4-abbrev-expansion (substring text 1 -1))))
             (cursor (and pair (string-search "$CURSOR" pair))))
        (delete-region (- (point) (length text)) (point))
        (if (not cursor)
            (insert new)
          (insert (substring pair 0 cursor) (if whole "" (substring text -1)))
          (save-excursion (insert (substring pair (+ cursor (length "$CURSOR"))))))))))

(defun lean4-find--finish-symbol ()
  "Replace the abbreviation before point, as no more of it will be typed."
  (cond ((fboundp 'lean4-abbrev-convert-string) (lean4-find--convert-symbol t))
        ((and abbrev-mode (bound-and-true-p nael-abbrev-singleton-table)) (expand-abbrev))))

(defun lean4-find--type-symbols ()
  "Let abbreviations such as \\alpha be typed in this prompt."
  (cond
   ;; cjrl/lean4-mode.  Its own mode loses track when ivy writes the prompt anew.
   ((fboundp 'lean4-abbrev-convert-string)
    (when (bound-and-true-p lean4-abbrev-mode) (lean4-abbrev-mode -1))
    (add-hook 'post-self-insert-hook #'lean4-find--convert-symbol nil t))
   ;; leanprover-community/lean4-mode.
   ((assoc "Lean" input-method-alist)
    (activate-input-method "Lean"))
   ((bound-and-true-p nael-abbrev-singleton-table)
    (setq-local local-abbrev-table nael-abbrev-singleton-table)
    (abbrev-mode 1))))

;;;; Loogle and LeanSearch

(defun lean4-find--service (source root)
  "How to search with SOURCE, `loogle' or `leansearch', from ROOT.
Return (LABEL . FUNCTION); FUNCTION takes a query and a callback for
\(HITS ERROR-STRING), and returns a process or a function that stops it."
  (if (eq source 'leansearch)
      (cons "LeanSearch (online)" #'lean4-find--run-leansearch)
    (let ((problem (lean4-find--loogle-problem root)))
      (cond ((not problem)
             (cons "Loogle (local)"
                   (lambda (query done) (lean4-find--run-loogle root query done))))
            (lean4-find-loogle-online
             (cons "Loogle (online)" #'lean4-find--run-loogle-online))
            (t (user-error "Loogle: %s" problem))))))

(defun lean4-find--search (source query root)
  "Search for QUERY with SOURCE from ROOT, and show the results in a buffer."
  (let ((query (string-trim query)))
    (when (string-empty-p query) (user-error "Nothing to search for"))
    (pcase-let ((`(,label . ,run) (lean4-find--service source root)))
      (message "Asking %s…" label)
      (funcall run query
               (lambda (hits err)
                 (lean4-find--show root (cons source query) label hits err))))))

(defun lean4-find--read-query (source)
  "Read a text to search for with SOURCE."
  (let ((prompt (format "%s: " (car (lean4-find--service source (lean4-find--root)))))
        (symbol (thing-at-point 'symbol t)))
    (minibuffer-with-setup-hook
        (:append (lambda ()
                   (lean4-find--type-symbols)
                   (add-hook 'minibuffer-exit-hook #'lean4-find--finish-symbol nil t)))
      (read-string prompt nil 'lean4-find-history symbol))))

;;;###autoload
(defun lean4-find-loogle (query)
  "Search for QUERY, a pattern or type, with Loogle.
The prompt says whether Loogle runs on this computer or online, where it
receives the text."
  (interactive (list (lean4-find--read-query 'loogle)))
  (lean4-find--search 'loogle query (lean4-find--root)))

;;;###autoload
(defun lean4-find-leansearch (query)
  "Search for QUERY, in plain English, with LeanSearch.
LeanSearch is an online service, which receives the text."
  (interactive (list (lean4-find--read-query 'leansearch)))
  (lean4-find--search 'leansearch query (lean4-find--root)))

(defun lean4-find-refresh ()
  "Search again for what this buffer shows."
  (interactive)
  (unless lean4-find--request (user-error "Nothing was searched for here"))
  (lean4-find--search (car lean4-find--request) (cdr lean4-find--request)
                      default-directory))

;;;###autoload
(defun lean4-find-setup-loogle ()
  "Download and build Loogle for the current project's version of Lean.
See `lean4-find-loogle-project'."
  (interactive)
  (let ((project (lean4-find--loogle-root (lean4-find--root))))
    (make-directory lean4-find-cache-directory t)
    (async-shell-command
     (mapconcat #'shell-quote-argument
                (list "bash" (lean4-find--script "setup-loogle.sh")
                      (expand-file-name lean4-find-loogle-dir)
                      project (lean4-find--loogle-index project))
                " ")
     "*lean4-find-setup*")))

;;;; Listing names and files as you type, with `completing-read'

(defun lean4-find--wait (function &rest args)
  "Call FUNCTION with ARGS and a callback, and return what that gets.
If interrupted, stop the process or call the function that FUNCTION returns."
  (let* ((result 'none)
         (job (apply function (append args (list (lambda (value) (setq result value)))))))
    (unwind-protect
        (while (eq result 'none) (accept-process-output nil 0.02))
      (when (eq result 'none)
        (if (functionp job) (funcall job) (delete-process job))))
    result))

(defvar lean4-find--hits nil
  "Hash table from the listed candidates to their hits.")

(defun lean4-find--table (files root)
  "Completion table for the names seen from ROOT, or files if FILES.
It is searched anew for each text, and finds more than prefixes, so its
category has a completion style that takes what it finds as it is."
  (let ((last nil) (found nil))
    (cl-flet ((search (text)
                (unless (equal text last)
                  (setq found
                        (and (>= (length (string-trim text)) lean4-find-min-chars)
                             (mapcar
                              (lambda (hit)
                                (let ((name (if files (lean4-find--hit-path hit)
                                              (plist-get hit :name))))
                                  (puthash name hit lean4-find--hits)
                                  (lean4-find--highlight name (lean4-find--words text))))
                              (lean4-find--wait
                               (if files #'lean4-find--find-files #'lean4-find--find-names)
                               root text)))
                        last text))
                found))
      (lambda (text _predicate action)
        (pcase action
          ('metadata
           `(metadata (category . lean4-find)
                      (display-sort-function . identity)
                      (cycle-sort-function . identity)
                      ,@(unless files
                          '((affixation-function . lean4-find--affixes)))))
          ('t (search text))
          ('lambda (and (gethash text lean4-find--hits) t))
          ('nil (and (search text) text)))))))

(defun lean4-find--affixes (names)
  "NAMES with their kinds and types."
  (let ((width (min 60 (apply #'max 24 (mapcar #'length (seq-take names 12))))))
    (mapcar
     (lambda (name)
       (let ((hit (gethash (substring-no-properties name) lean4-find--hits)))
         (list name
               (propertize (format "%-5s" (lean4-find--short-kind (plist-get hit :kind)))
                           'face 'lean4-find-kind)
               (concat (make-string (+ 2 (max 0 (- width (length name)))) ?\s)
                       (propertize (truncate-string-to-width
                                    (or (plist-get hit :type) "")
                                    (max 20 (- (frame-width) width 10)) nil nil "…")
                                   'face 'shadow)))))
     names)))

(defun lean4-find--all-completions (text table predicate _point)
  "All that TABLE finds for TEXT with PREDICATE, as a completion style."
  (all-completions text table predicate))

(defun lean4-find--try-completion (text table predicate point)
  "Keep TEXT and POINT if TABLE finds anything with PREDICATE."
  (and (funcall table text predicate t) (cons text point)))

(add-to-list 'completion-styles-alist
             '(lean4-find lean4-find--try-completion lean4-find--all-completions
                          "What lean4-find finds, in its order."))
(add-to-list 'completion-category-defaults '(lean4-find (styles lean4-find)))

(defvar lean4-find--then nil
  "What to do after the prompt.
It is a cons (ACTION . FUNCTION), whose function takes a hit and the project,
or (SOURCE . QUERY) to search with Loogle or LeanSearch.")

(defun lean4-find--choose-with (function)
  "Command that chooses the current candidate and calls FUNCTION with it."
  (lambda ()
    (interactive)
    (setq lean4-find--then (cons 'action function))
    (call-interactively (or (key-binding (kbd "RET")) #'exit-minibuffer))))

(defun lean4-find--leave-for (source)
  "Command that searches for the text in the prompt with SOURCE instead."
  (lambda ()
    (interactive)
    (lean4-find--finish-symbol)
    (setq lean4-find--then (cons source (minibuffer-contents-no-properties)))
    (exit-minibuffer)))

(defvar lean4-find-minibuffer-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "M-l") (lean4-find--leave-for 'loogle))
    (define-key map (kbd "M-n") (lean4-find--leave-for 'leansearch))
    (define-key map (kbd "M-o j") (lean4-find--choose-with #'lean4-find-visit-other-window))
    (define-key map (kbd "M-o i") (lean4-find--choose-with #'lean4-find-insert-name))
    (define-key map (kbd "M-o m") (lean4-find--choose-with #'lean4-find-add-import))
    (define-key map (kbd "M-o d") (lean4-find--choose-with #'lean4-find-browse-docs))
    map)
  "Keys in the prompts of `lean4-find' and `lean4-find-file'.
Ivy's prompts have their own.")

(defun lean4-find--read (files initial)
  "Find a name, or a file if FILES, starting with the text INITIAL."
  (let* ((root (lean4-find--root))
         (list-file (if files (lean4-find--files-file root) (lean4-find--names-file root)))
         (lister (if files #'lean4-find--list-files #'lean4-find--list-names))
         (lean4-find--hits (make-hash-table :test 'equal))
         (lean4-find--then nil)
         choice)
    (if (file-exists-p list-file)
        ;; Search the last list, and bring it up to date meanwhile.
        (funcall lister root (lambda (err) (when err (message "lean4-find: %s" err))))
      (message "Listing the Lean %s…" (if files "files" "names"))
      (when-let* ((err (lean4-find--wait lister root)))
        (user-error "Can't make the list: %s" err)))
    (minibuffer-with-setup-hook
        (:append
         (lambda ()
           (use-local-map (make-composed-keymap lean4-find-minibuffer-map
                                                (current-local-map)))
           (lean4-find--type-symbols)))
      (setq choice (completing-read
                    (if files "Lean file: " "Lean name: ")
                    (lean4-find--table files root) nil t initial
                    (if files 'lean4-find-file-history 'lean4-find-history))))
    (pcase lean4-find--then
      (`(,(and source (or 'loogle 'leansearch)) . ,query)
       (lean4-find--search source query root))
      (then
       (let ((hit (gethash (substring-no-properties choice) lean4-find--hits)))
         (unless hit (user-error "Nothing chosen"))
         (funcall (or (cdr then) #'lean4-find-visit) hit root))))))

;;;; Commands

(declare-function lean4-find-ivy "lean4-find-ivy")

(defun lean4-find--start (files initial)
  "Find a name, or a file if FILES, starting with the text INITIAL."
  (if (or (eq lean4-find-interface 'ivy)
          (and (eq lean4-find-interface 'auto) (bound-and-true-p ivy-mode)))
      (progn (require 'lean4-find-ivy)
             (lean4-find-ivy files initial))
    (lean4-find--read files initial)))

;;;###autoload
(defun lean4-find (&optional initial)
  "Find a Lean theorem or definition by any parts of its name.
Words match in any order, and case, dots, underscores, left out letters and
single typing mistakes don't matter.  Choosing a name opens its source; see
`lean4-find-minibuffer-map' for the keys that do something else with it, or
search for the text with Loogle or LeanSearch.
INITIAL is the text to start with; interactively, the region if active."
  (interactive (list (and (use-region-p)
                          (buffer-substring-no-properties (region-beginning) (region-end)))))
  (lean4-find--start nil initial))

;;;###autoload
(defun lean4-find-file (&optional initial)
  "Find a Lean file of this project, its packages (such as Mathlib) or Lean.
It matches any parts of the path, as `lean4-find' does with names.
INITIAL is the text to start with."
  (interactive)
  (lean4-find--start t initial))

(provide 'lean4-find)
;;; lean4-find.el ends here
