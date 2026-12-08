#!/usr/bin/env bash
# 一条命令构建 Kelivo x SillyTavern 的 release APK。
#
# 需要 x86_64 的 Linux/macOS 主机 + JDK 17。Android 的 aapt2 只有 x86_64 二进制，
# 所以这个脚本在 arm64 设备（包括手机上的 proot Ubuntu）上跑不起来 —— 这不是
# 权限问题，是架构问题。没有本地环境就直接用 GitHub Actions，见 docs/BUILD.md。
#
#   ./build-apk.sh                 # 三个 ABI 全打
#   ./build-apk.sh android-arm64   # 只打一个 ABI
#
# 如果 android/key.properties 不存在，构建出来的 APK 不会被签名，装不上；
# 脚本会在结尾把这一点喊出来。
set -euo pipefail

TARGET="${1:-}"
cd "$(dirname "$0")"

BASE_VERSION="$(grep -m1 '^version:' pubspec.yaml | sed 's/^version:[[:space:]]*//' | tr -d ' \r')"
BASE_VERSION="${BASE_VERSION%%+*}"
echo "==> 版本 $BASE_VERSION"

echo "==> 1/5 依赖（含 vendored 的 sillytavern_core）"
flutter pub get

echo "==> 2/5 验证 SillyTavern 兼容层（245 项，不需要 Flutter）"
(
  cd dependencies/sillytavern_core
  dart analyze lib
  dart run tool/verify.dart
)

echo "==> 3/5 分析 Kelivo（暂只告警，不拦构建）"
dart analyze lib || echo "⚠️  分析有告警，继续（Gradle 才是真正的编译门禁）"

echo "==> 4/5 构建 APK"
if [ -n "$TARGET" ]; then
  flutter build apk --release --target-platform "$TARGET"
else
  flutter build apk --release --split-per-abi
fi

echo "==> 5/5 重命名 + 校验和"
cd build/app/outputs/flutter-apk
shopt -s nullglob
for file in app-*-release.apk; do
  abi="${file#app-}"
  abi="${abi%-release.apk}"
  mv "$file" "KelivoST_android_${BASE_VERSION}_${abi}.apk"
done
if [ -f app-release.apk ]; then
  mv app-release.apk "KelivoST_android_${BASE_VERSION}_universal.apk"
fi
if ls KelivoST_android_*.apk >/dev/null 2>&1; then
  sha256sum KelivoST_android_*.apk > SHA256SUMS.txt
  ls -lh KelivoST_android_*.apk
  cat SHA256SUMS.txt
else
  echo "没有找到构建产物" >&2
  exit 1
fi

if [ ! -f ../../../android/key.properties ]; then
  echo
  echo "⚠️  android/key.properties 不存在：这些 APK 可能没有签名，装不上。"
  echo "    CI 上会自动生成一次性密钥；本地请参考 docs/BUILD.md 配置。"
fi
