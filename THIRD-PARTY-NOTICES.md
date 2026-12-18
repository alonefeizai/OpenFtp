# 第三方组件与许可声明

OpenFtp 本体以 GPLv3（附 App Store 分发例外，见 `LICENSE`）开源。下列第三方组件按各自许可随附。

## 已随 App 分发

| 组件 | 形态 | 许可 | 用途 |
| --- | --- | --- | --- |
| Gyroflow `gyroflow_core` | `Frameworks/GyroflowCore.xcframework`（静态库 `libgyroflow_ffi.a`，ios-arm64 + ios-arm64-simulator） | **GPL-3.0（含 App Store 分发例外）** | 解析视频内嵌陀螺仪元数据、逐帧计算防抖裁切与光流 |
| 本项目 `GyroflowFFI`（Rust → C ABI） | 源码见 `GyroflowFFI/`（随仓库提供） | GPL-3.0 | `gyroflow_core` 的 FFI 封装（`gyroflow_bridge.h` / `lib.rs`） |

Gyroflow 上游项目：<https://github.com/gyroflow/gyroflow>（GPL-3.0）。按 GPLv3 要求，本 App 分发时随附完整对应源码：`gyroflow_core` 基于上游 `master`（core 版本 1.7.1，2026-11）编译，未修改任何上游算法源码；本项目自己的封装源码见本仓库 `GyroflowFFI/`。如需 `gyroflow_core` 源码包，见上游 tag 对应源码，或联系 `alonefeizai@qq.com` 索取。

App 内「开源许可」页同步声明该组件与许可，两者保持一致。

其余依赖为 Apple 系统框架（SwiftUI / AVFoundation / CoreVideo / Network.framework），按 iOS SDK 授权使用；无第三方网络库、无统计/广告 SDK、无崩溃上报 SDK。

## 版本沿革

| 版本 | 第三方二进制 |
| --- | --- |
| 1.0.0（接入防抖前） | 无 |
| 1.0.0（接入防抖后，当前） | Gyroflow `gyroflow_core`（GPL-3.0 + App Store 例外） |

## 素材与商标

- 应用名 `OpenFtp`、图标为本项目原创。
- `LutFtp`（姊妹 App）名称与图标归作者所有，App 内仅作跳转引用。
- 未内嵌任何第三方 LUT、字体或图标资源。