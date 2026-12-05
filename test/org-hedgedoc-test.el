;;; org-hedgedoc-test.el --- Unit tests for org-hedgedoc -*- lexical-binding: t; -*-

;;; Commentary:

;; Fast tests with no network access.  Run with `make test-unit'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org-hedgedoc)

(defmacro org-hedgedoc-test-with-org (content &rest body)
  "Run BODY in a temporary Org buffer holding CONTENT, point at the start."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (insert ,content)
     (org-mode)
     (goto-char (point-min))
     ,@body))

;;;; Endpoint

(ert-deftest org-hedgedoc-test-endpoint ()
  (dolist (case '(("http://localhost:3000" . "http://localhost:3000/new")
                  ("http://localhost:3000/" . "http://localhost:3000/new")
                  ("http://localhost:3000///" . "http://localhost:3000/new")
                  ("https://example.com/pad/" . "https://example.com/pad/new")))
    (let ((org-hedgedoc-base-url (car case)))
      (should (equal (org-hedgedoc--endpoint) (cdr case)))))
  (let ((org-hedgedoc-base-url "http://localhost:3000/"))
    (should (equal (org-hedgedoc--endpoint "uploadimage")
                   "http://localhost:3000/uploadimage"))))

;;;; YAML front matter

(ert-deftest org-hedgedoc-test-yaml-string ()
  (should (equal (org-hedgedoc--yaml-string "Plain") "\"Plain\""))
  (should (equal (org-hedgedoc--yaml-string "Grüße") "\"Grüße\""))
  (should (equal (org-hedgedoc--yaml-string "say \"hi\"") "\"say \\\"hi\\\"\""))
  (should (equal (org-hedgedoc--yaml-string "a\\b") "\"a\\\\b\""))
  (should (equal (org-hedgedoc--yaml-string "a: b # c") "\"a: b # c\"")))

;;;; Title

(ert-deftest org-hedgedoc-test-title-from-keyword ()
  (org-hedgedoc-test-with-org "#+TITLE:   My Note  \n* Heading\n"
    (should (equal (org-hedgedoc--title nil) "My Note"))))

(ert-deftest org-hedgedoc-test-title-missing ()
  (org-hedgedoc-test-with-org "* Heading\nText\n"
    (should-not (org-hedgedoc--title nil))))

(ert-deftest org-hedgedoc-test-title-blank ()
  (org-hedgedoc-test-with-org "#+TITLE:    \n* Heading\n"
    (should-not (org-hedgedoc--title nil))))

(ert-deftest org-hedgedoc-test-title-from-subtree ()
  (org-hedgedoc-test-with-org
      "#+TITLE: File\n* TODO [#A] Sub heading :tag:\nBody text\n"
    (search-forward "Body")
    (should (equal (org-hedgedoc--title t) "Sub heading"))))

;;;; Markdown

(ert-deftest org-hedgedoc-test-markdown-with-title ()
  (org-hedgedoc-test-with-org
      "#+TITLE: Say \"hi\"\n#+OPTIONS: toc:nil\n* Heading\nBody text\n"
    (let ((md (car (org-hedgedoc--export nil))))
      (should (string-prefix-p "---\ntitle: \"Say \\\"hi\\\"\"\n---\n\n" md))
      (should (string-match-p "^# Heading$" md))
      (should (string-match-p "Body text" md)))))

(ert-deftest org-hedgedoc-test-markdown-without-title ()
  (org-hedgedoc-test-with-org "#+OPTIONS: toc:nil\n* Heading\nBody text\n"
    (let ((md (car (org-hedgedoc--export nil))))
      (should-not (string-prefix-p "---" md))
      (should (string-match-p "Body text" md)))))

(ert-deftest org-hedgedoc-test-markdown-subtree ()
  (org-hedgedoc-test-with-org
      "#+TITLE: File\n#+OPTIONS: toc:nil\n* First\nfirst body\n* Second\nsecond body\n"
    (search-forward "second body")
    (let ((md (car (org-hedgedoc--export t))))
      (should (string-prefix-p "---\ntitle: \"Second\"\n---\n\n" md))
      (should (string-match-p "second body" md))
      (should-not (string-match-p "first body" md)))))

(ert-deftest org-hedgedoc-test-markdown-excludes-noexport ()
  (org-hedgedoc-test-with-org
      "#+OPTIONS: toc:nil\n* Shown\nvisible\n* Hidden :noexport:\nsecret\n"
    (let ((md (car (org-hedgedoc--export nil))))
      (should (string-match-p "visible" md))
      (should-not (string-match-p "secret" md)))))

;;;; Note URL check

(ert-deftest org-hedgedoc-test-note-url-p ()
  (should (org-hedgedoc--note-url-p "http://localhost:3000/abcDEF123"))
  (should (org-hedgedoc--note-url-p "https://example.com/pad/xyz"))
  (should-not (org-hedgedoc--note-url-p "http://localhost:3000/"))
  (should-not (org-hedgedoc--note-url-p "http://localhost:3000")))

;;;; Response handling

(ert-deftest org-hedgedoc-test-parse-status-success ()
  (should (equal (org-hedgedoc--parse-status
                  '(:redirect "http://localhost:3000/abc"))
                 '(ok . "http://localhost:3000/abc"))))

(ert-deftest org-hedgedoc-test-parse-status-http-error ()
  (let ((result (org-hedgedoc--parse-status '(:error (error http 403)))))
    (should (eq (car result) 'error))
    (should (string-match-p "403" (cdr result)))))

(ert-deftest org-hedgedoc-test-parse-status-error-wins-over-redirect ()
  (should (eq 'error
              (car (org-hedgedoc--parse-status
                    '(:redirect "http://h/abc" :error (error http 404)))))))

(ert-deftest org-hedgedoc-test-parse-status-no-redirect ()
  (should (equal (org-hedgedoc--parse-status nil)
                 '(error . "the server did not redirect to a new note"))))

(ert-deftest org-hedgedoc-test-parse-status-start-page ()
  (let ((result (org-hedgedoc--parse-status '(:redirect "http://localhost:3000/"))))
    (should (eq (car result) 'error))
    (should (string-match-p "anonymous" (cdr result)))))

;;;; Reporting

(ert-deftest org-hedgedoc-test-report-success-opens-browser ()
  (let ((kill-ring nil)
        (org-hedgedoc-open-after-publish t)
        (opened nil))
    (cl-letf (((symbol-function 'browse-url)
               (lambda (url &rest _) (setq opened url))))
      (org-hedgedoc--report '(ok . "http://h/abc")))
    (should (equal (car kill-ring) "http://h/abc"))
    (should (equal opened "http://h/abc"))))

(ert-deftest org-hedgedoc-test-report-success-without-browser ()
  (let ((kill-ring nil)
        (org-hedgedoc-open-after-publish nil)
        (opened nil))
    (cl-letf (((symbol-function 'browse-url)
               (lambda (url &rest _) (setq opened url))))
      (org-hedgedoc--report '(ok . "http://h/abc")))
    (should (equal (car kill-ring) "http://h/abc"))
    (should-not opened)))

(ert-deftest org-hedgedoc-test-report-error ()
  (let ((kill-ring nil)
        (shown nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq shown (apply #'format fmt args)))))
      (org-hedgedoc--report '(error . "boom")))
    (should-not kill-ring)
    (should (equal shown "HedgeDoc publish failed: boom"))))

;;;; Images

(defmacro org-hedgedoc-test-with-image-doc (content &rest body)
  "Run BODY in an Org buffer visiting a file with CONTENT.
The file lives in a temporary directory that also holds dot.png and
img/sub.png."
  (declare (indent 1) (debug t))
  `(org-hedgedoc-test-with-dir
       (list (cons "dot.png" org-hedgedoc-test-png)
             (cons "img/sub.png" org-hedgedoc-test-png))
     (with-current-buffer (find-file-noselect "doc.org")
       (unwind-protect
           (progn
             (insert ,content)
             (goto-char (point-min))
             ,@body)
         (set-buffer-modified-p nil)
         (kill-buffer)))))

