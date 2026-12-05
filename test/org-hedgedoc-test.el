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
      (should (equal (org-hedgedoc--endpoint) (cdr case))))))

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
    (let ((md (org-hedgedoc--markdown nil)))
      (should (string-prefix-p "---\ntitle: \"Say \\\"hi\\\"\"\n---\n\n" md))
      (should (string-match-p "^# Heading$" md))
      (should (string-match-p "Body text" md)))))

(ert-deftest org-hedgedoc-test-markdown-without-title ()
  (org-hedgedoc-test-with-org "#+OPTIONS: toc:nil\n* Heading\nBody text\n"
    (let ((md (org-hedgedoc--markdown nil)))
      (should-not (string-prefix-p "---" md))
      (should (string-match-p "Body text" md)))))

(ert-deftest org-hedgedoc-test-markdown-subtree ()
  (org-hedgedoc-test-with-org
      "#+TITLE: File\n#+OPTIONS: toc:nil\n* First\nfirst body\n* Second\nsecond body\n"
    (search-forward "second body")
    (let ((md (org-hedgedoc--markdown t)))
      (should (string-prefix-p "---\ntitle: \"Second\"\n---\n\n" md))
      (should (string-match-p "second body" md))
      (should-not (string-match-p "first body" md)))))

(ert-deftest org-hedgedoc-test-markdown-excludes-noexport ()
  (org-hedgedoc-test-with-org
      "#+OPTIONS: toc:nil\n* Shown\nvisible\n* Hidden :noexport:\nsecret\n"
    (let ((md (org-hedgedoc--markdown nil)))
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

;;;; Command

(ert-deftest org-hedgedoc-test-publish-requires-org-mode ()
  (with-temp-buffer
    (fundamental-mode)
    (should-error (org-hedgedoc-publish) :type 'user-error)))

(provide 'org-hedgedoc-test)
;;; org-hedgedoc-test.el ends here
