# camera2 · Camera2 JNI 取帧

> 独立发布单元 ｜ L3 感知绑定 ｜ `preferred_target = native` ｜ Apache-2.0
> 状态：`moon test` **64/64** 通过（2026-11-27 本机复验，Windows/MSVC x86_64）；另有 L3 真机 oracle **1 条 `#skip`**，不计入通过；本文件是本仓库**唯一**说明文档。
> 公开 API 以 `pkg.generated.mbti` 为准（由 `moon info` 生成，禁手工编辑）；加法性变更须登记簿记 + 快照审阅 + 快照门禁。

## 1. 定位与边界

把 Android Camera2 的帧封装成可替换的 `YuvFrame`，并把回调安全送回 owner 线程。

**能力**

- `Camera::{open,start_preview,grab_yuv,on_frame,clear_on_frame,pump_marshal,marshal_stats,device_event,frame_orientation,close}`、`enumerate_cameras`、`enumerate_cameras_detailed`、`validate_camera_config`
- 18 个包私有 `mb_camera2_*` C shim（9 核心 + 2 marshal + 1 marshal stats + 4 internal + 1 detailed enumerate + 1 device event），桌面 native-stub 可全链路测试
- E1 回调 marshal 层：投递线程浅拷贝入有界队列（容量 8，keep-latest），owner 线程 `pump_marshal` 派发，重入抛 `MarshalReentrant`
- W4 公开记账：`marshal_stats` 暴露 pending/dropped/pushed，满足恒等式 I7
- W3 方向元数据：`frame_orientation` 返回 config 原值且 `applied` 恒 false（不做像素旋转）；`validate_camera_config` 值化预检
- W5 详细枚举：`enumerate_cameras_detailed` 增加 sensor 朝向与闪光灯
- W6 设备事件：`device_event` 轮询断连/错误（值类型 enum，消费式读取）
- `FrameSource` 契约冻结，`CameraState` 收紧为单分支 `Open`，`close` 幂等

**测试分层**：L0 单元/程序化 fixture、L1 截断扫描 + 固定种子变异（≥1000 变异体）+ 边界值矩阵、L2 check_frame 黄金差分、L4 冒烟 E2E、L5 快照/簿记门禁。**当前 `moon test` 64/64 全绿；L3 另有 1 条 `#skip`，不计入通过。**

**非目标**

- 不执行真实 JNI 调用（当前为桌面 stub）；不引入 `ajni@0.3.6` / `justjavac/camera`
- 不做 Camera1 / UVC 回退；不感知下游帧格式或姿态类型
- 不做相机参数控制（对焦/曝光/变焦/火炬）；不做拍照/录像——本库是帧源不是相机控制器

## 2. 关键设计决策（本仓库自足记录）

- 只缓存 `JavaVM*` 不缓存 `JNIEnv*`（线程局部）；`FuncRef` 只接受无捕获闭包，`#owned` 闭包在 detach/close 成对 decref。
- 被钩/投递线程**从不**执行 MoonBit 闭包，这是设计不变量而非待验证假设。
- `preferred_target = native`（`extern "C"` 在 wasm 后端不受支持）。
- 相机是可替换帧源，不是下游姿态估计的前置条件。

## 3. 公开 API 索引（自动抽取 `pkg.generated.mbti` 的 `pub` 声明行；完整字段见快照）

```text
pub fn enumerate_cameras(JavaVMPtr) -> Array[CameraInfo] raise CameraError
pub fn enumerate_cameras_detailed(JavaVMPtr) -> Array[CameraInfoDetailed] raise CameraError
pub fn validate_camera_config(CameraConfig) -> ConfigReport
pub(all) suberror CameraError {
pub(all) struct Camera {
pub fn Camera::clear_on_frame(Self) -> Unit raise CameraError
pub fn Camera::close(Self) -> Unit raise CameraError
pub fn Camera::device_event(Self) -> DeviceEvent raise CameraError
pub fn Camera::frame_orientation(Self) -> FrameOrientation raise CameraError
pub fn Camera::grab_yuv(Self, Int32) -> YuvFrame raise CameraError
pub fn Camera::marshal_stats(Self) -> MarshalStats raise CameraError
pub fn Camera::on_frame(Self, (YuvFrame) -> Unit) -> Unit raise CameraError
pub fn Camera::open(JavaVMPtr, CameraConfig) -> Self raise CameraError
pub fn Camera::pump_marshal(Self, Int32) -> Int32 raise CameraError
pub fn Camera::start_preview(Self) -> Unit raise CameraError
pub(all) struct CameraConfig {
pub(all) struct CameraInfo {
pub(all) struct CameraInfoDetailed {
pub(all) enum CameraState {
pub(all) struct ConfigReport {
pub(all) enum DeviceEvent {
pub(all) enum Facing {
pub(all) struct FrameOrientation {
pub(all) struct FrameSize {
pub(all) struct MarshalStats {
pub(all) struct YuvFrame {
pub(all) struct YuvPlane {
pub(open) trait FrameSource {
```

## 4. 依赖、平台与许可

零第三方依赖（仅 core + `native-stub: stub/camera2_stub.c`）；`preferred_target = native`；Apache-2.0；Android SDK License 3.4 不可再分发。

## 5. 命令行与验证

- 本库无独立 CLI；`cmd/main` 为冒烟全链路示例。
- 复验：`moon clean` → `moon check --deny-warn` → `moon build` → `moon test` → `moon fmt --check` → `moon info` 后检查 `pkg.generated.mbti` 无意外 diff。
- 本仓库为独立 Git 仓库，文档与 CI 均自包含，不依赖工作区其他目录。

## 6. 风险与未决

- **W8 Linux 平台实证：deferred**。当前实测环境为 Windows/MSVC x86_64；Linux（pthread 路径 + CI 云上实跑）需 Linux/WSL/容器执行五门禁 + threaded 子集，本机不可复验，**不得声称跨平台通过**。
- E1 原始 Linux pthread 直调实验在本机 Windows 未实测；本地已用并发/重入/关闭竞态白盒测试替代其设计目的。
- E4：真实对接尚未实证；已裁决（2026-11-16，见 `docs/2026-11-16-camera2-benchmark-dev-plan.md` W7）：首选纯 C camera2ndk 同符号替换（零新依赖），`ajni` 仅作条件备选。Q9 已裁决：无需 Camera1/UVC 回退——Camera1 永久非目标（API 21 起弃用，LEGACY 仍由 Camera2 服务）；UVC 在 Camera2 EXTERNAL 语义之内（AOSP External Camera Provider，API 28+），设备启用性是真实对接前置探测项。**W7 当前 deferred（E4 未解禁、无真机）**，真机 oracle 用例解禁前一律 SKIPPED。
- `YuvFrame` 无 `format` 字段；组合根须显式声明按 `Yuv420888` 消费，不能从帧值推断像素格式。
- 测试计数口径：`moon test` 64/64（L0+L1+L2 层）；L3 真机 oracle 另有 1 条 `#skip`，与 R runner / W7 / W8 的 deferred 项一并单列，不计入通过。

