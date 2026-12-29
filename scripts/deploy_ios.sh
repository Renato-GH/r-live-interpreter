#!/usr/bin/env bash
# 默认构建并覆盖安装，--install-only 安装既有的 Debug 真机产物。
set -euo pipefail

case "${1:-}" in
    ''|--install-only) ;;
    *) echo "用法：$0 [--install-only]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "用法：$0 [--install-only]" >&2
    exit 2
fi
if [[ ! ${IOS_DEVICE_UDID:-} =~ ^([[:xdigit:]]{8}-[[:xdigit:]]{16}|[[:xdigit:]]{40})$ ]]; then
    echo '请通过 IOS_DEVICE_UDID 指定真机 UDID。' >&2
    exit 1
fi

cd "$(dirname "${BASH_SOURCE[0]}")/.."
scheme=R-RealtimeInterpreteriOS
derived_data=build
app="$derived_data/Build/Products/Debug-iphoneos/$scheme.app"

if [[ ${1:-} != --install-only ]]; then
    # 构建号 = commit 数，能看出装的是哪个提交
    xcodebuild build -project R_RealtimeInterpreter.xcodeproj -scheme "$scheme" \
        -configuration Debug -destination "platform=iOS,id=$IOS_DEVICE_UDID" \
        -derivedDataPath "$derived_data" -allowProvisioningUpdates -jobs 1 \
        CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" </dev/null
fi

expires=$(security cms -D -i "$app/embedded.mobileprovision" |
    plutil -extract ExpirationDate raw -expect date -)
xcrun devicectl device install app --device "$IOS_DEVICE_UDID" "$app" </dev/null
printf 'EXPIRES=%s\n' "$expires"
