EMACS ?= emacs
# Extra -L flags, e.g. to use already-installed packages instead of .deps/:
#   make test EXTRA_LOAD_PATH="-L ~/.emacs.d/straight/build/ox-gfm"
EXTRA_LOAD_PATH ?=

BATCH = $(EMACS) -Q --batch -L . -L test $(EXTRA_LOAD_PATH) -l test/test-helper.el
RUN_TESTS = -f ert-run-tests-batch-and-exit

.PHONY: all test test-unit test-integration test-live compile lint clean

all: compile lint test

test: test-unit test-integration

test-unit:
	$(BATCH) -l test/org-hedgedoc-test.el $(RUN_TESTS)

test-integration:
	$(BATCH) -l test/org-hedgedoc-integration-test.el $(RUN_TESTS)

# Needs a running HedgeDoc, e.g. `docker compose up -d`.
test-live:
	ORG_HEDGEDOC_LIVE_URL=$${ORG_HEDGEDOC_LIVE_URL:-http://localhost:3000} \
	$(BATCH) -l test/org-hedgedoc-live-test.el $(RUN_TESTS)

compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile org-hedgedoc.el
	rm -f org-hedgedoc.elc

lint:
	ORG_HEDGEDOC_TEST_PACKAGES=package-lint $(BATCH) \
	  --eval '(require (quote package-lint))' \
	  -f package-lint-batch-and-exit org-hedgedoc.el
	$(BATCH) --eval '(checkdoc-file "org-hedgedoc.el")'

clean:
	rm -rf .deps *.elc test/*.elc
