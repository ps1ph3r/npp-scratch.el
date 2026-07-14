;;; npp-scratch.el --- Frictionless, persistent scratchpads -*- lexical-binding: t; -*-

;; Version: 1.0.0
;; Package-Requires: ((emacs "26.1"))
;; Homepage: https://github.com/your-username/npp-scratch

;;; Commentary:
;; The ultimate Notepad++ style scratchpad manager.
;; Uses OS files for payload, savehist for state, and native Emacs hooks for UX.
;; Features: Auto-saving, zero-byte garbage collection, and "Save As" orphan cleanup.

;;; Code:

(require 'subr-x)
(require 'savehist)

(defgroup npp-scratch nil
  "Frictionless, persistent scratchpads."
  :group 'convenience)

(defcustom npp-scratch-directory (expand-file-name "npp-data/" user-emacs-directory)
  "The directory where physical scratchpad files are permanently stored."
  :type 'directory)

(defcustom npp-scratch-default-mode 'org-mode
  "The default major mode for new scratchpads."
  :type 'symbol)

(defcustom npp-scratch-hard-save-interval 45
  "How often (in seconds) to force a save while actively typing."
  :type 'integer
  :group 'npp-scratch)

(defvar npp-scratch--hard-timer nil
  "Internal variable holding the active timer.")

(defvar npp-scratch-mode-extensions
  '((org-mode . "org")
    (markdown-mode . "md")
    (text-mode . "txt")
    (python-mode . "py")
    (c-mode . "c")
    (emacs-lisp-mode . "el"))
  "Lookup table to translate major modes into physical file extensions.")

;; --- The Savehist State (Immortality) ---

;; Monotonic identifier.
;; Values are never reused, even after deletion.
(defvar npp-scratch-counter 1
  "Monotonic counter for scratchpad IDs.  Saved via savehist.")

;; Snapshot of scratchpads that were open during the last
;; clean Emacs shutdown. This is not live state.
(defvar npp-scratch-open-files nil
  "List of currently active scratchpad paths.  Saved via savehist.")

(defvar-local npp-scratch--old-file-name nil
  "Store the buffer's file name right before saving.")

;; --- Utilities ---

(defun npp-scratch--sanitize-slug (name)
  "Convert NAME into a filesystem-safe, shell-friendly slug.
Whitespace is normalized to '-', invalid characters are replaced,
repeated '-' are collapsed, and leading/trailing '-' are removed."
  (let* ((illegal "[[:space:]/\\\\:*?\"<>|]+")
         (stage1 (replace-regexp-in-string illegal "-" name))
         (stage2 (replace-regexp-in-string "-+" "-" stage1))
         (trimmed (string-trim stage2 "-+" "-+")))
    (when (string-empty-p trimmed)
      (user-error "Name contains no valid filename characters"))
    trimmed))

(defun npp-scratch--in-npp-dir-p (file)
  "Check if FILE is inside the npp-scratch directory."
  (and file
       (file-in-directory-p (file-truename file)
                            (file-truename npp-scratch-directory))))

(defun npp-scratch--get-extension (mode)
  "Get the file extension for MODE, defaulting to txt."
  (or (cdr (assq mode npp-scratch-mode-extensions)) "txt"))

(defun npp-scratch--buffer-name (slug)
  "Generate the standardized buffer name for SLUG."
  (format "*scratch: %s*" slug))

;; --- Core Actions ---

;;;###autoload
(defun npp-scratch-new ()
  "Create a new persistent scratchpad."
  (interactive)
  ;; Idempotent directory check and creation
  (make-directory npp-scratch-directory t)
  
  ;; Filename format:
  ;; <slug>@<creation-timestamp>.<extension>
  ;;
  ;; The timestamp is immutable and acts as a stable identifier
  ;; even if the user later renames the scratchpad.
  (let* ((timestamp (format-time-string "%Y-%m-%d_%H%M%S"))
         (ext (npp-scratch--get-extension npp-scratch-default-mode))
         (filename (format "new-%d@%s.%s" npp-scratch-counter timestamp ext))
         (filepath (expand-file-name filename npp-scratch-directory)))
    
    (setq npp-scratch-counter (1+ npp-scratch-counter))
    (find-file filepath)
    (message "Created scratchpad: %s" filename)))

;;;###autoload
(defun npp-scratch-rename (new-name)
  "Rename the current scratchpad to NEW-NAME, preserving timestamp/extension."
  (interactive "sRename scratchpad to: ")
  (let* ((filepath (buffer-file-name))
         (filename (when filepath (file-name-nondirectory filepath))))
    (unless (npp-scratch--in-npp-dir-p filepath)
      (user-error "Current buffer is not a managed npp-scratch file"))

    ;; Use non-greedy scanning to safely extract tokens
    (if (string-match "^\\([^@]+\\)@\\([^.]+\\)\\.\\([^.]+\\)$" filename)
        (let* ((timestamp (match-string 2 filename))
               (ext (match-string 3 filename))
               (new-slug (npp-scratch--sanitize-slug new-name))
               (new-filename (format "%s@%s.%s" new-slug timestamp ext))
               (new-filepath (expand-file-name new-filename npp-scratch-directory)))
          
          ;; Guard against destructive overwrites
          (when (and (file-exists-p new-filepath)
                     (not (string= (file-truename filepath) (file-truename new-filepath))))
            (user-error "Scratchpad already exists: %s" new-filename))
          
          (when (file-exists-p filepath)
            (rename-file filepath new-filepath nil))
          (set-visited-file-name new-filepath nil t)
          (rename-buffer (npp-scratch--buffer-name new-slug) t)
          (message "Renamed scratchpad to %s" new-slug))
      (user-error "Filename does not match npp-scratch convention"))))

;;;###autoload
(defun npp-scratch-find ()
  "Find and open a scratchpad file from the scratchpad directory."
  (interactive)
  (make-directory npp-scratch-directory t)
  (let ((default-directory npp-scratch-directory))
    (call-interactively #'find-file)))


;; --- Session Restoration & Snapshotting ---

;; Missing files are silently removed from the saved session,
;; allowing the session to heal automatically over time.
;;;###autoload
(defun npp-scratch-restore-session ()
  "Restore active scratchpads and heal the tracking list."
  (interactive)
  (let ((healed-list nil))
    (dolist (file npp-scratch-open-files)
      (if (file-exists-p file)
          (progn (find-file-noselect file) (push file healed-list))
        (message "npp-scratch: Removing stale entry: %s" file)))
    (setq npp-scratch-open-files (nreverse healed-list))))

;; Capture the current session state.
;;
;; Open buffers are the source of truth while Emacs is running.
;; This function serializes that state for restoration.
(defun npp-scratch--gc-buffer (buf)
  "Clean up buffer BUF if it is empty and managed.
Returns t if the buffer was empty and cleaned up, nil otherwise."
  (with-current-buffer buf
    (let ((file (buffer-file-name)))
      (when (and (npp-scratch--in-npp-dir-p file)
                 (= (buffer-size) 0))
        (set-buffer-modified-p nil)
        (when (file-exists-p file)
          (delete-file file))
        t))))

(defun npp-scratch-save-session-snapshot ()
  "Take a snapshot of currently open scratchpads on exit."
  (let ((active-pads nil))
    (dolist (buf (buffer-list))
      (let ((file (buffer-file-name buf)))
        (when (npp-scratch--in-npp-dir-p file)
          (if (npp-scratch--gc-buffer buf)
              nil
            (push file active-pads)))))
    (setq npp-scratch-open-files active-pads)))

;; --- Hooks ---

(defun npp-scratch--hide-timestamp-hook ()
  "Clean up the buffer name to hide the timestamp and extension from the UI."
  (when (npp-scratch--in-npp-dir-p buffer-file-name)
    (setq npp-scratch--old-file-name buffer-file-name)
    (let ((filename (file-name-nondirectory buffer-file-name)))
      (when (string-match "^\\([^@]+\\)@" filename)
        (rename-buffer (npp-scratch--buffer-name (match-string 1 filename)) t)))))

(defun npp-scratch--gc-on-kill-hook ()
  "Clean up empty zero-byte allocations dynamically."
  (npp-scratch--gc-buffer (current-buffer)))

(defun npp-scratch--cleanup-after-save-as ()
  "Delete the old temporary scratchpad if it was saved to a new location."
  (when (and npp-scratch--old-file-name buffer-file-name
             (not (string= npp-scratch--old-file-name buffer-file-name)))
    (when (file-exists-p npp-scratch--old-file-name)
      (delete-file npp-scratch--old-file-name))
    (setq npp-scratch--old-file-name buffer-file-name)))

;; --- Timer ---

(defun npp-scratch-force-save-all ()
  "Silently save all modified scratchpads immediately."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (npp-scratch--in-npp-dir-p buffer-file-name)
                 (buffer-modified-p))
        (let ((inhibit-message t)) (save-buffer))))))

(defun npp-scratch-toggle-hard-timer ()
  "Toggle the furious-typing backup timer."
  (interactive)
  (if npp-scratch--hard-timer
      (progn
        (cancel-timer npp-scratch--hard-timer)
        (setq npp-scratch--hard-timer nil)
        (message "NPP Scratch: Hard save timer OFF"))
    (progn
      (setq npp-scratch--hard-timer 
            (run-with-timer npp-scratch-hard-save-interval 
                            npp-scratch-hard-save-interval 
                            #'npp-scratch-force-save-all))
      (message "NPP Scratch: Hard save timer ON (%ds)" npp-scratch-hard-save-interval))))

;; --- Setup ---

;;;###autoload
(defun npp-scratch-setup ()
  "Initialize hooks and savehist persistence for npp-scratch.
Safe to call multiple times (idempotent)."
  (unless (bound-and-true-p savehist-mode)
    (display-warning 'npp-scratch "savehist-mode is disabled! Persistence will fail." :warning))
  (add-to-list 'savehist-additional-variables 'npp-scratch-counter)
  (add-to-list 'savehist-additional-variables 'npp-scratch-open-files)
  
  ;; Hooks
  (add-hook 'find-file-hook #'npp-scratch--hide-timestamp-hook)
  (add-hook 'kill-buffer-hook #'npp-scratch--gc-on-kill-hook)
  (add-hook 'after-save-hook #'npp-scratch--cleanup-after-save-as)
  (add-hook 'savehist-save-hook #'npp-scratch-save-session-snapshot)
  (add-hook 'emacs-startup-hook #'npp-scratch-restore-session))

(provide 'npp-scratch)
;;; npp-scratch.el ends here
