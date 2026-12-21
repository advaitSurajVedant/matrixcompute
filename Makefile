PYTHON ?= python3
JOBS ?= 3
CORE ?= exact
A_BITS ?= 8
B_BITS ?= 4
ROWS ?= 16
TOP ?= matrix_processor
INPUT_DEPTH ?= 8
OUTPUT_DEPTH ?= 1
MAX_READ_OUTSTANDING ?= 16
MAX_WRITE_OUTSTANDING ?= 24
A_PANEL ?= 0
DMA = --a-panel $(A_PANEL) --input-depth $(INPUT_DEPTH) --output-depth $(OUTPUT_DEPTH) \
      --read-limit $(MAX_READ_OUTSTANDING) --write-limit $(MAX_WRITE_OUTSTANDING)
CONFIG = --a-bits $(A_BITS) --b-bits $(B_BITS) --rows $(ROWS)

.PHONY: test doctor model compile sim demo profile golden synth fpga compare compare-fast uvm
test doctor model compile sim demo golden:
	$(PYTHON) run.py $@ --core $(CORE) $(CONFIG) $(DMA)
READ_DELAY ?= 0
WRITE_DELAY ?= 0
profile:
	$(PYTHON) run.py profile --core $(CORE) $(CONFIG) $(DMA) \
	    --read-delay $(READ_DELAY) --write-delay $(WRITE_DELAY) $(if $(filter 1,$(TRACE)),--trace)
synth fpga:
	$(PYTHON) run.py $@ --top $(TOP) --core $(CORE) $(CONFIG) $(DMA)
compare:
	$(PYTHON) bench/compare.py $(CONFIG) --jobs $(JOBS)
compare-fast:
	$(PYTHON) bench/compare.py $(CONFIG) --jobs $(JOBS) --sim-only
uvm:
	bash tb/uvm/run.sh $(CORE) $(A_BITS) $(B_BITS) $(ROWS)

GOLDEN_RUNS = golden-exact golden-direct golden-standard
.PHONY: golden-all $(GOLDEN_RUNS)
golden-all: $(GOLDEN_RUNS)
$(GOLDEN_RUNS):
	$(PYTHON) run.py golden --core $(@:golden-%=%) $(CONFIG) $(DMA)

.PHONY: host diagnose accuracy storage
host:
	$(PYTHON) -m unittest discover -s host -v
	$(PYTHON) -m doctest BUILD.md
diagnose:
	$(PYTHON) -m bench.diagnose --jobs $(JOBS) $(if $(GROUP),--group $(GROUP))
accuracy:
	$(PYTHON) -m bench.accuracy --csv build/diagnostics/accuracy.csv
storage:
	$(PYTHON) -m bench.storage

.PHONY: array stress
array:
	$(PYTHON) run.py sim --bench array --core $(CORE) $(CONFIG)
SEED ?= 927
EXTRA_JOBS ?= 80
stress:
	$(PYTHON) run.py golden --core $(CORE) $(CONFIG) $(DMA) --seed $(SEED) --extra-jobs $(EXTRA_JOBS)
