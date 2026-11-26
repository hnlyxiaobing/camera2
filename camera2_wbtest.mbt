// Whitebox tests run within the package scope.
// Use them to validate internal helpers or invariants.
// Keep them focused; public behavior belongs to `_test.mbt`.
//
// 本文件覆盖：全链路、状态机（未 open 拒绝 / 重复 close）、缓冲池耗尽与
// acquire→release 归还、可配置帧序列、三平面 stride 描述与非紧凑 padding、
// 回调注册/派发/注销后不再触发、#owned 闭包 set/clear 成对、错误映射、
// 解析校验，以及 **R4 marshal 层**并发/竞态/错误路径（多线程投递、
// 重入调用、乱序/满队列、关闭竞态、投递后释放）。
// 回调线程契约（本仓库线程与回调所有权决策，见 docs/DECISIONS.md「回调投递线程 → owner 线程 marshal」）：
// 投递线程（threaded 模式独立线程）只做浅拷贝入队、绝不执行 MoonBit 闭包；
// 闭包只由 owner 线程 `Camera::pump_marshal` 派发（断言回调线程 == owner 线程）。

///|
/// ---- 桌面 stub 测试替身控制（非 pub extern，仅测试期使用）----

///|
extern "C" fn stub_reset() -> Unit = "mb_camera2_stub_reset"

///|
extern "C" fn stub_fake_vm() -> JavaVMPtr = "mb_camera2_stub_fake_vm"

///|
extern "C" fn stub_set_open_status(st : Int32) -> Unit = "mb_camera2_stub_set_open_status"

///|
extern "C" fn stub_set_reader_status(st : Int32) -> Unit = "mb_camera2_stub_set_reader_status"

///|
extern "C" fn stub_set_preview_status(st : Int32) -> Unit = "mb_camera2_stub_set_preview_status"

///|
extern "C" fn stub_set_acquire_status(st : Int32) -> Unit = "mb_camera2_stub_set_acquire_status"

///|
extern "C" fn stub_set_unattached(flag : Int32) -> Unit = "mb_camera2_stub_set_unattached"

///|
extern "C" fn stub_set_threaded(flag : Int32) -> Unit = "mb_camera2_stub_set_threaded"

///|
extern "C" fn stub_set_frame_count(n : Int32) -> Unit = "mb_camera2_stub_set_frame_count"

///|
extern "C" fn stub_set_frame_interval_ms(ms : Int32) -> Unit = "mb_camera2_stub_set_frame_interval_ms"

///|
extern "C" fn stub_produce(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_produce"

///|
extern "C" fn stub_callback_calls(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_callback_calls"

///|
extern "C" fn stub_live_closures() -> Int32 = "mb_camera2_stub_live_closures"

///|
extern "C" fn stub_live_cameras() -> Int32 = "mb_camera2_stub_live_cameras"

///|
extern "C" fn stub_live_readers() -> Int32 = "mb_camera2_stub_live_readers"

///|
extern "C" fn stub_inflight(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_inflight"

///|
extern "C" fn stub_pending(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_pending"

///|
extern "C" fn stub_sleep(ms : Int32) -> Unit = "mb_camera2_stub_sleep"

///|
extern "C" fn stub_quiesce() -> Unit = "mb_camera2_stub_quiesce"

///|
extern "C" fn stub_marshal_pending(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_marshal_pending"

///|
extern "C" fn stub_marshal_dropped(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_marshal_dropped"

///|
extern "C" fn stub_marshal_pushed(reader : ImageReaderRaw) -> Int32 = "mb_camera2_stub_marshal_pushed"

///|
extern "C" fn stub_marshal_live_events() -> Int32 = "mb_camera2_stub_marshal_live_events"

///|
extern "C" fn stub_set_device_event(
  reader : ImageReaderRaw,
  kind : Int32,
  code : Int32,
) -> Unit = "mb_camera2_stub_set_device_event"

///|
/// ---- 测试辅助 ----

///|
fn expect_camera_error(
  f : () -> Unit raise CameraError,
  what : String,
) -> CameraError raise Failure {
  try f() catch {
    err => err
  } noraise {
    _ => fail("\{what}: expected CameraError")
  }
}

///|
fn test_config(id : String, w : Int32, h : Int32, pool : Int32) -> CameraConfig {
  CameraConfig::{
    camera_id: id,
    size: FrameSize::{ width: w, height: h, },
    max_inflight_buffers: pool,
    rotation_degrees: 0,
    mirror_x: false,
  }
}

///|
/// stub 帧图案（与 stub/camera2_stub.c 的 sample_byte 一致）。
fn expected_sample(k : Int32, plane : Int32, x : Int32, y : Int32) -> Int32 {
  (k * 7 + x + y * 3 + plane * 64) & 255
}

///|
/// 按 stride 索引校验样本；行尾 padding 与 chroma 间隔字节必须为 0xEE。
fn check_samples(
  data : Bytes,
  k : Int32,
  plane : Int32,
  aw : Int32,
  ah : Int32,
  rs : Int32,
  px : Int32,
  what : String,
) -> Unit raise Failure {
  for row in 0..<ah {
    for x in 0..<aw {
      let got = data.at(row * rs + x * px).to_int()
      let want = expected_sample(k, plane, x, row)
      if got != want {
        fail("\{what}: sample(\{x},\{row}) = \{got}, want \{want}")
      }
    }
    // P2：整行所有非样本字节（行尾 padding + chroma 间隔）必须恒为 0xEE。
    for col in 0..<rs {
      let is_sample = col % px == 0 && col / px < aw
      if !is_sample && data.at(row * rs + col).to_int() != 0xEE {
        fail("\{what}: row \{row} non-sample col \{col} != 0xEE")
      }
    }
  }
}

///|
/// 校验一帧的维度、三平面 stride 描述、时间戳与像素图案。
fn check_frame(
  frame : YuvFrame,
  k : Int32,
  w : Int32,
  h : Int32,
  what : String,
) -> Unit raise Failure {
  if frame.width != w || frame.height != h {
    fail("\{what}: dims \{frame.width}x\{frame.height}, want \{w}x\{h}")
  }
  if frame.planes.length() != 3 {
    fail("\{what}: plane count \{frame.planes.length()}")
  }
  let y = frame.planes[0]
  let u = frame.planes[1]
  let v = frame.planes[2]
  let y_rs = w + 8
  let c_rs = w + 4
  if y.row_stride != y_rs || y.pixel_stride != 1 || y.data.length() != y_rs * h {
    fail("\{what}: Y descriptor")
  }
  if u.row_stride != c_rs ||
    u.pixel_stride != 2 ||
    u.data.length() != c_rs * (h / 2) {
    fail("\{what}: U descriptor")
  }
  if v.row_stride != c_rs ||
    v.pixel_stride != 2 ||
    v.data.length() != c_rs * (h / 2) {
    fail("\{what}: V descriptor")
  }
  let want_ts = (k + 1).to_uint64() * 33333333UL
  if frame.timestamp_ns != want_ts {
    fail("\{what}: timestamp \{frame.timestamp_ns}, want \{want_ts}")
  }
  check_samples(y.data, k, 0, w, h, y_rs, 1, what + " Y")
  check_samples(u.data, k, 1, w / 2, h / 2, c_rs, 2, what + " U")
  check_samples(v.data, k, 2, w / 2, h / 2, c_rs, 2, what + " V")
}

///|
/// 两段式裸 acquire（不 release），返回 (打包缓冲, 已写字节数)。
fn raw_acquire(
  reader : ImageReaderRaw,
) -> (FixedArray[Byte], Int32) raise Failure {
  let probe = FixedArray::make(64, b'\x00')
  let first = mb_camera2_acquire_frame(reader, probe, 64, 0)
  if first <= 0 {
    fail("raw_acquire: expected needed capacity, got \{first}")
  }
  let big = FixedArray::make(first, b'\x00')
  let second = mb_camera2_acquire_frame(reader, big, first, 0)
  if second != 0 {
    fail("raw_acquire: expected ok, got \{second}")
  }
  (big, first)
}

///|
fn write_i32_le(buf : FixedArray[Byte], off : Int32, v : Int32) -> Unit {
  let u = v.to_uint64()
  buf[off] = u.to_byte()
  buf[off + 1] = (u >> 8).to_byte()
  buf[off + 2] = (u >> 16).to_byte()
  buf[off + 3] = (u >> 24).to_byte()
}

///|
/// ---- 测试 ----

///|
test "enumerate_cameras returns fake device snapshot" {
  stub_reset()
  let vm = stub_fake_vm()
  let infos = enumerate_cameras(vm)
  assert_eq(infos.length(), 4)
  assert_eq(infos[0].id, "0")
  assert_true(infos[0].facing is Facing::Back)
  assert_true(infos[0].supports_yuv420888)
  assert_eq(infos[0].supported_sizes.length(), 3)
  assert_eq(infos[0].supported_sizes[0].width, 1280)
  assert_eq(infos[0].supported_sizes[0].height, 720)
  assert_eq(infos[1].id, "1")
  assert_true(infos[1].facing is Facing::Front)
  assert_eq(infos[2].id, "2")
  assert_true(infos[2].facing is Facing::External)
  assert_eq(infos[3].id, "3")
  assert_true(!infos[3].supports_yuv420888)
}

///|
test "full chain: enumerate -> open -> preview -> on_frame -> grab -> clear -> close" {
  stub_reset()
  let vm = stub_fake_vm()
  let infos = enumerate_cameras(vm)
  assert_eq(infos.length(), 4)
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  Camera::start_preview(cam) // 幂等：不重复建会话
  let hits : Array[Int32] = [0]
  let seen : Array[YuvFrame] = []
  Camera::on_frame(cam, fn(frame) {
    hits[0] = hits[0] + 1
    seen.push(frame)
  })
  assert_eq(stub_live_closures(), 1)
  assert_eq(stub_produce(cam.reader), 0) // 投递第 0 帧（浅拷贝入 marshal 队列）
  assert_eq(hits[0], 0) // 未 pump 前闭包不执行（投递线程不跑 MoonBit 闭包）
  assert_eq(Camera::pump_marshal(cam, 8), 1) // owner 线程 pump 派发
  assert_eq(hits[0], 1)
  assert_eq(seen.length(), 1)
  check_frame(seen[0], 0, 320, 240, "callback frame")
  assert_eq(stub_inflight(cam.reader), 0) // 回调路径不占缓冲池（投递侧浅拷贝）
  let frame = Camera::grab_yuv(cam, 100) // 同步路径自动产第 1 帧
  check_frame(frame, 1, 320, 240, "grabbed frame")
  assert_eq(stub_inflight(cam.reader), 0) // 每帧缓冲均归还
  Camera::clear_on_frame(cam)
  assert_eq(stub_live_closures(), 0)
  let before = hits[0]
  assert_eq(stub_produce(cam.reader), 0) // 注销后投递（无回调：入 pending）
  assert_eq(stub_callback_calls(cam.reader), 0) // C 侧不再派发（clear 已清零）
  assert_eq(Camera::pump_marshal(cam, 8), 0) // marshal 队列已空
  assert_eq(hits[0], before) // 注销后不再触发
  Camera::close(cam)
  assert_eq(stub_live_cameras(), 0)
  assert_eq(stub_live_readers(), 0)
  assert_eq(stub_live_closures(), 0)
}

///|
test "operations before open / after close are rejected; repeated close raises" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::close(cam)
  let e1 = expect_camera_error(
    () => Camera::start_preview(cam),
    "start after close",
  )
  assert_true(e1 is CameraError::AlreadyClosed)
  let e2 = expect_camera_error(
    () => Camera::grab_yuv(cam, 10) |> ignore,
    "grab after close",
  )
  assert_true(e2 is CameraError::AlreadyClosed)
  let e3 = expect_camera_error(
    () => Camera::on_frame(cam, fn(_) { () }),
    "on_frame after close",
  )
  assert_true(e3 is CameraError::AlreadyClosed)
  let e4 = expect_camera_error(
    () => Camera::clear_on_frame(cam),
    "clear after close",
  )
  assert_true(e4 is CameraError::AlreadyClosed)
  let e5 = expect_camera_error(() => Camera::close(cam), "repeated close")
  assert_true(e5 is CameraError::AlreadyClosed)
}

///|
test "grab_yuv without preview times out with BufferAcquireFailed" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  let e = expect_camera_error(
    () => Camera::grab_yuv(cam, 20) |> ignore,
    "grab before preview",
  )
  assert_true(e is CameraError::BufferAcquireFailed(20))
  Camera::close(cam)
}

///|
test "forced acquire failure maps to BufferAcquireFailed" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  stub_set_acquire_status(-6) // 注入瞬态取帧失败
  let e = expect_camera_error(
    () => Camera::grab_yuv(cam, 50) |> ignore,
    "forced acquire failure",
  )
  assert_true(e is CameraError::BufferAcquireFailed(-6))
  stub_set_acquire_status(0) // 恢复正常
  let frame = Camera::grab_yuv(cam, 50)
  check_frame(frame, 0, 320, 240, "recovered")
  Camera::close(cam)
}

///|
test "buffer pool exhaustion raises BufferPoolExhausted; release restores" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 1)) // 池上限 1
  Camera::start_preview(cam)
  // 显式投递一帧：pending 队列有 1 帧；裸 acquire 消费后归零（不 release）
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_pending(cam.reader), 1)
  ignore(raw_acquire(cam.reader))
  assert_eq(stub_pending(cam.reader), 0)
  assert_eq(stub_inflight(cam.reader), 1)
  let e = expect_camera_error(
    () => Camera::grab_yuv(cam, 50) |> ignore,
    "pool exhausted",
  )
  assert_true(e is CameraError::BufferPoolExhausted(1))
  // 归还后恢复
  mb_camera2_release_frame(cam.reader)
  assert_eq(stub_inflight(cam.reader), 0)
  let frame = Camera::grab_yuv(cam, 50)
  check_frame(frame, 1, 320, 240, "after release")
  assert_eq(stub_inflight(cam.reader), 0)
  Camera::close(cam)
}

