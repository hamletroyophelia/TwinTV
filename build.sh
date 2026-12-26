#!/bin/sh
# TwinTV · macOS 15+ · Apple Silicon
# ./build.sh               本机使用，延用已有签名
# ./build.sh run           构建并启动本机应用
# ./build.sh test          运行测试，可追加 --filter 等参数
# ./build.sh dmg           独立输出临时签名应用、DMG 和 SHA256SUMS.txt
set -eu
cd "$(dirname "$0")"
ROOT=$(pwd -P)
MODE=${1:-app}
case "$MODE" in
    app|run|test|dmg) ;;
    *) echo "用法 ./build.sh [run|test|dmg]" >&2; exit 2 ;;
esac
export COPYFILE_DISABLE=1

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
        echo "请安装完整 Xcode，或通过 DEVELOPER_DIR 指定 Xcode 的 Developer 目录。" >&2
        exit 1
    fi
    echo "已补充加载 SwiftUIMacros"
fi

if [ "$MODE" = test ]; then
    shift
    if [ -n "$SWIFTUI_MACROS" ]; then
        set -- -Xswiftc -load-plugin-library -Xswiftc "$SWIFTUI_MACROS" "$@"
    fi
    exec swift test --jobs 2 --no-parallel "$@"
fi

# 明确指定 SDK 以使 macOS 26+ 使用原生玻璃效果。最低系统版本保持 15.0。
SDK_VER=$(xcrun --sdk macosx --show-sdk-version)
VERSION=$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)
# Swift Build 会用机器的逻辑核心总数覆盖整模块编译的线程数。
# 使用 SwiftPM 原生构建引擎，使本机设置的并发限制也适用于发布配置。
set -- -j 2 -c release --arch arm64 --build-system native --disable-index-store \
    -Xswiftc -num-threads -Xswiftc 2 \
    -Xswiftc -file-prefix-map -Xswiftc "$ROOT=/TwinTV" \
    -debug-info-format none \
    -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VER"
if [ -n "$SWIFTUI_MACROS" ]; then
    set -- "$@" -Xswiftc -load-plugin-library -Xswiftc "$SWIFTUI_MACROS"
fi
swift build "$@"
BIN=$(swift build "$@" --show-bin-path)/TwinTV
test -x "$BIN"

if [ "$MODE" = dmg ]; then
    OUT=${TWINTV_RELEASE_DIR:-"$ROOT/build/release"}
    mkdir -p "$OUT"
    OUT=$(cd "$OUT" && pwd -P)
    if [ "$OUT" = "$ROOT/build" ]; then
        echo "请为发行包指定独立目录，保留本机应用。" >&2
        exit 1
    fi
    IDENTITY=-
else
    OUT="$ROOT/build"
    mkdir -p "$OUT"
    IDENTITY=${SIGN_IDENTITY:-}
    if [ -z "$IDENTITY" ]; then
        # 日常开发包沿用已有签名。签名身份不可用时保留原件。
        if [ -d "$OUT/TwinTV.app" ]; then
            IDENTITY=$(codesign -dv "$OUT/TwinTV.app" 2>&1 | sed -n 's/^Authority=//p' | head -1 || true)
            if [ -z "$IDENTITY" ]; then
                codesign -dv "$OUT/TwinTV.app" 2>&1 | grep -q 'Signature=adhoc' || exit 1
                IDENTITY=-
            fi
        else
            IDENTITIES=$(security find-identity -v -p codesigning 2>/dev/null || true)
            for KIND in "Developer ID Application" "Apple Development"; do
                IDENTITY=$(printf '%s\n' "$IDENTITIES" | grep "\"$KIND" | head -1 | sed -E 's/.*"(.*)".*/\1/' || true)
                [ -n "$IDENTITY" ] && break
            done
            IDENTITY=${IDENTITY:--}
        fi
    fi
