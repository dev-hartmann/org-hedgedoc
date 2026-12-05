;;; org-hedgedoc-integration-test.el --- HTTP tests against a mock HedgeDoc -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs the real publish path (export, url.el, redirect, reporting)
;; against a small HTTP server started inside Emacs, so no network
;; access or Docker is needed.  Run with `make test-integration'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'org-hedgedoc)

;;;; Mock server

(defvar org-hedgedoc-test--requests nil
  "Requests the mock server received, newest first.
Each is a plist with :method, :path, :headers and :body (raw bytes).")

(defun org-hedgedoc-test--parse-request (raw)
  "Parse RAW into a request plist, or nil if it is still incomplete."
  (let ((end (string-match "\r\n\r\n" raw)))
    (when end
      (let* ((lines (split-string (substring raw 0 end) "\r\n"))
             (start (split-string (car lines) " "))
             (headers (mapcar (lambda (line)
                                (let ((colon (string-match ":" line)))
                                  (cons (downcase (substring line 0 colon))
                                        (string-trim (substring line (1+ colon))))))
                              (cdr lines)))
             (length (string-to-number
                      (or (cdr (assoc "content-length" headers)) "0")))
             (body (substring raw (+ end 4))))
        (when (>= (length body) length)
          (list :method (nth 0 start) :path (nth 1 start)
                :headers headers :body (substring body 0 length)))))))

(defun org-hedgedoc-test--response (status &optional headers body)
  "Return an HTTP response with STATUS, extra HEADERS alist and BODY."
  (let ((body (or body "")))
    (concat (format "HTTP/1.1 %s\r\n" status)
            (mapconcat (lambda (h) (format "%s: %s\r\n" (car h) (cdr h)))
                       headers "")
            (format "Content-Length: %d\r\nConnection: close\r\n\r\n"
                    (string-bytes body))
            body)))

(defun org-hedgedoc-test--start-server (handler)
  "Start a mock HTTP server on a free local port and return it.
HANDLER is called with each request plist and returns a response
string, or nil to never answer."
  (setq org-hedgedoc-test--requests nil)
  (make-network-process
   :name "org-hedgedoc-mock"
   :server t
   :host 'local
   :family 'ipv4
   :service t
   :coding 'binary
   :noquery t
   :filter
   (lambda (proc chunk)
     (let ((raw (concat (or (process-get proc :raw) "") chunk)))
       (process-put proc :raw raw)
       (let ((request (org-hedgedoc-test--parse-request raw)))
         (when request
           (process-put proc :raw "")
           (push request org-hedgedoc-test--requests)
           (let ((response (funcall handler request)))
             (when response
               (process-send-string proc response)
               (delete-process proc)))))))))

(defun org-hedgedoc-test--base-url (server)
  "Return the base URL of the mock SERVER."
  (format "http://127.0.0.1:%d" (process-contact server :service)))

(defun org-hedgedoc-test--hedgedoc-handler (request)
  "Answer REQUEST like a HedgeDoc that allows anonymous notes."
  (pcase (plist-get request :method)
    ("POST" (org-hedgedoc-test--response "302 Found" '(("Location" . "/abc123"))))
    (_ (org-hedgedoc-test--response "200 OK" nil "note page"))))

(defvar org-hedgedoc-test--results nil
  "Results passed to `org-hedgedoc--report', newest first.")

(defun org-hedgedoc-test--record (result)
  "Advice for `org-hedgedoc--report' recording RESULT."
  (push result org-hedgedoc-test--results))

(defun org-hedgedoc-test--wait-for-result (&optional seconds)
  "Wait up to SECONDS (default 5) for a reported result, and return it."
  (let ((deadline (+ (float-time) (or seconds 5))))
    (while (and (null org-hedgedoc-test--results)
                (< (float-time) deadline))
      (accept-process-output nil 0.05)))
  ;; Give late duplicate callbacks a chance to show up.
  (accept-process-output nil 0.2)
  (car org-hedgedoc-test--results))

