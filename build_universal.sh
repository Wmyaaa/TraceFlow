#!/bin/bash
# TraceFlow Universal (arm64 + x86_64) 打包脚本
# 用法: ./build_universal.sh          # 清理缓存 + 全量重建
#       ./build_universal.sh --no-clean   # 跳过清理,增量构建

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$PROJECT_DIR/TraceFlow.xcodeproj"
OUTPUT_APP="$PROJECT_DIR/TraceFlow.app"
ARCHS="arm64 x86_64"

# ---------- 定位 Xcode ----------
# 机器默认 developer dir 是 CommandLineTools,这里优先显式指向 Xcode.app
if [ -d "/Applications/Xcode.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app"
elif [ -n "${DEVELOPER_DIR:-}" ]; then
    echo "使用环境变量 DEVELOPER_DIR=$DEVELOPER_DIR"
else
    echo "错误: 未找到 /Applications/Xcode.app,也未设置 DEVELOPER_DIR" >&2
    exit 1
fi

echo "=========================================="
echo " TraceFlow Universal 打包"
echo " 项目: $PROJECT"
echo " 架构: $ARCHS"
echo "=========================================="

# ---------- 1. 清理 ----------
if [ "${1:-}" != "--no-clean" ]; then
    echo "[1/4] 清理构建缓存..."
    xcodebuild clean -project "$PROJECT" -scheme TraceFlow -configuration Release -quiet
    echo "  清理完成"
else
    echo "[1/4] 跳过清理 (--no-clean)"
fi

# ---------- 2. Universal 构建 ----------
echo "[2/4] 构建 Universal Release (arm64 + x86_64)..."
xcodebuild -project "$PROJECT" \
    -scheme TraceFlow \
    -configuration Release \
    ARCHS="$ARCHS" ONLY_ACTIVE_ARCH=NO \
    build -quiet
echo "  构建完成"

# ---------- 3. 定位构建产物并验证架构 ----------
APP_DIR=$(xcodebuild -project "$PROJECT" -scheme TraceFlow -configuration Release \
    -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2}')
APP_PATH="$APP_DIR/TraceFlow.app"

if [ ! -d "$APP_PATH" ]; then
    echo "错误: 未找到构建产物 $APP_PATH" >&2
    exit 1
fi

echo "[3/4] 验证二进制架构..."
ARCHS_ACTUAL=$(lipo -archs "$APP_PATH/Contents/MacOS/TraceFlow")
echo "  实际架构: $ARCHS_ACTUAL"
for arch in $ARCHS; do
    if ! echo "$ARCHS_ACTUAL" | grep -qw "$arch"; then
        echo "错误: 缺少架构 $arch,构建产物不是 Universal 包" >&2
        exit 1
    fi
done
echo "  Universal 验证通过"

# ---------- 4. 复制到项目根目录 ----------
echo "[4/4] 复制产物到项目根目录..."
rm -rf "$OUTPUT_APP"
cp -R "$APP_PATH" "$OUTPUT_APP"
SIZE=$(du -sh "$OUTPUT_APP" | cut -f1)
echo ""
echo "=========================================="
echo " 打包完成: $OUTPUT_APP ($SIZE)"
echo "=========================================="
