# hnlyxiaobing/camera2

定义 Android Camera2 的帧适配与 owner 线程回调契约。默认构建使用桌面 stub；真实 JNI 链路需显式 opt-in，真机验证仍未完成。

本包是独立发布单元。完整说明（能力边界、公开 API、依赖、验证、风险与未决）见本仓库 `README.md`；公开签名以 `pkg.generated.mbti` 为准。

许可：Apache-2.0。
