ERLC ?= erlc
PYTHON ?= python3
SOURCES := $(wildcard src/*.erl)
BEAMS := $(patsubst src/%.erl,ebin/%.beam,$(SOURCES))
.PHONY: all test benchmark plots clean
all: $(BEAMS)
ebin/%.beam: src/%.erl
	mkdir -p ebin
	$(ERLC) -Wall -o ebin $<
test: all
	$(PYTHON) tests/test_pastry.py
benchmark: all
	$(PYTHON) scripts/benchmark.py
plots:
	$(PYTHON) scripts/plot_results.py
clean:
	rm -rf ebin results erl_crash.dump
