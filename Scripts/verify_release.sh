#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CHECK_SOURCE_FLAG=""
if [[ "${1:-}" == "--release" ]]; then
  CHECK_SOURCE_FLAG="--check-source-json"
fi

if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
  export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi

echo "==> [1/4] 静态格式串守卫 & 双端版本号一致性检查"
python3 "$ROOT_DIR/scripts/check_format_strings.py" $CHECK_SOURCE_FLAG

echo "==> [2/4] 运行 iOS / NavHUDCore 单元测试 (swift test)"
mkdir -p /tmp/swift-module-cache /tmp/clang-module-cache
(cd "$ROOT_DIR" && CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/swift-module-cache swift test --disable-sandbox)

echo "==> [3/4] 运行 Android 单元测试 (:app:testDebugUnitTest)"
"$ROOT_DIR/android/gradlew" -p "$ROOT_DIR/android" :app:testDebugUnitTest

echo "==> [4/4] 运行 Android Release Lint (:app:lintVitalRelease)"
"$ROOT_DIR/android/gradlew" -p "$ROOT_DIR/android" :app:lintVitalRelease

echo "✅ VERIFY_RELEASE_ALL_GREEN"
