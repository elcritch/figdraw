#!/bin/bash
# Build the FigDraw + Siwin example with the iOS Simulator SDK and launch it.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
case "$(uname -m)" in
  arm64) cpu=arm64 ;;
  x86_64) cpu=amd64 ;;
  *) echo "Unsupported simulator architecture" >&2; exit 1 ;;
esac
app="$PWD/bin/ios-simulator/FigDraw.app"
mkdir -p "$app"
cp examples/ios/Info.plist "$app/"
minimum=$(plutil -extract MinimumOSVersion raw "$app/Info.plist")
target="$(uname -m)-apple-ios$minimum-simulator"
SDKROOT="$sdk" nim c --os:ios --cpu:"$cpu" --cc:clang --path:src \
  --passC:"-target $target" --passL:"-target $target" \
  --out:"$app/FigDraw" examples/ios/orbits.nim
codesign --force --sign - "$app"
if [[ "${1:-}" == --build-only ]]; then
  exit 0
fi

device=${1:-}
if [[ -z "$device" ]]; then
  device=$(xcrun simctl list devices available | awk '
    /iPhone/ {
      id = $(NF-1)
      gsub(/[()]/, "", id)
      if (first == "") first = id
      if (/Booted/) running = id
    }
    END { print running ? running : first }')
fi
if [[ -z "$device" ]]; then
  echo "Install an iOS runtime in Xcode and create an iPhone simulator." >&2
  exit 1
fi
xcrun simctl bootstatus "$device" -b
open "$(xcode-select -p)/Applications/Simulator.app" --args -CurrentDeviceUDID "$device"
xcrun simctl install "$device" "$app"
xcrun simctl launch --terminate-running-process "$device" "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
