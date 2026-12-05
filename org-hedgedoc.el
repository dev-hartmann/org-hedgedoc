;;; org-hedgedoc.el --- Publish Org files to HedgeDoc -*- lexical-binding: t; -*-

;; Author: Ben Hartmann
;; Version: 0.2.0
;; Package-Requires: ((emacs "26.1") (org "9.4") (ox-gfm "1.0"))
;; Keywords: outlines, hypermedia

;;; Commentary:

;; Export the current Org buffer (or subtree) to GitHub Flavored Markdown
;; and POST it to a HedgeDoc instance's /new endpoint.  Configure the
;; target with `org-hedgedoc-base-url'.
;;
;; The Org #+TITLE is sent as YAML front matter, because ox-gfm does not
;; export it and HedgeDoc would otherwise title the note after its first
;; heading.

;;; Code:

(require 'org)
(require 'ox-gfm)
(require 'subr-x)
(require 'url)
(require 'url-http)

(defgroup org-hedgedoc nil
  "Publish Org files to HedgeDoc."
  :group 'org
  :prefix "org-hedgedoc-")

(defcustom org-hedgedoc-base-url "http://localhost:3000"
  "Base URL of the HedgeDoc instance."
  :type 'string
  :group 'org-hedgedoc)

(defcustom org-hedgedoc-open-after-publish t
  "When non-nil, open the new note in a browser after publishing."
  :type 'boolean
  :group 'org-hedgedoc)

(defun org-hedgedoc--endpoint ()
  "Return the fully-qualified /new endpoint."
  (concat (string-trim-right org-hedgedoc-base-url "/+") "/new"))

(defun org-hedgedoc--yaml-string (s)
  "Return S as a double-quoted YAML scalar."
  (format "\"%s\""
          (replace-regexp-in-string
           "[\"\\]" (lambda (m) (concat "\\" m)) s t t)))

(defun org-hedgedoc--title (subtreep)
  "Return the note title, or nil.
With SUBTREEP, use the current heading; otherwise use #+TITLE."
  (let ((title (if subtreep
                   (save-excursion
                     (org-back-to-heading t)
                     (org-get-heading t t t t))
                 (cadr (assoc "TITLE" (org-collect-keywords '("TITLE")))))))
    (and title
         (not (string-empty-p (string-trim title)))
         (string-trim title))))

(defun org-hedgedoc--markdown (subtreep)
  "Return the buffer (or, with SUBTREEP, the current subtree) as GFM.
The title, if any, is prepended as YAML front matter."
  (let ((title (org-hedgedoc--title subtreep))
        (body (org-export-as 'gfm subtreep)))
    (if title
        (concat "---\ntitle: " (org-hedgedoc--yaml-string title) "\n---\n\n"
                body)
      body)))

(defun org-hedgedoc--handle-response (status done)
  "Handle the HTTP response to the /new POST.
STATUS is the plist passed to `url-retrieve' callbacks.  HedgeDoc answers
with a 302 to the new note; `url-http' follows it as a GET and records
the target under :redirect.  DONE is a one-element list used to ignore
repeated calls, which `url-http' makes on some connection failures."
  (let ((note-url (plist-get status :redirect))
        (err (plist-get status :error))
        (already (car done)))
    (setcar done t)
    (when (buffer-live-p (current-buffer))
      (kill-buffer (current-buffer)))
    (cond
     (already nil)
     (err
      (message "HedgeDoc publish failed: %S" err))
     ((null note-url)
      (message "HedgeDoc publish failed: no redirect to a new note"))
     (t
      (kill-new note-url)
      (message "Published to %s (copied to kill ring)" note-url)
      (when org-hedgedoc-open-after-publish
        (browse-url note-url))))))

;;;###autoload
(defun org-hedgedoc-publish (&optional subtreep)
  "Publish the current Org buffer to HedgeDoc as a new note.
With prefix argument SUBTREEP, publish only the subtree at point,
titled after its heading.  The new note's URL is copied to the kill
ring and, if `org-hedgedoc-open-after-publish' is non-nil, opened."
  (interactive "P")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an Org-mode buffer"))
  (let ((url-request-method "POST")
        (url-request-extra-headers
         '(("Content-Type" . "text/markdown; charset=utf-8")))
        (url-request-data
         (encode-coding-string (org-hedgedoc--markdown (and subtreep t))
                               'utf-8)))
    (url-retrieve (org-hedgedoc--endpoint)
                  #'org-hedgedoc--handle-response (list (list nil)) t)
    (message "Publishing to HedgeDoc...")))

(provide 'org-hedgedoc)
;;; org-hedgedoc.el ends here