///|
test "frame budget bounds the frame sequence" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  stub_set_frame_count(2) // 只产 2 帧
  let f0 = Camera::grab_yuv(cam, 50)
  let f1 = Camera::grab_yuv(cam, 50)
  check_frame(f0, 0, 320, 240, "budget frame 0")
  check_frame(f1, 1, 320, 240, "budget frame 1")
  let e = expect_camera_error(
    () => Camera::grab_yuv(cam, 30) |> ignore,
    "budget exhausted",
  )
  assert_true(e is CameraError::BufferAcquireFailed(30))
  Camera::close(cam)
}

///|
test "three-plane stride descriptors and non-compact padding are correct" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let frame = Camera::grab_yuv(cam, 100)
  check_frame(frame, 0, 320, 240, "strides")
  // 显式断言三平面 stride 描述
  assert_eq(frame.planes[0].row_stride, 328) // 320 + 8，非紧凑
  assert_eq(frame.planes[0].pixel_stride, 1)
  assert_eq(frame.planes[1].row_stride, 324) // 320 + 4，U/V 共享
  assert_eq(frame.planes[1].pixel_stride, 2)
  assert_eq(frame.planes[2].row_stride, 324)
  assert_eq(frame.planes[2].pixel_stride, 2)
  assert_eq(frame.planes[1].data.length(), 324 * 120)
  // U/V 描述共享但数据不同
  assert_true(frame.planes[1].data != frame.planes[2].data)
  // 非紧凑：行尾 padding 与 chroma 间隔字节均为 0xEE
  assert_eq(frame.planes[0].data.at(327).to_int(), 0xEE)
  assert_eq(frame.planes[1].data.at(1).to_int(), 0xEE)
  Camera::close(cam)
}

///|
test "callback is marshalled to the owner thread; delivery thread only enqueues" {
  stub_reset()
  stub_set_threaded(1) // 独立投递线程（模拟相机投递线程，只浅拷贝入队）
  stub_set_frame_interval_ms(5)
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  let calls : Array[Int32] = [0]
  let tids : Array[UInt64] = [0UL]
  Camera::on_frame(cam, fn(_f) {
    calls[0] = calls[0] + 1
    tids[0] = mb_camera2_current_thread_id()
  })
  Camera::start_preview(cam) // 投递线程开始入队
  for _ in 0..<30 {
    ignore(Camera::pump_marshal(cam, 8)) // owner 线程 pump 派发
    stub_sleep(10)
  }
  stub_quiesce()
  assert_true(calls[0] >= 1)
  // 闭包只在 owner（pump 调用线程）执行；投递线程绝不执行 MoonBit 闭包
  assert_eq(tids[0], mb_camera2_current_thread_id())
  Camera::clear_on_frame(cam)
  let before = calls[0]
  for _ in 0..<15 {
    ignore(Camera::pump_marshal(cam, 8)) // 注销后 pump 丢弃排水
    stub_sleep(10)
  }
  stub_quiesce()
  assert_eq(calls[0], before) // 注销后不再触发
  Camera::close(cam) // join 投递线程并释放
  assert_eq(stub_live_closures(), 0)
  assert_eq(stub_marshal_live_events(), 0) // 队列事件随 close 全部释放
}

