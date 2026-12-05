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
With SUBTREE-SEARCH, publish the subtree containing that text.
Relative image links resolve against `default-directory'."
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
      (org-hedgedoc--publish-1 (and subtree-search t)
                               (lambda (r) (setq result r)))
      (let ((deadline (+ (float-time) 30)))
        (while (and (null result) (< (float-time) deadline))
          (accept-process-output nil 0.1))))
    result))

(defun org-hedgedoc-live-test--fetch (url)
  "GET URL and return (STATUS-CODE . BODY), BODY as raw bytes."
  (let ((url-show-status nil))
    (with-current-buffer (url-retrieve-synchronously url t nil 30)
      (prog1 (progn
               (set-buffer-multibyte nil)
               (goto-char (point-min))
               (re-search-forward "\r?\n\r?\n")
               (cons url-http-response-status
                     (buffer-substring-no-properties (point) (point-max))))
        (kill-buffer)))))

(defun org-hedgedoc-live-test--download (note-url)
  "Return the Markdown of the note at NOTE-URL."
  (decode-coding-string
   (cdr (org-hedgedoc-live-test--fetch (concat note-url "/download")))
   'utf-8))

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

(ert-deftest org-hedgedoc-live-publish-with-image ()
  (skip-unless org-hedgedoc-live-test--url)
  (org-hedgedoc-test-with-dir (list (cons "dot.png" org-hedgedoc-test-png))
    (let* ((marker (org-hedgedoc-live-test--marker))
           (result (org-hedgedoc-live-test--publish
                    (format "#+TITLE: Image %s\n#+OPTIONS: toc:nil\n[[file:dot.png]]\n"
                            marker))))
      (should (eq (car result) 'ok))
      (let ((markdown (org-hedgedoc-live-test--download (cdr result))))
        (should (string-match "!\\[img\\](\\(https?://[^)]+/uploads/[^)]+\\.png\\))"
                              markdown))
        (let ((image (org-hedgedoc-live-test--fetch (match-string 1 markdown))))
          (should (equal (car image) 200))
          (should (equal (cdr image) org-hedgedoc-test-png)))))))

(ert-deftest org-hedgedoc-live-command-saves-url ()
  (skip-unless org-hedgedoc-live-test--url)
  (let ((org-hedgedoc-base-url org-hedgedoc-live-test--url)
        (org-hedgedoc-open-after-publish nil)
        (url-show-status nil)
        (kill-ring nil)
        (marker (org-hedgedoc-live-test--marker)))
    (with-temp-buffer
      (insert (format "#+TITLE: Saved %s\n* Section\n%s body\n" marker marker))
      (org-mode)
      (org-hedgedoc-publish)
      (let ((deadline (+ (float-time) 30)))
        (while (and (null kill-ring) (< (float-time) deadline))
          (accept-process-output nil 0.1)))
      (let ((saved (org-hedgedoc--saved-url nil)))
        (should saved)
        (should (equal saved (car kill-ring)))
        (should (string-match-p (regexp-quote (concat marker " body"))
                                (org-hedgedoc-live-test--download saved)))))))

(provide 'org-hedgedoc-live-test)
;;; org-hedgedoc-live-test.el ends here
