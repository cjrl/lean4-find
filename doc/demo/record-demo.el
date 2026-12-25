;;; record-demo.el --- Record the README's tour on a virtual display -*- lexical-binding: t -*-

;;; Commentary:

;; Run by record.sh, in an Emacs with your own init.el, on a virtual X
;; display.  type.py presses real keys while ffmpeg records the screen to
;; tour.mkv in $DEMO_OUT; titles go to tour-titles.txt, for captions.py to
;; draw on afterwards.  No Lean server is started and no file is saved.
;;
;; Adapted from cjrl/lean4-mode's doc/demo/record-demos.el.

;;; Code:

(defvar demo-here (file-name-directory (or load-file-name buffer-file-name)))
(defvar demo-dir (file-name-as-directory (or (getenv "DEMO_OUT") temporary-file-directory)))
(defvar demo-mathlib (file-name-as-directory (getenv "DEMO_MATHLIB")))
(defvar demo-ffmpeg nil)
(defvar demo-t0 nil "When the recording started.")
(defvar demo-titles nil "Titles shown, newest first: (SECONDS . TEXT).")

(advice-add 'eglot-ensure :override #'ignore)
(advice-add 'lsp :override #'ignore)

;; Record this checkout, whichever version the config installed.
(dolist (file '("lean4-find.el" "lean4-find-ivy.el"))
  (load (expand-file-name (concat "../../" file) demo-here) nil t))
(setq lean4-find-loogle-project demo-mathlib)

;; Keep the user's own state files untouched.
(setq recentf-save-file (expand-file-name "recentf" demo-dir)
      savehist-file (expand-file-name "history" demo-dir)
      prescient-save-file (expand-file-name "prescient" demo-dir)
      make-backup-files nil
      create-lockfiles nil
      auto-save-default nil
      echo-keystrokes 0)

(defvar demo-steps
  '((1.0 "lean4-find:  any parts of a name, in any order")
    (3.6 nil "<F5>" "add sin")
    (1.6 nil "<Return>")
    (1.2 "no need for underscores, dots, or all the letters")
    (4.2 nil "<F5>" "crdbiun")
    (1.6 nil "<Return>")
    (1.2 "lean4-find-file:  the same, for files")
    (3.6 nil "<F6>" "trig deriv")
    (1.6 nil "<Return>")
    (1.2 "M-l  asks Loogle, by shape or type")
    (7.0 nil "<F5>" "Real.sin, tsum" "<M-l>")
    (1.6 nil "<Return>")
    (0.5 nil))
  "What to do: (SECONDS TITLE KEYS...), waiting SECONDS afterwards.")

(defun demo-step ()
  "Do the next of `demo-steps'."
  (if (null demo-steps)
      (demo-finish)
    (pcase-let ((`(,seconds ,title . ,keys) (pop demo-steps)))
      (when title (push (cons (- (float-time) demo-t0) title) demo-titles))
      (when keys
        (apply #'start-process "type" nil "python3" (expand-file-name "type.py" demo-here) keys))
      (run-with-timer seconds nil #'demo-step))))

(defun demo-start ()
  "Record the tour."
  (condition-case err
      (progn
        (when (member "Ubuntu Sans Mono" (font-family-list))
          (set-face-attribute 'default nil :family "Ubuntu Sans Mono" :height 154))
        (blink-cursor-mode -1)
        (tooltip-mode -1)
        (make-frame-visible)
        (set-frame-position nil 0 0)
        (set-frame-size nil 1280 800 t)
        (delete-other-windows)
        (find-file (expand-file-name "Mathlib/Data/Nat/Prime/Infinite.lean" demo-mathlib))
        (global-set-key (kbd "<f5>") #'lean4-find)
        (global-set-key (kbd "<f6>") #'lean4-find-file)
        (when (fboundp 'evil-normal-state) (evil-normal-state))
        ;; The lists are there from the first key.
        (lean4-find--wait #'lean4-find--list-names (lean4-find--root))
        (lean4-find--wait #'lean4-find--list-files (lean4-find--root))
        (setq demo-ffmpeg
              (make-process
               :name "ffmpeg" :buffer nil :connection-type 'pipe :noquery t
               :command (list (or (getenv "DEMO_FFMPEG") "ffmpeg") "-y" "-loglevel" "error"
                              "-f" "x11grab" "-draw_mouse" "0" "-framerate" "25"
                              "-video_size" "1280x800" "-i" (getenv "DISPLAY")
                              "-c:v" "libx264rgb" "-preset" "ultrafast" "-crf" "0"
                              (expand-file-name "tour.mkv" demo-dir)))
              demo-t0 (float-time))
        (run-with-timer 1 nil #'demo-step))
    (error (demo-fail err))))

(defun demo-fail (err)
  "Report ERR to record.sh and exit."
  (with-temp-file (expand-file-name "error.txt" demo-dir) (insert (format "%S" err)))
  (setq kill-emacs-hook nil)
  (kill-emacs 1))

(defun demo-finish ()
  "Stop recording and exit."
  (process-send-string demo-ffmpeg "q")
  (while (process-live-p demo-ffmpeg) (accept-process-output demo-ffmpeg 0.1))
  (with-temp-file (expand-file-name "tour-titles.txt" demo-dir)
    (dolist (title (reverse demo-titles))
      (insert (format "%.2f\t%s\n" (car title) (cdr title)))))
  (setq kill-emacs-hook nil)
  (kill-emacs 0))

(run-with-timer 2 nil #'demo-start)

;;; record-demo.el ends here
