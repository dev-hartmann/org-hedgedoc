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

(defvar org-hedgedoc-test--upload-count 0
  "Number of images the mock server has accepted.")

(defun org-hedgedoc-test--hedgedoc-handler (request)
  "Answer REQUEST like a HedgeDoc that allows anonymous notes.
Uploaded images get the links /uploads/image-0.png, /uploads/image-1.png, ..."
  (pcase (list (plist-get request :method) (plist-get request :path))
    (`("POST" "/uploadimage")
     (prog1 (org-hedgedoc-test--response
             "200 OK" '(("Content-Type" . "application/json"))
             (format "{\"link\":\"http://%s/uploads/image-%d.png\"}"
                     (cdr (assoc "host" (plist-get request :headers)))
                     org-hedgedoc-test--upload-count))
       (cl-incf org-hedgedoc-test--upload-count)))
    (`("POST" ,_)
     (org-hedgedoc-test--response "302 Found" '(("Location" . "/abc123"))))
    (_ (org-hedgedoc-test--response "200 OK" nil "note page"))))

(defvar org-hedgedoc-test--results nil
  "Results passed to `org-hedgedoc--report', newest first.")

(defvar org-hedgedoc-test--previous nil
  "PREVIOUS arguments passed to `org-hedgedoc--report', newest first.")

(defun org-hedgedoc-test--record (result &optional previous)
  "Advice for `org-hedgedoc--report' recording RESULT and PREVIOUS."
  (push previous org-hedgedoc-test--previous)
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
            (org-hedgedoc-test--upload-count 0)
            (org-hedgedoc-test--previous nil)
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
  "Return the newest note POST the mock server received."
  (cl-find-if (lambda (r) (and (equal (plist-get r :method) "POST")
                               (equal (plist-get r :path) "/new")))
              org-hedgedoc-test--requests))

(defun org-hedgedoc-test--uploads ()
  "Return the image upload requests the mock server received, oldest first."
  (reverse (cl-remove-if-not
            (lambda (r) (equal (plist-get r :path) "/uploadimage"))
            org-hedgedoc-test--requests)))

(defun org-hedgedoc-test--request-summary ()
  "Return (METHOD PATH) for each request received, oldest first."
  (mapcar (lambda (r) (list (plist-get r :method) (plist-get r :path)))
          (reverse org-hedgedoc-test--requests)))

(defmacro org-hedgedoc-test-with-image-file (content &rest body)
  "Run BODY in an Org buffer visiting a file with CONTENT.
Its directory also holds one.png and two.png, which differ."
  (declare (indent 1) (debug t))
  `(org-hedgedoc-test-with-dir
       (list (cons "one.png" org-hedgedoc-test-png)
             (cons "two.png" (concat org-hedgedoc-test-png "\0")))
     (with-current-buffer (find-file-noselect "doc.org")
       (unwind-protect
           (progn
             (insert ,content)
             (goto-char (point-min))
             ,@body)
         (set-buffer-modified-p nil)
         (kill-buffer)))))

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

;;;; Images

(ert-deftest org-hedgedoc-integration-publish-with-images ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (org-hedgedoc-test-with-image-file
        "#+TITLE: Images
#+OPTIONS: toc:nil
First: [[file:one.png]]
Second: [[file:two.png][Two]]
Again: [[./one.png]]
"
      (org-hedgedoc-publish)
      (org-hedgedoc-test--wait-for-result))
    (let* ((result (org-hedgedoc-test--wait-for-result))
           (host (substring org-hedgedoc-base-url (length "http://")))
           (uploads (org-hedgedoc-test--uploads))
           (body (decode-coding-string
                  (plist-get (org-hedgedoc-test--last-post) :body) 'utf-8)))
      (should (eq (car result) 'ok))
      ;; Each file is uploaded once, in document order, before the note.
      (should (equal (org-hedgedoc-test--request-summary)
                     '(("POST" "/uploadimage") ("POST" "/uploadimage")
                       ("POST" "/new") ("GET" "/abc123"))))
      (should (string-prefix-p
               "multipart/form-data; boundary="
               (cdr (assoc "content-type" (plist-get (car uploads) :headers)))))
      (should (string-match-p "name=\"image\"; filename=\"one.png\""
                              (plist-get (car uploads) :body)))
      (should (string-match-p (regexp-quote org-hedgedoc-test-png)
                              (plist-get (car uploads) :body)))
      (should (string-match-p (regexp-quote (concat org-hedgedoc-test-png "\0"))
                              (plist-get (cadr uploads) :body)))
      (should (string-match-p
               (regexp-quote (format "First: ![img](http://%s/uploads/image-0.png)" host))
               body))
      (should (string-match-p
               (regexp-quote (format "Second: [Two](http://%s/uploads/image-1.png)" host))
               body))
      (should (string-match-p
               (regexp-quote (format "Again: ![img](http://%s/uploads/image-0.png)" host))
               body))
      (should-not (string-match-p "org-hedgedoc-image-" body)))))

(ert-deftest org-hedgedoc-integration-failed-upload-creates-no-note ()
  (org-hedgedoc-test-with-server
      (lambda (request)
        (if (equal (plist-get request :path) "/uploadimage")
            (org-hedgedoc-test--response "400 Bad Request" nil "bad")
          (org-hedgedoc-test--hedgedoc-handler request)))
    (org-hedgedoc-test-with-image-file "[[file:one.png]]\n[[file:two.png]]\n"
      (org-hedgedoc-publish)
      (org-hedgedoc-test--wait-for-result))
    (let ((result (org-hedgedoc-test--wait-for-result)))
      (should (eq (car result) 'error))
      (should (string-match-p "uploading .*one\\.png failed: .*400" (cdr result)))
      (should (= 1 (length org-hedgedoc-test--results)))
      ;; It stopped after the first failure and never created a note.
      (should (equal (org-hedgedoc-test--request-summary)
                     '(("POST" "/uploadimage"))))
      (should-not kill-ring))))

(ert-deftest org-hedgedoc-integration-upload-timeout ()
  (org-hedgedoc-test-with-server
      (lambda (request)
        (unless (equal (plist-get request :path) "/uploadimage")
          (org-hedgedoc-test--hedgedoc-handler request)))
    (let ((org-hedgedoc-timeout 0.5))
      (org-hedgedoc-test-with-image-file "[[file:one.png]]\n"
        (org-hedgedoc-publish)
        (org-hedgedoc-test--wait-for-result 3)))
    (let ((result (org-hedgedoc-test--wait-for-result 3)))
      (should (eq (car result) 'error))
      (should (string-match-p "one\\.png failed: no response after 0.5 seconds"
                              (cdr result)))
      (should-not (org-hedgedoc-test--last-post)))))

(ert-deftest org-hedgedoc-integration-no-images-no-uploads ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (org-hedgedoc-test-with-image-file "[[file:one.png]]\n"
      (let ((org-hedgedoc-upload-images nil))
        (org-hedgedoc-publish)
        (org-hedgedoc-test--wait-for-result)))
    (should (eq 'ok (car (org-hedgedoc-test--wait-for-result))))
    (should-not (org-hedgedoc-test--uploads))))

;; An image that disappears between export and upload.
(ert-deftest org-hedgedoc-integration-image-removed-before-upload ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (org-hedgedoc-test-with-image-file "[[file:one.png]]\n[[file:two.png]]\n"
      (let ((uploading (lambda (&rest _)
                         ;; Delete two.png once one.png is being uploaded.
                         (ignore-errors (delete-file "two.png")))))
        (advice-add 'org-hedgedoc--multipart :before uploading)
        (unwind-protect
            (progn
              (org-hedgedoc-publish)
              (org-hedgedoc-test--wait-for-result))
          (advice-remove 'org-hedgedoc--multipart uploading))))
    (let ((result (car org-hedgedoc-test--results)))
      (should (eq (car result) 'error))
      (should (string-match-p "uploading .*two\\.png failed" (cdr result)))
      (should (= 1 (length org-hedgedoc-test--results)))
      (should-not (org-hedgedoc-test--last-post)))))

;;;; Saved note URLs

(defvar org-hedgedoc-test--note-count 0
  "Number of notes the counting mock server has created.")

(defun org-hedgedoc-test--counting-handler (request)
  "Answer REQUEST like HedgeDoc, giving each new note its own URL."
  (if (equal (plist-get request :method) "POST")
      (org-hedgedoc-test--response
       "302 Found"
       `(("Location" . ,(format "/note-%d"
                                (cl-incf org-hedgedoc-test--note-count)))))
    (org-hedgedoc-test--response "200 OK" nil "note page")))

