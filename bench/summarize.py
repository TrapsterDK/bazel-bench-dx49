"""Summarizes results.tsv files written by bench.sh as Markdown.

Usage: summarize.py RESULTS_TSV...

Per case and binary: median and interquartile range (p25-p75) of the measured
builds. Per case: the median (min-max) of patched minus base, paired by job
and round. Pairing cancels the runner-to-runner variance.
"""

import csv
import statistics
import sys
from collections import defaultdict

ARMS = ["base", "patched"]
CASES = ["fresh_ob", "restart", "first"]
METRICS = [
    ("wall_s", "wall s"),
    ("fetch_s", "repo fetch s"),
    ("fetched", "repos fetched"),
    ("repo_calls", "remote repo calls"),
    ("repo_read", "remote repo reads"),
]


def fmt(xs):
    if not xs:
        return "-"
    xs = sorted(xs)
    if len(xs) == 1:
        return f"{xs[0]:g}"
    q = statistics.quantiles(xs, n=4, method="inclusive")
    return f"{statistics.median(xs):g} ({q[0]:g}-{q[2]:g})"


def main(paths):
    rows = []
    for p in paths:
        with open(p, newline="", encoding="utf-8") as f:
            rows += [r for r in csv.DictReader(f, delimiter="\t") if r["round"] != "0"]
    failed = [r for r in rows if r["rc"] != "0"]
    rows = [r for r in rows if r["rc"] == "0"]
    out = ["Median (p25-p75) over n builds.\n"]
    out.append("| case | bin | n | " + " | ".join(m[1] for m in METRICS) + " |")
    out.append("|---|---|---|" + "---|" * len(METRICS))
    for c in CASES:
        for a in ARMS:
            sel = [r for r in rows if r["case"] == c and r["arm"] == a]
            if sel:
                cells = [fmt([float(r[k]) for r in sel if r[k]]) for k, _ in METRICS]
                out.append(f"| {c} | {a} | {len(sel)} | " + " | ".join(cells) + " |")
    out.append("")
    out.append("Patched minus base, paired by job and round: median (min-max), n.\n")
    out.append("| case | " + " | ".join(m[1] for m in METRICS) + " |")
    out.append("|---|" + "---|" * len(METRICS))
    for c in CASES:
        blocks = defaultdict(dict)
        for r in rows:
            if r["case"] == c:
                blocks[(r["shard"], r["round"])][r["arm"]] = r
        cells = []
        for k, _ in METRICS:
            ds = [
                float(b["patched"][k]) - float(b["base"][k])
                for b in blocks.values()
                if "patched" in b and "base" in b and b["patched"][k] and b["base"][k]
            ]
            cells.append(
                f"{statistics.median(ds):+.2f} ({min(ds):+.2f} to {max(ds):+.2f}), {len(ds)}"
                if ds
                else "-"
            )
        out.append(f"| {c} | " + " | ".join(cells) + " |")
    out.append("")
    if failed:
        out.append(
            "Failed builds (excluded): "
            + ", ".join(f"{r['shard']}/{r['round']}/{r['case']}/{r['arm']} rc={r['rc']}" for r in failed)
        )
    print("\n".join(out))


if __name__ == "__main__":
    main(sys.argv[1:])
