#!/bin/sh
# 构建 双台 TwinTV（build/TwinTV.app）：Release 编译，复制 wiliwili 的 i18n 文案与 SVG 图标，有正式证书时用正式证书签名。
# 用法：./build.sh            产物在 build/TwinTV.app
#       ./build.sh run        构建后直接打开
#       ./build.sh dmg        构建后打包可分发的 build/TwinTV-<版本号>.dmg
set -eu

cd "$(dirname "$0")"
ROOT=$(pwd)
# wiliwili 的 i18n 文案与 SVG 图标（GPL-3.0，见 Support/wiliwili/LICENSE）已复制进本仓库。
WILIWILI_RES="$ROOT/Support/wiliwili"
APP="$ROOT/build/TwinTV.app"

# Command Line Tools 的 swift 不会加载 SwiftUIMacros。@State 没展开时，
# View 里的赋值会报 “self is immutable”，$ 绑定会报 “cannot find in scope”。
# 完整 Xcode 从 MacOSX 平台插件目录自动加载；当前工具链看不到时再显式补上。
SWIFTUI_MACROS=""
PLATFORM_PLUGIN="$(xcrun --show-sdk-platform-path 2>/dev/null || true)/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"
if [ ! -f "$PLATFORM_PLUGIN" ]; then
    for CANDIDATE in \
        "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
        "/Applications/Xcode-beta.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"
    do
        if [ -f "$CANDIDATE" ]; then
            SWIFTUI_MACROS=$CANDIDATE
            break
        fi
    done
    if [ -z "$SWIFTUI_MACROS" ]; then
        echo "找不到 SwiftUIMacros。当前 swift 来自 Command Line Tools，@State 无法展开。" >&2
        echo "请安装 Xcode，或执行：sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
        exit 1
    fi
    echo "加载 SwiftUIMacros：$SWIFTUI_MACROS"
fi
# SwiftPM 默认把 LC_BUILD_VERSION 的 sdk 写成 Package.swift 的部署目标（15.0），
# macOS 26+ 会据此启用 macOS 15 兼容模式，导致 SwiftUI `.glassEffect` 无法渲染原生液态玻璃。
# 显式把活跃 SDK 版本传给链接器，同时保持最低系统版本 15.0。
SDK_VER=$(xcrun --show-sdk-version 2>/dev/null || echo "")
BUILD_FLAGS="-c release --arch arm64"
if [ -n "$SDK_VER" ]; then
    echo "链接 macOS SDK 版本：${SDK_VER}（minos 15.0）"
fi
if [ -n "$SWIFTUI_MACROS" ] && [ -n "$SDK_VER" ]; then
    swift build $BUILD_FLAGS \
        -Xswiftc -load-plugin-library -Xswiftc "$SWIFTUI_MACROS" \
        -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VER"
    BIN=$(swift build $BUILD_FLAGS --show-bin-path \
        -Xswiftc -load-plugin-library -Xswiftc "$SWIFTUI_MACROS")/TwinTV
elif [ -n "$SWIFTUI_MACROS" ]; then
    swift build $BUILD_FLAGS \
        -Xswiftc -load-plugin-library -Xswiftc "$SWIFTUI_MACROS"
    BIN=$(swift build $BUILD_FLAGS --show-bin-path \
        -Xswiftc -load-plugin-library -Xswiftc "$SWIFTUI_MACROS")/TwinTV
elif [ -n "$SDK_VER" ]; then
    swift build $BUILD_FLAGS \
        -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VER"
    BIN=$(swift build $BUILD_FLAGS --show-bin-path)/TwinTV
else
    swift build $BUILD_FLAGS
    BIN=$(swift build $BUILD_FLAGS --show-bin-path)/TwinTV
fi

