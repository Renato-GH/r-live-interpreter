#!/usr/bin/env bash
# RealtimeInterpreter 版本号同步脚本（与 R_Flashcards 的同名脚本做法一致）
# 用法：
#   scripts/sync-version.sh <版本>          # 把 pbxproj 里 4 处 MARKETING_VERSION 改成 <版本>
#   scripts/sync-version.sh --check [版本]  # 只校验：4 处一致；给了版本则必须相等
# 构建号（CURRENT_PROJECT_VERSION）不在这里管：构建时自动注入 commit 数（deploy_ios.sh 与 release.yml）。

set -eo pipefail
cd "$(dirname "$0")/.."
PROJECT="R_RealtimeInterpreter.xcodeproj/project.pbxproj"

usage() {
    sed -n '3,5p' "$0" | sed 's/^#//'
    exit 1
}

[[ $# -ge 1 && $# -le 2 ]] || usage

CHECK=0
VERSION=""
case "$1" in
    --check)
        CHECK=1
        [[ $# -ge 2 ]] && VERSION="$2"
        ;;
    -h|--help) usage ;;
    *) VERSION="$1" ;;
esac

[[ -f "$PROJECT" ]] || { echo "❌ 找不到 $PROJECT"; exit 1; }

# 读出 pbxproj 里全部 MARKETING_VERSION（应为 4 处：iOS / macOS target × Debug / Release）
read_versions() {
    awk -F'= ' '/MARKETING_VERSION = / { gsub(/;| /, "", $2); print $2 }' "$PROJECT"
}

versions=$(read_versions)
count=$(printf '%s\n' "$versions" | wc -l | tr -d ' ')
current=$(printf '%s\n' "$versions" | head -n 1)
if [[ "$(printf '%s\n' "$versions" | sort -u | wc -l | tr -d ' ')" != 1 ]]; then
    echo "❌ MARKETING_VERSION $count 处不一致："
    printf '%s\n' "$versions"
    exit 1
fi

if [[ $CHECK -eq 1 ]]; then
    if [[ -n "$VERSION" && "$current" != "$VERSION" ]]; then
        echo "❌ MARKETING_VERSION = ${current}，期望 ${VERSION}"
        exit 1
    fi
    echo "✅ MARKETING_VERSION = ${current}（${count} 处一致）"
    exit 0
fi

# 设置模式
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "❌ 版本号格式应为 X.Y 或 X.Y.Z：${VERSION}"; exit 1; }
if [[ "$current" == "$VERSION" ]]; then
    echo "MARKETING_VERSION 已是 ${VERSION}，无需修改"
    exit 0
fi
esc=$(printf '%s' "$current" | sed 's/\./\\./g')
sed -i '' "s/MARKETING_VERSION = ${esc};/MARKETING_VERSION = ${VERSION};/g" "$PROJECT"
after=$(read_versions)
if [[ "$(printf '%s\n' "$after" | sort -u | wc -l | tr -d ' ')" != 1 || "$(printf '%s\n' "$after" | head -n 1)" != "$VERSION" ]]; then
    echo "❌ 修改后校验失败，请检查 $PROJECT"
    exit 1
fi
echo "✅ MARKETING_VERSION：${current} → ${VERSION}（${count} 处）"
