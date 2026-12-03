#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# 单一真相源：直接从 android/app/build.gradle.kts 读取 versionName，杜绝脚本硬编码漂移
VERSION="$(python3 - "$ROOT_DIR/android/app/build.gradle.kts" << 'PYEOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'versionName\s*=\s*"([^"]+)"', text)
assert m, "versionName not found in build.gradle.kts"
print(m.group(1))
PYEOF
)"
OUT_DIR="$ROOT_DIR/dist"
OUT_APK="$OUT_DIR/NinebotFighterHUD-${VERSION}-android.apk"

if [ -z "${JAVA_HOME:-}" ]; then
  if [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
  fi
fi

mkdir -p "$OUT_DIR"

echo "==> [1/3] 运行 Android 核心单元测试 (:app:testDebugUnitTest)"
"$ROOT_DIR/android/gradlew" -p "$ROOT_DIR/android" :app:testDebugUnitTest

echo "==> [2/3] 编译打包 Android Release APK (:app:assembleRelease)"
"$ROOT_DIR/android/gradlew" -p "$ROOT_DIR/android" :app:assembleRelease

BUILT_APK="$ROOT_DIR/android/app/build/outputs/apk/release/app-release.apk"
if [ ! -f "$BUILT_APK" ]; then
  echo "ERROR: 未找到构建产物 $BUILT_APK"
  exit 1
fi

echo "==> [3/3] 拷贝输出至 $OUT_APK"
cp "$BUILT_APK" "$OUT_APK"
ls -lh "$OUT_APK"
echo "BUILD_APK_SUCCESS: $OUT_APK"
