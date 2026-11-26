# camera2 API 变更登记簿（加法性 ledger）

> 建立：2026-11-16 ｜ 状态：生效 ｜ 本文件登记本仓库公开 API 面（`pkg.generated.mbti`）
> 的**纯加法**变更，与 CI Gate 5 快照门禁对齐。
> 规则：公开 API 冻结于 `pkg.generated.mbti`；只允许纯加法（新 pub fn / 新 struct / 新 enum）。
> 禁止给既有 `pub(all)` struct 加字段；禁止新增 `CameraError` 变体（13 变体冻结）。
> 破坏性需求须走四件例外流程（ADR + 用户裁决 + CHANGELOG + 主版本号）。
> 本文件初始条目 = 冻结基线；后续每包合入在此追加条目。

## 冻结基线（2026-11-16，W1 建立）

公开函数（9）：`enumerate_cameras`、`Camera::open`、`Camera::start_preview`、
`Camera::grab_yuv`、`Camera::on_frame`、`Camera::clear_on_frame`、
`Camera::pump_marshal`、`Camera::close`、`CameraError::to_repr`。

公开 struct（7）：`Camera`、`CameraConfig`、`CameraInfo`、`FrameSize`、
`YuvFrame`、`YuvPlane`、`CameraHandleRaw`/`ImageReaderRaw`/`JNIEnvPtr`/`JObjectRef`/`JavaVMPtr`
（5 `#external` 句柄类型）。

公开 enum（3）：`CameraState`（单分支 `Open`）、`Facing`（`Front/Back/External`）、
`CameraError`（**13 变体**，冻结）。

suberror `CameraError` 13 变体：
`PermissionDenied(String)`、`CameraNotFound(String)`、`OpenFailed(Int32,String)`、
`PreviewFailed(Int32,String)`、`UnsupportedSize(Int32,Int32)`、`UnsupportedFormat(String)`、
`BufferAcquireFailed(Int32)`、`BufferPoolExhausted(Int32)`、`JniThreadNotAttached(String)`、
`MarshalReentrant(String)`、`AlreadyOpen`、`AlreadyClosed`、`VendorQuirk(String)`。

别名（1）：`FrameCallback = (YuvFrame) -> Unit`。

open trait（1）：`pub(open) trait FrameSource`（`grab_yuv` / `close`）。

## 变更登记

> 每包合入在此追加。格式：日期 / 工作包 / 新增 pub 声明 / 快照 diff 结论 / 测试增量。

（暂无后续条目——W2–W6 落地后逐条登记。）