(defun org-hedgedoc-test--publish-and-wait (&optional subtreep)
  "Publish the current buffer (or with SUBTREEP the subtree) and wait.
Return the result."
  (setq org-hedgedoc-test--results nil)
  (org-hedgedoc-publish subtreep)
  (org-hedgedoc-test--wait-for-result))

(ert-deftest org-hedgedoc-integration-save-url-buffer ()
  (let ((org-hedgedoc-test--note-count 0))
    (org-hedgedoc-test-with-server #'org-hedgedoc-test--counting-handler
      (with-temp-buffer
        (insert "#+TITLE: Doc\n\n* Section\nText\n")
        (org-mode)
        (set-buffer-modified-p nil)
        (let ((first (cdr (org-hedgedoc-test--publish-and-wait))))
          (should (equal first (concat org-hedgedoc-base-url "/note-1")))
          (should (buffer-modified-p))
          (should (equal (buffer-string)
                         (format "#+TITLE: Doc\n#+HEDGEDOC_URL: %s\n\n* Section\nText\n"
                                 first)))
          (should-not (car org-hedgedoc-test--previous))
          ;; Publishing again creates a new note, replaces the saved URL
          ;; and names the previous note.
          (let ((second (cdr (org-hedgedoc-test--publish-and-wait))))
            (should (equal second (concat org-hedgedoc-base-url "/note-2")))
            (should (equal (car org-hedgedoc-test--previous) first))
            (should (equal (buffer-string)
                           (format "#+TITLE: Doc\n#+HEDGEDOC_URL: %s\n\n* Section\nText\n"
                                   second)))
            ;; The saved URL is not part of the published note.
            (should-not (string-match-p
                         "note-1"
                         (decode-coding-string
                          (plist-get (org-hedgedoc-test--last-post) :body)
                          'utf-8)))))))))

(ert-deftest org-hedgedoc-integration-save-url-subtree ()
  (let ((org-hedgedoc-test--note-count 0))
    (org-hedgedoc-test-with-server #'org-hedgedoc-test--counting-handler
      (with-temp-buffer
        (insert "#+TITLE: Doc\n* First\nfirst body\n* Second\nsecond body\n")
        (org-mode)
        (goto-char (point-min))
        (search-forward "second body")
        (let ((url (cdr (org-hedgedoc-test--publish-and-wait '(4)))))
          (should (equal url (concat org-hedgedoc-base-url "/note-1")))
          (goto-char (point-min))
          (search-forward "* Second")
          (should (equal (org-entry-get nil "HEDGEDOC_URL") url))
          (search-backward "* First")
          (should-not (org-entry-get nil "HEDGEDOC_URL"))
          (should-not (org-hedgedoc--saved-url nil)))))))

(ert-deftest org-hedgedoc-integration-save-url-not-on-failure ()
  (org-hedgedoc-test-with-server
      (lambda (_) (org-hedgedoc-test--response "403 Forbidden"))
    (with-temp-buffer
      (insert "* Section\n")
      (org-mode)
      (set-buffer-modified-p nil)
      (should (eq 'error (car (org-hedgedoc-test--publish-and-wait))))
      (should-not (buffer-modified-p))
      (should (equal (buffer-string) "* Section\n")))))

(ert-deftest org-hedgedoc-integration-save-url-disabled ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (with-temp-buffer
      (insert "* Section\n")
      (org-mode)
      (set-buffer-modified-p nil)
      (let ((org-hedgedoc-save-url nil))
        (should (eq 'ok (car (org-hedgedoc-test--publish-and-wait)))))
      (should-not (buffer-modified-p)))))

(ert-deftest org-hedgedoc-integration-save-url-buffer-killed ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (with-temp-buffer
      (insert "* Section\n")
      (org-mode)
      (org-hedgedoc-publish))
    ;; The buffer is gone before the response arrives.
    (should (eq 'ok (car (org-hedgedoc-test--wait-for-result))))))

(ert-deftest org-hedgedoc-integration-save-url-read-only ()
  (org-hedgedoc-test-with-server #'org-hedgedoc-test--hedgedoc-handler
    (with-temp-buffer
      (insert "* Section\n")
      (org-mode)
      (setq buffer-read-only t)
      (should (eq 'ok (car (org-hedgedoc-test--publish-and-wait))))
      (should (equal (buffer-string) "* Section\n")))))

(provide 'org-hedgedoc-integration-test)
;;; org-hedgedoc-integration-test.el ends here
