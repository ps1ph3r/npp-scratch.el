;;; npp-scratch-tests.el --- Tests for npp-scratch -*- lexical-binding: t; -*-

(require 'ert)
(require 'npp-scratch)
(require 'savehist)

(defmacro with-npp-test-env (&rest body)
  "Create a temporary environment for testing npp-scratch."
  (declare (indent 0) (debug t))
  `(let* ((temp-dir (make-temp-file "npp-test-" t))
          (npp-scratch-directory (file-name-as-directory temp-dir))
          (npp-scratch-counter 1)
          (npp-scratch-open-files nil)
          (npp-scratch--hard-timer nil)
          (kill-emacs-hook nil)
          (find-file-hook nil)
          (kill-buffer-hook nil)
          (write-file-functions nil)
          (after-save-hook nil))
     (unwind-protect
         (progn
           (npp-scratch-setup)
           ,@body)
       ;; Clean up temp directory
       (when (file-directory-p temp-dir)
         (delete-directory temp-dir t)))))

(ert-deftest test-npp-scratch-new ()
  "Test creating a new scratchpad buffer and file structure."
  (with-npp-test-env
    (npp-scratch-new)
    (let ((buf (current-buffer)))
      (unwind-protect
          (progn
            (should (equal npp-scratch-counter 2))
            (should (string-match-p "\\*scratch: new-1\\*" (buffer-name buf)))
            (should (npp-scratch--in-npp-dir-p (buffer-file-name buf)))
            (should (string-match-p "new-1@[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}_[0-9]\\{6\\}\\.org"
                                    (file-name-nondirectory (buffer-file-name buf)))))
        (when (buffer-live-p buf)
          (kill-buffer buf))))))

(ert-deftest test-npp-scratch-rename ()
  "Test renaming a scratchpad file and buffer."
  (with-npp-test-env
    (npp-scratch-new)
    (let ((buf (current-buffer)))
      (unwind-protect
          (progn
            (with-current-buffer buf
              (npp-scratch-rename "my-todo-list")
              (should (string-match-p "\\*scratch: my-todo-list\\*" (buffer-name)))
              (should (string-match-p "my-todo-list@[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}_[0-9]\\{6\\}\\.org"
                                      (file-name-nondirectory (buffer-file-name))))))
        (when (buffer-live-p buf)
          (kill-buffer buf))))))

(ert-deftest test-npp-scratch-gc-on-kill ()
  "Test that empty scratchpad files are deleted upon killing buffer."
  (with-npp-test-env
    (npp-scratch-new)
    (let* ((buf (current-buffer))
           (filepath (buffer-file-name buf)))
      ;; Write empty content to disk to simulate zero-byte file
      (write-region "" nil filepath nil 'silent)
      (should (file-exists-p filepath))
      ;; Killing the buffer should delete the empty file
      (kill-buffer buf)
      (should-not (file-exists-p filepath)))))

(ert-deftest test-npp-scratch-no-gc-if-content ()
  "Test that non-empty scratchpad files are NOT deleted upon killing buffer."
  (with-npp-test-env
    (npp-scratch-new)
    (let* ((buf (current-buffer))
           (filepath (buffer-file-name buf)))
      (with-current-buffer buf
        (insert "important scratch data")
        (save-buffer))
      (should (file-exists-p filepath))
      (kill-buffer buf)
      ;; File should still exist because it has content
      (should (file-exists-p filepath)))))

(ert-deftest test-npp-scratch-cleanup-save-as ()
  "Test that saving as to a new location cleans up the old scratchpad file."
  (with-npp-test-env
    (npp-scratch-new)
    (let* ((buf (current-buffer))
           (old-filepath (buffer-file-name buf))
           (new-filepath (expand-file-name "saved-as-file.org" npp-scratch-directory)))
      (with-current-buffer buf
        (insert "some data")
        (save-buffer)
        (should (file-exists-p old-filepath))
        ;; Simulate Save As by saving to a new name
        (write-file new-filepath)
        ;; The hook should have deleted the old file
        (should-not (file-exists-p old-filepath))
        (should (file-exists-p new-filepath)))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(ert-deftest test-npp-scratch-session-snapshot-restore ()
  "Test that session snapshots and restores correctly track open scratchpads."
  (with-npp-test-env
    (npp-scratch-new)
    (let* ((buf1 (current-buffer))
           (file1 (buffer-file-name buf1)))
      (npp-scratch-new)
      (let* ((buf2 (current-buffer))
             (file2 (buffer-file-name buf2)))
        (with-current-buffer buf1 (insert "buf1") (save-buffer))
        (with-current-buffer buf2 (insert "buf2") (save-buffer))
        
        ;; Snapshot the session
        (npp-scratch-save-session-snapshot)
        (should (member file1 npp-scratch-open-files))
        (should (member file2 npp-scratch-open-files))
        
        ;; Close buffers
        (kill-buffer buf1)
        (kill-buffer buf2)
        
        ;; Restore session
        (npp-scratch-restore-session)
        ;; Buffers should be open again
        (let ((restored-buf1 (get-file-buffer file1))
              (restored-buf2 (get-file-buffer file2)))
          (should restored-buf1)
          (should restored-buf2)
          (kill-buffer restored-buf1)
          (kill-buffer restored-buf2))))))

(ert-deftest test-npp-scratch-force-save-all ()
  "Test that force-save-all saves modified scratchpads."
  (with-npp-test-env
    (npp-scratch-new)
    (let* ((buf (current-buffer))
           (filepath (buffer-file-name buf)))
      (with-current-buffer buf
        (insert "unsaved typing")
        (should (buffer-modified-p))
        (npp-scratch-force-save-all)
        (should-not (buffer-modified-p))
        (should (file-exists-p filepath)))
      (kill-buffer buf))))

(ert-deftest test-npp-scratch-load-twice ()
  "Test that loading npp-scratch multiple times doesn't error."
  (should (load "npp-scratch" nil t))
  (should (load "npp-scratch" nil t)))

(ert-deftest test-npp-scratch-savehist-integration ()
  "Test that npp-scratch integrates with savehist saving and emacs-startup-hook."
  (with-npp-test-env
    (let* ((savehist-file (expand-file-name "savehist-test" npp-scratch-directory))
           (savehist-mode t)
           (emacs-startup-hook (list #'npp-scratch-restore-session)))
      (npp-scratch-new)
      (let* ((buf (current-buffer))
             (file (buffer-file-name buf)))
        (with-current-buffer buf
          (insert "some data")
          (save-buffer))
        (should (file-exists-p file))
        ;; Trigger savehist-save which should execute npp-scratch-save-session-snapshot via savehist-save-hook
        (savehist-save)
        ;; Check if the variable was written to savehist file
        (with-temp-buffer
          (insert-file-contents savehist-file)
          (goto-char (point-min))
          (should (search-forward (concat "npp-scratch-open-files '(\"" file "\")") nil t)))
        (kill-buffer buf)
        ;; Verify that restoration on emacs-startup-hook loads the file
        (run-hooks 'emacs-startup-hook)
        (let ((restored-buf (get-file-buffer file)))
          (should restored-buf)
          (kill-buffer restored-buf))))))

(ert-deftest test-npp-scratch-setup-multiple-times ()
  "Test that calling npp-scratch-setup multiple times is safe and idempotent."
  (with-npp-test-env
    (should (progn
              (npp-scratch-setup)
              (npp-scratch-setup)
              t))))

(ert-deftest test-npp-scratch-gc-on-snapshot ()
  "Test that empty scratchpad buffers are garbage-collected and files deleted during session snapshotting."
  (with-npp-test-env
    (npp-scratch-new)
    (let* ((buf (current-buffer))
           (file (buffer-file-name buf)))
      (with-current-buffer buf
        (insert "some content")
        (save-buffer))
      (should (file-exists-p file))
      ;; Now empty the buffer
      (with-current-buffer buf
        (erase-buffer)
        (should (= (buffer-size) 0)))
      ;; Snapshot the session
      (npp-scratch-save-session-snapshot)
      ;; The file should be deleted from disk and NOT in the tracking list
      (should-not (file-exists-p file))
      (should-not (member file npp-scratch-open-files))
      (kill-buffer buf))))

(provide 'npp-scratch-tests)
;;; npp-scratch-tests.el ends here