///|
test "callback set/clear pairing owns and releases the closure" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let seen1 : Array[Int32] = [0]
  let seen2 : Array[Int32] = [0]
  Camera::on_frame(cam, fn(_) { seen1[0] = seen1[0] + 1 })
  assert_eq(stub_live_closures(), 1)
  Camera::on_frame(cam, fn(_) { seen2[0] = seen2[0] + 1 }) // 重复注册：替换并释放旧闭包
  assert_eq(stub_live_closures(), 1)
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(Camera::pump_marshal(cam, 4), 1) // owner 线程 pump 派发
  assert_eq(seen1[0], 0) // 旧回调不再触发
  assert_eq(seen2[0], 1)
  assert_eq(stub_inflight(cam.reader), 0) // 回调路径不占缓冲池（投递侧浅拷贝）
  Camera::clear_on_frame(cam)
  assert_eq(stub_live_closures(), 0)
  Camera::clear_on_frame(cam) // 幂等 no-op
  assert_eq(stub_live_closures(), 0)
  Camera::on_frame(cam, fn(_) { seen1[0] = seen1[0] + 1 })
  assert_eq(stub_live_closures(), 1)
  Camera::close(cam) // 未 clear 直接 close：close 内注销并释放
  assert_eq(stub_live_closures(), 0)
}

///|
test "open error mapping covers permission/not-found/size/format/quirk/attached" {
  let vm = stub_fake_vm()
  stub_reset()
  stub_set_open_status(-2)
  let e1 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 2)) |> ignore,
    "permission",
  )
  assert_true(e1 is CameraError::PermissionDenied(_))
  stub_reset()
  let e2 = expect_camera_error(
    () => Camera::open(vm, test_config("9", 64, 48, 2)) |> ignore,
    "not found",
  )
  assert_true(e2 is CameraError::CameraNotFound(_))
  stub_reset()
  let e3 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 1000, 1000, 2)) |> ignore,
    "unsupported size",
  )
  assert_true(e3 is CameraError::UnsupportedSize(1000, 1000))
  stub_reset()
  let e4 = expect_camera_error(
    () => Camera::open(vm, test_config("3", 1920, 1080, 2)) |> ignore,
    "unsupported format",
  )
  assert_true(e4 is CameraError::UnsupportedFormat(_))
  stub_reset()
  stub_set_open_status(-9)
  let e5 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 2)) |> ignore,
    "vendor quirk",
  )
  assert_true(e5 is CameraError::VendorQuirk(_))
  stub_reset()
  stub_set_unattached(1)
  let e6 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 2)) |> ignore,
    "not attached",
  )
  assert_true(e6 is CameraError::JniThreadNotAttached(_))
  stub_reset()
  stub_set_open_status(-1)
  let e7 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 2)) |> ignore,
    "open failed",
  )
  assert_true(e7 is CameraError::OpenFailed(-1, _))
  stub_reset()
  let e8 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 0, 0, 2)) |> ignore,
    "zero size",
  )
  assert_true(e8 is CameraError::UnsupportedSize(0, 0))
  stub_reset()
  let e9 = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 0)) |> ignore,
    "bad pool",
  )
  assert_true(e9 is CameraError::OpenFailed(-13, _))
  stub_reset()
}

///|
test "failed create_reader releases camera handle in reverse order" {
  stub_reset()
  let vm = stub_fake_vm()
  stub_set_reader_status(-1)
  let e = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 2)) |> ignore,
    "reader failure",
  )
  assert_true(e is CameraError::OpenFailed(-1, _))
  assert_eq(stub_live_cameras(), 0) // 逆序释放：camera 句柄已归还
  assert_eq(stub_live_readers(), 0)
}

///|
test "start_preview failure maps to PreviewFailed" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  stub_set_preview_status(-10)
  let e1 = expect_camera_error(() => Camera::start_preview(cam), "preview -10")
  assert_true(e1 is CameraError::PreviewFailed(-10, _))
  stub_set_preview_status(-1)
  let e2 = expect_camera_error(() => Camera::start_preview(cam), "preview -1")
  assert_true(e2 is CameraError::PreviewFailed(-1, _))
  Camera::close(cam)
}

///|
test "opening the same device twice raises AlreadyOpen" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  let e = expect_camera_error(
    () => Camera::open(vm, test_config("0", 320, 240, 2)) |> ignore,
    "double open",
  )
  assert_true(e is CameraError::AlreadyOpen)
  assert_eq(stub_live_cameras(), 1) // 第二次 open 未泄漏
  Camera::close(cam)
}

///|
test "owner thread mismatch raises JniThreadNotAttached" {
  stub_reset()
  // 线程归属守卫（grab_yuv/start_preview/on_frame 均经此校验）
  let e = expect_camera_error(
    () => ensure_owner(123456UL),
    "wrong owner thread",
  )
  assert_true(e is CameraError::JniThreadNotAttached(_))
  ensure_owner(mb_camera2_current_thread_id()) // 正确线程通过
}

///|
test "status mapper covers unambiguous codes and site fallbacks" {
  match map_unambiguous(-2, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::PermissionDenied("x"))
    None => fail("map -2")
  }
  match map_unambiguous(-3, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::CameraNotFound("x"))
    None => fail("map -3")
  }
  match map_unambiguous(-4, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::UnsupportedSize(4, 4))
    None => fail("map -4")
  }
  match map_unambiguous(-5, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::UnsupportedFormat("x"))
    None => fail("map -5")
  }
  match map_unambiguous(-8, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::JniThreadNotAttached("x"))
    None => fail("map -8")
  }
  match map_unambiguous(-9, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::VendorQuirk("x"))
    None => fail("map -9")
  }
  match map_unambiguous(-14, "x", 4, 4) {
    Some(e) => assert_true(e is CameraError::AlreadyOpen)
    None => fail("map -14")
  }
  match map_unambiguous(-1, "x", 4, 4) {
    None => ()
    Some(_) => fail("map -1 should fall through to site mapping")
  }
  assert_true(open_error(-1, "c", 1, 2) is CameraError::OpenFailed(-1, "c"))
  assert_true(
    preview_error(-1, "c", 1, 2) is CameraError::PreviewFailed(-1, "c"),
  )
  assert_true(
    acquire_error(-11, 20, 3, "c", 1, 2) is CameraError::BufferAcquireFailed(20),
  )
  assert_true(
    acquire_error(-7, 20, 3, "c", 1, 2) is CameraError::BufferPoolExhausted(3),
  )
  assert_true(
    acquire_error(-6, 20, 3, "c", 1, 2) is CameraError::BufferAcquireFailed(-6),
  )
  assert_true(
    acquire_error(-1, 20, 3, "c", 1, 2) is CameraError::BufferAcquireFailed(-1),
  )
}

///|
test "parse_yuv_frame rejects malformed frame headers" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let (buf, written) = raw_acquire(cam.reader)
  // 合法缓冲解析成功
  let frame = parse_yuv_frame(buf, written)
  check_frame(frame, 0, 320, 240, "valid parse")
  mb_camera2_release_frame(cam.reader)
  // 截断
  let e1 = expect_camera_error(
    () => parse_yuv_frame(buf, 10) |> ignore,
    "truncated",
  )
  assert_true(e1 is CameraError::UnsupportedFormat(_))
  // 非法维度
  write_i32_le(buf, 0, 0)
  let e2 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "zero width",
  )
  assert_true(e2 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 0, 320)
  // plane1 offset 越界
  write_i32_le(buf, 32, written + 100)
  let e3 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "offset out of bounds",
  )
  assert_true(e3 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 32, 64 + 328 * 240)
  // row_stride = 0
  write_i32_le(buf, 24, 0)
  let e4 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "zero row_stride",
  )
  assert_true(e4 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 24, 328)
  // row_stride 覆盖不了样本
  write_i32_le(buf, 28, 4) // Y pixel_stride = 4 → 行跨度 1277 > 328
  let e5 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "stride too small",
  )
  assert_true(e5 is CameraError::UnsupportedFormat(_))
  Camera::close(cam)
}

///|
test "parse_camera_infos rejects malformed enumeration buffers" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm)) // raw 调用前先建立 VM 会话
  let buf = FixedArray::make(8192, b'\x00')
  let written = mb_camera2_enumerate_raw(vm, buf, 8192)
  assert_true(written > 0)
  // 合法缓冲解析成功
  let infos = parse_camera_infos(buf, written)
  assert_eq(infos.length(), 4)
  // 截断
  let e1 = expect_camera_error(
    () => parse_camera_infos(buf, 6) |> ignore,
    "truncated enum",
  )
  assert_true(e1 is CameraError::UnsupportedFormat(_))
  // 非法 count
  write_i32_le(buf, 0, 999)
  let e2 = expect_camera_error(
    () => parse_camera_infos(buf, written) |> ignore,
    "bad count",
  )
  assert_true(e2 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 0, 4)
  // 非法 facing（第一台：count(4) + id_len(4) + id"0"(1) = 偏移 9）
  write_i32_le(buf, 9, 7)
  let e3 = expect_camera_error(
    () => parse_camera_infos(buf, written) |> ignore,
    "bad facing",
  )
  assert_true(e3 is CameraError::UnsupportedFormat(_))
}

