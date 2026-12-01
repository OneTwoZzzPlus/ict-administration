#!/usr/bin/env python3
"""Собирает отчёт сравнения static и dynamic из сохранённых ответов API GitLab.

Использование: bench_report.py <каталог с run*.json, peak*, label*> <файл отчёта .md>
"""
import glob
import json
import os
import re
import sys
from collections import Counter
from datetime import datetime, timedelta

tmp, out = sys.argv[1], sys.argv[2]
STAGES = ["lint", "test", "audit", "build"]
VARIANTS = ["static", "dynamic"]


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")) if s else None


def avg(xs):
    return sum(xs) / len(xs) if xs else 0.0


def read(path, default=""):
    return open(path).read().strip() if os.path.exists(path) else default


lines = ["# Сравнение static и dynamic", ""]
runs = sorted(glob.glob(os.path.join(tmp, "run*.json")), key=lambda p: int(re.findall(r"\d+", os.path.basename(p))[0]))

for path in runs:
    n = int(re.findall(r"\d+", os.path.basename(path))[0])
    jobs = json.load(open(path))
    peaks = [int(x) for x in read(os.path.join(tmp, f"peak{n}")).split()]
    peak = max(peaks) if peaks else 0
    label = read(os.path.join(tmp, f"label{n}"), "")

    lines += [
        f"## Запуск {n} ({label}); пик одновременных подов k3s: {peak}",
        "",
        "| Этап | Раннер | Задач | Статусы | Ожидание, с (ср.) | Выполнение, с (ср.) | Этап целиком, с |",
        "|---|---|---|---|---|---|---|",
    ]
    for stage in STAGES:
        for variant in VARIANTS:
            js = [j for j in jobs if j["stage"] == stage and re.match(rf"^{stage}:{variant}\b", j["name"])]
            if not js:
                lines.append(f"| {stage} | {variant} | 0 | нет задач | | | |")
                continue
            statuses = ", ".join(f"{k} x{v}" for k, v in sorted(Counter(j["status"] for j in js).items()))
            queued = [j.get("queued_duration") or 0 for j in js]
            durations = [j.get("duration") or 0 for j in js]
            started = [ts(j.get("started_at")) for j in js]
            finished = [ts(j.get("finished_at")) for j in js]
            if all(started) and all(finished):
                begins = [s - timedelta(seconds=q) for s, q in zip(started, queued)]
                wall = f"{(max(finished) - min(begins)).total_seconds():.1f}"
            else:
                wall = "?"
            lines.append(
                f"| {stage} | {variant} | {len(js)} | {statuses} | {avg(queued):.1f} | {avg(durations):.1f} | {wall} |"
            )
    lines.append("")

report = "\n".join(lines)
open(out, "w").write(report + "\n")
print(report)