(ert-deftest org-hedgedoc-test-mime-type ()
  (should (equal (org-hedgedoc--mime-type "a.png") "image/png"))
  (should (equal (org-hedgedoc--mime-type "a.JPG") "image/jpeg"))
  (should (equal (org-hedgedoc--mime-type "dir/a.svg") "image/svg+xml"))
  (should-not (org-hedgedoc--mime-type "a.pdf"))
  (should-not (org-hedgedoc--mime-type "README")))

(ert-deftest org-hedgedoc-test-export-replaces-local-images ()
  (org-hedgedoc-test-with-image-doc
      "#+OPTIONS: toc:nil
Inline: [[file:dot.png]]
Again: [[./dot.png]]
Described: [[file:img/sub.png][A diagram]]
Absolute: [[file:%s]]
Remote: [[https://example.com/x.png]]
Missing: [[file:missing.png]]
Not an image: [[file:doc.org]]
"
    ;; Use an absolute path to the same file as the third reference.
    (search-forward "%s")
    (replace-match (expand-file-name "dot.png") t t)
    (let* ((export (org-hedgedoc--export nil))
           (markdown (car export))
           (images (cdr export))
           (dot (expand-file-name "dot.png"))
           (sub (expand-file-name "img/sub.png")))
      (should (equal (mapcar #'car images) (list dot sub)))
      (dolist (image images)
        (should (string-match-p "\\`org-hedgedoc-image-[0-9a-f]+-[0-9]+\\.png\\'"
                                (cdr image))))
      (let ((dot-ph (cdr (assoc dot images)))
            (sub-ph (cdr (assoc sub images))))
        (should (string-match-p (regexp-quote (format "Inline: ![img](%s)" dot-ph))
                                markdown))
        (should (string-match-p (regexp-quote (format "Again: ![img](%s)" dot-ph))
                                markdown))
        (should (string-match-p (regexp-quote (format "Absolute: ![img](%s)" dot-ph))
                                markdown))
        (should (string-match-p (regexp-quote (format "[A diagram](%s)" sub-ph))
                                markdown)))
      (should (string-match-p (regexp-quote "![img](https://example.com/x.png)")
                              markdown))
      (should (string-match-p (regexp-quote "![img](missing.png)") markdown))
      (should-not (string-match-p "dot\\.png\\|sub\\.png" markdown)))))

(ert-deftest org-hedgedoc-test-export-keeps-caption ()
  (org-hedgedoc-test-with-image-doc
      "#+OPTIONS: toc:nil\n#+CAPTION: My caption\n[[file:dot.png]]\n"
    (let* ((export (org-hedgedoc--export nil))
           (placeholder (cdr (car (cdr export)))))
      (should (string-match-p
               (regexp-quote (format "![img](%s \"My caption\")" placeholder))
               (car export))))))

(ert-deftest org-hedgedoc-test-export-skips-excluded-images ()
  (org-hedgedoc-test-with-image-doc
      "#+OPTIONS: toc:nil
* Shown
[[file:dot.png]]
* Hidden :noexport:
[[file:img/sub.png]]
"
    (should (equal (mapcar #'car (cdr (org-hedgedoc--export nil)))
                   (list (expand-file-name "dot.png"))))))

(ert-deftest org-hedgedoc-test-export-subtree-images ()
  (org-hedgedoc-test-with-image-doc
      "#+OPTIONS: toc:nil
* First
[[file:dot.png]]
* Second
[[file:img/sub.png]]
"
    (search-forward "sub.png")
    (should (equal (mapcar #'car (cdr (org-hedgedoc--export t)))
                   (list (expand-file-name "img/sub.png"))))))

(ert-deftest org-hedgedoc-test-export-upload-disabled ()
  (org-hedgedoc-test-with-image-doc "#+OPTIONS: toc:nil\n[[file:dot.png]]\n"
    (let* ((org-hedgedoc-upload-images nil)
           (export (org-hedgedoc--export nil)))
      (should-not (cdr export))
      (should (string-match-p (regexp-quote "![img](dot.png)") (car export))))))

(ert-deftest org-hedgedoc-test-export-unsaved-buffer-uses-default-directory ()
  (org-hedgedoc-test-with-dir (list (cons "dot.png" org-hedgedoc-test-png))
    (org-hedgedoc-test-with-org "#+OPTIONS: toc:nil\n[[file:dot.png]]\n"
      (should (equal (mapcar #'car (cdr (org-hedgedoc--export nil)))
                     (list (expand-file-name "dot.png")))))))

(ert-deftest org-hedgedoc-test-fill-placeholders ()
  (should (equal (org-hedgedoc--fill-placeholders
                  "![img](ph-0.png) and [x](ph-1.png) and ![img](ph-0.png)"
                  '(("ph-0.png" . "http://h/uploads/a.png")
                    ("ph-1.png" . "http://h/uploads/b.png")))
                 (concat "![img](http://h/uploads/a.png) and "
                         "[x](http://h/uploads/b.png) and "
                         "![img](http://h/uploads/a.png)")))
  (should (equal (org-hedgedoc--fill-placeholders "no images" nil) "no images")))

(ert-deftest org-hedgedoc-test-multipart ()
  (org-hedgedoc-test-with-dir (list (cons "Grüße \"x\".png" org-hedgedoc-test-png))
    (let ((body (org-hedgedoc--multipart (expand-file-name "Grüße \"x\".png")
                                         "BOUNDARY")))
      (should-not (multibyte-string-p body))
      (should (equal body
                     (concat "--BOUNDARY\r\n"
                             "Content-Disposition: form-data; name=\"image\"; "
                             "filename=\""
                             (encode-coding-string "Grüße _x_.png" 'utf-8)
                             "\"\r\n"
                             "Content-Type: image/png\r\n\r\n"
                             org-hedgedoc-test-png
                             "\r\n--BOUNDARY--\r\n"))))))

(defun org-hedgedoc-test--parse-upload-response (response &optional status)
  "Run `org-hedgedoc--parse-upload' on raw RESPONSE with STATUS."
  (with-temp-buffer
    (insert response)
    (org-hedgedoc--parse-upload status)))

(ert-deftest org-hedgedoc-test-parse-upload ()
  (let ((org-hedgedoc-base-url "http://localhost:3000"))
    (should (equal (org-hedgedoc-test--parse-upload-response
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"link\":\"http://localhost:3000/uploads/a.png\"}")
                   '(ok . "http://localhost:3000/uploads/a.png")))
    ;; A relative link is resolved against the instance.
    (should (equal (org-hedgedoc-test--parse-upload-response
                    "HTTP/1.1 200 OK\r\n\r\n{\"link\":\"/uploads/b.png\"}")
                   '(ok . "http://localhost:3000/uploads/b.png")))
    (should (equal (org-hedgedoc-test--parse-upload-response
                    "HTTP/1.1 200 OK\r\n\r\n<html>not json</html>")
                   '(error . "the server did not return an image link")))
    (should (equal (org-hedgedoc-test--parse-upload-response
                    "HTTP/1.1 200 OK\r\n\r\n{\"other\":1}")
                   '(error . "the server did not return an image link")))
    (let ((result (org-hedgedoc-test--parse-upload-response
                   "HTTP/1.1 400 Bad Request\r\n\r\n<html></html>"
                   '(:error (error http 400)))))
      (should (eq (car result) 'error))
      (should (string-match-p "400" (cdr result))))))

;;;; Command

(ert-deftest org-hedgedoc-test-publish-requires-org-mode ()
  (with-temp-buffer
    (fundamental-mode)
    (should-error (org-hedgedoc-publish) :type 'user-error)))

(provide 'org-hedgedoc-test)
;;; org-hedgedoc-test.el ends here
