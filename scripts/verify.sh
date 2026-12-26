#!/usr/bin/env bash
set -euo pipefail

PROJECT_PATH="${PROJECT_PATH:-R_RealtimeInterpreter.xcodeproj}"
MAC_SCHEME="${MAC_SCHEME:-R-RealtimeInterpreterMac}"
IOS_SCHEME="${IOS_SCHEME:-R-RealtimeInterpreteriOS}"
CONFIGURATION="${CONFIGURATION:-Debug}"
MAC_APP_PROCESS_NAME="${MAC_APP_PROCESS_NAME:-R-RealtimeInterpreterMac}"

echo "==> Stopping existing macOS app process: ${MAC_APP_PROCESS_NAME}"
pkill -x "${MAC_APP_PROCESS_NAME}" >/dev/null 2>&1 || true

echo "==> Resolving Swift packages"
xcodebuild -resolvePackageDependencies \
  -quiet \
  -project "${PROJECT_PATH}"

echo "==> Building (macOS) scheme=${MAC_SCHEME} configuration=${CONFIGURATION}"
xcodebuild build \
  -quiet \
  -project "${PROJECT_PATH}" \
  -scheme "${MAC_SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination "generic/platform=macOS" \
  CODE_SIGNING_ALLOWED=NO

echo "==> Building (iOS Simulator) scheme=${IOS_SCHEME} configuration=${CONFIGURATION}"
xcodebuild build \
  -quiet \
  -project "${PROJECT_PATH}" \
  -scheme "${IOS_SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -sdk iphonesimulator \
  CODE_SIGNING_ALLOWED=NO

echo "==> OK"
