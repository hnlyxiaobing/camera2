// Learn more about moon.mod configuration:
// https://docs.moonbitlang.com/en/latest/toolchain/moon/module.html
//
// To add a dependency, run this command in your terminal:
//   moon add moonbitlang/x
//
// Or manually declare it in `import`, for example:
// import {
//   "moonbitlang/x@0.4.6",
// }

name = "hnlyxiaobing/camera2"

version = "0.1.0"

readme = "README.mbt.md"

repository = "https://github.com/hnlyxiaobing/camera2"

license = "Apache-2.0"

keywords = [ "camera2", "android", "jni", "yuv", "frame-source" ]

preferred_target = "native"

description = "Android Camera2 取帧绑定：把相机帧封装为可替换的 YuvFrame 纯值，并经 owner 线程 marshal 安全派发回调"
