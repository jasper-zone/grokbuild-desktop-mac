#!/usr/bin/env bash
# ==============================================================================
# build_mac_app.sh - 打包 GrokBuild Proxy 为 macOS 菜单栏应用 (.app) 与 DMG 安装包
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_NAME="GrokBuildProxy"
DISPLAY_NAME="GrokBuild Proxy"
VERSION="${VERSION:-0.1.0}"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_NAME="${APP_NAME}-${VERSION}-mac.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"

echo "=========================================="
echo "🚀 开始构建 ${DISPLAY_NAME} v${VERSION}"
echo "=========================================="


# 1. 清理并准备输出目录
rm -rf "${DIST_DIR}"
mkdir -p "${DIST_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

# 2. 编译 Go 核心代理二进制
echo "📦 [1/5] 编译 Go 核心代理服务 (darwin/arm64 & darwin/amd64)..."
LDFLAGS="-s -w -X main.version=${VERSION}"

# 构建 arm64 版本
CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath \
    -ldflags="${LDFLAGS}" \
    -o "${DIST_DIR}/proxy_arm64" \
    "${ROOT_DIR}/cmd/grokbuild-proxy"

# 构建 amd64 (Intel) 版本
CGO_ENABLED=0 GOOS=darwin GOARCH=amd64 go build -trimpath \
    -ldflags="${LDFLAGS}" \
    -o "${DIST_DIR}/proxy_amd64" \
    "${ROOT_DIR}/cmd/grokbuild-proxy"

# 合成 Universal 二进制
lipo -create "${DIST_DIR}/proxy_arm64" "${DIST_DIR}/proxy_amd64" -output "${APP_BUNDLE}/Contents/MacOS/grokbuild-proxy"
chmod +x "${APP_BUNDLE}/Contents/MacOS/grokbuild-proxy"
rm -f "${DIST_DIR}/proxy_arm64" "${DIST_DIR}/proxy_amd64"

# 3. 编译 Swift 菜单栏外壳程序
echo "💻 [2/5] 编译原生 Swift 菜单栏控制器 (Universal 2)..."
swiftc -O -target arm64-apple-macos12.0 "${ROOT_DIR}/packaging/mac/main.swift" -o "${DIST_DIR}/launcher_arm64"
swiftc -O -target x86_64-apple-macos12.0 "${ROOT_DIR}/packaging/mac/main.swift" -o "${DIST_DIR}/launcher_amd64"

lipo -create "${DIST_DIR}/launcher_arm64" "${DIST_DIR}/launcher_amd64" -output "${APP_BUNDLE}/Contents/MacOS/AppLauncher"
chmod +x "${APP_BUNDLE}/Contents/MacOS/AppLauncher"
rm -f "${DIST_DIR}/launcher_arm64" "${DIST_DIR}/launcher_amd64"

# 4. 拷贝资源文件与元数据
echo "🎨 [3/5] 组装 App Bundle 资源与元数据..."
cp "${ROOT_DIR}/packaging/mac/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
if [ -x /usr/libexec/PlistBuddy ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
fi

if [ -f "${ROOT_DIR}/packaging/mac/AppIcon.icns" ]; then
    cp "${ROOT_DIR}/packaging/mac/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

if [ ! -f "${ROOT_DIR}/config.example.yaml" ]; then
    echo "错误: 缺少 ${ROOT_DIR}/config.example.yaml，无法生成默认配置模板。" >&2
    exit 1
fi
cp "${ROOT_DIR}/config.example.yaml" "${APP_BUNDLE}/Contents/Resources/config.default.yaml"

echo -n "APPL????" > "${APP_BUNDLE}/Contents/PkgInfo"

# 5. Ad-hoc 代码签名
echo "🔏 [4/5] 执行本地 Ad-hoc 代码签名..."
codesign --force --deep --sign - "${APP_BUNDLE}"

# 6. 生成 DMG 镜像安装包
echo "💿 [5/5] 制作 DMG 镜像安装包..."
DMG_TMP="${DIST_DIR}/dmg_tmp"
rm -rf "${DMG_TMP}"
mkdir -p "${DMG_TMP}"

cp -R "${APP_BUNDLE}" "${DMG_TMP}/"
ln -s /Applications "${DMG_TMP}/Applications"

hdiutil create -volname "${DISPLAY_NAME}" \
    -srcfolder "${DMG_TMP}" \
    -ov -format UDZO \
    "${DMG_PATH}"

rm -rf "${DMG_TMP}"

echo "=========================================="
echo "✅ 构建完成！"
echo "  • 应用程序包: ${APP_BUNDLE}"
echo "  • DMG 安装包: ${DMG_PATH}"
echo "=========================================="
