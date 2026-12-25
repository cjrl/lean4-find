;;; lean4-find-ivy-test.el --- Tests for the ivy interface -*- lexical-binding: t -*-

;;; Commentary:

;; Run with `make test'.

;;; Code:

(require 'ert)
(require 'test-init)
(require 'lean4-find-ivy)

(defmacro lean4-find-ivy-test--with (&rest body)
  "Run BODY as if a search were open, recording refreshes in `shown'."
  `(let ((lean4-find-ivy--root "/nowhere/")
         (lean4-find-ivy--session (list nil))
         (lean4-find-ivy--answer nil)
         (lean4-find-ivy--job nil)
         (lean4-find-ivy--token nil)
         (lean4-find-ivy--names nil)
         (lean4-find-ivy--error nil)
         (lean4-find-ivy--cache (make-hash-table :test 'equal))
         (shown 0))
     (cl-letf (((symbol-function 'lean4-find-ivy--refresh)
                (lambda (_) (cl-incf shown)))
               ((symbol-function 'lean4-find--names-file) (lambda (_) "/"))
               ((symbol-function 'lean4-find--find-names)
                (lambda (_root input found)
                  (funcall found (list (list :name (concat "Name." input) :cost 0)))
                  nil)))
       ,@body)))

(ert-deftest lean4-find-ivy-typing-stays-here ()
  (cl-letf (((symbol-function 'lean4-find--fetch) (lambda (&rest _) (ert-fail "Went online")))
            ((symbol-function 'lean4-find--run-loogle) (lambda (&rest _) (ert-fail "Ran Loogle"))))
    (lean4-find-ivy-test--with
     (should (string-prefix-p "     Name.foo" (car (lean4-find-ivy--collect "foo"))))
     (should (string-prefix-p "Type any" (car (lean4-find-ivy--collect "f")))))))

(ert-deftest lean4-find-ivy-answers ()
  (lean4-find-ivy-test--with
   (let (reply (runs 0) (stopped 0))
     (cl-flet ((ask (query)
                 (lean4-find-ivy--ask "X" query
                                        (lambda (done)
                                          (setq reply done) (cl-incf runs)
                                          (lambda () (cl-incf stopped))))))
       (ask "foo")
       (should (equal '("Asking X\u2026") (lean4-find-ivy--collect "foo")))
       (funcall reply '((:name "Hit")) nil)
       (should (string-prefix-p "     Hit" (car (lean4-find-ivy--collect "foo"))))
       ;; Changing the text goes back to names; asking again uses the cache.
       (should (string-prefix-p "     Name.food" (car (lean4-find-ivy--collect "food"))))
       (ask "foo")
       (should (= 1 runs))
       (should (string-prefix-p "     Hit" (car (lean4-find-ivy--collect "foo"))))
       ;; An answer that comes after the text changed is dropped.
       (ask "bar")
       (lean4-find-ivy--collect "bars")
       (should (= 1 stopped))
       (funcall reply '((:name "Late")) nil)
       (should-not lean4-find-ivy--answer)
       ;; Errors are listed, and not remembered.
       (ask "baz")
       (funcall reply nil "broken\nmore")
       (should (equal '("X: broken") (lean4-find-ivy--collect "baz")))
       (ask "baz")
       (should (= 4 runs))))))

(ert-deftest lean4-find-ivy-keeps-list-while-searching ()
  "The names listed before stay until the new ones are found."
  (lean4-find-ivy-test--with
   (let (found)
     (lean4-find-ivy--collect "foo")
     (cl-letf (((symbol-function 'lean4-find--find-names)
                (lambda (_root _input callback) (setq found callback) #'ignore)))
       (should (string-prefix-p "     Name.foo" (car (lean4-find-ivy--collect "food"))))
       (let ((late found))
         (lean4-find-ivy--collect "foods")
         (funcall late '((:name "Late" :cost 0)))
         (should (string-prefix-p "     Name.foo" (car (lean4-find-ivy--collect "foods")))))
       (funcall found nil)
       (should (string-match-p "Loogle" (car (lean4-find-ivy--collect "foods"))))))))

(provide 'lean4-find-ivy-test)
;;; lean4-find-ivy-test.el ends here
