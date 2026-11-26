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

## 2026-11-16 · W2 冒烟退出码 fail-closed + 发布元数据（P0/S）

- 新增 pub 声明：无（`cmd/main` 为示例包，非冻结公开面）。
- 快照 diff 结论：`pkg.generated.mbti` / `cmd/main/pkg.generated.mbti` 零 diff。
- 测试增量：无单元测试（`@env.exit` 终止进程，无法在 `moon test` 内测退出码）；退出码
  行为经 L4 E2E 手工验证（详见下）。
- 变更内容：
  - `cmd/main/main.mbt`：失败路径 `catch` 分支打印 `camera2 smoke FAILED` 后
    `@env.exit(1)` 非零退出（修复 B22 fail-open）；输出行契约不变。
  - `cmd/main/moon.pkg`：追加 `moonbitlang/core/env` 依赖（core 一等包，非第三方，
    保持 B23 零第三方依赖）。
  - `moon.mod`：填 `description`（一句话定位）与 `keywords`
    （camera2/android/jni/yuv/frame-source），修复 B27 发布元数据缺口。
- 验收验证（命令 + 退出码）：
  - T-W2-1 正常路径：`moon build` 后运行 `main.exe` → 退出码 0，三行输出契约不变
    （`camera2 smoke: 4 cameras` / `camera2 smoke: frame 640x480, 3 planes` /
    `camera2 smoke OK`）。
  - T-W2-2 失败路径：临时注入 open 失败（`camera_id: "9"` → `CameraNotFound`）→
    退出码 1，输出 `camera2 smoke FAILED`；验证后已还原 `camera_id: "0"`。
  - T-W2-3 五门禁：`moon check --deny-warn` / `moon build` / `moon test 31/31` /
    `moon fmt --check` / `moon info` + 快照 diff 全绿。
