"""Prepare isolated QWeather fixtures or summarize 12 gestures per run.

Run prepare on a disposable copy only. Pass a destination that does not exist.
Run summary on folders containing scroll-1.json ... scroll-12.json.
Collect matching scroll-*.json.stats files from the same run if available.
The original over25/over50 columns use display timestamps. Blank callback
columns mean no paired measurements were collected.
For current builds, drag covers active pan states (began/changed), and
inertia covers the remaining active scroll callbacks after the pan.
"""
import argparse
import csv
import datetime as dt
import json
import math
from pathlib import Path
import re
import shutil
import statistics
import sys


def prepare(src, out):
    if out.exists():
        raise FileExistsError(out)
    targets = ("Assets.xcassets Config Core ZhishengWeather ZhishengWeatherTests "
               "ZhishengWeatherWidget SceneUITests project.yml scene-tests.yml").split()
    out.mkdir(parents=True)
    for name in targets:
        p = src / name
        if p.is_dir():
            shutil.copytree(p, out / name)
        else:
            shutil.copy2(p, out / name)
    scene = out / "SceneUITests/SceneChecks.swift"
    code = scene.read_text(encoding="utf8")
    flag = 'app.launchArguments.append("-scrollSample")'
    if code.count(flag) != 1:
        raise ValueError("Scroll test changed. Check the launch arguments.")
    scene.write_bytes(code.replace(flag, 'app.launchArguments += ["-scrollSample", "-referencePreview"]').encode())
    fixture = out / "ZhishengWeather/WeatherFixture.swift"
    code = fixture.read_text(encoding="utf8")
    for kind, n, field, step in [("daily", 10, "forecastStartTime", 24), ("hourly", 72, "forecastTime", 1)]:
        raw = re.search('let ' + kind + ' = #"(.*?)"#', code)[1]
        obj = json.loads(raw)
        items = next(iter(obj.values()))
        if len(items) != 1:
            raise ValueError("Expected a one-point sample")
        first = items[0]
        fmt = "%Y-%m-%dT%H:%MZ"
        start = dt.datetime.strptime(first[field], fmt)
        for i in range(1, n):
            items.append({**first, field: (start + dt.timedelta(hours=i*step)).strftime(fmt)})
        code = code.replace(raw, json.dumps(obj, ensure_ascii=False, separators=(",", ":")))
    fixture.write_bytes(code.encode())


def summary(folders):
    writer = csv.writer(sys.stdout, lineterminator="\n")
    fields = ["callback25", "callback50", "drag25", "inertia25", "updates"]
    phases = ["dragCount", "inertiaCount"]
    writer.writerow(["run", "mode", "gestures", "samples", "avg_ms", "p95_ms", "max_ms", "over25", "over50"] + fields + phases)
    for folder in folders:
        if len(list(folder.glob("scroll-*.json"))) != 12:
            raise ValueError(f"{folder}: expected exactly 12 gestures")
        paired = list(folder.glob("scroll-*.json.stats"))
        if paired and len(paired) != 12:
            raise ValueError(f"{folder}: incomplete callback data")
        has_phases = None
        for mode, start in [("overview", 1), ("multiSource", 7)]:
            times = []
            totals = dict.fromkeys(fields, 0)
            phase_totals = dict.fromkeys(phases, 0)
            for i in range(start, start + 6):
                chunk = json.loads((folder / f"scroll-{i}.json").read_text())
                if not chunk or not all(math.isfinite(t) and t > 0 for t in chunk):
                    raise ValueError(f"{folder}: invalid gesture {i}")
                times.extend(chunk)
                if paired:
                    stats = json.loads((folder / f"scroll-{i}.json.stats").read_text())
                    if (stats["count"] != len(chunk) or
                            any(type(stats[k]) is not int or stats[k] < 0 for k in fields) or
                            stats["drag25"] + stats["inertia25"] != stats["callback25"] or
                            not stats["callback50"] <= stats["callback25"] <= len(chunk)):
                        raise ValueError(f"{folder}: inconsistent callback data for gesture {i}")
                    for k in fields:
                        totals[k] += stats[k]
                    if has_phases is None:
                        has_phases = "dragCount" in stats
                    if any((k in stats) != has_phases for k in phases):
                        raise ValueError(f"{folder}: mixed phase formats")
                    if has_phases:
                        if (any(type(stats[k]) is not int for k in phases) or
                                stats["dragCount"] + stats["inertiaCount"] != len(chunk) or
                                stats["dragCount"] < stats["drag25"] or stats["inertiaCount"] < stats["inertia25"]):
                            raise ValueError(f"{folder}: inconsistent phases for gesture {i}")
                        for k in phases:
                            phase_totals[k] += stats[k]
            times.sort()
            writer.writerow([folder.name, mode, 6, len(times), round(statistics.mean(times), 2),
                             round(times[int(len(times)*.95)], 2), round(times[-1], 2),
                             sum(t > 25 for t in times), sum(t > 50 for t in times)] +
                            (list(totals.values()) if paired else [""] * len(fields)) +
                            (list(phase_totals.values()) if has_phases else [""] * len(phases)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    prep = commands.add_parser("prepare")
    prep.add_argument("source", type=Path)
    prep.add_argument("destination", type=Path)
    report = commands.add_parser("summary")
    report.add_argument("folders", nargs="+", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        prepare(args.source, args.destination)
    else:
        summary(args.folders)
