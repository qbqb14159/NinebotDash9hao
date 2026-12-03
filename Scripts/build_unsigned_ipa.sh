#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="NinebotFighterHUD"
# 单一真相源：直接从 App/Info.plist 读取版本号与 Build 号，杜绝脚本硬编码漂移
read -r VERSION BUILD_NUMBER < <(python3 - "$ROOT_DIR/App/Info.plist" << 'PYEOF'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    info = plistlib.load(f)
print(info["CFBundleShortVersionString"], info["CFBundleVersion"])
PYEOF
)
BUNDLE_ID="com.ninebotfighterhud.app"
MIN_IOS="16.0"

DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TOOLCHAIN="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin"
SDK="$DEVELOPER_DIR/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
ACTOOL="$DEVELOPER_DIR/usr/bin/actool"

# 动态读取当前 Xcode & iPhoneOS SDK 版本与 Build 号，确保二进制 LC_BUILD_VERSION.sdk >= 26.0
# 让 iOS 26+ 系统自动启用原生液态玻璃（Liquid Glass）TabView 与系统控件外观
read -r SDK_VERSION SDK_NAME SDK_BUILD DT_XCODE DT_XCODE_BUILD < <(python3 - "$SDK" "$DEVELOPER_DIR" << 'PYEOF'
import json, os, plistlib, sys

sdk_dir, dev_dir = sys.argv[1], sys.argv[2]
sdk_settings = os.path.join(sdk_dir, "SDKSettings.plist")
sdk_sysver = os.path.join(sdk_dir, "System/Library/CoreServices/SystemVersion.plist")
xcode_plist = os.path.abspath(os.path.join(dev_dir, "../Info.plist"))

with open(sdk_settings, "rb") as f:
    s = plistlib.load(f)
sdk_ver = str(s.get("Version", "26.0"))
sdk_name = str(s.get("CanonicalName", f"iphoneos{sdk_ver}"))

sdk_build = "23A000"
if os.path.exists(sdk_sysver):
    with open(sdk_sysver, "rb") as f:
        sv = plistlib.load(f)
    sdk_build = str(sv.get("ProductBuildVersion", sdk_build))

dt_xcode = "2600"
dt_xcode_build = "17A000"
if os.path.exists(xcode_plist):
    with open(xcode_plist, "rb") as f:
        xp = plistlib.load(f)
    dt_xcode = str(xp.get("DTXcode", dt_xcode))
    dt_xcode_build = str(xp.get("DTXcodeBuild", dt_xcode_build))

print(sdk_ver, sdk_name, sdk_build, dt_xcode, dt_xcode_build)
PYEOF
)

WORK_DIR="/tmp/${APP_NAME}-ipa-build"
OBJ_DIR="$WORK_DIR/obj"
PAYLOAD_DIR="$WORK_DIR/Payload"
APP_DIR="$PAYLOAD_DIR/${APP_NAME}.app"
MODULE_CACHE="/tmp/clang-cache"
OUT_DIR="$ROOT_DIR/dist"
OUT_IPA="$OUT_DIR/${APP_NAME}-${VERSION}-unsigned.ipa"

rm -rf "$WORK_DIR"
mkdir -p "$OBJ_DIR" "$APP_DIR" "$MODULE_CACHE" "$OUT_DIR"

echo "==> [1/6] 编译 CKCP (ikcp.c -> arm64-apple-ios${MIN_IOS}, SDK ${SDK_VERSION})"
"$TOOLCHAIN/clang" \
    -target "arm64-apple-ios${MIN_IOS}" \
    -isysroot "$SDK" \
    -O2 -fPIC -c \
    -I "$ROOT_DIR/Sources/CKCP/include" \
    "$ROOT_DIR/Sources/CKCP/ikcp.c" \
    -o "$OBJ_DIR/ikcp.o"

