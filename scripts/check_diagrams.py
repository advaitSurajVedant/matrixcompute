"""Catch stale source labels and missing module boxes in the architecture figures."""
from pathlib import Path
import re
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
RTL = {p.name: p for p in (ROOT / "rtl").rglob("*.sv")}


def labels(svg):
    root = ElementTree.parse(svg)
    text = " ".join(node.text or "" for node in root.iter("{http://www.w3.org/2000/svg}text"))
    files = set()
    for label in re.findall(r"\b(?:\w+/)*\w+\.svh?\b", text):
        path = ROOT / label if "/" in label else RTL.get(label)
        if not path or not path.is_file():
            raise SystemExit(f"{svg.name} references missing source {label}")
        files.add(path.name)
    return files


def children(filename):
    # Both wrappers instantiate one module per statement, with optional parameters.
    source = RTL[filename].read_text(encoding="utf-8")
    names = re.findall(r"^\s*(\w+)\s+(?:#\s*\(|\w+\s*\()", source, re.MULTILINE)
    return {f"{name}.sv" for name in names if f"{name}.sv" in RTL}


def main():
    for name in ("README.md", "BUILD.md"):
        doc = (ROOT / name).read_text(encoding="utf-8")
        for link in re.findall(r"\]\(([^)]+)\)", doc):
            path = link.split("#", 1)[0]
            if path and "://" not in path and not (ROOT / path).exists():
                raise SystemExit(f"{name} links to missing path {path}")
    figures = {p.stem: labels(p) for p in (ROOT / "docs/diagrams").glob("*.svg")}
    top, core = "matrix_processor.sv", "matrix_multiply.sv"
    expected = {top} | children(top) | children(core)
    shown = figures["architecture"] - {"matrix_ports.svh"}
    if shown != expected:
        raise SystemExit(f"Overview and RTL disagree on {sorted(shown ^ expected)}")
    missing = {p.name for p in (ROOT / "rtl/compute").glob("*.sv")} - figures["compute"]
    if missing:
        raise SystemExit(f"Compute figure omits {sorted(missing)}")
    print(f"Checked {len(figures)} diagrams, {len(children(top))} processor children, "
          f"{len(children(core))} compute stages")


if __name__ == "__main__":
    main()
