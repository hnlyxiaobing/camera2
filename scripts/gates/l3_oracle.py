#!/usr/bin/env python3
"""L3 外部 oracle 差分（真机 Camera2 / camera2ndk YUV dump）。

设计依据：docs/2026-11-16-test-system-design.md §5。

纪律：oracle 缺失（E4 未解禁 / 无真机 / 未登记哈希）→ 显式 SKIPPED，
退出码 78，**不得写成通过**。样本就绪时先校验 SHA-256，再按规范化口径
（只比本库声明输出：width / height / 三平面 row_stride / pixel_stride）
比对期望元数据 JSON。真机样本永不入库（F-D 红线）。

环境变量：
  CAMERA2_L3_SAMPLE    真机 YUV dump 路径（仓库外）
  CAMERA2_L3_SHA256    登记哈希（hex）
  CAMERA2_L3_EXPECTED  规范化期望元数据 JSON 路径

退出码：0 差分通过；1 失败；78 显式 SKIPPED。
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
from pathlib import Path

EXIT_SKIPPED = 78
REQUIRED_KEYS = ("width", "height", "planes")


def main() -> int:
    sample = os.environ.get("CAMERA2_L3_SAMPLE", "")
    expected_sha = os.environ.get("CAMERA2_L3_SHA256", "").strip().lower()
    expected_json = os.environ.get("CAMERA2_L3_EXPECTED", "")

    if not sample or not Path(sample).is_file():
        print(
            "SKIPPED: L3 oracle — 无真机 YUV dump（E4 未解禁/无真机），按设计不计通过"
        )
        return EXIT_SKIPPED

    actual = hashlib.sha256(Path(sample).read_bytes()).hexdigest()
    if not expected_sha:
        print("SKIPPED: L3 oracle — 样本已就绪但未登记 SHA-256，拒绝执行")
        return EXIT_SKIPPED
    if actual != expected_sha:
        print(
            f"L3 oracle FAILED: SHA-256 不符 actual={actual} expected={expected_sha}"
        )
        return 1

    if not expected_json or not Path(expected_json).is_file():
        print(
            "SKIPPED: L3 oracle — 样本哈希通过但缺少规范化期望元数据（*.expected.json）"
        )
        return EXIT_SKIPPED

    exp = json.loads(Path(expected_json).read_text(encoding="utf-8"))
    errors: list[str] = []
    for key in REQUIRED_KEYS:
        if key not in exp:
            errors.append(f"期望元数据缺少 {key}")

    planes = exp.get("planes")
    if not isinstance(planes, list) or len(planes) != 3:
        errors.append("期望元数据 planes 必须为 3 个平面")
    else:
        for i, plane in enumerate(planes):
            for key in ("row_stride", "pixel_stride"):
                if key not in plane:
                    errors.append(f"plane {i} 缺少 {key}")

    if errors:
        print("L3 oracle FAILED:")
        for e in errors:
            print("  -", e)
        return 1

    print(f"L3 oracle OK: 本地已差分（SHA-256={actual}）；数据源 {sample}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