///|
/// ---- W5 详细枚举能力快照 ----

///|
/// W5: enumerate_cameras_detailed 4 台设备逐字段断言（sensor 朝向 + 闪光灯）。
test "enumerate_cameras_detailed: 4 devices full field snapshot" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm))
  let infos = enumerate_cameras_detailed(vm)
  assert_eq(infos.length(), 4)
  // 设备 "0"：Back, YUV, 3 尺寸, sensor 90, flash
  assert_eq(infos[0].id, "0")
  assert_true(infos[0].facing is Facing::Back)
  assert_eq(infos[0].supported_sizes.length(), 3)
  assert_eq(infos[0].supports_yuv420888, true)
  assert_eq(infos[0].sensor_orientation_degrees, 90)
  assert_eq(infos[0].supports_flash, true)
  assert_eq(infos[0].supported_sizes[0].width, 1280)
  assert_eq(infos[0].supported_sizes[0].height, 720)
  // 设备 "1"：Front, YUV, 1 尺寸, sensor 270, 无 flash
  assert_eq(infos[1].id, "1")
  assert_true(infos[1].facing is Facing::Front)
  assert_eq(infos[1].supported_sizes.length(), 1)
  assert_eq(infos[1].supports_yuv420888, true)
  assert_eq(infos[1].sensor_orientation_degrees, 270)
  assert_eq(infos[1].supports_flash, false)
  // 设备 "2"：External, YUV, 2 尺寸, sensor 0, 无 flash
  assert_eq(infos[2].id, "2")
  assert_true(infos[2].facing is Facing::External)
  assert_eq(infos[2].supported_sizes.length(), 2)
  assert_eq(infos[2].supports_yuv420888, true)
  assert_eq(infos[2].sensor_orientation_degrees, 0)
  assert_eq(infos[2].supports_flash, false)
  // 设备 "3"：Back, 不支持 YUV, 1 尺寸, sensor 90, flash
  assert_eq(infos[3].id, "3")
  assert_true(infos[3].facing is Facing::Back)
  assert_eq(infos[3].supported_sizes.length(), 1)
  assert_eq(infos[3].supports_yuv420888, false)
  assert_eq(infos[3].sensor_orientation_degrees, 90)
  assert_eq(infos[3].supports_flash, true)
}

///|
/// W5: 旧 enumerate_cameras 输出零变化（防火墙 I10）：4 台设备字段不变。
test "enumerate_cameras unchanged by W5 (old semantics firewall)" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm))
  let infos = enumerate_cameras(vm)
  assert_eq(infos.length(), 4)
  assert_eq(infos[0].id, "0")
  assert_true(infos[0].facing is Facing::Back)
  assert_eq(infos[0].supported_sizes.length(), 3)
  assert_eq(infos[0].supports_yuv420888, true)
  assert_eq(infos[3].id, "3")
  assert_eq(infos[3].supports_yuv420888, false)
}

///|
/// W5: parse_camera_infos_detailed 拒绝 5 类畸形缓冲（截断/count/facing/
/// sensor 朝向/零维度），合法缓冲解析成功。
test "parse_camera_infos_detailed rejects 5 malformed classes" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm))
  let buf = FixedArray::make(8192, b'\x00')
  let written = mb_camera2_enumerate_detailed_raw(vm, buf, 8192)
  assert_true(written > 0)
  // 合法缓冲解析成功
  let infos = parse_camera_infos_detailed(buf, written)
  assert_eq(infos.length(), 4)
  // 1) 截断（written 过短）
  let e1 = expect_camera_error(
    () => parse_camera_infos_detailed(buf, 6) |> ignore,
    "truncated detailed enum",
  )
  assert_true(e1 is CameraError::UnsupportedFormat(_))
  // 2) 非法 count
  write_i32_le(buf, 0, 999)
  let e2 = expect_camera_error(
    () => parse_camera_infos_detailed(buf, written) |> ignore,
    "bad count",
  )
  assert_true(e2 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 0, 4)
  // 3) 非法 facing（第一台：count(4)+id_len(4)+id"0"(1)=偏移 9）
  write_i32_le(buf, 9, 7)
  let e3 = expect_camera_error(
    () => parse_camera_infos_detailed(buf, written) |> ignore,
    "bad facing",
  )
  assert_true(e3 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 9, 1)
  // 4) 非法 sensor_orientation（第一台 offset 45 = 4+4+1+12+24）
  write_i32_le(buf, 45, 45)
  let e4 = expect_camera_error(
    () => parse_camera_infos_detailed(buf, written) |> ignore,
    "bad sensor orientation",
  )
  assert_true(e4 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 45, 90)
  // 5) 零维度（第一台第一个 size 的 width 在 offset 21）
  write_i32_le(buf, 21, 0)
  let e5 = expect_camera_error(
    () => parse_camera_infos_detailed(buf, written) |> ignore,
    "zero dimension",
  )
  assert_true(e5 is CameraError::UnsupportedFormat(_))
}

///|
/// ---- R4 marshal 层：并发 / 竞态 / 错误路径 ----

///|
test "marshal: pump dispatches queued frames on the owner thread in FIFO order" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let tids : Array[UInt64] = []
  let seen : Array[YuvFrame] = []
  Camera::on_frame(cam, fn(f) {
    tids.push(mb_camera2_current_thread_id())
    seen.push(f)
  })
  assert_eq(stub_produce(cam.reader), 0) // 3 帧只入队
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_marshal_pending(cam.reader), 3)
  assert_eq(seen.length(), 0) // 未 pump 前闭包不执行
  assert_eq(Camera::pump_marshal(cam, 8), 3)
  assert_eq(seen.length(), 3)
  check_frame(seen[0], 0, 320, 240, "marshal frame 0")
  check_frame(seen[1], 1, 320, 240, "marshal frame 1")
  check_frame(seen[2], 2, 320, 240, "marshal frame 2")
  // FIFO = 线性化顺序：时间戳严格递增
  assert_true(seen[0].timestamp_ns < seen[1].timestamp_ns)
  assert_true(seen[1].timestamp_ns < seen[2].timestamp_ns)
  // 闭包全部在 owner（本测试线程）执行
  for t in tids {
    assert_eq(t, mb_camera2_current_thread_id())
  }
  assert_eq(Camera::pump_marshal(cam, 8), 0) // 队列已空
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
test "marshal: multi-thread delivery is fully accounted (dispatched + dropped + queued)" {
  stub_reset()
  stub_set_threaded(1) // 投递线程只入队
  stub_set_frame_interval_ms(5)
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  let calls : Array[Int32] = [0]
  Camera::on_frame(cam, fn(_f) { calls[0] = calls[0] + 1 })
  stub_set_frame_count(20) // 投递预算恰好 20 帧（先设预算再开投递）
  Camera::start_preview(cam)
  let mut rounds = 0
  for _ in 0..<100 {
    ignore(Camera::pump_marshal(cam, 16))
    stub_sleep(5)
    rounds = rounds + 1
    if stub_marshal_pushed(cam.reader) >= 20 {
      break
    }
  }
  assert_true(rounds < 100) // 未打满等待上限（防挂死）
  ignore(Camera::pump_marshal(cam, 16)) // 排空
  let pushed = stub_marshal_pushed(cam.reader)
  let dropped = stub_marshal_dropped(cam.reader)
  assert_eq(pushed, 20) // 预算恰好 20，无多投
  assert_eq(stub_marshal_pending(cam.reader), 0) // 已排空
  // 每个事件有归属：派发 / 满队列丢弃 / 在队（此处为 0）
  assert_eq(calls[0] + dropped, 20)
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
  assert_eq(stub_live_closures(), 0)
}