(defmacro org-hedgedoc-test-with-server (handler &rest body)
  "Run BODY with a mock server answering through HANDLER.
`org-hedgedoc-base-url' points at the server, results are recorded
in `org-hedgedoc-test--results', no browser is opened, and the
kill ring starts empty."
  (declare (indent 1) (debug t))
  (let ((server (make-symbol "server")))
    `(let* ((,server (org-hedgedoc-test--start-server ,handler))
            (org-hedgedoc-base-url (org-hedgedoc-test--base-url ,server))
            (org-hedgedoc-open-after-publish nil)
            (org-hedgedoc-timeout 5)
            (url-show-status nil)
            (kill-ring nil)
            (org-hedgedoc-test--results nil))
       (advice-add 'org-hedgedoc--report :before #'org-hedgedoc-test--record)
       (unwind-protect (progn ,@body)
         (advice-remove 'org-hedgedoc--report #'org-hedgedoc-test--record)
         (delete-process ,server)))))

(defconst org-hedgedoc-test--document
  "#+TITLE: Grüße \"Quotes\" \\ Title
#+OPTIONS: toc:nil
* Intro
Unicode: äöü — 🚀
* Second Section
Second body.
** Child
Child body.
"
  "Org document published by the integration tests.")

(defun org-hedgedoc-test--last-post ()
  "Return the newest POST the mock server received."
  (cl-find "POST" org-hedgedoc-test--requests
           :key (lambda (r) (plist-get r :method)) :test #'equal))

;;;; Tests

(ert-deftest org-hedgedoc-integration-publish-buffer ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (with-temp-buffer
      (insert org-hedgedoc-test--document)
      (org-mode)
      (org-hedgedoc-publish))
    (let* ((result (org-hedgedoc-test--wait-for-result))
           (post (org-hedgedoc-test--last-post))
           (body (decode-coding-string (plist-get post :body) 'utf-8))
           (note-url (concat org-hedgedoc-base-url "/abc123")))
      (should (equal result (cons 'ok note-url)))
      (should (= 1 (length org-hedgedoc-test--results)))
      (should (equal (car kill-ring) note-url))
      (should (equal (plist-get post :path) "/new"))
      (should (equal (cdr (assoc "content-type" (plist-get post :headers)))
                     "text/markdown; charset=utf-8"))
      (should (string-prefix-p
               "---\ntitle: \"Grüße \\\"Quotes\\\" \\\\ Title\"\n---\n\n" body))
      (should (string-match-p "äöü — 🚀" body))
      (should (string-match-p "Child body" body))
      ;; url.el followed the 302 with a GET, not a second POST.
      (should (equal (mapcar (lambda (r) (plist-get r :method))
                             (reverse org-hedgedoc-test--requests))
                     '("POST" "GET"))))))

(ert-deftest org-hedgedoc-integration-publish-subtree ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (with-temp-buffer
      (insert org-hedgedoc-test--document)
      (org-mode)
      (goto-char (point-min))
      (search-forward "Second body")
      (org-hedgedoc-publish '(4)))
    (should (eq 'ok (car (org-hedgedoc-test--wait-for-result))))
    (let ((body (decode-coding-string
                 (plist-get (org-hedgedoc-test--last-post) :body) 'utf-8)))
      (should (string-prefix-p "---\ntitle: \"Second Section\"\n---\n\n" body))
      (should (string-match-p "Child body" body))
      (should-not (string-match-p "Unicode" body)))))

(ert-deftest org-hedgedoc-integration-http-error ()
  (org-hedgedoc-test-with-server
      (lambda (_) (org-hedgedoc-test--response "403 Forbidden"))
    (org-hedgedoc--post "x" #'org-hedgedoc--report)
    (let ((result (org-hedgedoc-test--wait-for-result)))
      (should (eq (car result) 'error))
      (should (string-match-p "403" (cdr result)))
      (should-not kill-ring))))

(ert-deftest org-hedgedoc-integration-redirect-to-start-page ()
  (org-hedgedoc-test-with-server
      (lambda (request)
        (if (equal (plist-get request :method) "POST")
            (org-hedgedoc-test--response "302 Found" '(("Location" . "/")))
          (org-hedgedoc-test--response "200 OK" nil "start page")))
    (org-hedgedoc--post "x" #'org-hedgedoc--report)
    (let ((result (org-hedgedoc-test--wait-for-result)))
      (should (eq (car result) 'error))
      (should (string-match-p "anonymous" (cdr result)))
      (should-not kill-ring))))

(ert-deftest org-hedgedoc-integration-no-redirect ()
  (org-hedgedoc-test-with-server
      (lambda (_) (org-hedgedoc-test--response "200 OK" nil "hello"))
    (org-hedgedoc--post "x" #'org-hedgedoc--report)
    (should (equal (org-hedgedoc-test--wait-for-result)
                   '(error . "the server did not redirect to a new note")))))

(ert-deftest org-hedgedoc-integration-timeout ()
  (org-hedgedoc-test-with-server (lambda (_) nil)
    (let ((org-hedgedoc-timeout 0.5))
      (org-hedgedoc--post "x" #'org-hedgedoc--report))
    (let ((result (org-hedgedoc-test--wait-for-result 3)))
      (should (equal result '(error . "no response after 0.5 seconds")))
      (should (= 1 (length org-hedgedoc-test--results))))))

(ert-deftest org-hedgedoc-integration-connection-refused ()
  (let* ((server (org-hedgedoc-test--start-server #'ignore))
         (base-url (org-hedgedoc-test--base-url server)))
    ;; Free the port again, so nothing is listening on it.
    (delete-process server)
    (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
      (let ((org-hedgedoc-base-url base-url))
        (org-hedgedoc--post "x" #'org-hedgedoc--report))
      (let ((result (org-hedgedoc-test--wait-for-result)))
        (should (eq (car result) 'error))
        (should (= 1 (length org-hedgedoc-test--results)))))))

(provide 'org-hedgedoc-integration-test)
;;; org-hedgedoc-integration-test.el ends here
