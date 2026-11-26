#!/usr/bin/env python3
"""L4 冒烟场景 E2E：正常路径退出码 0 + 三行输出契约；失败路径非 0 + FAILED 行。

设计依据：docs/2026-11-16-test-system-design.md §7。

失败路径通过环境变量 `CAMERA2_SMOKE_FORCE_FAIL=1` 注入（cmd/main 测试钩子
把 camera_id 改为不存在的 "9"），不修改仓库源码。

退出码：0 通过；1 失败。
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
EXPECTED_LINES = [
    "camera2 smoke: 4 cameras",
    "camera2 smoke: frame 640x480, 3 planes",
    "camera2 smoke OK",
]


def run_smoke(env_extra: dict[str, str] | None = None) -> tuple[int, str]:
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    p = subprocess.run(
        ["moon", "run", "cmd/main"],
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        env=env,
        timeout=600,
    )
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main() -> int:
    errors: list[str] = []

    code, out = run_smoke()
    if code != 0:
        errors.append(f"正常路径退出码 {code} != 0")
    for line in EXPECTED_LINES:
        if line not in out:
            errors.append(f"正常路径缺少输出行: {line!r}")

    code_f, out_f = run_smoke({"CAMERA2_SMOKE_FORCE_FAIL": "1"})
    if code_f == 0:
        errors.append("失败路径退出码为 0（fail-open 缺口）")
    if "camera2 smoke FAILED" not in out_f:
        errors.append("失败路径缺少 'camera2 smoke FAILED'")

    if errors:
        print("L4 冒烟 E2E FAILED:")
        for e in errors:
            print("  -", e)
        return 1

    print(
        "L4 冒烟 E2E OK: 正常退出 0 + 三行契约；失败退出非 0 + FAILED 行"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
