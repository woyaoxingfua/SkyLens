"""Summarize ps samples captured by scene-sample.sh. CPU is per-process, not GPU time."""
from pathlib import Path
from statistics import median
import argparse
import csv
import sys


def read_samples(path, warmup):
    rows = []
    for line in path.read_text().splitlines():
        cpu, rss = line.split()
        rows.append((float(cpu), int(rss) / 1024))
    measured = rows[warmup:]
    if not measured:
        raise ValueError(f"No steady-state readings in {path}")
    cpu, mem = zip(*measured)
    return (len(rows), round(median(cpu), 2), round(median(mem), 2),
            round(max(mem), 2), round(median(mem[-3:]) - median(mem[:3]), 2))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("dirs", nargs="+", type=Path)
    parser.add_argument("--warmup", type=int, default=5)
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, lineterminator=chr(10))
    writer.writerow(["run", "scene", "samples", "median_cpu_pct", "median_rss_mib",
                     "peak_rss_mib", "rss_change_mib"])
    for folder in args.dirs:
        for path in sorted(folder.glob("*.txt")):
            writer.writerow([folder.name, path.stem, *read_samples(path, args.warmup)])


if __name__ == "__main__":
    main()
