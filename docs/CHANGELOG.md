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

## 2026-11-16 · W3 配置值化校验 + 帧方向元数据（P1/M）

- 新增 pub 声明（纯加法）：`pub(all) struct ConfigReport`（4 Bool）、
  `pub fn validate_camera_config(CameraConfig) -> ConfigReport`、
  `pub(all) struct FrameOrientation`（rotation/mirror/applied）、
  `pub fn Camera::frame_orientation(Self) -> FrameOrientation raise CameraError`。
- 快照 diff 结论：纯加法（新增 2 struct + 2 fn，无 modify/delete）。
- 测试增量：+8（黑盒 5：合法/非法 rotation/零尺寸/零池/四向合法；白盒 3：
  方向原值 + applied==false、270° 用例、close 后 AlreadyClosed）。31→39。
- 恒等式 I6：`frame_orientation.applied == false` 恒成立（不做像素旋转）。
- 防火墙 I10：既有 31 条测试零修改全绿。

## 2026-11-16 · W4 marshal 队列可观测性（P1/M）

- 新增 pub 声明（纯加法）：`pub(all) struct MarshalStats`（pending/dropped/pushed）、
  `pub fn Camera::marshal_stats(Self) -> MarshalStats raise CameraError`。
- 新私有 shim：`mb_camera2_marshal_stats(reader, dst, capacity)`（锁内读
  `mq_len/staged_valid/mq_dropped/mq_seq`，定长 12 字节 3×i32 小端）；abi.h 登记。
- 快照 diff 结论：纯加法。
- 测试增量：+3（13 投递 → pending 8/dropped 5/pushed 13；I7 恒等式
  `pushed == dispatched + dropped + pending`；close 后 AlreadyClosed）。39→42。
- 恒等式 I7 公开复验；白盒观测符号（B24）不升格为公开 API。

## 2026-11-16 · W5 详细枚举能力快照（P2/M）

- 新增 pub 声明（纯加法）：`pub(all) struct CameraInfoDetailed`、
  `pub fn enumerate_cameras_detailed(JavaVMPtr) -> Array[CameraInfoDetailed] raise CameraError`。
- 新私有 shim：`mb_camera2_enumerate_detailed_raw`（现有枚举格式 + 每台 2×i32）；
  stub 假设备表追加 `sensor_orientation` / `supports_flash` 确定性常量。
- 解析 fail-closed：sensor ∈ {0,90,180,270}，与 `parse_camera_infos` 同构。
- 快照 diff 结论：纯加法。
- 测试增量：+3（4 台逐字段断言；旧 `enumerate_cameras` 零变化；5 类畸形拒绝）。42→45。
- 防火墙 I10：`enumerate_cameras` 输出零变化。

## 2026-11-16 · W6 设备事件轮询通道（P2/M）

- 新增 pub 声明（纯加法）：`pub(all) enum DeviceEvent`（NoEvent/Disconnected/
  DeviceError）、`pub fn Camera::device_event(Self) -> DeviceEvent raise CameraError`。
- 新私有 shim：`mb_camera2_device_event`（i32 kind + i32 code + i32 msg_len + msg，
  消费式读取）；stub reader 增加事件槽 + 测试注入符号
  `mb_camera2_stub_set_device_event`。
- `DeviceEvent` 为值类型 enum（非 suberror），不触碰 13 错误变体冻结。
- 快照 diff 结论：纯加法。
- 测试增量：+4（断连消费式 / 错误消费式 / 无事件恒 NoEvent / close 后 AlreadyClosed）。
  45→49。

## 2026-11-16 · L1 性质与变异测试层（测试系统设计 §4）

- 测试增量：+8（49→57），全部白盒。
- 全前缀截断扫描：`parse_yuv_frame` / `parse_camera_infos` /
  `parse_camera_infos_detailed` / `parse_device_event` 的 0..written 每个前缀
  逐一喂入，只允许 `UnsupportedFormat` 或合法解析，零 panic（W5/W6 新解析路径入集）。
- 固定种子变异：确定性 LCG，1000 个单 bit 翻转变异体 × 2 路径（packed frame +
  detailed enum），恢复原缓冲后复绿。
- 边界值矩阵：维度 {1,2,16384,16385}、written {63,64,65}、
  max_events {0,-3,1,8,16}、timeout {0,-1,20}。
- 五门禁全绿；mbti 零 diff。

## 2026-11-16 · W7 / W8 状态（deferred，非通过）

- **W7 真实对接（E4）**：**deferred**。前置条件为目标设备 camera2ndk / EXTERNAL
  可用性实证（M7-1 设备探测），当前无真机、E4 未解禁。已裁决首选纯 C camera2ndk
  同符号替换（零新依赖），`ajni` 仅条件备选。不得写成通过；真机 oracle 用例在
  解禁前一律 SKIPPED。
- **W8 Linux 平台实证**：**deferred**。当前环境为 Windows/MSVC x86_64；Linux
  （pthread 路径 + CI 云上实跑）需 Linux/WSL/容器执行五门禁 + threaded 子集。
  本机不可复验，不得声称跨平台通过。

