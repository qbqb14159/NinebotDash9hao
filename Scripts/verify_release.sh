#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CHECK_SOURCE_FLAG=""
VERBOSE=0

for arg in "$@"; do
  case "$arg" in
    --release) CHECK_SOURCE_FLAG="--check-source-json" ;;
    --verbose|-v) VERBOSE=1 ;;
  esac
done

if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
  export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi

LOG_DIR="/tmp/ninebot-verify"
mkdir -p "$LOG_DIR" /tmp/swift-module-cache /tmp/clang-module-cache

run_step() {
  local label="$1"
  local logfile="$LOG_DIR/$2.log"
  shift 2
  local start_ts
  start_ts="$(date +%s)"
  if [[ "$VERBOSE" -eq 1 ]]; then
    echo "==> $label"
    "$@" 2>&1 | tee "$logfile"
  else
    if "$@" >"$logfile" 2>&1; then
      local elapsed=$(( $(date +%s) - start_ts ))
      echo "PASS [${elapsed}s] $label"
    else
      local rc=$?
      local elapsed=$(( $(date +%s) - start_ts ))
      echo "FAIL [${elapsed}s] $label (log: $logfile)"
      tail -n 60 "$logfile"
      exit "$rc"
    fi
  fi
}

run_step "[1/4] 静态格式串守卫 & 双端版本号一致性" "01-format" \
  python3 "$ROOT_DIR/Scripts/check_format_strings.py" $CHECK_SOURCE_FLAG

run_step "[2/4] iOS / NavHUDCore 单元测试 (swift test)" "02-swift-test" \
  env CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/swift-module-cache \
  swift test --package-path "$ROOT_DIR" --disable-sandbox

run_step "[3/4] Android 单元测试 (:app:testDebugUnitTest)" "03-android-test" \
  "$ROOT_DIR/Android/gradlew" -p "$ROOT_DIR/Android" :app:testDebugUnitTest --console=plain

run_step "[4/4] Android Release Lint (:app:lintVitalRelease)" "04-android-lint" \
  "$ROOT_DIR/Android/gradlew" -p "$ROOT_DIR/Android" :app:lintVitalRelease --console=plain

echo "✅ VERIFY_RELEASE_ALL_GREEN (logs: $LOG_DIR)"
