"""Measure isolated W4A8 queues and DMA control with Yosys generic gates, before FPGA mapping."""
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUT = Path("build/diagnostics")
SWEEPS = (
    ("matrix_input_fifo", "INPUT_DEPTH", (2, 4, 8)),
    ("matrix_output_fifo", "OUTPUT_DEPTH", (1, 2, 4)),
    ("matrix_scheduler", "SLOT_BITS", (3,)),
    ("matrix_read_dma", "MAX_READ_OUTSTANDING", (8, 16, 32)),
    ("matrix_write_dma", "MAX_WRITE_OUTSTANDING", (4, 16, 24, 32)),
)


def measure(module, parameter, value, timeout):
    stats = OUT / f"{module}_{value}.json"
    commands = [
        f"read_verilog -sv rtl/processor/{module}.sv",
        f"chparam -set {parameter} {value} {module}",
        f"synth -top {module} -noabc",
        "check -assert",
        f"tee -o {stats.as_posix()} stat -json",
    ]
    try:
        subprocess.run(["yosys", "-q", "-p", "; ".join(commands)],
                       cwd=ROOT, check=True, timeout=timeout)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        raise SystemExit(f"{module} {parameter}={value} synthesis failed: {exc}") from exc

    modules = json.loads((ROOT / stats).read_text(encoding="utf-8"))["modules"]
    top = next(data for name, data in modules.items() if name.lstrip("\\") == module)
    counts = top["num_cells_by_type"]
    flops = sum(n for cell, n in counts.items() if "DFF" in cell)
    muxes = counts.get("$_MUX_", 0)
    total = sum(n for cell, n in counts.items() if cell != "$scopeinfo")
    if not flops or top["num_memories"]:
        raise SystemExit(f"Expected mapped register storage in {stats}")
    return dict(module=module, parameter=parameter, value=value,
                flip_flops=flops, mux2=muxes,
                other=total - flops - muxes, generic_cells=total)


def main():
    if not shutil.which("yosys"):
        raise SystemExit("Install Yosys to measure storage.")
    timeout = int(os.environ.get("SYNTH_TIMEOUT", 120))
    if timeout < 1:
        raise SystemExit("SYNTH_TIMEOUT must be positive.")
    folder = ROOT / OUT
    folder.mkdir(parents=True, exist_ok=True)
    print("W4A8 generic gate counts per isolated module, before FPGA mapping")
    print(f"{'Module':22} {'Parameter':22} Value       FF     MUX2    Other    Total")
    rows = []
    for module, parameter, settings in SWEEPS:
        for value in settings:
            row = measure(module, parameter, value, timeout)
            rows.append(row)
            print("{module:22} {parameter:22} {value:5} {flip_flops:8} {mux2:8} {other:8} "
                  "{generic_cells:8}".format(**row), flush=True)

    with (folder / "storage.csv").open("w", encoding="utf-8", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)
    print(f"Wrote {OUT / 'storage.csv'}")


if __name__ == "__main__":
    main()
