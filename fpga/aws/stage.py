"""Prepare a W4A8 CL in an existing AWS F2 HDK checkout."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[1] / "rtl"
CORES = {"exact": 0, "direct": 1, "standard": 2}


def connect(template, name, core, rows):
    top = template.replace("CL_TEMPLATE", name)
    for begin, end in (("PCIM", "PCIS"), ("OCL", "SDA")):
        pattern = rf"^// {begin}\s*\n.*?(?=^// {end}\s*$)"
        top, count = re.subn(pattern, "", top, flags=re.M | re.S)
        if count != 1:
            raise ValueError(f"Unsupported F2 template layout around {begin}")
    top, count = re.subn(r"^ *cl_sh_flr_done\s*=.*$", "", top, flags=re.M)
    if count != 1 or top.count("endmodule") != 1:
        raise ValueError("Check F2 template reset and module declaration")
    top = re.sub(r"cl_sh_ddr_stat_ack\s*=.*?;", "cl_sh_ddr_stat_ack = 1'b1;", top)
    body = (f"localparam integer MATRIX_CORE = {core};\n"
            f"localparam integer MATRIX_ROWS = {rows};\n"
            + (HERE / "matrix_ports.svh").read_text())
    return top.replace("endmodule", body + "\nendmodule")


def stage(repo, core, rows):
    examples = repo / "hdk/cl/examples"
    template = examples / "CL_TEMPLATE/design/CL_TEMPLATE.sv"
    name = f"cl_matrix_{core}"
    target = examples / name
    marker = target / ".matrixcompute"
    top = connect(template.read_text(), name, CORES[core], rows)
    if not target.exists():
        subprocess.run(["python3", "create_new_cl.py", "--new_cl_name", name],
                       cwd=examples, check=True, stdout=subprocess.DEVNULL)
        marker.touch()
    elif not marker.is_file() or target.is_symlink():
        raise FileExistsError(f"Refusing to overwrite unrelated CL {target}")

    design = target / "design"
    for directory in ("processor", "compute", "common"):
        for src in (RTL / directory).glob("*.sv*"):
            shutil.copyfile(src, design / src.name)
    (design / f"{name}.sv").write_text(top)
    test = (HERE / "smoke.sv").read_text().replace("matrix_smoke", f"{name}_base_test")
    (target / f"verif/tests/{name}_base_test.sv").write_text(test)
    print(target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", choices=CORES, default="exact")
    parser.add_argument("--rows", type=int, choices=(1, 2, 4, 8, 16), default=16)
    args = parser.parse_args()
    if not os.getenv("AWS_FPGA_REPO_DIR"):
        parser.error("First source hdk_setup.sh in the aws-fpga checkout")
    stage(Path(os.environ["AWS_FPGA_REPO_DIR"]).resolve(), args.core, args.rows)
