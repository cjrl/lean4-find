;;; install-deps.el --- Install test dependencies into .deps/ -*- lexical-binding: t -*-

;;; Commentary:

;; Usage: emacs -Q --batch -l test/test-init.el -l test/install-deps.el

;;; Code:

(defconst lean4-find-test-packages '(ivy vertico package-lint magit-section dash lsp-mode)
  "Packages needed to run the package and the Lean modes, and to lint.")

(defconst lean4-find-test-repositories
  '(("fork" "https://github.com/cjrl/lean4-mode" "evil-mode")
    ("community" "https://github.com/leanprover-community/lean4-mode" nil)
    ("nael" "https://codeberg.org/mekeor/nael" nil))
  "The Lean major modes: (DIRECTORY URL BRANCH).")

(when-let* ((missing (seq-remove #'package-installed-p lean4-find-test-packages)))
  (package-refresh-contents)
  (let ((package-install-upgrade-built-in t))
    (mapc #'package-install missing)))

(pcase-dolist (`(,dir ,url ,branch) lean4-find-test-repositories)
  (let ((dir (expand-file-name dir lean4-find-test-deps)))
    (unless (file-directory-p dir)
      (unless (= 0 (apply #'call-process "git" nil nil nil "clone" "-q" "--depth" "1"
                          (append (and branch (list "-b" branch)) (list url dir))))
        (error "Could not clone %s" url)))))

;;; install-deps.el ends here