///|
test "marshal: full queue drops oldest (keep-latest) and reports drops" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let seen : Array[YuvFrame] = []
  Camera::on_frame(cam, fn(f) { seen.push(f) })
  for _ in 0..<13 { // 队列容量 8：13 = 8 在队 + 5 溢出
    assert_eq(stub_produce(cam.reader), 0)
  }
  assert_eq(stub_marshal_pending(cam.reader), 8) // 有界
  assert_eq(stub_marshal_dropped(cam.reader), 5) // 丢最旧 5 帧
  assert_eq(Camera::pump_marshal(cam, 16), 8)
  assert_eq(seen.length(), 8)
  // keep-latest：保留最新 8 帧（k=5..12），FIFO 派发
  check_frame(seen[0], 5, 320, 240, "drop-oldest first kept")
  check_frame(seen[7], 12, 320, 240, "drop-oldest last kept")
  for i in 1..<seen.length() {
    assert_true(seen[i].timestamp_ns > seen[i - 1].timestamp_ns)
  }
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
test "marshal: reentrant pump raises MarshalReentrant; outer pump completes" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let calls : Array[Int32] = [0]
  let reentrant : Array[CameraError] = []
  Camera::on_frame(cam, fn(_f) {
    calls[0] = calls[0] + 1
    if calls[0] == 1 {
      // 回调内重入 pump：必须以 CameraError 拒绝，且不 panic
      ignore(Camera::pump_marshal(cam, 8)) catch {
        e => reentrant.push(e)
      }
    }
  })
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(Camera::pump_marshal(cam, 8), 3) // 外层 pump 正常派发完
  assert_eq(calls[0], 3)
  assert_eq(reentrant.length(), 1) // 恰好拒绝一次，走 Error 枚举
  assert_true(reentrant[0] is CameraError::MarshalReentrant(_))
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
test "marshal: clear/replace/grab inside callback are safe (deferred release)" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let first : Array[Int32] = [0]
  let second : Array[Int32] = [0]
  Camera::on_frame(cam, fn(_f) {
    first[0] = first[0] + 1
    // 回调内重入同步取帧（递归锁）：不 panic 且缓冲归还
    ignore(Camera::grab_yuv(cam, 50)) catch {
      _ => ()
    }
    // 回调内替换注册：旧闭包正在执行，borrow 约定下 cb(closure) 不消费引用，
    // 替换由 set 的 decref 释放旧闭包、不造成双重释放
    Camera::on_frame(cam, fn(_g) { second[0] = second[0] + 1 }) catch {
      _ => ()
    }
    // 回调内注销（新回调被清）：释放成对、不泄漏
    Camera::clear_on_frame(cam) catch {
      _ => ()
    }
  })
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0)
  // 两事件均消费：第 1 个派发，第 2 个时注册已清 → 丢弃排水
  assert_eq(Camera::pump_marshal(cam, 8), 2)
  assert_eq(first[0], 1)
  assert_eq(second[0], 0)
  assert_eq(stub_live_closures(), 0) // 注销后无泄漏
  assert_eq(stub_inflight(cam.reader), 0) // 回调内 grab 的缓冲已归还
  Camera::close(cam)
  assert_eq(stub_live_closures(), 0)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
test "marshal: close inside callback defers teardown and rejects later ops" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let calls : Array[Int32] = [0]
  Camera::on_frame(cam, fn(_f) {
    calls[0] = calls[0] + 1
    Camera::close(cam) // 回调内 close：结构体释放延迟到 pump 收尾
     catch {
      _ => ()
    }
  })
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0) // 第 2 事件派发前会话已死，不再触发
  assert_eq(Camera::pump_marshal(cam, 8), 1) // 只消费 1 个（close 后停派发）
  assert_eq(calls[0], 1)
  // 延迟释放已在 pump 收尾完成：资源全部归零，无泄漏、无二次释放
  assert_eq(stub_live_cameras(), 0)
  assert_eq(stub_live_readers(), 0)
  assert_eq(stub_live_closures(), 0)
  assert_eq(stub_marshal_live_events(), 0)
  // 后续操作一律 AlreadyClosed（不 panic）
  let e1 = expect_camera_error(
    () => Camera::grab_yuv(cam, 10) |> ignore,
    "grab after in-callback close",
  )
  assert_true(e1 is CameraError::AlreadyClosed)
  let e2 = expect_camera_error(() => Camera::close(cam), "repeated close")
  assert_true(e2 is CameraError::AlreadyClosed)
  let e3 = expect_camera_error(
    () => Camera::pump_marshal(cam, 8) |> ignore,
    "pump after close",
  )
  assert_true(e3 is CameraError::AlreadyClosed)
}

///|
test "marshal: release after delivery frees queued events without dispatch" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let calls : Array[Int32] = [0]
  Camera::on_frame(cam, fn(_f) { calls[0] = calls[0] + 1 })
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_produce(cam.reader), 0)
  assert_eq(stub_marshal_pending(cam.reader), 3) // 已投递未派发
  Camera::close(cam) // 投递后直接释放：队列事件全部释放
  assert_eq(calls[0], 0) // 从未派发
  assert_eq(stub_marshal_live_events(), 0) // 无泄漏
  assert_eq(stub_live_closures(), 0)
  // 第二段：clear 后 pump 丢弃排水（不派发）
  stub_reset()
  let cam2 = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam2)
  Camera::on_frame(cam2, fn(_f) { calls[0] = calls[0] + 1 })
  assert_eq(stub_produce(cam2.reader), 0)
  assert_eq(stub_produce(cam2.reader), 0)
  Camera::clear_on_frame(cam2)
  assert_eq(Camera::pump_marshal(cam2, 8), 2) // 事件被消费但丢弃（无回调）
  assert_eq(calls[0], 0) // 注销后不触发
  assert_eq(stub_marshal_pending(cam2.reader), 0)
  Camera::close(cam2)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
test "marshal: pump error paths map to CameraError; marshal_next misuse is non-panicking" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  // max_events < 1：invalid arg 走 Error 枚举
  let e1 = expect_camera_error(
    () => Camera::pump_marshal(cam, 0) |> ignore,
    "pump with max_events=0",
  )
  assert_true(e1 is CameraError::OpenFailed(-13, _))
  let e2 = expect_camera_error(
    () => Camera::pump_marshal(cam, -3) |> ignore,
    "pump with negative max_events",
  )
  assert_true(e2 is CameraError::OpenFailed(-13, _))
  // marshal_next 非派发期间误用：负数返回，不 panic（白盒直调）
  let buf = FixedArray::make(64, b'\x00')
  assert_true(mb_camera2_marshal_next(cam.reader, buf, 64) < 0)
  // pump_error 映射覆盖
  assert_true(pump_error(-15, "c") is CameraError::MarshalReentrant("c"))
  assert_true(pump_error(-8, "c") is CameraError::JniThreadNotAttached("c"))
  assert_true(pump_error(-1, "c") is CameraError::OpenFailed(-1, "c"))
  // 空队列 pump：0 事件，不 panic
  assert_eq(Camera::pump_marshal(cam, 8), 0)
  Camera::close(cam)
}

///|
test "marshal: out-of-order concurrent pushes dispatch in linearized FIFO order" {
  stub_reset()
  stub_set_threaded(1) // 投递线程
  stub_set_frame_interval_ms(3)
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  let seen : Array[YuvFrame] = []
  Camera::on_frame(cam, fn(f) { seen.push(f) })
  Camera::start_preview(cam)
  // owner 线程也投递（与投递线程并发 push，乱序竞争入队）
  for _ in 0..<10 {
    assert_eq(stub_produce(cam.reader), 0)
    ignore(Camera::pump_marshal(cam, 4))
    stub_sleep(3)
  }
  stub_set_frame_count(0) // 停止一切再投递（确定性收尾）
  stub_quiesce()
  stub_sleep(10)
  ignore(Camera::pump_marshal(cam, 16)) // 排空
  assert_true(seen.length() >= 1)
  // 并发乱序投递被锁串行化：派发顺序 = 线性化入队顺序（时间戳严格递增）
  for i in 1..<seen.length() {
    assert_true(seen[i].timestamp_ns > seen[i - 1].timestamp_ns)
  }
  // 全部事件有归属：派发 + 丢弃 == 入队
  let pushed = stub_marshal_pushed(cam.reader)
  let dropped = stub_marshal_dropped(cam.reader)
  assert_true(pushed >= 10)
  assert_eq(stub_marshal_pending(cam.reader), 0)
  assert_eq(seen.length() + dropped, pushed)
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
/// set_frame_callback 失败路径不得泄漏 #owned 闭包（P1 回归）。
test "on_frame failure path releases owned closure" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  assert_eq(stub_live_closures(), 0)
  stub_set_unattached(1)
  let e = expect_camera_error(
    () => Camera::on_frame(cam, fn(_) { () }),
    "unattached on_frame",
  )
  assert_true(e is CameraError::JniThreadNotAttached(_))
  assert_eq(stub_live_closures(), 0) // 失败路径已 decref，无泄漏
  stub_set_unattached(0)
  Camera::close(cam)
  assert_eq(stub_live_closures(), 0)
}

///|
/// W3: frame_orientation 返回 config 原值 + applied==false（I6 恒等式）。
test "frame_orientation returns config values with applied=false" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, CameraConfig::{
    camera_id: "0",
    size: FrameSize::{ width: 320, height: 240, },
    max_inflight_buffers: 2,
    rotation_degrees: 90,
    mirror_x: true,
  })
  let o = Camera::frame_orientation(cam)
  assert_eq(o.rotation_degrees, 90)
  assert_eq(o.mirror_x, true)
  assert_eq(o.applied, false) // I6: 本库不做像素旋转
  Camera::close(cam)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// W3: frame_orientation 不同 rotation/mirror 均如实际。