fi
APP="$OUT/TwinTV.app"
WORK=$(mktemp -d "$OUT/.twintv.XXXXXXXX")
STAGE="$WORK/TwinTV.app"
cleanup() {
    if [ -d "$WORK/old.app" ] && [ ! -e "$APP" ]; then
        mv "$WORK/old.app" "$APP" || return
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
R="$STAGE/Contents/Resources"
mkdir -p "$STAGE/Contents/MacOS" "$R/svg" "$R/icons/Licenses" "$R/anime4k" "$R/Licenses"
EXE="$STAGE/Contents/MacOS/TwinTV"
cp -X "$BIN" "$EXE"
xcrun strip -S -x "$EXE"
cp -X Support/Info.plist "$STAGE/Contents/Info.plist"
cp -X Support/Icon/AppIcon.icns PRIVACY.md "$R/"
cp -X LICENSE "$R/Licenses/GPL-3.0.txt"
cp -X THIRD_PARTY.md "$R/Licenses/"
for locale in Support/wiliwili/i18n/*; do
    [ -d "$locale" ] || continue
    folder="$R/i18n/$(basename "$locale")"
    mkdir -p "$folder"
    cp -X "$locale"/*.json "$folder/"
done
for name in widget-video-play-count widget-video-danmaku widget-up; do
    cp -X "Support/wiliwili/svg/$name.svg" "$R/svg/"
done
cp -X Support/Icons/*.svg Support/Icons/LICENSES.md "$R/icons/"
cp -X Support/Icons/Licenses/*.txt "$R/icons/Licenses/"
cp -X Support/Anime4K/*.glsl Support/Anime4K/LICENSE "$R/anime4k/"
if [ "$MODE" = dmg ]; then
    if LC_ALL=C grep -aFq "$HOME/" "$EXE"; then
        echo "公开包中检测到本机个人路径，已停止打包。" >&2
        exit 1
    fi
    plutil -insert TwinTVDistribution -string "adhoc" "$STAGE/Contents/Info.plist"
fi
chmod -R a+rX,go-w "$STAGE"
test "$(lipo -archs "$EXE")" = arm64
xcrun vtool -show-build "$EXE" | grep -Eq 'minos 15\.0([.]0)?$'
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$STAGE"
codesign --verify --strict --deep "$STAGE"
if [ "$MODE" = dmg ]; then
    "$EXE" --verify-installation
    codesign -dv "$STAGE" 2>&1 | grep -q 'Signature=adhoc'
    DMG="TwinTV-$VERSION-arm64.dmg"
    VOLUME="$WORK/volume"
    mkdir "$VOLUME"
    mv "$STAGE" "$VOLUME/"
    STAGE="$VOLUME/TwinTV.app"
    ln -s /Applications "$VOLUME/Applications"
    cp -X "Support/安装说明.txt" "$VOLUME/"
    chmod 755 "$VOLUME"
    chmod 644 "$VOLUME/安装说明.txt"
    if diskutil image create from --help 2>&1 | grep -q -- '--volumeName'; then
        diskutil image create from --volumeName "TwinTV $VERSION" --format UDZO "$VOLUME" "$WORK/$DMG"
    else
        hdiutil create -volname "TwinTV $VERSION" -srcfolder "$VOLUME" -format UDZO -fs HFS+ "$WORK/$DMG"
    fi
    hdiutil verify "$WORK/$DMG" >/dev/null
    (cd "$WORK" && shasum -a 256 "$DMG" > SHA256SUMS.txt)
    mv -f "$WORK/$DMG" "$OUT/$DMG"
    mv -f "$WORK/SHA256SUMS.txt" "$OUT/SHA256SUMS.txt"
    echo "发行镜像 ${OUT}/${DMG}，临时签名，未经 Apple 公证。"
fi
if [ -e "$APP" ]; then mv "$APP" "$WORK/old.app"; fi
mv "$STAGE" "$APP"
echo "已生成 $APP"
if [ "$MODE" = run ]; then open "$APP"; fi
