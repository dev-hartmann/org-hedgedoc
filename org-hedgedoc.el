;;; org-hedgedoc.el --- Publish Org files to HedgeDoc -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Ben Hartmann

;; Author: Ben Hartmann
;; URL: https://github.com/dev-hartmann/org-hedgedoc
;; Version: 0.3.0
;; Package-Requires: ((emacs "27.2") (org "9.4") (ox-gfm "1.0"))
;; Keywords: outlines, hypermedia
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
(require 'url-parse)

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

(defcustom org-hedgedoc-timeout 30
  "Seconds to wait for HedgeDoc before giving up, or nil to wait forever."
  :type '(choice (number :tag "Seconds") (const :tag "No timeout" nil))
  :group 'org-hedgedoc)

;;;; Building the note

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

;;;; Talking to HedgeDoc

(defun org-hedgedoc--note-url-p (url)
  "Return non-nil if URL points to a note rather than the start page.
HedgeDoc sends users who may not create notes back to its start page."
  (let ((path (car (url-path-and-query (url-generic-parse-url url)))))
    (not (member path '(nil "" "/")))))

(defun org-hedgedoc--parse-status (status)
  "Turn the `url-retrieve' callback STATUS into a result.
Return (ok . NOTE-URL) or (error . MESSAGE).  HedgeDoc answers a
successful POST with a 302 to the new note; `url-http' follows it as
a GET and records the target under :redirect."
  (let ((note-url (plist-get status :redirect))
        (err (plist-get status :error)))
    (cond
     (err
      (cons 'error (format "%S" err)))
     ((null note-url)
      (cons 'error "the server did not redirect to a new note"))
     ((not (org-hedgedoc--note-url-p note-url))
      (cons 'error
            (format "redirected to %s instead of a note \
(does the server allow anonymous notes?)"
                    note-url)))
     (t
      (cons 'ok note-url)))))

(defun org-hedgedoc--post (markdown callback)
  "POST MARKDOWN to HedgeDoc's /new endpoint asynchronously.
Call CALLBACK exactly once with (ok . NOTE-URL) or (error . MESSAGE),
in the form `org-hedgedoc--parse-status' uses.  Give up after
`org-hedgedoc-timeout' seconds.  Return the request's buffer."
  (let* ((done nil)
         (timer nil)
         (buffer nil)
         (finish (lambda (result)
                   (unless done
                     (setq done t)
                     (when timer (cancel-timer timer))
                     (funcall callback result)))))
    (let ((url-request-method "POST")
          (url-request-extra-headers
           '(("Content-Type" . "text/markdown; charset=utf-8")))
          (url-request-data (encode-coding-string markdown 'utf-8)))
      (setq buffer
            (url-retrieve
             (org-hedgedoc--endpoint)
             (lambda (status)
               (let ((response-buffer (current-buffer)))
                 (funcall finish (org-hedgedoc--parse-status status))
                 (when (buffer-live-p response-buffer)
                   (kill-buffer response-buffer))))
             nil t)))
    (when (and org-hedgedoc-timeout (not done))
      (let ((seconds org-hedgedoc-timeout))
        (setq timer
              (run-at-time
               seconds nil
               (lambda ()
                 (funcall finish
                          (cons 'error (format "no response after %s seconds"
                                               seconds)))
                 (when (buffer-live-p buffer)
                   (let ((proc (get-buffer-process buffer)))
                     (when proc (delete-process proc)))
                   (kill-buffer buffer)))))))
    buffer))

(defun org-hedgedoc--report (result)
  "Tell the user about RESULT, a value of `org-hedgedoc--parse-status'."
  (pcase result
    (`(ok . ,note-url)
     (kill-new note-url)
     (message "Published to %s (copied to kill ring)" note-url)
     (when org-hedgedoc-open-after-publish
       (browse-url note-url)))
    (`(error . ,reason)
     (message "HedgeDoc publish failed: %s" reason))))

;;;###autoload
(defun org-hedgedoc-publish (&optional subtreep)
  "Publish the current Org buffer to HedgeDoc as a new note.
With prefix argument SUBTREEP, publish only the subtree at point,
titled after its heading.  The new note's URL is copied to the kill
ring and, if `org-hedgedoc-open-after-publish' is non-nil, opened."
  (interactive "P")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an Org-mode buffer"))
  (let ((markdown (org-hedgedoc--markdown (and subtreep t))))
    (message "Publishing to HedgeDoc...")
    (org-hedgedoc--post markdown #'org-hedgedoc--report)))

(provide 'org-hedgedoc)
;;; org-hedgedoc.el ends here
