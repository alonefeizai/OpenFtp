# OpenFtp

把相机原片用 FTP 传进 iPhone，在手机上直接看、直接处理。完全免费、无内购、无账号、无统计。

- **FTP 收片**：iPhone 开一个局域网 FTP 服务，相机 / 电脑往上一丢就进本机，视频照片混排，支持 HEIF / RAW 缩略图与元信息。
- **视频防抖**：五档（关 / 低 / 中 / 高 / 超高）＋裁切系数 1.2–2.0x＋摇镜优先＋IMU 三轴修正，底层是 Gyroflow 的 `gyroflow_core`（GPL-3.0）。点「用新档位重新处理当前视频」即逐帧防抖并生成成片（`原名-防抖.mp4`），只对含陀螺仪数据的相机原片有效。
- **横竖屏对等**：竖屏看片 + 底部 sheet 调参数；横屏是 2/3 画面 + 右侧紧凑控制栏，防抖细项默认折叠。
- 不做视频 LUT —— 需要套 LUT 请用姊妹 App LutFtp（App Store 搜索 `LutFtp`）。

## 构建

```bash
xcodebuild -project OpenFtp.xcodeproj -scheme OpenFtp \
  -configuration Debug -sdk iphoneos \
  -derivedDataPath buildDerivedData build
```

要求 Xcode 16+、iOS 17+，界面固定深色、仅中文。

防抖引擎在本地开发时以静态库形式提供（`Frameworks/GyroflowCore.xcframework`，device + simulator 双切片，约 196MB）。公开仓库没有附带这个二进制（单个 `.a` 约 102MB，超过 GitHub 100MB 单文件上限），克隆后先跑一次 `./build_gyroflow_core.sh` 生成（需要 Rust + `aarch64-apple-ios` / `aarch64-apple-ios-sim` target，源码取自 `gyroflow-master`）；脚本产物落在同一个路径，之后正常编译即可。

## 快速验证（不需要相机）

1. 手机与电脑连同一个 Wi-Fi，启动 App，允许「本地网络」。
2. 主界面服务卡显示 `IP:2121`，默认账号 `a12345678 / a12345678`（可在「修改用户名密码」里改）。
3. 电脑上直接推一个文件（macOS 自带 curl 就够）：
   ```bash
   curl --user a12345678:a12345678 -T sample.mov ftp://<手机IP>:2121/
   ```
4. 文件会出现在「最近传输」，点开即可播放；系统「文件」App → 我的 iPhone → OpenFtp → `FTP`（按日期建子目录）里也能取走。

真机验证防抖需要带陀螺仪数据的相机原片（索尼 A7C2 / A7M5 / FX30 的 XAVC 原片实测可用）。这类素材体积大、含个人拍摄内容，因此不进仓库，自己放在任意本地目录即可，不参与打包。

## 文档

- `SPEC.md` —— 完整产品与界面规格（唯一事实来源）
- `PRIVACY.md` —— 隐私政策（App 内「隐私政策」指向 ilut.top 的同内容页面）
- `LICENSE` —— GPL-3.0 + App Store 分发例外
- `THIRD-PARTY-NOTICES.md` —— 第三方组件与许可（含 Gyroflow GPL-3.0 声明）
- `防抖方向规则.md` —— 防抖成片方向/IMU/换库的定稿规则与验收判据（改防抖代码前必读）
- `GyroflowFFI/` —— Rust → C ABI 桥接源码（GPL-3.0）

## 许可

GPLv3，附 App Store 分发例外。详见 `LICENSE`。