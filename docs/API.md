# camera2 API 变更登记簿（加法性 ledger）

> 建立：2026-11-16 ｜ 状态：生效 ｜ 本文件登记本仓库公开 API 面（`pkg.generated.mbti`）
> 的**纯加法**变更，与 CI Gate 5 快照门禁对齐。
> 规则：公开 API 冻结于 `pkg.generated.mbti`；只允许纯加法（新 pub fn / 新 struct / 新 enum）。
> 禁止给既有 `pub(all)` struct 加字段；禁止新增 `CameraError` 变体（13 变体冻结）。
> 破坏性需求须走四件例外流程（ADR + 用户裁决 + CHANGELOG + 主版本号）。
> 本文件初始条目 = 冻结基线；后续每包合入在此追加条目。

## 冻结基线（W1 历史，2026-11-16）

W1 建立登记簿时的公开面（历史记录，不代表当前汇总）：

公开函数（9）：`enumerate_cameras`、`Camera::open`、`Camera::start_preview`、
`Camera::grab_yuv`、`Camera::on_frame`、`Camera::clear_on_frame`、
`Camera::pump_marshal`、`Camera::close`、`CameraError::to_repr`。

公开 struct（6）：`Camera`、`CameraConfig`、`CameraInfo`、`FrameSize`、
`YuvFrame`、`YuvPlane`；另有 5 个 `#external` 句柄类型：
`CameraHandleRaw`、`ImageReaderRaw`、`JNIEnvPtr`、`JObjectRef`、`JavaVMPtr`。

公开 enum（2）：`CameraState`（单分支 `Open`）、`Facing`（`Front/Back/External`）。

suberror `CameraError` 13 变体：
`PermissionDenied(String)`、`CameraNotFound(String)`、`OpenFailed(Int32,String)`、
`PreviewFailed(Int32,String)`、`UnsupportedSize(Int32,Int32)`、`UnsupportedFormat(String)`、
`BufferAcquireFailed(Int32)`、`BufferPoolExhausted(Int32)`、`JniThreadNotAttached(String)`、
`MarshalReentrant(String)`、`AlreadyOpen`、`AlreadyClosed`、`VendorQuirk(String)`。

别名（1）：`FrameCallback = (YuvFrame) -> Unit`。

open trait（1）：`pub(open) trait FrameSource`（`grab_yuv` / `close`）。

## 变更登记

> 每包合入在此追加。格式：日期 / 工作包 / 新增 pub 声明 / 快照 diff 结论 / 测试增量。

### 2026-11-16 · W3 配置值化校验 + 帧方向元数据

- 新增 pub 声明（纯加法）：
  - `pub(all) struct ConfigReport { size_ok, pool_ok, rotation_ok, mirror_ok }`
  - `pub fn validate_camera_config(CameraConfig) -> ConfigReport`
  - `pub(all) struct FrameOrientation { rotation_degrees, mirror_x, applied }`
  - `pub fn Camera::frame_orientation(Self) -> FrameOrientation raise CameraError`
- 快照 diff：纯加法；测试增量 +8（31→39）。

### 2026-11-16 · W4 marshal 队列可观测性

- 新增 pub 声明（纯加法）：
  - `pub(all) struct MarshalStats { pending, dropped, pushed }`
  - `pub fn Camera::marshal_stats(Self) -> MarshalStats raise CameraError`
- 新私有 shim `mb_camera2_marshal_stats`（非公开 API 面）；快照 diff：纯加法；
  测试增量 +3（39→42）。

### 2026-11-16 · W5 详细枚举能力快照

- 新增 pub 声明（纯加法）：
  - `pub(all) struct CameraInfoDetailed { id, facing, supported_sizes,
    supports_yuv420888, sensor_orientation_degrees, supports_flash }`
  - `pub fn enumerate_cameras_detailed(JavaVMPtr) -> Array[CameraInfoDetailed] raise CameraError`
- 新私有 shim `mb_camera2_enumerate_detailed_raw`；快照 diff：纯加法；
  测试增量 +3（42→45）；`enumerate_cameras` 输出零变化。

### 2026-11-16 · W6 设备事件轮询通道

- 新增 pub 声明（纯加法）：
  - `pub(all) enum DeviceEvent { NoEvent, Disconnected(String), DeviceError(Int32, String) }`
  - `pub fn Camera::device_event(Self) -> DeviceEvent raise CameraError`
- 新私有 shim `mb_camera2_device_event`（非公开 API 面）；快照 diff：纯加法；
  测试增量 +4（45→49）；**13 错误变体集合不变**（DeviceEvent 为值类型 enum）。

### 当前 API 面汇总（W1–W6 后，按 `pkg.generated.mbti` 复核）

- 公开函数（14）：`enumerate_cameras`、`enumerate_cameras_detailed`、
  `validate_camera_config`、`Camera::{open,start_preview,grab_yuv,on_frame,
  clear_on_frame,pump_marshal,marshal_stats,device_event,frame_orientation,close}`、
  `CameraError::to_repr`。
- 公开 struct（10）：`Camera`、`CameraConfig`、`CameraInfo`、`CameraInfoDetailed`、
  `ConfigReport`、`FrameOrientation`、`FrameSize`、`MarshalStats`、`YuvFrame`、`YuvPlane`。
- 公开 enum（3）：`CameraState`、`Facing`、`DeviceEvent`。
- suberror（1）：`CameraError`，13 变体冻结。
- `#external` 类型（5）：`CameraHandleRaw`、`ImageReaderRaw`、`JNIEnvPtr`、
  `JObjectRef`、`JavaVMPtr`。
- 别名（1）：`FrameCallback`；open trait（1）：`FrameSource`。
- 私有 shim：18 个（9 核心 + 2 marshal + 1 marshal stats + 4 internal + 1 detailed
  enumerate + 1 device event）。
