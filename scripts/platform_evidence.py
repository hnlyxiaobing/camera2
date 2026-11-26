#!/usr/bin/env python3
"""A7 / W8 平台等价证据：记录 OS、工具链、测试计数与冒烟结果。

设计依据：docs/2026-11-16-test-system-design.md §8.6 / §10。

在 CI 的 ubuntu-latest 上运行即构成 Linux 实证（命令 + 日期 + 计数）；
本地运行则记录当前平台证据。`--github-summary` 会追加到
$GITHUB_STEP_SUMMARY，便于在 Actions 页面留痕。

退出码：0 证据显示全绿；1 有失败。
"""

from __future__ import annotations

import os
import platform
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def sh(args: list[str], timeout: int = 900) -> tuple[int, str]:
    try:
        p = subprocess.run(
            args,
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return 124, "timeout"
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main() -> int:
    os_name = f"{platform.system()} {platform.machine()}"
    code_v, out_v = sh(["moon", "version", "--all"], timeout=120)
    first = out_v.splitlines()[0] if out_v.splitlines() else "unknown"
    moon_ver = first.strip()

    code_t, out_t = sh(["moon", "test"])
    match = re.search(
        r"Total tests:\s*(\d+),\s*passed:\s*(\d+),\s*failed:\s*(\d+)", out_t
    )
    counts = (
        f"total={match.group(1)} passed={match.group(2)} failed={match.group(3)}"
        if match
        else "counts-unparsed"
    )

    code_s, out_s = sh(["moon", "run", "cmd/main"])
    smoke_ok = code_s == 0 and "camera2 smoke OK" in out_s
    ok = code_v == 0 and code_t == 0 and smoke_ok

    lines = [
        "# Platform evidence",
        f"- date: {datetime.now(timezone.utc).isoformat()}",
        f"- os: {os_name}",
        f"- moon: {moon_ver}",
        f"- moon test: exit {code_t} {counts}",
        f"- smoke: {'OK' if smoke_ok else 'FAILED'} (exit {code_s})",
        f"- result: {'PASS' if ok else 'FAIL'}",
    ]
    body = "\n".join(lines)
    print(body)

    if "--github-summary" in sys.argv:
        summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary:
            with open(summary, "a", encoding="utf-8") as f:
                f.write(body + "\n")

    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
