# camera2 关键设计决策（本仓库自足记录）

> 建立：2026-11-16 ｜ 状态：生效 ｜ 本文件是本仓库**唯一**的决策记录，不引用仓库外文件。
> 配套文档：[2026-11-16-camera2-benchmark-dev-plan.md](2026-11-16-camera2-benchmark-dev-plan.md)、
> [2026-11-16-test-system-design.md](2026-11-16-test-system-design.md)。
> 本文件由 W1（漂移清理）建立：消灭历史中注释/CI 引用的 `docs/DESIGN.md`、`docs/DECISIONS.md`、
> `docs/API.md` 三者实存性漂移（开发文档 B17），把决策记录落回本仓库并保持自包含。

以下五项决策为公开 API 面与线程/所有权语义的**冻结基线**。任何对既有语义的破坏性变更
须走四件例外流程（ADR + 用户裁决 + CHANGELOG + 主版本号），不得直接改动本文件口径。

## 决策一：JNI 线程亲和性与回调所有权

- 只缓存 `JavaVM*`（`g_vm`），**不缓存 `JNIEnv*`**；JNIEnv 为线程局部，避免跨线程误用。
- 状态码经 `mb_camera2_last_status`（线程局部）读取，不依赖全局状态。
- owner 线程 = 创建 JNI session 的线程（`Camera.owner_thread_id`）。所有 MoonBit 闭包
  **只在 owner 线程执行**；`ensure_owner` 比对线程 id，跨线程操作被拒绝。
- 被钩/投递线程**从不**执行 MoonBit 闭包，这是设计不变量而非待验证假设。

落地位置：`stub/camera2_stub.c`（`g_vm` 缓存 / `ensure_owner`）、`camera2.mbt` 与
`internal.mbt` 的守卫函数、`camera2_test.mbt` / `camera2_wbtest.mbt` 的线程断言测试。

## 决策二：回调投递线程 → owner 线程 marshal

- 相机 / ImageReader 回调线程（threaded 模式的独立线程）**只做浅拷贝入队**
  （`marshal_push`），把打包帧 malloc 副本 + 单调 seq 放入有界 FIFO（`MAX_MARSHAL = 8`）。
- 队列满则丢最旧（keep-latest）并计数 `mq_dropped`；出队顺序 = 线性化入队顺序。
- 闭包只由 owner 线程 `mb_camera2_marshal_pump` 同步派发，每事件恰好调用一次已注册二元组
  `(cb, closure)`；无注册回调时事件被丢弃（保证有界排水）。
- 派发期间释放全局锁，回调可安全重入 `acquire / set / clear / close`；派发期间再次 pump
  返回 -15 → `CameraError::MarshalReentrant`。
- 派发期间 close 延迟释放结构体（`close_pending`），pump 收尾统一 teardown，
  防止闭包返回后 UAF。

落地位置：`stub/camera2_stub.c` marshal 层（R4）、`camera2.mbt` `pump_marshal`、
`camera2_wbtest.mbt` marshal 9 例。

## 决策三：可替换帧源设计

- `FrameSource` 为冻结的 `pub(open)` trait，包外可实现；`grab_yuv` 无超时参数、
  `close` 不二次释放——帧源契约保持最小且稳定。
- 相机是可替换帧源，不是 `pose` 的前置条件；组合根把任一 `FrameSource` 实例接入
  消费者，不绑定到相机实现。
- 黑盒测试用 `FileSource` 替身覆盖包外实现路径。

落地位置：`camera2.mbt` `pub(open) trait FrameSource`、`camera2_test.mbt` 黑盒测试。

## 决策四：CameraState 收紧

- `CameraState` 收紧为**单分支 `Open`**（唯一写入点 `Camera::open`）。
- 存活裁决由 C 侧会话注册表完成（`mb_camera2_session_alive`），不依赖 state 字段分支。
- 该收紧避免了「枚举多状态推断」带来的契约膨胀，保持状态机判定单一来源。

落地位置：`camera2.mbt` L46–48/L104–110、`stub/camera2_stub.c` `mb_camera2_session_alive`。

## 决策五：borrow 调用约定（R5 修正）

- 回调二元组 `(cb, closure)` 的派发采用 **borrow 调用约定**：`cb(closure)` 调用
  **不消费引用**（callee 在作用域内使用，不负责 `moonbit_incref` / `decref`）。
- 全文件无任何 `moonbit_incref` 调用；闭包的生命周期由注册/替换/注销/关闭处的
  成对 `decref` 管理（`#owned` 闭包成对不泄漏）。
- R5 前代码与注释曾按「派发前 incref / 作用域末 decref」的 owned 约定描述，现统一为
  borrow 约定，避免所有权协议与实现不一致（开发文档 B19）。

落地位置：`stub/camera2_stub.c` 泵内派发（L1038–1044）、`camera2_wbtest.mbt` 回调替换用例。

## 决策六：真实对接路径（W7，2026-11-16 裁决）

- **首选 W7-A**：纯 C camera2ndk（API 24+）实现同批 `mb_camera2_*` 符号，零新依赖。
- **备选 W7-B**：ajni@0.3.6 + Java Camera2，仅当 W7-A 遇设备级障碍时启用，须五门槛
  审查 + 版本钉死 + 用户批准 + CHANGELOG。
- Q9 已裁决：不需要 Camera1/UVC 回退代码（Camera1 API 21 起弃用；UVC 在 Camera2
  EXTERNAL 语义之内）。
