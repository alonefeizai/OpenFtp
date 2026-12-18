#!/bin/bash
# ============================================================
# 一键编译 gyroflow_ffi（含 gyroflow-core）并打包 GyroflowCore.xcframework
# 用法: ./build_gyroflow_core.sh [--offline]
#   --offline  使用本地缓存构建（依赖已下载时推荐，避免网络等待）
# 产物: Frameworks/GyroflowCore.xcframework（OpenFtp 工程内）
# 前置: rustup + aarch64-apple-ios / aarch64-apple-ios-sim targets（阶段0）
# ============================================================
set -euo pipefail
cd "$(dirname "$0")"

export PATH="$HOME/.cargo/bin:$PATH"

OFFLINE=""
if [[ "${1:-}" == "--offline" ]]; then
    OFFLINE="--offline"
    echo ">> 使用 --offline 模式（本地缓存）"
fi

# 1) 编译真机 arm64
echo ">> 编译 aarch64-apple-ios (release)"
cargo build $OFFLINE --release --target aarch64-apple-ios --manifest-path GyroflowFFI/Cargo.toml

# 2) 编译模拟器 arm64
echo ">> 编译 aarch64-apple-ios-sim (release)"
cargo build $OFFLINE --release --target aarch64-apple-ios-sim --manifest-path GyroflowFFI/Cargo.toml

# 3) 打包 xcframework
echo ">> 打包 GyroflowCore.xcframework"
rm -rf Frameworks/GyroflowCore.xcframework
xcodebuild -create-xcframework \
    -library GyroflowFFI/target/aarch64-apple-ios/release/libgyroflow_ffi.a \
    -headers GyroflowFFI/include \
    -library GyroflowFFI/target/aarch64-apple-ios-sim/release/libgyroflow_ffi.a \
    -headers GyroflowFFI/include \
    -output Frameworks/GyroflowCore.xcframework

echo "✅ 完成: Frameworks/GyroflowCore.xcframework"
