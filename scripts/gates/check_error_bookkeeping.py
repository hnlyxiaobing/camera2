#!/usr/bin/env python3
"""L5 错误簿记门禁：CameraError 变体集合冻结 + 测试显式触发双向核对。

设计依据：docs/2026-11-16-test-system-design.md §6.2 / §8.2。

- 从 pkg.generated.mbti 解析 CameraError 变体集合，必须恰为 13 个冻结变体；
  任何新增/删除/改名都视为破坏性变更（门禁红）。
- 每个变体必须在测试文件中以 `is ...CameraError::<Variant>` 显式断言触发，
  缺一即红（防止“簿记写了但用例没抓”的假绿）。

退出码：0 通过；1 失败。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# 设计 §6.2 冻结的 13 个错误变体（顺序无关）。
EXPECTED = [
    "PermissionDenied",
    "CameraNotFound",
    "OpenFailed",
    "PreviewFailed",
    "UnsupportedSize",
    "UnsupportedFormat",
    "BufferAcquireFailed",
    "BufferPoolExhausted",
    "JniThreadNotAttached",
    "MarshalReentrant",
    "AlreadyOpen",
    "AlreadyClosed",
    "VendorQuirk",
]

TEST_FILES = ("camera2_wbtest.mbt", "camera2_test.mbt")


def parse_variants(mbti: Path) -> list[str]:
    text = mbti.read_text(encoding="utf-8")
    block = re.search(r"suberror\s+CameraError\s*\{(.*?)\}", text, re.S)
    if not block:
        return []
    names: list[str] = []
    for raw in block.group(1).splitlines():
        line = raw.strip()
        if not line or line.startswith("//"):
            continue
        m = re.match(r"([A-Za-z_][A-Za-z0-9_]*)", line)
        if m:
            names.append(m.group(1))
    return names


def main() -> int:
    mbti = ROOT / "pkg.generated.mbti"
    if not mbti.is_file():
        print(f"L5 错误簿记门禁 FAILED: 缺少 {mbti}")
        return 1

    variants = parse_variants(mbti)
    errors: list[str] = []
    if sorted(variants) != sorted(EXPECTED):
        errors.append(f"变体集合不符：实际 {variants}，期望 {EXPECTED}")

    tests = ""
    for name in TEST_FILES:
        p = ROOT / name
        if p.is_file():
            tests += p.read_text(encoding="utf-8")

    for v in EXPECTED:
        pat = re.compile(
            r"is\s+(?:@camera2\.)?CameraError::" + re.escape(v) + r"\b"
        )
        if not pat.search(tests):
            errors.append(f"变体 {v} 缺少测试显式触发断言（is ...CameraError::{v}）")

    if errors:
        print("L5 错误簿记门禁 FAILED:")
        for e in errors:
            print("  -", e)
        return 1

    print(
        f"L5 错误簿记门禁 OK: {len(EXPECTED)}/{len(EXPECTED)} "
        "变体冻结且均有显式触发断言"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
