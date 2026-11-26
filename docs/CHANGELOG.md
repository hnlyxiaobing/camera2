# camera2 变更日志（CHANGELOG）

> 建立：2026-11-16 ｜ 每工作包合入在此登记：日期 / 工作包 / 新增 pub 声明 /
> 快照 diff 结论 / 测试增量。

## 2026-11-16 · W1 漂移清理与决策文档自包含（P0/S）

- 新增 pub 声明：无（纯文档/注释清理，公开 API 零变化）。
- 快照 diff 结论：`pkg.generated.mbti` / `cmd/main/pkg.generated.mbti` 零 diff。
- 测试增量：无（31/31 保持，零 `#skip`）。
- 变更内容：
  - 新建 `docs/DECISIONS.md`：自包含记录五项关键设计决策（线程亲和性、marshal、
    可替换帧源、CameraState 收紧、borrow 约定）+ 真实对接路径裁决。
  - 新建 `docs/API.md`：加法性变更登记簿（初始条目 = 冻结基线）。
  - 新建 `docs/CHANGELOG.md`：本文件。
  - `stub/camera2_abi.h` L8：`docs/DESIGN.md §15` 引用改指 `docs/DECISIONS.md`。
  - `camera2.mbt` L159：注释「9 个 `mb_camera2_*`」→「15 个（9 核心 + 2 marshal + 4 internal）」。
  - `stub/camera2_stub.c` L11/L874/L989：incref owned 措辞 → borrow 约定。
  - `camera2_wbtest.mbt` L862：incref 措辞 → borrow 约定。
  - `.github/workflows/ci.yml` L16–17：删除对不存在的 `pkg.generated.mbti.r1` 的引用。
  - `README.md`：非目标节追加相机控制/拍照录像非目标声明。
