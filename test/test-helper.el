;;; test-helper.el --- Load dependencies for org-hedgedoc tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded by the Makefile before any test file.  Makes `ox-gfm' (and,
;; on Emacs versions that bundle an older Org, Org >= 9.4) available,
;; installing them from (M)ELPA into .deps/ on first use.  Packages
;; already on `load-path' (for example via EXTRA_LOAD_PATH) are used
;; as they are.
;;
;; Extra packages, such as package-lint, can be requested with the
;; ORG_HEDGEDOC_TEST_PACKAGES environment variable (space-separated).

;;; Code:

(require 'package)

(defconst org-hedgedoc-test-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name))))
  "The repository root.")

(setq package-user-dir (expand-file-name ".deps" org-hedgedoc-test-root)
      package-archives '(("gnu" . "https://elpa.gnu.org/packages/")
                         ("melpa" . "https://melpa.org/packages/")))
(package-initialize)

(defvar org-hedgedoc-test--refreshed nil)

(defun org-hedgedoc-test--install (package)
  "Install PACKAGE from the archives if it is not installed yet."
  (unless (package-installed-p package)
    (unless org-hedgedoc-test--refreshed
      (package-refresh-contents)
      (setq org-hedgedoc-test--refreshed t))
    (package-install package)))

;; Emacs < 28 bundles Org < 9.4.  Check without loading Org, and pass a
;; package description so package.el installs over the built-in copy.
(unless (package-installed-p 'org '(9 4))
  (unless org-hedgedoc-test--refreshed
    (package-refresh-contents)
    (setq org-hedgedoc-test--refreshed t))
  (package-install (cadr (assq 'org package-archive-contents))))

(unless (locate-library "ox-gfm")
  (org-hedgedoc-test--install 'ox-gfm))

(dolist (name (split-string (or (getenv "ORG_HEDGEDOC_TEST_PACKAGES") "")))
  (let ((package (intern name)))
    (unless (locate-library name)
      (org-hedgedoc-test--install package))))

(add-to-list 'load-path org-hedgedoc-test-root)

;;;; Fixtures

(defconst org-hedgedoc-test-png
  (base64-decode-string
   "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
  "A valid 1x1 PNG image, as a unibyte string.")

(defmacro org-hedgedoc-test-with-dir (files &rest body)
  "Run BODY with `default-directory' set to a new temporary directory.
FILES is an alist of (NAME . CONTENT) written there first, as raw bytes.
The directory is deleted afterwards."
  (declare (indent 1) (debug t))
  (let ((dir (make-symbol "dir")))
    `(let* ((,dir (file-name-as-directory (make-temp-file "org-hedgedoc-test" t)))
            (default-directory ,dir))
       (unwind-protect
           (progn
             (dolist (file ,files)
               (let ((coding-system-for-write 'binary))
                 (make-directory (file-name-directory
                                  (expand-file-name (car file) ,dir))
                                 t)
                 (write-region (cdr file) nil (expand-file-name (car file) ,dir)
                               nil 'silent)))
             ,@body)
         (delete-directory ,dir t)))))

(provide 'test-helper)
;;; test-helper.el ends here
