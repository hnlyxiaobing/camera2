#!/usr/bin/env python3
"""L5 变异自检：注入 3 类缺陷，套件必须变红；还原后必须复绿。

设计依据：docs/2026-11-16-test-system-design.md §8.4。

注入清单：
  1. 跳过 parse_yuv_frame 的 stride 覆盖校验；
  2. 放行 off+len 越界；
  3. 移除 stub marshal 的 dispatch_depth 重入守卫。

每类缺陷注入后运行 `moon test`，非 0（变红）即视为被套件捕获；
全部结束后还原源文件并再次运行 `moon test`，必须为 0（复绿）。

退出码：0 自检通过；1 任一环节异常。
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

MUTATIONS = [
    (
        "internal.mbt",
        "if rs < row_span || len < need {",
        "if false && (rs < row_span || len < need) {",
        "跳过 parse_yuv_frame stride 覆盖校验",
    ),
    (
        "internal.mbt",
        "if off < 64 || len <= 0 || len > written || off > written - len {",
        "if false && (off < 64 || len <= 0 || len > written || off > written - len) {",
        "放行 off+len 越界",
    ),
    (
        "stub/camera2_stub.c",
        "  if (r->dispatch_depth > 0) {\n"
        "    set_status(ST_REENTRANT);\n"
        "    unlock();\n"
        "    return ST_REENTRANT;\n"
        "  }",
        "  if (0 && r->dispatch_depth > 0) {\n"
        "    set_status(ST_REENTRANT);\n"
        "    unlock();\n"
        "    return ST_REENTRANT;\n"
        "  }",
        "移除 dispatch_depth 重入守卫",
    ),
]


def run_tests() -> tuple[int, str]:
    try:
        p = subprocess.run(
            ["moon", "test"],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            timeout=900,
        )
    except subprocess.TimeoutExpired:
        return 124, "moon test timed out"
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def main() -> int:
    failures: list[str] = []
    print("== L5 变异自检 ==")

    for rel, old, new, desc in MUTATIONS:
        path = ROOT / rel
        if not path.is_file():
            failures.append(f"{desc}: 源文件不存在 {rel}")
            continue
        original = path.read_text(encoding="utf-8")
        count = original.count(old)
        if count != 1:
            failures.append(f"{desc}: 注入锚点不唯一或缺失（count={count}）")
            print(f"  [FAIL] {desc}: 锚点 count={count}")
            continue
        try:
            path.write_text(original.replace(old, new, 1), encoding="utf-8")
            code, _ = run_tests()
            if code == 0:
                failures.append(f"{desc}: 注入后 moon test 仍通过（缺陷未被捕获）")
                print(f"  [FAIL] {desc}: 套件未变红")
            else:
                print(f"  [OK] {desc}: 套件变红（exit {code}）")
        finally:
            path.write_text(original, encoding="utf-8")

    code, out = run_tests()
    if code != 0:
        failures.append("还原后 moon test 未复绿")
        print(f"  [FAIL] 还原后复绿: exit {code}")
        print(out[-2000:])
    else:
        print("  [OK] 还原后套件复绿")

    if failures:
        print("L5 变异自检 FAILED:")
        for f in failures:
            print("  -", f)
        return 1

    print("L5 变异自检 OK: 3/3 缺陷均被套件捕获且还原复绿")
    return 0


if __name__ == "__main__":
    sys.exit(main())