# 本机数据不在 .app 里，签名和替换包都不许碰它们：
#   ~/Library/Caches/com.wiliwili.mac            播放缓存、图片缓存
#   ~/Library/Application Support/com.wiliwili.mac  兴趣画像、下载
#   钥匙串 service com.wiliwili.mac              登录 Cookie
# 先在临时目录装好并签名，成功后才换掉旧包。签名失败就留下原来的 TwinTV.app。
STAGED="$ROOT/build/.TwinTV.app.staging"
rm -rf "$STAGED"
mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources"
cp "$BIN" "$STAGED/Contents/MacOS/TwinTV"
cp "$ROOT/Support/Info.plist" "$STAGED/Contents/Info.plist"
cp -R "$WILIWILI_RES/i18n" "$STAGED/Contents/Resources/i18n"
cp -R "$WILIWILI_RES/svg" "$STAGED/Contents/Resources/svg"
cp "$ROOT/Support/Icon/AppIcon.icns" "$STAGED/Contents/Resources/AppIcon.icns"
# 开源图标（Material Symbols / MDI / Lucide，来源与许可见 Support/Icons/LICENSES.md）
mkdir -p "$STAGED/Contents/Resources/icons"
cp "$ROOT"/Support/Icons/*.svg "$ROOT/Support/Icons/LICENSES.md" "$STAGED/Contents/Resources/icons/"
# Anime4K 着色器（bloc97/Anime4K，MIT，见 Support/Anime4K/LICENSE）
mkdir -p "$STAGED/Contents/Resources/anime4k"
cp "$ROOT"/Support/Anime4K/*.glsl "$ROOT/Support/Anime4K/LICENSE" "$STAGED/Contents/Resources/anime4k/"

# 签名身份要和上一份包一致。ad-hoc 每次 cdhash 都变，钥匙串会认为是另一个程序，登录态就像没了。
# 优先：SIGN_IDENTITY、当前包已有的正式证书、Developer ID、Apple Development。
IDENTITIES=$(security find-identity -v -p codesigning 2>/dev/null || true)
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && [ -d "$APP" ]; then
    CURRENT=$(codesign -dv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1 || true)
    case "$CURRENT" in
        ""|*"ad-hoc"*|*"Ad-hoc"*) ;;
        *)
            if printf '%s\n' "$IDENTITIES" | grep -F "\"$CURRENT\"" >/dev/null 2>&1; then
                IDENTITY=$CURRENT
            fi
            ;;
    esac
fi
if [ -z "$IDENTITY" ]; then
    for KIND in "Developer ID Application" "Apple Development"; do
        IDENTITY=$(printf '%s\n' "$IDENTITIES" | grep "\"$KIND" | head -1 | sed -E 's/.*"(.*)".*/\1/' || true)
        [ -n "$IDENTITY" ] && break
    done
fi
if [ -n "$IDENTITY" ]; then
    codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$STAGED"
    echo "已用正式证书签名：$IDENTITY"
else
    if [ -d "$APP" ]; then
        rm -rf "$STAGED"
        echo "没有可用的正式证书。已保留原来的 TwinTV.app，以及播放缓存、图片缓存和钥匙串登录。" >&2
        echo "不改用 ad-hoc：那会换成新的签名，旧登录态读不出来。" >&2
        exit 1
    fi
    codesign --force --sign - --timestamp=none "$STAGED"
    echo "未找到正式证书，首次包使用 ad-hoc 签名（之后有正式证书会固定下来）"
fi
rm -rf "$APP"
mv "$STAGED" "$APP"
echo "已生成 ${APP}（未改动 ~/Library 里的缓存和登录数据）"

if [ "${1:-}" = "run" ]; then
    open "$APP"
elif [ "${1:-}" = "dmg" ]; then
    VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Support/Info.plist" 2>/dev/null || echo "0.0.0")
    STAGE="$ROOT/build/dmg-stage"
    DMG="$ROOT/build/TwinTV-$VERSION.dmg"
    rm -rf "$STAGE" "$DMG"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "双台 TwinTV" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
    rm -rf "$STAGE"
    echo "已生成 $DMG"
fi
