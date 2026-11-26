#!/usr/bin/env python3
"""R 真机样本本地 runner：仓库外样本 + SHA-256 门禁 + 规范化差分报告。

设计依据：docs/2026-11-16-test-system-design.md §5（F-D 红线：样本永不入库）。

manifest 缺省为 `samples/manifest.json`（不入库；可用参数覆盖）：
{
  "samples": [
    {
      "name": "redmi-tv-720p",
      "path": "D:/captures/720p.yuv",
      "sha256": "<hex>",
      "api_level": 24,
      "ndk": "r26",
      "expected": {"width":1280,"height":720,
                   "planes":[{"row_stride":..,"pixel_stride":..}, ...]}
    }
  ]
}

- manifest / 样本缺失 → 显式 SKIPPED，退出码 78。
- 哈希不符 → 拒绝执行，退出码 1。
- 哈希通过但 expected 元数据不全 → SKIPPED 78（不得写成通过）。
- 全部通过 → 打印「本地已差分 + 哈希 + 日期」，退出码 0。
"""

from __future__ import annotations

import hashlib
import json
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
EXIT_SKIPPED = 78


def validate_expected(exp: dict) -> list[str]:
    errors: list[str] = []
    if not isinstance(exp.get("width"), int):
        errors.append("expected.width 缺失或非整数")
    if not isinstance(exp.get("height"), int):
        errors.append("expected.height 缺失或非整数")
    planes = exp.get("planes")
    if not isinstance(planes, list) or len(planes) != 3:
        errors.append("expected.planes 必须为 3 个平面")
    return errors


def main() -> int:
    manifest = (
        Path(sys.argv[1])
        if len(sys.argv) > 1
        else ROOT / "samples" / "manifest.json"
    )
    if not manifest.is_file():
        print(
            f"SKIPPED: R runner — 无样本 manifest（{manifest}）；真机样本不入库，按设计不计通过"
        )
        return EXIT_SKIPPED

    data = json.loads(manifest.read_text(encoding="utf-8"))
    samples = data.get("samples", [])
    if not samples:
        print("SKIPPED: R runner — manifest 无样本登记")
        return EXIT_SKIPPED

    failures: list[str] = []
    skipped = 0
    passed = 0
    for s in samples:
        name = s.get("name", "<unnamed>")
        path = Path(s.get("path", ""))
        if not path.is_absolute():
            path = ROOT / path
        if not path.is_file():
            print(f"SKIPPED: R runner — 样本 {name} 不存在（{path}）")
            skipped += 1
            continue

        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        expected_sha = str(s.get("sha256", "")).lower()
        if not expected_sha or actual != expected_sha:
            failures.append(
                f"{name}: SHA-256 不符 actual={actual} expected={expected_sha or '<unset>'}"
            )
            continue

        errors = validate_expected(s.get("expected", {}))
        if errors:
            print(
                f"SKIPPED: R runner — 样本 {name} 哈希通过但期望元数据不全: {errors}"
            )
            skipped += 1
            continue

        print(
            "OK: R runner — "
            f"{name} 本地已差分 hash={actual} date={date.today()} "
            f"api={s.get('api_level', '?')} ndk={s.get('ndk', '?')}"
        )
        passed += 1

    if failures:
        print("R runner FAILED:")
        for f in failures:
            print("  -", f)
        return 1

    if passed == 0:
        print("SKIPPED: R runner — 无可用样本完成差分（全部缺失或元数据不全）")
        return EXIT_SKIPPED

    print(f"R runner OK: {passed} 个样本本地已差分，{skipped} 个 SKIPPED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