test "frame_orientation: rotation 270 mirror false" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, CameraConfig::{
    camera_id: "0",
    size: FrameSize::{ width: 320, height: 240, },
    max_inflight_buffers: 2,
    rotation_degrees: 270,
    mirror_x: false,
  })
  let o = Camera::frame_orientation(cam)
  assert_eq(o.rotation_degrees, 270)
  assert_eq(o.mirror_x, false)
  assert_eq(o.applied, false)
  Camera::close(cam)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// W3: close 后 frame_orientation → AlreadyClosed（ensure_session 守卫）。
test "frame_orientation after close throws AlreadyClosed" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::close(cam)
  let e = expect_camera_error(
    () => Camera::frame_orientation(cam) |> ignore,
    "frame_orientation after close",
  )
  assert_true(e is CameraError::AlreadyClosed)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// W3: frame_orientation 的 ensure_owner 线程守卫与 Camera 其他方法同构
/// （同段代码路径），在 stub 不可调线程 ID 的无并发环境里由结构覆盖保证；
/// 并发路径覆盖见 marshal 层线程归属测试（I4 / tids 断言）。

///|
/// W4: marshal_stats — 13 投递（队列容量 8）→ pending 8/dropped 5/pushed 13。
test "marshal_stats: 13 deliveries reports pending 8 dropped 5 pushed 13" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  // 有回调注册时帧才走 marshal 队列（无回调则入 pending 供同步 acquire）
  Camera::on_frame(cam, fn(_f) { () })
  for _ in 0..<13 {
    assert_eq(stub_produce(cam.reader), 0)
  }
  let s = Camera::marshal_stats(cam)
  assert_eq(s.pending, 8)
  assert_eq(s.dropped, 5)
  assert_eq(s.pushed, 13)
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
/// W4: marshal_stats 恒等式 I7 — pushed == dispatched + dropped + pending。
test "marshal_stats: invariant I7 holds after pump" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  Camera::on_frame(cam, fn(_f) { () })
  // 投入 5 帧
  for _ in 0..<5 {
    assert_eq(stub_produce(cam.reader), 0)
  }
  let s0 = Camera::marshal_stats(cam)
  assert_eq(s0.pushed, 5)
  assert_eq(s0.pending, 5)
  assert_eq(s0.dropped, 0)
  // 派发 3 帧
  let dispatched = Camera::pump_marshal(cam, 3)
  assert_eq(dispatched, 3)
  let s1 = Camera::marshal_stats(cam)
  // I7: pushed == dispatched + dropped + pending
  assert_eq(s1.pushed, s1.dropped + dispatched + s1.pending)
  assert_eq(s1.pending, 2)
  assert_eq(s1.dropped, 0)
  Camera::close(cam)
  assert_eq(stub_marshal_live_events(), 0)
}

///|
/// W4: close 后 marshal_stats → AlreadyClosed。
test "marshal_stats after close throws AlreadyClosed" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::close(cam)
  let e = expect_camera_error(
    () => Camera::marshal_stats(cam) |> ignore,
    "marshal_stats after close",
  )
  assert_true(e is CameraError::AlreadyClosed)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// ---- W6 设备事件轮询通道 ----

///|
/// W6: 注入断连 → 轮询得 Disconnected，二次轮询 NoEvent（消费式）。
test "device_event: injected disconnect consumed then NoEvent" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  stub_set_device_event(cam.reader, 1, 0)
  let ev = Camera::device_event(cam)
  assert_true(ev is DeviceEvent::Disconnected("camera disconnected"))
  let ev2 = Camera::device_event(cam)
  assert_true(ev2 is DeviceEvent::NoEvent)
  Camera::close(cam)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// W6: 注入设备错误 → 轮询得 DeviceError(code, msg)，二次轮询 NoEvent。
test "device_event: injected error consumed then NoEvent" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  stub_set_device_event(cam.reader, 2, -7)
  let ev = Camera::device_event(cam)
  assert_true(ev is DeviceEvent::DeviceError(-7, "device error"))
  let ev2 = Camera::device_event(cam)
  assert_true(ev2 is DeviceEvent::NoEvent)
  Camera::close(cam)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// W6: 无事件恒 NoEvent（多次轮询均为 NoEvent）。
test "device_event: no event always NoEvent" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  for _ in 0..<3 {
    assert_true(Camera::device_event(cam) is DeviceEvent::NoEvent)
  }
  Camera::close(cam)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// W6: close 后 device_event → AlreadyClosed。
test "device_event after close throws AlreadyClosed" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::close(cam)
  let e = expect_camera_error(
    () => Camera::device_event(cam) |> ignore,
    "device_event after close",
  )
  assert_true(e is CameraError::AlreadyClosed)
  assert_eq(stub_live_cameras(), 0)
}

///|
/// ---- L1 性质与变异（截断扫描 / 边界矩阵 / 固定种子变异）----

///|
/// L1 截断扫描辅助：对 0..written 每个前缀喂 parser，只允许
/// `UnsupportedFormat` 或成功解析；任何其它结果（意外错误/panic）即失败。
fn assert_prefix_scan(
  written : Int32,
  parse : (Int32) -> Unit raise CameraError,
  what : String,
) -> Unit raise Failure {
  for prefix in 0..<(written + 1) {
    let ok = try {
      parse(prefix)
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    if !ok {
      fail("\{what}: prefix \{prefix}/\{written} raised unexpected error")
    }
  }
}

///|
/// L1 固定种子 LCG（确定性变异源，可复现）。
fn lcg_next(state : Array[UInt64]) -> UInt64 {
  state[0] = state[0] * 6364136223846793005UL + 1442695040888963407UL
  state[0]
}

///|
/// L1: parse_yuv_frame 全前缀截断扫描（0..written），不允许 panic。
test "L1 truncation scan: parse_yuv_frame all prefixes" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let (buf, written) = raw_acquire(cam.reader)
  assert_prefix_scan(
    written,
    prefix => ignore(parse_yuv_frame(buf, prefix)),
    "parse_yuv_frame",
  )
  mb_camera2_release_frame(cam.reader)
  Camera::close(cam)
}

///|
/// L1: parse_camera_infos 全前缀截断扫描。
test "L1 truncation scan: parse_camera_infos all prefixes" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm))
  let buf = FixedArray::make(8192, b'\x00')
  let written = mb_camera2_enumerate_raw(vm, buf, 8192)
  assert_true(written > 0)
  assert_prefix_scan(
    written,
    prefix => ignore(parse_camera_infos(buf, prefix)),
    "parse_camera_infos",
  )
}

///|
/// L1: parse_camera_infos_detailed 全前缀截断扫描（W5 新解析路径入集）。
test "L1 truncation scan: parse_camera_infos_detailed all prefixes" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm))
  let buf = FixedArray::make(8192, b'\x00')
  let written = mb_camera2_enumerate_detailed_raw(vm, buf, 8192)
  assert_true(written > 0)
  assert_prefix_scan(
    written,
    prefix => ignore(parse_camera_infos_detailed(buf, prefix)),
    "parse_camera_infos_detailed",
  )
}

///|
/// L1: parse_device_event 全前缀截断扫描（W6 新解析路径入集）。
test "L1 truncation scan: parse_device_event all prefixes" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  stub_set_device_event(cam.reader, 2, -7)
  let buf = FixedArray::make(128, b'\x00')
  let written = mb_camera2_device_event(cam.reader, buf, 128)
  assert_true(written > 0)
  assert_prefix_scan(
    written,
    prefix => ignore(parse_device_event(buf, prefix)),
    "parse_device_event",
  )
  Camera::close(cam)
}

///|
/// L1: 固定种子变异——1000 个单 bit 翻转变异体，parse_yuv_frame 不 panic。
test "L1 mutation: 1000 single-bit flips on packed frame never panic" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let (buf, written) = raw_acquire(cam.reader)
  let state : Array[UInt64] = [1311768467463790320UL] // 固定种子
  for _ in 0..<1000 {
    let r = lcg_next(state)
    let off = (r % written.to_uint64()).to_int()
    let bit = ((r >> 32) % 8UL).to_int()
    let orig = buf[off]
    buf[off] = (orig.to_int() ^ (1 << bit)).to_byte()
    let ok = try {
      ignore(parse_yuv_frame(buf, written))
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    buf[off] = orig
    if !ok {
      fail("mutation at offset \{off} bit \{bit} raised unexpected error")
    }
  }
  // 还原后仍能合法解析（变异自检：恢复原缓冲复绿）
  let frame = parse_yuv_frame(buf, written)
  check_frame(frame, 0, 320, 240, "post-mutation valid parse")
  mb_camera2_release_frame(cam.reader)
  Camera::close(cam)
}

