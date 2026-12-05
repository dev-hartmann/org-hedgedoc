;;; org-hedgedoc-live-test.el --- Tests against a real HedgeDoc -*- lexical-binding: t; -*-

;;; Commentary:

;; Publishes to a running HedgeDoc 1.x and reads the note back through
;; its /download endpoint.  Skipped unless ORG_HEDGEDOC_LIVE_URL is set,
;; for example:
;;
;;   docker compose up -d
;;   ORG_HEDGEDOC_LIVE_URL=http://localhost:3000 make test-live
;;
;; Each run creates real notes on that server.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org-hedgedoc)

(defvar org-hedgedoc-live-test--url (getenv "ORG_HEDGEDOC_LIVE_URL")
  "Base URL of the HedgeDoc to test against, or nil to skip.")

(defun org-hedgedoc-live-test--publish (content &optional subtree-search)
  "Publish Org CONTENT and return the result.
With SUBTREE-SEARCH, publish the subtree containing that text."
  (let ((org-hedgedoc-base-url org-hedgedoc-live-test--url)
        (org-hedgedoc-open-after-publish nil)
        (url-show-status nil)
        (kill-ring nil)
        (result nil))
    (with-temp-buffer
      (insert content)
      (org-mode)
      (goto-char (point-min))
      (when subtree-search (search-forward subtree-search))
      (org-hedgedoc--post (org-hedgedoc--markdown (and subtree-search t))
                          (lambda (r) (setq result r))))
    (let ((deadline (+ (float-time) 30)))
      (while (and (null result) (< (float-time) deadline))
        (accept-process-output nil 0.1)))
    result))

(defun org-hedgedoc-live-test--download (note-url)
  "Return the Markdown of the note at NOTE-URL."
  (let ((url-show-status nil))
    (with-current-buffer (url-retrieve-synchronously
                          (concat note-url "/download") t nil 30)
      (prog1 (progn
               (goto-char (point-min))
               (re-search-forward "\r?\n\r?\n")
               (decode-coding-string
                (buffer-substring-no-properties (point) (point-max)) 'utf-8))
        (kill-buffer)))))

(defun org-hedgedoc-live-test--marker ()
  "Return a string unique to this test run."
  (format "marker-%s-%d" (format-time-string "%s") (random 100000)))

(ert-deftest org-hedgedoc-live-publish-buffer ()
  (skip-unless org-hedgedoc-live-test--url)
  (let* ((marker (org-hedgedoc-live-test--marker))
         (result (org-hedgedoc-live-test--publish
                  (format "#+TITLE: Live Grüße \"%s\"\n* Intro\n%s äöü 🚀\n"
                          marker marker))))
    (should (eq (car result) 'ok))
    (let ((markdown (org-hedgedoc-live-test--download (cdr result))))
      (should (string-match-p
               (regexp-quote (format "title: \"Live Grüße \\\"%s\\\"\"" marker))
               markdown))
      (should (string-match-p (regexp-quote (concat marker " äöü 🚀"))
                              markdown)))))

(ert-deftest org-hedgedoc-live-publish-subtree ()
  (skip-unless org-hedgedoc-live-test--url)
  (let* ((marker (org-hedgedoc-live-test--marker))
         (result (org-hedgedoc-live-test--publish
                  (format "#+TITLE: File\n* Other\nother text\n* Target %s\ntarget body\n"
                          marker)
                  "target body")))
    (should (eq (car result) 'ok))
    (let ((markdown (org-hedgedoc-live-test--download (cdr result))))
      (should (string-match-p (regexp-quote (format "title: \"Target %s\"" marker))
                              markdown))
      (should (string-match-p "target body" markdown))
      (should-not (string-match-p "other text" markdown)))))

(provide 'org-hedgedoc-live-test)
;;; org-hedgedoc-live-test.el ends here
