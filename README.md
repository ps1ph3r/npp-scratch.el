# npp-scratch

npp-scratch is a frictionless, persistent scratchpad manager for GNU Emacs, inspired by the scratchpad behavior of Notepad++. It uses physical files on the OS filesystem for storage, Emacs's built-in savehist-mode to persist metadata, and native hooks to provide a seamless user experience.

## Features

* **Automatic Persistence**: Scratchpads are saved automatically in the background.
* **Metadata Immortality**: Leverages savehist-mode to remember open scratchpads and monotonic counters across Emacs sessions.
* **Auto-healing Restoration**: Restores open scratchpad buffers on startup, automatically healing the session tracking list by removing files that have been deleted from disk.
* **Zero-Byte Garbage Collection**: Automatically deletes empty scratchpad files when their buffers are killed, avoiding clutter.
* **Orphan Cleanup**: If you save a scratchpad buffer to a new location using Save As (write-file), the temporary scratchpad file is cleaned up automatically.
* **Clean Buffer Names**: Hides timestamp and file extension details from the buffer name in the Emacs UI while preserving them on the filesystem.

## Under the Hood

### Filename Structure
Each scratchpad is saved to disk using a unique, immutable timestamp identifier and extension:
```
<slug>@<creation-timestamp>.<extension>
```
For example, a new Org scratchpad might be named `new-1@2026-07-13_221500.org`. 

### The UI Illusion
To avoid visual noise, npp-scratch intercepts the buffer name during buffer creation or restoration and renames the buffer to hide the timestamp and extension details (e.g., `*scratch: new-1*`). When you rename a scratchpad, only the `<slug>` part is updated, preserving the file's original timestamp and format extension.

---

## Installation & Setup

Ensure `savehist-mode` is enabled in your configuration for session persistence to work.

### Recommended Unified Configuration

For a systems-focused workflow, it is recommended to pair npp-scratch with `buffer-guardian` to handle background saves. This simplifies your architecture by eliminating the need for npp-scratch's custom hard save timer loop and prevents language server (LSP) stutters by managing save intervals intelligently.

Below is the recommended configuration using `use-package`:

```elisp
;; Enable the core persistence engine globally
(savehist-mode 1)

;; Centralized Safety Net for Auto-Saving
(use-package buffer-guardian
  :ensure (:host github :repo "jameschriti/buffer-guardian.el")
  :hook (after-init . buffer-guardian-mode)
  :custom
  (buffer-guardian-save-all-buffers-idle 5)         ; Save 5s after you pause typing
  (buffer-guardian-save-all-buffers-interval 45)     ; Absolute failsafe fallback every 45s
  (buffer-guardian-save-on-focus-out t)             ; Save when switching apps/windows
  (buffer-guardian-override-save-some-buffers t)    ; Instant, prompt-free Emacs exits
  (buffer-guardian-verbose nil))

;; Persistent Scratchpads
(use-package npp-scratch
  :bind (("C-c n" . npp-scratch-new)
         ("C-c r" . npp-scratch-rename)
         ("C-c f" . npp-scratch-find))
  :custom
  (npp-scratch-default-mode 'org-mode)
  :config
  (npp-scratch-setup)
  (npp-scratch-restore-session)
  (with-eval-after-load 'easysession
    (add-hook 'easysession-after-load-hook #'npp-scratch-restore-session)))
```

---

## Configuration Options

The package can be customized using `M-x customize-group RET npp-scratch RET` or through your init file:

* `npp-scratch-directory` (default: `"~/.config/emacs/npp-data/"`): The directory where physical scratchpad files are permanently stored.
* `npp-scratch-default-mode` (default: `org-mode`): The default major mode initialized in new scratchpads.
* `npp-scratch-mode-extensions`: Association list linking major modes to physical file extensions (e.g. `(org-mode . "org")`, `(markdown-mode . "md")`).

---

## Usage

### Default Keybindings

If using the recommended configuration, the following key combinations are bound:

| Keybinding | Command | Description |
| :--- | :--- | :--- |
| C-c n | M-x npp-scratch-new | Open a new timestamped scratchpad |
| C-c r | M-x npp-scratch-rename | Rename the active scratchpad slug |
| C-c f | M-x npp-scratch-find | Find/open a scratchpad file |

### Commands

* `M-x npp-scratch-new`: Creates a new persistent scratchpad and opens it.
* `M-x npp-scratch-find`: Finds and opens an existing scratchpad file from the scratchpad directory.
* `M-x npp-scratch-rename`: Renames the current scratchpad to `NEW-NAME`, updating both the buffer name and the physical file while preserving the original creation timestamp and file extension.
  * **Sanitization**: Spaces and filesystem-hostile characters (`/ \ : * ? " < > \|`) are automatically converted to hyphens. Multiple hyphens are collapsed.
  * **Safety Lock**: If you attempt to rename a scratchpad to a slug that matches an existing file with the same timestamp, the operation safely aborts with an error to prevent accidental data overwrites.
* `M-x npp-scratch-restore-session`: Restores all scratchpad buffers that were active during the last session.
* `M-x npp-scratch-toggle-hard-timer`: Toggles the fallback periodic save timer (only needed if a global auto-save mode like `buffer-guardian` is not active).

## License

GPLv3
