EMACS ?= emacs
BATCH  = $(EMACS) -Q --batch -l test/test-init.el
SRCS   = lean4-find.el lean4-find-ivy.el
MODES  = fork community nael
LEAN  ?= lean

.PHONY: all deps compile checkdoc lint test $(MODES:%=test-%) lean clean

all: compile checkdoc test

deps: .deps/.stamp
.deps/.stamp: test/install-deps.el
	$(BATCH) -l test/install-deps.el
	@touch $@

## Byte-compile with warnings treated as errors, with ivy and without it.
compile: deps
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(SRCS)
	$(EMACS) -Q --batch -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(SRCS)
	@rm -f *.elc

checkdoc:
	$(BATCH) -l test/checkdoc-batch.el $(SRCS)

lint: deps
	$(BATCH) --eval '(require (quote package-lint))' \
	  --eval '(setq package-lint-main-file "lean4-find.el")' \
	  -f package-lint-batch-and-exit $(SRCS)

## The tests, with each Lean major mode.
test: $(MODES:%=test-%)
$(MODES:%=test-%): test-%: deps
	LEAN4_FIND_TEST_MODE=$* $(BATCH) -l test/lean4-find-test.el -l test/lean4-find-ivy-test.el \
	  -f ert-run-tests-batch-and-exit

## Check the script that lists generated names, with LEAN's version.
lean:
	test/lean.sh "$(LEAN)"

clean:
	rm -f *.elc