echo "==> [2/6] 编译 NavHUDCore (Swift Release arm64-apple-ios${MIN_IOS})"
"$TOOLCHAIN/swiftc" \
    -sdk "$SDK" \
    -target "arm64-apple-ios${MIN_IOS}" \
    -O -whole-module-optimization \
    -disable-sandbox \
    -module-cache-path "$MODULE_CACHE" \
    -I "$ROOT_DIR/Sources/CKCP/include" \
    -parse-as-library \
    -module-name NavHUDCore \
    -emit-module -emit-module-path "$OBJ_DIR/NavHUDCore.swiftmodule" \
    -emit-object -o "$OBJ_DIR/NavHUDCore.o" \
    "$ROOT_DIR"/Sources/NavHUDCore/*/*.swift

echo "==> [3/6] 编译与链接 ${APP_NAME} (minos ${MIN_IOS}, sdk ${SDK_VERSION})"
"$TOOLCHAIN/swiftc" \
    -sdk "$SDK" \
    -target "arm64-apple-ios${MIN_IOS}" \
    -O -whole-module-optimization \
    -disable-sandbox \
    -module-cache-path "$MODULE_CACHE" \
    -I "$OBJ_DIR" \
    -I "$ROOT_DIR/Sources/CKCP/include" \
    -parse-as-library \
    -module-name "$APP_NAME" \
    -Xlinker -platform_version -Xlinker ios -Xlinker "$MIN_IOS" -Xlinker "$SDK_VERSION" \
    -Xlinker -rpath -Xlinker @executable_path/Frameworks \
    -framework Accelerate \
    -framework SwiftUI \
    -framework UIKit \
    -framework Foundation \
    -framework CoreGraphics \
    -framework CoreText \
    -framework CoreImage \
    -framework CoreVideo \
    -framework CoreMedia \
    -framework ImageIO \
    -framework CoreBluetooth \
    -framework CoreLocation \
    -framework CoreMotion \
    -framework VideoToolbox \
    -framework AVFoundation \
    -framework Security \
    -framework Network \
    "$ROOT_DIR/App/NinebotFighterHUDApp.swift" \
    "$ROOT_DIR"/App/Services/*.swift \
    "$ROOT_DIR"/App/Views/*.swift \
    "$OBJ_DIR/NavHUDCore.o" \
    "$OBJ_DIR/ikcp.o" \
    -o "$APP_DIR/$APP_NAME"

# 去除调试符号，减小 IPA 体积并适配所有自签工具
"$TOOLCHAIN/strip" -x "$APP_DIR/$APP_NAME"

echo "==> [4/6] 编译 Assets.xcassets（AppIcon + AccentColor -> Assets.car）"
PARTIAL_PLIST="$WORK_DIR/assetcatalog_generated_info.plist"
DEVELOPER_DIR="$DEVELOPER_DIR" "$ACTOOL" \
    --notices --warnings \
    --output-format human-readable-text \
    --app-icon AppIcon \
    --accent-color AccentColor \
    --compress-pngs \
    --enable-on-demand-resources NO \
    --development-region zh-Hans \
    --target-device iphone \
    --target-device ipad \
    --minimum-deployment-target "$MIN_IOS" \
    --platform iphoneos \
    --output-partial-info-plist "$PARTIAL_PLIST" \
    --compile "$APP_DIR" \
    "$ROOT_DIR/App/Assets.xcassets"

echo "==> [5/6] 生成完整 Info.plist (SDK ${SDK_NAME} / ${SDK_BUILD})、PkgInfo 与开源许可"
python3 - "$ROOT_DIR/App/Info.plist" "$PARTIAL_PLIST" "$APP_DIR/Info.plist" "$APP_NAME" "$BUNDLE_ID" "$VERSION" "$BUILD_NUMBER" "$MIN_IOS" "$SDK_VERSION" "$SDK_NAME" "$SDK_BUILD" "$DT_XCODE" "$DT_XCODE_BUILD" << 'PYEOF'
import plistlib, sys

(
    src_plist,
    partial_plist,
    dst_plist,
    app_name,
    bundle_id,
    version,
    build_num,
    min_ios,
    sdk_ver,
    sdk_name,
    sdk_build,
    dt_xcode,
    dt_xcode_build,
) = sys.argv[1:]

with open(src_plist, "rb") as f:
    info = plistlib.load(f)

if partial_plist:
    try:
        with open(partial_plist, "rb") as f:
            partial = plistlib.load(f)
        info.update(partial)
    except FileNotFoundError:
        pass

info["CFBundleExecutable"] = app_name
info["CFBundleIdentifier"] = bundle_id
info["CFBundleName"] = app_name
info["CFBundleShortVersionString"] = version
info["CFBundleVersion"] = build_num
info["MinimumOSVersion"] = min_ios
info["UIDeviceFamily"] = [1, 2]
info["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
info["DTPlatformName"] = "iphoneos"
info["DTPlatformVersion"] = sdk_ver
info["DTPlatformBuild"] = sdk_build
info["DTSDKName"] = sdk_name
info["DTSDKBuild"] = sdk_build
info["DTXcode"] = dt_xcode
info["DTXcodeBuild"] = dt_xcode_build
info["DTCompiler"] = "com.apple.compilers.llvm.clang.1_0"

with open(dst_plist, "wb") as f:
    plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)
PYEOF

printf "APPL????" > "$APP_DIR/PkgInfo"
cp "$ROOT_DIR"/LICENSES/*.txt "$APP_DIR/"

echo "==> [6/6] 打包未签名可自签 IPA -> $OUT_IPA"
rm -f "$OUT_IPA"
(cd "$WORK_DIR" && /usr/bin/zip -qry "$OUT_IPA" Payload)

echo "BUILD_IPA_SUCCESS: $OUT_IPA"
ls -lh "$OUT_IPA"