///|
/// L1: 固定种子变异——1000 个单 bit 翻转变异体，parse_camera_infos_detailed
/// 不 panic。
test "L1 mutation: 1000 single-bit flips on detailed enum never panic" {
  stub_reset()
  let vm = stub_fake_vm()
  ignore(mb_camera2_init(vm))
  let buf = FixedArray::make(8192, b'\x00')
  let written = mb_camera2_enumerate_detailed_raw(vm, buf, 8192)
  assert_true(written > 0)
  let state : Array[UInt64] = [81985529216486895UL] // 固定种子
  for _ in 0..<1000 {
    let r = lcg_next(state)
    let off = (r % written.to_uint64()).to_int()
    let bit = ((r >> 32) % 8UL).to_int()
    let orig = buf[off]
    buf[off] = (orig.to_int() ^ (1 << bit)).to_byte()
    let ok = try {
      ignore(parse_camera_infos_detailed(buf, written))
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    buf[off] = orig
    if !ok {
      fail("mutation at offset \{off} bit \{bit} raised unexpected error")
    }
  }
  let infos = parse_camera_infos_detailed(buf, written)
  assert_eq(infos.length(), 4)
}

///|
/// L1: 边界值矩阵——packed frame 维度 {1,2,16384,16385} 与 written {63,64,65}。
test "L1 boundary matrix: frame dimensions and written boundaries" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let (buf, written) = raw_acquire(cam.reader)
  // written 边界：63 必拒（<64），64/65 视字段而定但不得 panic
  for w in [63, 64, 65] {
    let ok = try {
      ignore(parse_yuv_frame(buf, w))
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    assert_true(ok)
  }
  // 维度边界：1/2 合法但 stride/长度按原 320x240 打包 → 必拒（fail-closed）
  for dim in [1, 2] {
    write_i32_le(buf, 0, dim)
    write_i32_le(buf, 4, dim)
    let ok = try {
      ignore(parse_yuv_frame(buf, written))
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    assert_true(ok)
  }
  write_i32_le(buf, 0, 16384)
  write_i32_le(buf, 4, 16384)
  let e = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "dimension 16384 with small buffer",
  )
  assert_true(e is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 0, 16385)
  write_i32_le(buf, 4, 240)
  let e2 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "dimension 16385 exceeds max",
  )
  assert_true(e2 is CameraError::UnsupportedFormat(_))
  mb_camera2_release_frame(cam.reader)
  Camera::close(cam)
}

///|
/// L1: 边界值矩阵——pump_marshal max_events {0,-3,1,8,16} 与超时 {0,负数,20}。
test "L1 boundary matrix: max_events and timeout edges" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  // max_events < 1 → OpenFailed(-13)
  for v in [0, -3] {
    let e = expect_camera_error(
      () => Camera::pump_marshal(cam, v) |> ignore,
      "max_events < 1",
    )
    assert_true(e is CameraError::OpenFailed(-13, _))
  }
  // max_events 1/8/16 合法（空队列返回 0）
  for v in [1, 8, 16] {
    assert_eq(Camera::pump_marshal(cam, v), 0)
  }
  // 超时边界：0 / 负数 / 20 均不 panic
  for t in [0, -1, 20] {
    let ok = try {
      ignore(Camera::grab_yuv(cam, t))
      true
    } catch {
      _ => true
    }
    assert_true(ok)
  }
  Camera::close(cam)
}

///|
/// ---- 缺口 8–15 补全：边界矩阵 / 变异算子 / 多尺寸 / 跨通道 / 队列有界 / 错线程 ----

///|
/// 逐字节比较 Bytes（P4 跨通道差分用）。
fn assert_bytes_eq(a : Bytes, b : Bytes, what : String) -> Unit raise Failure {
  if a.length() != b.length() {
    fail("\{what}: length \{a.length()} != \{b.length()}")
  }
  for i in 0..<a.length() {
    if a.at(i) != b.at(i) {
      fail("\{what}: byte \{i} = \{a.at(i).to_int()}, want \{b.at(i).to_int()}")
    }
  }
}

///|
/// 构造最小打包帧（2x2）：header 64 + Y 20 + U 6 + V 6 = 96 字节。
fn build_small_frame() -> FixedArray[Byte] {
  let buf = FixedArray::make(96, b'\x00')
  write_i32_le(buf, 0, 2)
  write_i32_le(buf, 4, 2)
  write_i32_le(buf, 16, 64)
  write_i32_le(buf, 20, 20)
  write_i32_le(buf, 24, 10)
  write_i32_le(buf, 28, 1)
  write_i32_le(buf, 32, 84)
  write_i32_le(buf, 36, 6)
  write_i32_le(buf, 40, 6)
  write_i32_le(buf, 44, 2)
  write_i32_le(buf, 48, 90)
  write_i32_le(buf, 52, 6)
  write_i32_le(buf, 56, 6)
  write_i32_le(buf, 60, 2)
  buf
}

///|
/// 构造 N 台最小相机枚举缓冲（id_len=1、size_count=0）：4 + N*17 字节。
fn build_enum_buffer(n : Int32) -> (FixedArray[Byte], Int32) {
  let size = 4 + n * 17
  let buf = FixedArray::make(size, b'\x00')
  write_i32_le(buf, 0, n)
  let mut cur = 4
  for _ in 0..<n {
    write_i32_le(buf, cur, 1)
    buf[cur + 4] = b'\x30'
    write_i32_le(buf, cur + 5, 1)
    write_i32_le(buf, cur + 9, 1)
    write_i32_le(buf, cur + 13, 0)
    cur = cur + 17
  }
  (buf, size)
}

///|
/// 构造单台相机枚举缓冲，指定 id_len（用于 255±1 边界）。
fn build_enum_id_len(id_len : Int32) -> (FixedArray[Byte], Int32) {
  let size = 4 + 4 + id_len + 12
  let buf = FixedArray::make(size, b'\x00')
  write_i32_le(buf, 0, 1)
  write_i32_le(buf, 4, id_len)
  for i in 0..<id_len {
    buf[8 + i] = b'\x30'
  }
  let base = 8 + id_len
  write_i32_le(buf, base, 1)
  write_i32_le(buf, base + 4, 1)
  write_i32_le(buf, base + 8, 0)
  (buf, size)
}

///|
/// 构造单台相机枚举缓冲，指定 size_count（用于 64±1 边界）。
fn build_enum_size_count(sc : Int32) -> (FixedArray[Byte], Int32) {
  let size = 4 + 4 + 1 + 12 + sc * 8
  let buf = FixedArray::make(size, b'\x00')
  write_i32_le(buf, 0, 1)
  write_i32_le(buf, 4, 1)
  buf[8] = b'\x30'
  write_i32_le(buf, 9, 1)
  write_i32_le(buf, 13, 1)
  write_i32_le(buf, 17, sc)
  let mut cur = 21
  for _ in 0..<sc {
    write_i32_le(buf, cur, 640)
    write_i32_le(buf, cur + 4, 480)
    cur = cur + 8
  }
  (buf, size)
}

///|
/// 构造最小详细枚举缓冲（1 台、id_len=1、size_count=0）：29 字节。
fn build_small_detailed_enum() -> FixedArray[Byte] {
  let buf = FixedArray::make(29, b'\x00')
  write_i32_le(buf, 0, 1)
  write_i32_le(buf, 4, 1)
  buf[8] = b'\x30'
  write_i32_le(buf, 9, 1)
  write_i32_le(buf, 13, 1)
  write_i32_le(buf, 17, 0)
  write_i32_le(buf, 21, 90)
  write_i32_le(buf, 25, 1)
  buf
}

///|
/// 缺口 8：packed frame 的 off / len / ps / 维度 16383 边界值矩阵。
test "L1 boundary matrix: packed frame offset/len/stride edges" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  let (buf, written) = raw_acquire(cam.reader)
  let y_len = 328 * 240
  let c_len = 324 * 120
  // 负 len
  write_i32_le(buf, 20, -1)
  let e1 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "negative len",
  )
  assert_true(e1 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 20, y_len)
  // 负 off
  write_i32_le(buf, 16, -1)
  let e2 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "negative off",
  )
  assert_true(e2 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 16, 64)
  // pixel_stride = 0
  write_i32_le(buf, 28, 0)
  let e3 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "ps zero",
  )
  assert_true(e3 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 28, 1)
  // off = 63（低于 header 64）必拒
  write_i32_le(buf, 16, 63)
  let e4 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "off 63",
  )
  assert_true(e4 is CameraError::UnsupportedFormat(_))
  // off = written - len 恰好合法
  write_i32_le(buf, 16, written - y_len)
  ignore(parse_yuv_frame(buf, written))
  // off = written - len + 1 必拒
  write_i32_le(buf, 16, written - y_len + 1)
  let e5 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "off written-len+1",
  )
  assert_true(e5 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 16, 64)
  // plane1：off = written - c_len 合法；+1 必拒
  write_i32_le(buf, 32, written - c_len)
  ignore(parse_yuv_frame(buf, written))
  write_i32_le(buf, 32, written - c_len + 1)
  let e6 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "plane1 off written-len+1",
  )
  assert_true(e6 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 32, 64 + y_len)
  // 维度 16383（<= 上限，但缓冲不足）必 fail-closed
  write_i32_le(buf, 0, 16383)
  let e7 = expect_camera_error(
    () => parse_yuv_frame(buf, written) |> ignore,
    "dim 16383 small buffer",
  )
  assert_true(e7 is CameraError::UnsupportedFormat(_))
  write_i32_le(buf, 0, 320)
  // 还原后仍合法
  ignore(parse_yuv_frame(buf, written))
  mb_camera2_release_frame(cam.reader)
  Camera::close(cam)
}

