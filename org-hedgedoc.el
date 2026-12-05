;;; org-hedgedoc.el --- Publish Org files to HedgeDoc -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Ben Hartmann

;; Author: Ben Hartmann
;; URL: https://github.com/dev-hartmann/org-hedgedoc
;; Version: 0.5.0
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
;;
;; Local images linked from the document are uploaded to HedgeDoc first,
;; and the note links to the uploaded copies.

;;; Code:

(require 'cl-lib)
(require 'json)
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
  "Seconds to wait for each request to HedgeDoc, or nil to wait forever."
  :type '(choice (number :tag "Seconds") (const :tag "No timeout" nil))
  :group 'org-hedgedoc)

(defcustom org-hedgedoc-upload-images t
  "When non-nil, upload linked local images to HedgeDoc.
The note then links to the uploaded copies.  When nil, image links
keep their local paths, which do not work in the published note."
  :type 'boolean
  :group 'org-hedgedoc)

(defcustom org-hedgedoc-export-options "toc:nil ^:{}"
  "Export options for HedgeDoc, used unless the Org file sets them itself.
Written like an #+OPTIONS line.  The file's #+OPTIONS lines and a
subtree's EXPORT_OPTIONS property take precedence.  The default
leaves out the table of contents, since HedgeDoc has its own [TOC],
and keeps snake_case from turning into subscripts.  Set to nil to
use Org's defaults."
  :type '(choice (string :tag "Options") (const :tag "Org defaults" nil))
  :group 'org-hedgedoc)

(defcustom org-hedgedoc-save-url t
  "When non-nil, record the published note's URL in the Org buffer.
Publishing the whole buffer sets the #+HEDGEDOC_URL keyword;
publishing a subtree sets that heading's HEDGEDOC_URL property.
The buffer is changed but not saved."
  :type 'boolean
  :group 'org-hedgedoc)

(defconst org-hedgedoc--image-types
  '(("png" . "image/png")
    ("jpg" . "image/jpeg")
    ("jpeg" . "image/jpeg")
    ("gif" . "image/gif")
    ("svg" . "image/svg+xml")
    ("bmp" . "image/bmp")
    ("tif" . "image/tiff")
    ("tiff" . "image/tiff")
    ("webp" . "image/webp")
    ("avif" . "image/avif"))
  "File extensions of images to upload, with their MIME types.")

;;;; Building the note

(defun org-hedgedoc--endpoint (&optional path)
  "Return the fully-qualified URL of PATH on HedgeDoc (default \"new\")."
  (concat (string-trim-right org-hedgedoc-base-url "/+") "/" (or path "new")))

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

(defvar org-hedgedoc--images nil
  "Alist of (FILE . PLACEHOLDER) for the local images found during export.")

(defvar org-hedgedoc--image-dir nil
  "Directory that relative image links are resolved against during export.")

(defvar org-hedgedoc--placeholder-token nil
  "Random string that makes this export's image placeholders unique.")

(defun org-hedgedoc--mime-type (file)
  "Return the MIME type of image FILE, or nil if it is not an image."
  (cdr (assoc-string (or (file-name-extension file) "")
                     org-hedgedoc--image-types t)))

(defun org-hedgedoc--image-file (link)
  "Return the absolute file name of LINK if it is an existing local image."
  (when (equal (org-element-property :type link) "file")
    (let ((path (org-element-property :path link)))
      (and (not (file-remote-p path))
           (org-hedgedoc--mime-type path)
           (let ((file (expand-file-name path org-hedgedoc--image-dir)))
             (and (file-regular-p file)
                  (file-readable-p file)
                  file))))))

(defun org-hedgedoc--image-placeholder (file)
  "Return the placeholder standing in for image FILE, recording it."
  (or (cdr (assoc file org-hedgedoc--images))
      (let ((placeholder (format "org-hedgedoc-image-%s-%d.%s"
                                 org-hedgedoc--placeholder-token
                                 (length org-hedgedoc--images)
                                 (file-name-extension file))))
        (push (cons file placeholder) org-hedgedoc--images)
        placeholder)))

(defun org-hedgedoc--link (link desc info)
  "Transcode LINK like ox-gfm, with local images replaced by placeholders.
DESC and INFO are as in `org-md-link'."
  (let ((file (and org-hedgedoc-upload-images
                   (org-hedgedoc--image-file link))))
    (if (not file)
        (org-export-with-backend 'gfm link desc info)
      ;; Swap the path on the link itself rather than on a copy, so the
      ;; link keeps its parent and with it any #+CAPTION.
      (let ((path (org-element-property :path link)))
        (org-element-put-property
         link :path (org-hedgedoc--image-placeholder file))
        (unwind-protect (org-export-with-backend 'gfm link desc info)
          (org-element-put-property link :path path))))))

(org-export-define-derived-backend 'org-hedgedoc 'gfm
  :translate-alist '((link . org-hedgedoc--link)))

(defun org-hedgedoc--export-defaults ()
  "Return `org-hedgedoc-export-options' as an export property list.
Passed to `org-export-as' as EXT-PLIST, which in-buffer settings
override."
  (and org-hedgedoc-export-options
       (org-export--parse-option-keyword
        org-hedgedoc-export-options
        (org-export-get-backend 'org-hedgedoc))))

(defun org-hedgedoc--export (subtreep)
  "Export the buffer (or, with SUBTREEP, the current subtree) for HedgeDoc.
Return (MARKDOWN . IMAGES).  MARKDOWN starts with YAML front matter
holding the title, if there is one.  IMAGES is an alist of (FILE
. PLACEHOLDER) in document order; each PLACEHOLDER stands in
MARKDOWN for the URL of the uploaded FILE."
  (let* ((org-hedgedoc--images nil)
         (org-hedgedoc--image-dir
          (if buffer-file-name
              (file-name-directory buffer-file-name)
            default-directory))
         (org-hedgedoc--placeholder-token (format "%08x" (random #xffffffff)))
         (title (org-hedgedoc--title subtreep))
         (body (org-export-as 'org-hedgedoc subtreep nil nil
                              (org-hedgedoc--export-defaults))))
    (cons (if title
              (concat "---\ntitle: " (org-hedgedoc--yaml-string title)
                      "\n---\n\n" body)
            body)
          (reverse org-hedgedoc--images))))

(defun org-hedgedoc--fill-placeholders (markdown urls)
  "Replace the image placeholders in MARKDOWN using URLS.
URLS is an alist of (PLACEHOLDER . URL)."
  (dolist (entry urls markdown)
    (setq markdown (replace-regexp-in-string
                    (regexp-quote (car entry)) (cdr entry) markdown t t))))

;;;; Talking to HedgeDoc

(defun org-hedgedoc--request (url method content-type data parse callback)
  "Send an asynchronous METHOD request with DATA to URL.
CONTENT-TYPE is the request's Content-Type and DATA a unibyte string.
When the response arrives, call PARSE in its buffer with the
`url-retrieve' status; it returns (ok . VALUE) or (error . MESSAGE).
Call CALLBACK exactly once with that result, or with an error once
`org-hedgedoc-timeout' seconds have passed.  Return the request's buffer."
  (let* ((done nil)
         (timer nil)
         (buffer nil)
         (finish (lambda (result)
                   (unless done
                     (setq done t)
                     (when timer (cancel-timer timer))
                     (funcall callback result)))))
    (let ((url-request-method method)
          (url-request-extra-headers `(("Content-Type" . ,content-type)))
          (url-request-data data))
      (setq buffer
            (url-retrieve
             url
             (lambda (status)
               (let ((response-buffer (current-buffer)))
                 (funcall finish (funcall parse status))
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

(defun org-hedgedoc--note-url-p (url)
  "Return non-nil if URL points to a note rather than the start page.
HedgeDoc sends users who may not create notes back to its start page."
  (let ((path (car (url-path-and-query (url-generic-parse-url url)))))
    (not (member path '(nil "" "/")))))

(defun org-hedgedoc--parse-status (status)
  "Turn the `url-retrieve' callback STATUS of a note POST into a result.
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
Call CALLBACK exactly once with (ok . NOTE-URL) or (error . MESSAGE)."
  (org-hedgedoc--request (org-hedgedoc--endpoint) "POST"
                         "text/markdown; charset=utf-8"
                         (encode-coding-string markdown 'utf-8)
                         #'org-hedgedoc--parse-status
                         callback))

(defun org-hedgedoc--multipart (file boundary)
  "Return a multipart/form-data body uploading FILE as field \"image\".
BOUNDARY separates the parts.  The result is a unibyte string."
  (let ((name (replace-regexp-in-string
               "[\"\\\r\n]" "_"
               (encode-coding-string (file-name-nondirectory file) 'utf-8)))
        (content (with-temp-buffer
                   (set-buffer-multibyte nil)
                   (insert-file-contents-literally file)
                   (buffer-string))))
    (concat "--" boundary "\r\n"
            "Content-Disposition: form-data; name=\"image\"; filename=\""
            name "\"\r\n"
            "Content-Type: " (org-hedgedoc--mime-type file) "\r\n"
            "\r\n"
            content "\r\n"
            "--" boundary "--\r\n")))

(defun org-hedgedoc--parse-upload (status)
  "Turn the `url-retrieve' STATUS of an image upload into a result.
Must be called in the response buffer.  Return (ok . IMAGE-URL) or
\(error . MESSAGE).  HedgeDoc answers with JSON like {\"link\": URL}."
  (let ((err (plist-get status :error)))
    (if err
        (cons 'error (format "%S" err))
      (goto-char (point-min))
      (let* ((json (and (re-search-forward "\r?\n\r?\n" nil t)
                        (ignore-errors (json-read))))
             (link (and (listp json) (cdr (assq 'link json)))))
        (if (and (stringp link) (not (string-empty-p link)))
            (cons 'ok (url-expand-file-name link (org-hedgedoc--endpoint)))
          (cons 'error "the server did not return an image link"))))))

(defun org-hedgedoc--upload (file callback)
  "Upload image FILE to HedgeDoc asynchronously.
Call CALLBACK exactly once with (ok . IMAGE-URL) or (error . MESSAGE)."
  (let* ((boundary (format "org-hedgedoc-%s" (md5 (format "%s%s" (random) file))))
         (body (condition-case err
                   (org-hedgedoc--multipart file boundary)
                   (file-error
                    (funcall callback (cons 'error (error-message-string err)))
                    nil))))
    (when body
      (org-hedgedoc--request (org-hedgedoc--endpoint "uploadimage") "POST"
                             (concat "multipart/form-data; boundary=" boundary)
                             body
                             #'org-hedgedoc--parse-upload
                             callback))))

(defun org-hedgedoc--upload-all (images callback &optional urls)
  "Upload IMAGES, an alist of (FILE . PLACEHOLDER), one after another.
Call CALLBACK with (ok . ((PLACEHOLDER . URL) ...)), or with
\(error . MESSAGE) as soon as one upload fails.  URLS holds the
results so far."
  (if (null images)
      (funcall callback (cons 'ok (reverse urls)))
    (let ((file (caar images))
          (placeholder (cdar images)))
      (message "Uploading %s to HedgeDoc..." (file-name-nondirectory file))
      (org-hedgedoc--upload
       file
       (lambda (result)
         (pcase result
           (`(ok . ,url)
            (org-hedgedoc--upload-all (cdr images) callback
                                      (cons (cons placeholder url) urls)))
           (`(error . ,reason)
            (funcall callback
                     (cons 'error (format "uploading %s failed: %s"
                                          (abbreviate-file-name file)
                                          reason))))))))))

(defun org-hedgedoc--publish-1 (subtreep callback)
  "Export, upload images and create the note; then call CALLBACK.
SUBTREEP is as in `org-hedgedoc-publish'.  CALLBACK receives
\(ok . NOTE-URL) or (error . MESSAGE).  No note is created if an
image upload fails."
  (let* ((export (org-hedgedoc--export subtreep))
         (markdown (car export)))
    (org-hedgedoc--upload-all
     (cdr export)
     (lambda (result)
       (pcase result
         (`(ok . ,urls)
          (org-hedgedoc--post (org-hedgedoc--fill-placeholders markdown urls)
                              callback))
         (_ (funcall callback result)))))))

;;;; Remembering published notes

(defconst org-hedgedoc--url-keyword-regexp
  "^[ \t]*#\\+HEDGEDOC_URL:[ \t]*\\(.*?\\)[ \t]*$"
  "Regexp matching the #+HEDGEDOC_URL keyword; group 1 is the URL.")

(defun org-hedgedoc--saved-url (subtreep)
  "Return the note URL saved for the buffer, or nil.
With SUBTREEP, return the one saved on the current heading instead."
  (let ((url (if subtreep
                 (org-entry-get nil "HEDGEDOC_URL")
               (org-with-wide-buffer
                (goto-char (point-min))
                (let ((case-fold-search t))
                  (and (re-search-forward org-hedgedoc--url-keyword-regexp nil t)
                       (match-string-no-properties 1)))))))
    (and url (not (string-empty-p url)) url)))

(defun org-hedgedoc--skip-file-header ()
  "Move point past the comments, keywords and property drawer at the top."
  (goto-char (point-min))
  (let ((case-fold-search t))
    (while (cond
            ((looking-at-p "[ \t]*:PROPERTIES:[ \t]*$")
             (and (re-search-forward "^[ \t]*:END:[ \t]*$" nil t)
                  (= 0 (forward-line 1))))
            ((looking-at-p "[ \t]*\\(#\\+[^ \t\n:]+:\\|#\\([ \t]\\|$\\)\\)")
             (= 0 (forward-line 1)))))
    ;; The last header line may lack a newline.
    (when (and (eobp) (not (bolp)))
      (insert "\n"))))

(defun org-hedgedoc--save-url (url subtreep)
  "Record URL as the buffer's note, or with SUBTREEP as the current heading's."
  (org-with-wide-buffer
   (if subtreep
       (org-entry-put nil "HEDGEDOC_URL" url)
     (goto-char (point-min))
     (let ((case-fold-search t))
       (if (re-search-forward org-hedgedoc--url-keyword-regexp nil t)
           (replace-match url t t nil 1)
         (org-hedgedoc--skip-file-header)
         (insert "#+HEDGEDOC_URL: " url "\n"))))))

(defun org-hedgedoc--save-url-at (marker url subtreep)
  "Record URL at MARKER, as `org-hedgedoc--save-url' does with SUBTREEP.
Do nothing if MARKER's buffer is gone or read-only."
  (let ((buffer (marker-buffer marker)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (unless buffer-read-only
          (save-restriction
            (widen)
            (save-excursion
              (goto-char marker)
              (org-hedgedoc--save-url url subtreep))))))))

;;;; Commands

(defun org-hedgedoc--report (result &optional previous)
  "Tell the user about RESULT, a value of `org-hedgedoc--parse-status'.
PREVIOUS is the URL of the note published before, if any."
  (pcase result
    (`(ok . ,note-url)
     (kill-new note-url)
     (message "Published to %s (copied to kill ring)%s" note-url
              (if (and previous (not (equal previous note-url)))
                  (format "; previous version: %s" previous)
                ""))
     (when org-hedgedoc-open-after-publish
       (browse-url note-url)))
    (`(error . ,reason)
     (message "HedgeDoc publish failed: %s" reason))))

;;;###autoload
(defun org-hedgedoc-publish (&optional subtreep)
  "Publish the current Org buffer to HedgeDoc as a new note.
With prefix argument SUBTREEP, publish only the subtree at point,
titled after its heading.  Linked local images are uploaded first
\(see `org-hedgedoc-upload-images').  The new note's URL is copied to
the kill ring, saved in the buffer (see `org-hedgedoc-save-url') and,
if `org-hedgedoc-open-after-publish' is non-nil, opened.

HedgeDoc cannot update notes, so publishing again creates a new note;
the message names the previous one."
  (interactive "P")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an Org-mode buffer"))
  (let* ((subtreep (and subtreep t))
         (marker (save-excursion
                   (when subtreep (org-back-to-heading t))
                   (point-marker)))
         (previous (org-hedgedoc--saved-url subtreep)))
    (message "Publishing to HedgeDoc...")
    (org-hedgedoc--publish-1
     subtreep
     (lambda (result)
       (when (and org-hedgedoc-save-url (eq (car result) 'ok))
         (org-hedgedoc--save-url-at marker (cdr result) subtreep))
       (set-marker marker nil)
       (org-hedgedoc--report result previous)))))

;;;###autoload
(defun org-hedgedoc-browse (&optional subtreep)
  "Open the HedgeDoc note the current buffer was last published to.
With prefix argument SUBTREEP, open the note of the subtree at point."
  (interactive "P")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an Org-mode buffer"))
  (let ((url (org-hedgedoc--saved-url (and subtreep t))))
    (unless url
      (user-error (if subtreep
                      "This heading has no HEDGEDOC_URL property yet"
                    "This buffer has no #+HEDGEDOC_URL keyword yet")))
    (browse-url url)))

(provide 'org-hedgedoc)
;;; org-hedgedoc.el ends here
