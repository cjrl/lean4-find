;;; lean4-find-test.el --- Tests for lean4-find -*- lexical-binding: t -*-

;;; Commentary:

;; Run with `make test'.

;;; Code:

(require 'ert)
(require 'test-init)
(require 'lean4-find)

(defun lean4-find-test--fixture ()
  (let ((f (make-temp-file "ls-" nil ".lean")))
    (with-temp-file f
      (insert "import Mathlib\n"               ; 1
              "namespace Nat\n"                ; 2
              "/-- doc -/\n"                   ; 3
              "@[simp] protected theorem succ_le : True := trivial\n" ; 4
              "section Foo\n"                  ; 5
              "lemma bar (n : Nat) : True := trivial\n" ; 6
              "end Foo\n"                      ; 7
              "end Nat\n"                      ; 8
              "theorem Int.succ_le : True := trivial\n" ; 9
              "structure Pt where\n  x : Nat\n" ; 10
              "private noncomputable def _root_.top : Nat := 0\n")) ; 12
    f))

(ert-deftest lean4-find-find-line ()
  (let ((f (lean4-find-test--fixture)))
    (should (= 4 (lean4-find--find-line f "Nat.succ_le")))
    (should (= 6 (lean4-find--find-line f "Nat.bar")))
    (should (= 9 (lean4-find--find-line f "Int.succ_le")))
    (should (= 12 (lean4-find--find-line f "top")))
    (should (= 10 (lean4-find--find-line f "Pt.x")))   ; field -> structure
    (should (= 1 (lean4-find--find-line f "Nope.missing")))))

(ert-deftest lean4-find-kinds ()
  (let ((f (lean4-find-test--fixture)))
    (should (equal "theorem" (lean4-find--decl-kind f 4 "Nat.succ_le")))
    (should (equal "lemma" (lean4-find--decl-kind f 6 "Nat.bar")))
    (should (equal "structure" (lean4-find--decl-kind f 10 "Pt")))
    (should (equal "def" (lean4-find--decl-kind f 12 "top")))
    (should-not (lean4-find--decl-kind f 10 "Pt.x"))
    (let ((tag (lean4-find--kind-tag "lemma")))
      (should (equal "lemma" (substring-no-properties tag 1)))
      (should (eq 'lean4-find-kind-proof (get-text-property 1 'face tag)))
      (should (get-text-property 0 'display tag)))))

(ert-deftest lean4-find-parse-and-jump ()
  (let* ((root (make-temp-file "ls-root" t))
         (file (expand-file-name "Mathlib/Foo.lean" root)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert "namespace Foo\ntheorem baz : True := trivial\nend Foo\n"))
    (with-temp-file (expand-file-name "lean-toolchain" root) (insert "x"))
    (let ((hits (with-temp-buffer
                  (insert "noise\n{\"hits\":[{\"name\":\"Foo.baz\",\"module\":\"Mathlib.Foo\",\"type\":\" : True\",\"doc\":\"A doc.\"}]}")
                  (goto-char (point-min))
                  (lean4-find--loogle-hits (lean4-find--parse-json-here)))))
      (should (equal "Foo.baz" (plist-get (car hits) :name)))
      (cl-letf (((symbol-function 'pop-to-buffer) #'set-buffer))
        (lean4-find--show root '(loogle . "baz") "Loogle" hits nil))
      (with-current-buffer "*lean4-find*"
        (should (looking-at "Mathlib/Foo.lean:2: Foo.baz"))
        (should (string-match-p "theorem" (buffer-substring (point) (line-end-position))))
        (compile-goto-error)
        (should (equal file (buffer-file-name)))
        (should (= 2 (line-number-at-pos)))))))

(defmacro lean4-find-test--with-project (&rest body)
  "Run BODY with `root' bound to a small project and a private cache."
  `(let* ((root (file-name-as-directory (make-temp-file "ls-names" t)))
          (default-directory root)
          (lean4-find-cache-directory (expand-file-name "cache" root))
          (lean4-find-loogle-project nil))
     (with-temp-file (expand-file-name "lean-toolchain" root)
       (insert "leanprover/lean4:v4.38.0"))
     (make-directory (expand-file-name "My/Sub dir" root) t)
     (with-temp-file (expand-file-name "My/Names.lean" root)
       (insert "module\n@[expose] public section\nnamespace Nat\n"
               "/- theorem hidden : True\ntheorem hidden2 : True\n-/\n"
               "@[simp] protected theorem succ_le {n m : Nat} :\n"
               "    n.succ \u2264 m := trivial\n"                 ; 7, 8
               "alias \u27e8mp, foo.mpr\u27e9 := succ_le\n"       ; 9
               "section\nend\n"
               "theorem lt_succ_le' : True := trivial\nend Nat\n"  ; 12
               "public meta def after := 1\n"))
     (with-temp-file (expand-file-name "My/Sub dir/B.lean" root)
       (insert "theorem succ_le : True := trivial\n"))
     (unwind-protect
         (let ((done nil))
           (lean4-find--list-names root (lambda (err) (setq done (or err 'ok))))
           (while (not done) (accept-process-output nil 0.05))
           (should (eq done 'ok))
           ,@body)
       (delete-directory root t))))

(ert-deftest lean4-find-names ()
  (lean4-find-test--with-project
   (cl-flet ((names (q) (mapcar (lambda (h) (plist-get h :name))
                                (lean4-find--wait #'lean4-find--find-names root q))))
     (should (equal '("succ_le" "Nat.succ_le" "Nat.lt_succ_le'") (names "succ_le")))
     (dolist (query '("succ_le lt" "lt succle" "LTSUCC" "ltscle"))
       (should (equal '("Nat.lt_succ_le'") (names query))))
     (should (equal "Nat.succ_le" (car (names "Nat.succ_le"))))
     (should (equal '("succ_le" "Nat.succ_le" "Nat.lt_succ_le'") (names "succel")))
     (should (equal "Nat.mp" (car (names "Nat.mp"))))
     (should (equal '("after") (names "after")))
     (should (null (names "hidden")))
     (should (null (names "(")))
     (let ((hit (nth 1 (lean4-find--wait #'lean4-find--find-names root "succ_le"))))
       (should (= 7 (plist-get hit :line)))
       (should (equal "theorem" (plist-get hit :kind)))
       (should (equal "{n m : Nat} : n.succ \u2264 m" (plist-get hit :type)))
       (should (equal "My.Names" (lean4-find--hit-module hit root)))))))

(ert-deftest lean4-find-files ()
  (lean4-find-test--with-project
   (dolist (file '("My/Data/Finset/Card.lean" "My/Order/Card.lean" ".hidden/Card.lean"))
     (make-directory (file-name-directory (expand-file-name file root)) t)
     (with-temp-file (expand-file-name file root)))
   (cl-flet ((wait (function &rest args)
               (let ((result 'none))
                 (apply function (append args (list (lambda (r) (setq result r)))))
                 (while (eq result 'none) (accept-process-output nil 0.02))
                 result)))
     (should-not (wait #'lean4-find--list-files root))
     (cl-flet ((paths (q) (mapcar #'lean4-find--hit-path
                                  (wait #'lean4-find--find-files root q))))
       (should (equal '("My/Data/Finset/Card.lean")
                      (seq-take (paths "card finset") 1)))
       (dolist (query '("finset/card" "Finset/Card.lean" "fincard" "finsetcrad"))
         (should (equal "My/Data/Finset/Card.lean" (car (paths query)))))
       (should (= 2 (length (paths "card"))))
       (should (equal '("My/Sub dir/B.lean") (paths "subdir")))
       (let ((hit (car (wait #'lean4-find--find-files root "finset card"))))
         (should (equal (expand-file-name "My/Data/Finset/Card.lean" root)
                        (plist-get hit :file)))
         (should (equal "My.Data.Finset.Card" (lean4-find--hit-module hit root))))))))

(ert-deftest lean4-find-root ()
  (lean4-find-test--with-project
   (let ((lean4-find--last-root nil)
         (lean4-find-loogle-project nil))
     (let ((default-directory "/nowhere/"))
       (should-error (lean4-find--root) :type 'user-error))
     (let ((default-directory (expand-file-name "My/" root)))
       (should (equal root (lean4-find--root))))
     (let ((default-directory (expand-file-name ".lake/packages/mathlib/Mathlib/" root)))
       (should (equal root (lean4-find--root))))
     (let ((default-directory "/nowhere/"))
       (should (equal root (lean4-find--root)))))))

(ert-deftest lean4-find-add-import ()
  (cl-flet ((add (before module)
              (with-temp-buffer
                (insert before)
                (lean4-find-add-import (list :name "x" :module module) "/nowhere/")
                (buffer-string))))
    (should (equal "import A.B\ntheorem x\n" (add "theorem x\n" "A.B")))
    (should (equal "/- c\n-/\nimport A\nimport A.B\n\n/-! doc -/\n"
                   (add "/- c\n-/\nimport A\n\n/-! doc -/\n" "A.B")))
    (should (equal "module\n\npublic import A\npublic import A.B\n"
                   (add "module\n\npublic import A\n" "A.B")))
    (should (equal "import A.B\n" (add "import A.B\n" "A.B")))))

(ert-deftest lean4-find-loogle-problem ()
  (let* ((dir (make-temp-file "ls-loogle" t))
         (lean4-find-loogle-dir dir)
         (lean4-find-loogle-project nil))
    (cl-flet ((put (file text)
                (setq file (expand-file-name file dir))
                (make-directory (file-name-directory file) t)
                (with-temp-file file (insert text))
                file))
      (should (string-match-p "not built" (lean4-find--loogle-problem dir)))
      (set-file-modes (put ".lake/build/bin/loogle" "") #o755)
      (put "lean-toolchain" "leanprover/lean4:v4.38.0\n")
      (should-not (lean4-find--loogle-problem dir))
      (put ".lake/built-toolchain" "leanprover/lean4:v4.38.0")
      (should-not (lean4-find--loogle-problem dir))
      (put ".lake/built-toolchain" "leanprover/lean4:v4.34.0")
      (should (string-match-p "4\\.34\\.0.*4\\.38\\.0" (lean4-find--loogle-problem dir))))))

(defun lean4-find-test--serve (status body)
  "Start a server that answers every request with STATUS and BODY.
Return (PROCESS . URL)."
  (let ((server (make-network-process
                 :name "ls-server" :server t :host "127.0.0.1" :service t :noquery t
                 :coding 'binary
                 :filter (lambda (proc _text)
                           (process-send-string
                            proc (concat "HTTP/1.1 " status "\r\nConnection: close\r\n"
                                         "Content-Type: application/json\r\nContent-Length: "
                                         (number-to-string (string-bytes body)) "\r\n\r\n"
                                         (encode-coding-string body 'utf-8)))
                           (delete-process proc)))))
    (cons server (format "http://127.0.0.1:%d/" (process-contact server :service)))))

(ert-deftest lean4-find-online ()
  (dolist (case '(("200 OK" "{\"hits\":[{\"name\":\"A.b\",\"module\":\"M\",\"type\":\" : \u211d\",\"doc\":null}]}" ("A.b") nil)
                  ("200 OK" "{\"error\":\"unknown identifier\"}" nil "unknown identifier")
                  ("200 OK" "not json" nil "")
                  ("500 Internal Server Error" "oops" nil "error 500")))
    (pcase-let* ((`(,status ,body ,names ,message) case)
                 (`(,server . ,url) (lean4-find-test--serve status body))
                 (lean4-find-loogle-url url)
                 (calls nil))
      (unwind-protect
          (progn
            (lean4-find--run-loogle-online "x y" (lambda (hits err) (push (list hits err) calls)))
            (with-timeout (5 (ert-fail "No answer"))
              (while (not calls) (accept-process-output nil 0.05)))
            (accept-process-output nil 0.1)
            (should (= 1 (length calls)))
            (should (equal names (mapcar (lambda (h) (plist-get h :name)) (caar calls))))
            (if message
                (should (string-match-p (regexp-quote message) (cadar calls)))
              (should-not (cadar calls))))
        (delete-process server)))))

(ert-deftest lean4-find-table ()
  "The completion table lists what the search finds, in its order."
  (lean4-find-test--with-project
   (let* ((lean4-find--hits (make-hash-table :test 'equal))
          (table (lean4-find--table nil root))
          (list (lambda (text)
                  (let ((all (completion-all-completions text table nil (length text)
                                                         (completion-metadata text table nil))))
                    (when (consp all) (setcdr (last all) nil))
                    (mapcar #'substring-no-properties all)))))
     (should (equal '("succ_le" "Nat.succ_le" "Nat.lt_succ_le'") (funcall list "succle")))
     (should (equal '("Nat.lt_succ_le'") (funcall list "succ lt")))
     (should (null (funcall list "s")))
     (should (null (funcall list "nothing")))
     (should (test-completion "Nat.succ_le" table))
     (should-not (test-completion "succle" table))
     (should (equal '("Nat.succ_le" "thm  ")
                    (mapcar #'substring-no-properties
                            (seq-take (car (lean4-find--affixes '("Nat.succ_le"))) 2)))))))

(ert-deftest lean4-find-command ()
  "Typing a text and RET opens the chosen name in each Lean mode."
  (lean4-find-test--with-project
   (let ((lean4-find-interface 'default) (enable-recursive-minibuffers t))
     (with-current-buffer (find-file-noselect (expand-file-name "My/Sub dir/B.lean" root))
       (unless (derived-mode-p 'lean4-mode 'nael-mode)
         (ignore-errors (funcall lean4-find-test-major-mode)))
       (cl-letf (((symbol-function 'completing-read)
                  (lambda (_prompt table &rest _) (car (all-completions "Nat succ_le" table)))))
         (save-window-excursion
           (switch-to-buffer (current-buffer))
           (lean4-find)
           (should (equal "Names.lean" (file-name-nondirectory buffer-file-name)))
           (should (looking-at "@\\[simp\\] protected theorem succ_le"))))
       (set-buffer-modified-p nil)))))

(ert-deftest lean4-find-typing-stays-here ()
  "Finding names never uses a service."
  (lean4-find-test--with-project
   (cl-letf (((symbol-function 'url-retrieve) (lambda (&rest _) (ert-fail "Went online"))))
     (lean4-find--wait #'lean4-find--find-names root "no such name")
     (lean4-find--wait #'lean4-find--find-files root "no such file"))))

(ert-deftest lean4-find-services ()
  (cl-letf (((symbol-function 'lean4-find--loogle-problem) (lambda (_) "not built")))
    (should (equal "LeanSearch (online)" (car (lean4-find--service 'leansearch "/"))))
    (let ((lean4-find-loogle-online t))
      (should (equal "Loogle (online)" (car (lean4-find--service 'loogle "/")))))
    (let ((lean4-find-loogle-online nil))
      (should-error (lean4-find--service 'loogle "/") :type 'user-error)))
  (cl-letf (((symbol-function 'lean4-find--loogle-problem) #'ignore))
    (should (equal "Loogle (local)" (car (lean4-find--service 'loogle "/"))))))

(defun lean4-find-test-prompt ()
  "Read a text as `lean4-find-loogle' does."
  (interactive)
  (cl-letf (((symbol-function 'lean4-find--root) (lambda () "/"))
            ((symbol-function 'lean4-find--service) (lambda (&rest _) '("X"))))
    (lean4-find--read-query 'loogle)))

(ert-deftest lean4-find-symbols ()
  "Abbreviations become symbols in the prompt, with each Lean mode."
  (dolist (feature (pcase lean4-find-test-lean-mode
                     ('fork '(lean4-mode lean4-abbrev))
                     ('community '(lean4-mode lean4-input))
                     ('nael '(nael nael-abbrev))))
    (require feature))
  (keymap-global-set "<f5>" #'lean4-find-test-prompt)
  (cl-flet ((type (keys)
              (let (text)
                (minibuffer-with-setup-hook
                    (:append (lambda ()
                               (add-hook 'minibuffer-exit-hook
                                         (lambda ()
                                           (lean4-find--finish-symbol)
                                           (setq text (minibuffer-contents-no-properties)))
                                         nil t)))
                  (execute-kbd-macro
                   (vconcat [f5] keys (kbd "RET"))))
                text)))
    (if (eq lean4-find-test-lean-mode 'community)
        ;; An input method can't read keys in batch mode.
        (with-temp-buffer
          (lean4-find--type-symbols)
          (should (equal "Lean" current-input-method)))
      (should (equal "α x" (type "\\alpha x")))
      (should (equal "_ ≤ _" (type "_ \\le _")))
      (should (equal "a → b" (type "a \\to b")))
      (should (equal "_ ≤" (type "_ \\le"))))
    (when (eq lean4-find-test-lean-mode 'fork)
      (should (equal "⟨x⟩" (type "\\<>x"))))))

(provide 'lean4-find-test)
;;; lean4-find-test.el ends here
