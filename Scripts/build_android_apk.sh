#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="1.1.1"
OUT_DIR="$ROOT_DIR/dist"
OUT_APK="$OUT_DIR/NinebotFighterHUD-${VERSION}-android.apk"

if [ -z "${JAVA_HOME:-}" ]; then
  if [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
  fi
fi

mkdir -p "$OUT_DIR"

echo "==> [1/3] 运行 Android 核心单元测试 (:app:testDebugUnitTest)"
"$ROOT_DIR/Android/gradlew" -p "$ROOT_DIR/Android" :app:testDebugUnitTest

echo "==> [2/3] 编译打包 Android Release APK (:app:assembleRelease)"
"$ROOT_DIR/Android/gradlew" -p "$ROOT_DIR/Android" :app:assembleRelease

BUILT_APK="$ROOT_DIR/Android/app/build/outputs/apk/release/app-release.apk"
if [ ! -f "$BUILT_APK" ]; then
  echo "ERROR: 未找到构建产物 $BUILT_APK"
  exit 1
fi

echo "==> [3/3] 拷贝输出至 $OUT_APK"
cp "$BUILT_APK" "$OUT_APK"
ls -lh "$OUT_APK"
echo "BUILD_APK_SUCCESS: $OUT_APK"