///|
/// 缺口 8+12：枚举 count / id_len / size_count 边界与 65536 上限。
test "L1 boundary matrix: enumeration field bounds" {
  let (b63, w63) = build_enum_buffer(63)
  assert_eq(parse_camera_infos(b63, w63).length(), 63)
  let (b64, w64) = build_enum_buffer(64)
  assert_eq(parse_camera_infos(b64, w64).length(), 64)
  let (b65, w65) = build_enum_buffer(65)
  let e1 = expect_camera_error(
    () => parse_camera_infos(b65, w65) |> ignore,
    "count 65",
  )
  assert_true(e1 is CameraError::UnsupportedFormat(_))
  let tiny = FixedArray::make(4, b'\x00')
  write_i32_le(tiny, 0, 65536)
  let e2 = expect_camera_error(
    () => parse_camera_infos(tiny, 4) |> ignore,
    "count 65536",
  )
  assert_true(e2 is CameraError::UnsupportedFormat(_))
  let (b254, w254) = build_enum_id_len(254)
  assert_eq(parse_camera_infos(b254, w254).length(), 1)
  let (b255, w255) = build_enum_id_len(255)
  assert_eq(parse_camera_infos(b255, w255).length(), 1)
  let (b256, w256) = build_enum_id_len(256)
  let e3 = expect_camera_error(
    () => parse_camera_infos(b256, w256) |> ignore,
    "id_len 256",
  )
  assert_true(e3 is CameraError::UnsupportedFormat(_))
  let (s63, sw63) = build_enum_size_count(63)
  assert_eq(parse_camera_infos(s63, sw63)[0].supported_sizes.length(), 63)
  let (s64, sw64) = build_enum_size_count(64)
  assert_eq(parse_camera_infos(s64, sw64)[0].supported_sizes.length(), 64)
  let (s65, sw65) = build_enum_size_count(65)
  let e4 = expect_camera_error(
    () => parse_camera_infos(s65, sw65) |> ignore,
    "size_count 65",
  )
  assert_true(e4 is CameraError::UnsupportedFormat(_))
}

///|
/// 缺口 9：固定种子 replace / insert / delete 三类变异算子，两路径共 2400 变异体不 panic。
test "L1 mutation: replace/insert/delete mutants never panic" {
  // packed frame 路径：1200 变异体
  let base = build_small_frame()
  let state : Array[UInt64] = [11400714819323198485UL]
  for _ in 0..<1200 {
    let buf = FixedArray::make(97, b'\x00')
    for i in 0..<96 {
      buf[i] = base[i]
    }
    let r = lcg_next(state)
    let off = (r % 64UL).to_int()
    let op = ((r >> 20) % 3UL).to_int()
    let written = if op == 0 {
      buf[off] = (r >> 40).to_byte()
      96
    } else if op == 1 {
      for i in 0..<96 {
        if i >= off {
          buf[i + 1] = base[i]
        }
      }
      buf[off] = (r >> 40).to_byte()
      97
    } else {
      for i in 0..<96 {
        if i > off {
          buf[i - 1] = base[i]
        }
      }
      95
    }
    let ok = try {
      ignore(parse_yuv_frame(buf, written))
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    if !ok {
      fail("frame mutant op=\{op} off=\{off} raised unexpected error")
    }
  }
  // detailed enum 路径：1200 变异体
  let ebase = build_small_detailed_enum()
  let elen = 29
  let state2 : Array[UInt64] = [2862933555777941757UL]
  for _ in 0..<1200 {
    let buf = FixedArray::make(elen + 1, b'\x00')
    for i in 0..<elen {
      buf[i] = ebase[i]
    }
    let r = lcg_next(state2)
    let off = (r % elen.to_uint64()).to_int()
    let op = ((r >> 20) % 3UL).to_int()
    let written = if op == 0 {
      buf[off] = (r >> 40).to_byte()
      elen
    } else if op == 1 {
      for i in 0..<elen {
        if i >= off {
          buf[i + 1] = ebase[i]
        }
      }
      buf[off] = (r >> 40).to_byte()
      elen + 1
    } else {
      for i in 0..<elen {
        if i > off {
          buf[i - 1] = ebase[i]
        }
      }
      elen - 1
    }
    let ok = try {
      ignore(parse_camera_infos_detailed(buf, written))
      true
    } catch {
      CameraError::UnsupportedFormat(_) => true
      _ => false
    }
    if !ok {
      fail("enum mutant op=\{op} off=\{off} raised unexpected error")
    }
  }
}

///|
/// 缺口 10：P1 图案保真律跨多尺寸（320x240 / 640x480 / 1280x720）。
test "L2 pattern fidelity across multiple sizes" {
  let cases : Array[(Int32, Int32)] = [(320, 240), (640, 480), (1280, 720)]
  for dims in cases {
    let w = dims.0
    let h = dims.1
    stub_reset()
    let vm = stub_fake_vm()
    let cam = Camera::open(vm, test_config("0", w, h, 2))
    Camera::start_preview(cam)
    let frame = Camera::grab_yuv(cam, 200)
    check_frame(frame, 0, w, h, "size \{w}x\{h}")
    Camera::close(cam)
  }
}

///|
/// 缺口 11：P4 双通道一致律——同一帧序号 k=0 经 marshal 回调与同步 grab 逐字节一致。
test "P4 dual-channel: same frame index identical via grab and marshal" {
  // 通道 A：marshal 回调
  stub_reset()
  let vm = stub_fake_vm()
  let cam_a = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam_a)
  let got : Array[YuvFrame] = []
  Camera::on_frame(cam_a, fn(f) { got.push(f) })
  assert_eq(stub_produce(cam_a.reader), 0)
  assert_eq(Camera::pump_marshal(cam_a, 4), 1)
  assert_eq(got.length(), 1)
  let via_marshal = got[0]
  Camera::close(cam_a)
  // 通道 B：同步 grab（新会话帧序号从 0 开始）
  stub_reset()
  let vm2 = stub_fake_vm()
  let cam_b = Camera::open(vm2, test_config("0", 320, 240, 2))
  Camera::start_preview(cam_b)
  let via_grab = Camera::grab_yuv(cam_b, 100)
  Camera::close(cam_b)
  // 逐字节差分
  assert_eq(via_marshal.width, via_grab.width)
  assert_eq(via_marshal.height, via_grab.height)
  assert_eq(via_marshal.timestamp_ns, via_grab.timestamp_ns)
  assert_eq(via_marshal.planes.length(), via_grab.planes.length())
  for i in 0..<via_marshal.planes.length() {
    assert_eq(via_marshal.planes[i].row_stride, via_grab.planes[i].row_stride)
    assert_eq(
      via_marshal.planes[i].pixel_stride,
      via_grab.planes[i].pixel_stride,
    )
    assert_bytes_eq(
      via_marshal.planes[i].data,
      via_grab.planes[i].data,
      "plane \{i}",
    )
  }
}

///|
/// 缺口 12：A4 pending 队列上限 32——produce 40 帧后保留最新 32（丢最旧）。
test "A4 pending queue bounded at 32 (produce 40 keeps latest)" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  Camera::start_preview(cam)
  for _ in 0..<40 {
    assert_eq(stub_produce(cam.reader), 0)
  }
  assert_eq(stub_pending(cam.reader), 32)
  // 丢最旧：保留 k=8..39，最早可取 k=8
  let f = Camera::grab_yuv(cam, 100)
  check_frame(f, 8, 320, 240, "pending overflow keeps latest")
  Camera::close(cam)
}

///|
/// 缺口 13：W3 frame_orientation 的 owner 线程守卫直接用例（T-W3-3 错线程分支）。
test "frame_orientation wrong owner thread raises JniThreadNotAttached" {
  stub_reset()
  let vm = stub_fake_vm()
  let cam = Camera::open(vm, test_config("0", 320, 240, 2))
  let wrong = Camera::{
    handle: cam.handle,
    reader: cam.reader,
    config: cam.config,
    state: cam.state,
    owner_thread_id: 123456UL,
  }
  let e = expect_camera_error(
    () => Camera::frame_orientation(wrong) |> ignore,
    "frame_orientation wrong owner",
  )
  assert_true(e is CameraError::JniThreadNotAttached(_))
  Camera::close(cam)
}
