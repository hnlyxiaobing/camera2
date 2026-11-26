#!/usr/bin/env python3
"""L5 引用实存性门禁：代码 / CI / README 中引用的仓库内文件必须实存。

设计依据：docs/2026-11-16-test-system-design.md §8.3（防 B17/B18 类漂移复发）。

扫描范围刻意限定为“活引用”载体：.mbt / .h / .c / .yml / .yaml / .md，
并排除 docs/ 目录本身（设计/CHANGELOG 中含历史漂移叙事，不是活引用）
以及构建产物目录（_build / .mooncakes / target / node_modules / .git）。

退出码：0 通过；1 存在悬空引用。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCAN_SUFFIXES = {".mbt", ".h", ".c", ".yml", ".yaml", ".md"}
SKIP_DIRS = {".git", "_build", ".mooncakes", "node_modules", "target", "docs"}
SKIP_FILES = {"moon.mod", "moon.pkg"}

# docs/xxx.md 与（可带目录前缀的）pkg.generated.mbti[.suffix]。
PATTERNS = [
    re.compile(r"docs/[A-Za-z0-9_./\-]+\.(?:md|h|c|mbt|json|ya?ml)"),
    re.compile(r"(?:[A-Za-z0-9_./\-]+/)?pkg\.generated\.mbti(?:\.[A-Za-z0-9_]+)*"),
]

TRAILING = ".,;:)]}>\"'`"


def iter_files():
    for p in ROOT.rglob("*"):
        if not p.is_file():
            continue
        if p.name in SKIP_FILES:
            continue
        if any(part in SKIP_DIRS for part in p.parts):
            continue
        if p.suffix.lower() not in SCAN_SUFFIXES:
            continue
        yield p


def main() -> int:
    missing: dict[str, list[str]] = {}
    for f in iter_files():
        try:
            text = f.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for pat in PATTERNS:
            for m in pat.finditer(text):
                ref = m.group(0).rstrip(TRAILING)
                # 去掉行内可能黏连的标点后再判定。
                target = ROOT / ref
                if not target.exists():
                    missing.setdefault(ref, []).append(
                        str(f.relative_to(ROOT))
                    )

    if missing:
        print("L5 引用实存性门禁 FAILED: 以下引用指向不存在的文件")
        for ref, where in sorted(missing.items()):
            print(f"  - {ref}  （引用处: {', '.join(sorted(set(where)))}）")
        return 1

    print("L5 引用实存性门禁 OK: 代码/CI/README 引用全部实存")
    return 0


if __name__ == "__main__":
    sys.exit(main())
