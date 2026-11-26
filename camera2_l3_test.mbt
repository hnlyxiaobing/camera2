// L3 外部 oracle 差分层（设计 docs/2026-11-16-test-system-design.md §2/§5）。
// 真机 Camera2 / camera2ndk YUV dump 为仓库外资产（F-D 红线，永不入库）。
// E4 解禁（W7 M7-3）前显式 SKIPPED；真实结论永不进入通过计数。
// 解禁后实现差分逻辑时移除 #skip，并按设计 §5 的规范化口径比对。

///|
#skip("L3 oracle: 需要真机 YUV dump（E4 未解禁），按设计 SKIPPED，不计通过")
test "L3 oracle: real-device YUV differential (deferred until E4)" {
  assert_true(false)
}
