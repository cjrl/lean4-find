;;; lean4-find-ivy.el --- Ivy interface for lean4-find -*- lexical-binding: t -*-

;; Copyright (C) 2026 Christopher J. R. Lloyd

;; Author: Christopher J. R. Lloyd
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

;; `lean4-find' and `lean4-find-file' use this when `ivy-mode' is on.  The
;; list follows what you type without making you wait, and shows the results
;; of Loogle and LeanSearch in place.  In the prompt:
;;
;;   RET      open the source
;;   TAB      complete the text to the selected name
;;   M-o j    open the source in another window
;;   M-o i    insert the name
;;   M-o m    import its module
;;   M-o d    open its documentation in a browser
;;   M-l      search for the text with Loogle (types and patterns)
;;   M-n      search for the text with LeanSearch (plain English, online)
;;   S-SPC    keep these results, and narrow them down by typing
;;
;; Changing the text goes back to names.  The prompt says whether Loogle runs
;; on this computer or online.  Nothing is sent anywhere until you press M-l
;; or M-n.

;;; Code:

(require 'cl-lib)
(require 'lean4-find)
;; Ivy is optional for the package, so this file compiles without it.
(require 'ivy nil t)

(defvar ivy--all-candidates)
(defvar ivy--old-cands)
(defvar ivy--old-text)
(defvar ivy-count-format)
(defvar ivy-last)
(defvar ivy-re-builders-alist)
(defvar ivy-text)
(declare-function ivy--input "ext:ivy")
(declare-function ivy--regex-ignore-order "ext:ivy")
(declare-function ivy-configure "ext:ivy")
(declare-function ivy-done "ext:ivy")
(declare-function ivy-read "ext:ivy")
(declare-function ivy-set-actions "ext:ivy")
(declare-function ivy-set-index "ext:ivy")
(declare-function ivy-set-prompt "ext:ivy")
(declare-function ivy-set-text "ext:ivy")
(declare-function ivy-state-current "ext:ivy")
(declare-function ivy-state-dynamic-collection "ext:ivy")
(declare-function ivy-update-candidates "ext:ivy")

(defvar lean4-find-ivy-file-map
  (let ((map (make-sparse-keymap)))
    (define-key map [remap ivy-done] #'lean4-find-ivy-done)
    (define-key map [remap ivy-partial-or-done] #'lean4-find-ivy-complete)
    map)
  "Keys in the prompt of `lean4-find-file', besides ivy's own.")

(defvar lean4-find-ivy-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map lean4-find-ivy-file-map)
    (define-key map (kbd "M-l") #'lean4-find-ivy-loogle)
    (define-key map (kbd "M-n") #'lean4-find-ivy-leansearch)
    map)
  "Keys in the prompt of `lean4-find', besides ivy's own.")

(defvar lean4-find-ivy--files nil
  "Non-nil while the search is for files instead of names.")

(defvar lean4-find-ivy--root nil
  "Project the current search started from.")
(defvar lean4-find-ivy--hits (make-hash-table :test 'equal)
  "Hit for each line that was listed.")
(defvar lean4-find-ivy--cache (make-hash-table :test 'equal)
  "Results of Loogle and LeanSearch, by (ROOT LABEL QUERY).")
(defvar lean4-find-ivy--answer nil
  "Plist (:source LABEL :query TEXT :lines LINES) shown instead of names.")
(defvar lean4-find-ivy--names nil
  "The last names found, as (QUERY . LINES).")
(defvar lean4-find-ivy--job nil
  "Process or function that stops the running search.")
(defvar lean4-find-ivy--token nil
  "Changes with each search, so that late answers can be told apart.")
(defvar lean4-find-ivy--error nil
  "Why the names couldn't be listed.")
(defvar lean4-find-ivy--session nil
  "Changes with each `lean4-find-ivy'.")

(defun lean4-find-ivy--width ()
  "Columns available for a line of the list."
  (let ((width (frame-width (window-frame (or (minibuffer-selected-window)
                                              (selected-window))))))
    ;; A floating window is as wide as its longest line.
    (if (bound-and-true-p ivy-posframe-mode)
        (min 140 (max 40 (- width 12)))
      (max 40 (- width 2)))))

(defun lean4-find-ivy--lines (hits &optional input)
  "Lines to list for HITS, with the words of INPUT highlighted."
  (cl-mapcar (lambda (hit line)
               (puthash (substring-no-properties line) hit lean4-find-ivy--hits)
               line)
             hits
             (lean4-find--format-hits hits (lean4-find-ivy--width)
                                       (and input (lean4-find--words input)))))

(defun lean4-find-ivy--offers ()
  "Lines that offer to search for the text with Loogle and LeanSearch."
  (let ((loogle (concat "→ Search by shape or type: Loogle"
                        (if (lean4-find--loogle-problem lean4-find-ivy--root)
                            " (online)" "")
                        "  [M-l]"))
        (leansearch "→ Search by meaning: LeanSearch (online)  [M-n]"))
    (puthash loogle #'lean4-find-ivy-loogle lean4-find-ivy--hits)
    (puthash leansearch #'lean4-find-ivy-leansearch lean4-find-ivy--hits)
    (list (propertize loogle 'face 'font-lock-comment-face)
          (propertize leansearch 'face 'font-lock-comment-face))))

(defun lean4-find-ivy--collect (input)
  "Lines to list for INPUT."
  ;; `ivy-restrict-to-matches' (S-SPC) keeps `ivy--old-cands', which ivy
  ;; doesn't set for a list that depends on the input.
  (setq ivy--old-cands (lean4-find-ivy--lines-for input)))

(defun lean4-find-ivy--lines-for (input)
  "Lines to list for INPUT.
These are the last answer of Loogle or LeanSearch if it is about INPUT, and
names otherwise.  While names are being searched, the ones before stay."
  (let ((query (string-trim input)))
    (unless (equal query (plist-get lean4-find-ivy--answer :query))
      (when lean4-find-ivy--answer
        (setq lean4-find-ivy--answer nil)
        (lean4-find-ivy--stop))
      (when lean4-find-ivy--job (lean4-find-ivy--stop)))
    (cond
     (lean4-find-ivy--answer (plist-get lean4-find-ivy--answer :lines))
     ((< (length query) lean4-find-min-chars)
      (setq lean4-find-ivy--names
            (cons query (list (if lean4-find-ivy--files
                                  "Type any parts of a path, such as: finset card"
                                "Type any parts of a name, such as: card union"))))
      (cdr lean4-find-ivy--names))
     (lean4-find-ivy--error
      (list (concat "Can't make the list: " lean4-find-ivy--error)))
     ((not (file-exists-p (funcall (if lean4-find-ivy--files
                                       #'lean4-find--files-file
                                     #'lean4-find--names-file)
                                   lean4-find-ivy--root)))
      (list "Making the list, a moment…"))
     (t
      (unless (equal query (car lean4-find-ivy--names))
        (lean4-find-ivy--find query))
      (cdr lean4-find-ivy--names)))))

(defun lean4-find-ivy--find (query)
  "Search the names or files for QUERY, and list them when they are found.
This doesn't wait, so that typing never does."
  (let ((session lean4-find-ivy--session)
        (token (setq lean4-find-ivy--token (list nil))))
    (setq lean4-find-ivy--job
          (funcall
           (if lean4-find-ivy--files #'lean4-find--find-files #'lean4-find--find-names)
           lean4-find-ivy--root query
           (lambda (hits)
             (when (eq token lean4-find-ivy--token)
               (setq lean4-find-ivy--job nil
                     lean4-find-ivy--names
                     (let ((weak (and hits (> (plist-get (car hits) :cost) 45))))
                       (cons query
                             (append
                              (lean4-find-ivy--lines (if weak (seq-take hits 10) hits) query)
                              (cond (lean4-find-ivy--files
                                     (unless hits (list "No such file")))
                                    ((or weak (< (length hits) 20))
                                     (lean4-find-ivy--offers)))))))
               (lean4-find-ivy--refresh session)))))))

(defun lean4-find-ivy--catch-up ()
  "Wait a moment for the names that match the text in the prompt."
  (when (ivy-state-dynamic-collection ivy-last)
    (let ((query (string-trim (ivy--input)))
          (end (+ (float-time) 2)))
      (lean4-find-ivy--lines-for query)
      (while (and (not lean4-find-ivy--answer) lean4-find-ivy--job
                  (< (float-time) end))
        (accept-process-output nil 0.02))
      (let ((lines (lean4-find-ivy--lines-for query)))
        (unless (equal lines ivy--all-candidates)
          (lean4-find-ivy--put lines))))))

(defun lean4-find-ivy--current ()
  "Hit or command for the selected line."
  (let ((line (ivy-state-current ivy-last)))
    (and (stringp line)
         (gethash (substring-no-properties line) lean4-find-ivy--hits))))

(defun lean4-find-ivy-done ()
  "Choose the selected line: open the source, or start the search it offers."
  (interactive)
  (lean4-find-ivy--catch-up)
  (let ((hit (lean4-find-ivy--current)))
    (cond ((symbolp hit) (if hit (call-interactively hit) (ding)))
          (t (ivy-done)))))

(defun lean4-find-ivy-complete ()
  "Replace the text in the prompt with the selected name."
  (interactive)
  (lean4-find-ivy--catch-up)
  (let ((hit (lean4-find-ivy--current)))
    (when (consp hit)
      (delete-minibuffer-contents)
      (insert (plist-get hit :name)))))

(defun lean4-find-ivy--prompt ()
  "Prompt that says where the listed results come from."
  (concat ivy-count-format
          (or (plist-get lean4-find-ivy--answer :source)
              (if lean4-find-ivy--files "Lean files" "Lean names"))
          ": "))

(defun lean4-find-ivy--stop ()
  "Abandon the running search, if any."
  (setq lean4-find-ivy--token nil)
  (let ((job lean4-find-ivy--job))
    (setq lean4-find-ivy--job nil)
    (cond ((functionp job) (funcall job))
          ((processp job) (when (process-live-p job) (delete-process job))))))

(defun lean4-find-ivy--refresh (session)
  "List the results again if SESSION is still the one in the minibuffer."
  (let ((window (active-minibuffer-window)))
    (when (and window (eq session lean4-find-ivy--session)
               ;; Not after S-SPC, which turns the results into a fixed list.
               (ivy-state-dynamic-collection ivy-last))
      (with-selected-window window
        (ivy-set-text (ivy--input))
        ;; Not with `ivy--exhibit', which gives up when a key is pressed.
        (lean4-find-ivy--put (lean4-find-ivy--collect ivy-text))
        (setq ivy--old-text ivy-text)))))

(defun lean4-find-ivy--put (lines)
  "Show LINES with the first one selected."
  (ivy-set-index 0)
  (setq ivy--old-cands lines)
  (ivy-update-candidates lines))

(defun lean4-find-ivy--ask (label query run)
  "Search for QUERY with the service called LABEL in the prompt.
RUN starts the search; it gets a callback for (HITS ERROR-STRING) and
returns what `lean4-find-ivy--job' describes."
  (lean4-find-ivy--stop)
  (let* ((key (list lean4-find-ivy--root label query))
         (known (gethash key lean4-find-ivy--cache))
         (session lean4-find-ivy--session)
         (token (list nil))
         (show (lambda (lines)
                 (setq lean4-find-ivy--answer
                       (list :source label :query query :lines lines))
                 (lean4-find-ivy--refresh session))))
    (if known
        (funcall show (lean4-find-ivy--lines known))
      (setq lean4-find-ivy--token token)
      (funcall show (list (format "Asking %s…" label)))
      (let ((job (funcall
                  run
                  (lambda (hits err)
                    (when (eq token lean4-find-ivy--token)
                      (setq lean4-find-ivy--job nil)
                      (when hits (puthash key hits lean4-find-ivy--cache))
                      (funcall show
                               (cond (hits (lean4-find-ivy--lines hits))
                                     (err (list (format "%s: %s" label
                                                        (car (split-string err "\n")))))
                                     (t (list (format "%s found nothing" label))))))))))
        ;; It may have failed at once.
        (when (and (eq token lean4-find-ivy--token)
                   (equal (plist-get lean4-find-ivy--answer :lines)
                          (list (format "Asking %s…" label))))
          (setq lean4-find-ivy--job job))))))

(defun lean4-find-ivy--query ()
  "Text in the prompt, or an error if there is none."
  (let ((query (string-trim (ivy--input))))
    (when (string-empty-p query) (user-error "Type something to search for"))
    (unless (ivy-state-dynamic-collection ivy-last)
      (user-error "These results are fixed; start a new search"))
    query))

(defun lean4-find-ivy--service (source)
  "Search for the text in the prompt with SOURCE."
  (lean4-find--finish-symbol)
  (let ((query (lean4-find-ivy--query)))
    (pcase-let ((`(,label . ,run) (lean4-find--service source lean4-find-ivy--root)))
      (lean4-find-ivy--ask label query
                           (lambda (done) (funcall run query done))))))

(defun lean4-find-ivy-loogle ()
  "Search for the text in the prompt with Loogle."
  (interactive)
  (lean4-find-ivy--service 'loogle))

(defun lean4-find-ivy-leansearch ()
  "Send the text in the prompt to LeanSearch, which is online."
  (interactive)
  (lean4-find-ivy--service 'leansearch))

(defun lean4-find-ivy--act (function)
  "Action that calls FUNCTION with the chosen hit and the project."
  (lambda (line)
    (let ((hit (gethash (substring-no-properties line) lean4-find-ivy--hits)))
      (if (consp hit)
          (funcall function hit lean4-find-ivy--root)
        (message "Nothing chosen")))))

(defun lean4-find-ivy (files initial)
  "Find a name, or a file if FILES, starting with the text INITIAL.
`lean4-find' and `lean4-find-file' call this."
  (unless (featurep 'ivy) (user-error "Ivy is not installed"))
  (let ((session (list nil)))
    (setq lean4-find-ivy--session session
          lean4-find-ivy--files files
          lean4-find-ivy--answer nil
          lean4-find-ivy--error nil
          lean4-find-ivy--names nil
          lean4-find-ivy--root (lean4-find--root))
    ;; Lists kept with `ivy-occur' still need the hits of earlier searches.
    (when (> (hash-table-count lean4-find-ivy--hits) 50000)
      (clrhash lean4-find-ivy--hits))
    ;; Names listed last time are shown until this is done.
    (funcall
     (if files #'lean4-find--list-files #'lean4-find--list-names)
     lean4-find-ivy--root
     (lambda (err)
       (when (eq session lean4-find-ivy--session)
         (setq lean4-find-ivy--error (and err (car (split-string err "\n"))))
         ;; The list may have changed, unless Loogle's answer is shown.
         (unless lean4-find-ivy--answer
           (setcar (or lean4-find-ivy--names (list nil)) nil)
           (lean4-find-ivy--refresh session)))))
    (minibuffer-with-setup-hook (:append #'lean4-find--type-symbols)
      (ivy-read (if files "Lean files: " "Lean names: ") #'lean4-find-ivy--collect
                :dynamic-collection t
                :initial-input initial
                :history (if files 'lean4-find-file-history 'lean4-find-history)
                :keymap (if files lean4-find-ivy-file-map lean4-find-ivy-map)
                :require-match t
                :sort nil
                :action (lean4-find-ivy--act #'lean4-find-visit)
                :unwind #'lean4-find-ivy--stop
                :caller (if files 'lean4-find-ivy-file 'lean4-find-ivy)))))

(defun lean4-find-ivy--regexp (input)
  "Regular expression for INPUT, as ivy wants it.
The lines are highlighted already, so nothing matches until S-SPC makes
them a fixed list for ivy to filter."
  (if (ivy-state-dynamic-collection ivy-last)
      regexp-unmatchable
    (ivy--regex-ignore-order input)))

(defun lean4-find-ivy--setup ()
  "Tell ivy about the prompts."
  (dolist (caller '(lean4-find-ivy lean4-find-ivy-file))
    (add-to-list 'ivy-re-builders-alist (cons caller #'lean4-find-ivy--regexp))
    (ivy-configure caller :height 12)
    (ivy-set-prompt caller #'lean4-find-ivy--prompt)
    (ivy-set-actions
     caller
     `(("j" ,(lean4-find-ivy--act #'lean4-find-visit-other-window) "other window")
       ("i" ,(lean4-find-ivy--act #'lean4-find-insert-name) "insert name")
       ("m" ,(lean4-find-ivy--act #'lean4-find-add-import) "import module")
       ("d" ,(lean4-find-ivy--act #'lean4-find-browse-docs) "documentation")))))

(when (featurep 'ivy) (lean4-find-ivy--setup))

(provide 'lean4-find-ivy)
;;; lean4-find-ivy.el ends here
