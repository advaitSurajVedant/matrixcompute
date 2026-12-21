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

.PHONY: bounds prove-rounding
bounds:
	@set -eu; tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	for a in 4 8; do for b in 4 8; do \
	    iverilog -g2012 -s tb_matrix_descriptor -Ptb_matrix_descriptor.A_BITS=$$a \
	        -Ptb_matrix_descriptor.B_BITS=$$b -o "$$tmp/descriptor" \
	        rtl/processor/matrix_descriptor.sv tb/tb_matrix_descriptor.sv; \
	    timeout 30 vvp -n "$$tmp/descriptor"; \
	done; done; \
	iverilog -g2012 -s tb_requantize -o "$$tmp/round" rtl/compute/requantize.sv tb/tb_requantize.sv; \
	timeout 30 vvp -n "$$tmp/round"

prove-rounding:
	@set -eu; for bits in 4 8; do \
	    echo "Checking all INT32 inputs and shifts for INT$$bits"; \
	    yosys -q -p "read_verilog -sv rtl/compute/requantize.sv tb/requantize_spec.sv; \
	        chparam -set BITS $$bits requantize_spec; prep -top requantize_spec -flatten; \
	        sat -verify -timeout 60 -prove mismatch 0 -show-inputs -show-outputs"; \
	done
