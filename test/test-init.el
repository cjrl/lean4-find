;;; test-init.el --- Load path for the tests -*- lexical-binding: t -*-

;;; Commentary:

;; Loaded first by every Makefile target.  Dependencies live in .deps/,
;; so the tests never touch the user's own Emacs configuration.
;; LEAN4_FIND_TEST_MODE says which Lean major mode to test with: `fork'
;; (cjrl/lean4-mode), `community' (leanprover-community/lean4-mode) or
;; `nael'.

;;; Code:

(require 'package)

(setq load-prefer-newer t)

(defconst lean4-find-test-root
  (file-name-directory
   (directory-file-name (file-name-directory (or load-file-name buffer-file-name))))
  "Root directory of the checkout.")

(defconst lean4-find-test-deps (expand-file-name ".deps" lean4-find-test-root)
  "Where the dependencies are.")

(defconst lean4-find-test-lean-mode
  (let ((v (getenv "LEAN4_FIND_TEST_MODE")))
    (if (or (null v) (string-empty-p v)) 'fork (intern v)))
  "The Lean major mode to test with.")

(defconst lean4-find-test-major-mode
  (if (eq lean4-find-test-lean-mode 'nael) 'nael-mode 'lean4-mode)
  "The command turning on that major mode.")

(setq package-user-dir (expand-file-name "elpa" lean4-find-test-deps)
      package-archives '(("gnu" . "https://elpa.gnu.org/packages/")
                         ("nongnu" . "https://elpa.nongnu.org/nongnu/")
                         ("melpa" . "https://melpa.org/packages/")))
(package-initialize)

(add-to-list 'load-path lean4-find-test-root)
(add-to-list 'load-path (expand-file-name
                         (pcase lean4-find-test-lean-mode
                           ('nael "nael/nael")
                           (mode (symbol-name mode)))
                         lean4-find-test-deps))

(provide 'test-init)
;;; test-init.el ends here
