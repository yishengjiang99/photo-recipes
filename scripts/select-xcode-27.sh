#!/bin/bash
# Select a stable Xcode 27 toolchain and fail if the iOS 27 SDK is missing.
# GitHub-hosted macos-15 / macos-26 / macos-latest images do not ship Xcode 27;
# only the xcode-27 runner image does. Never fall back to an older Xcode.
set -euo pipefail

selected=""
# Newest stable first. Skip Release Candidate apps (Xcode_27.3 is an RC on the
# 2026-12-16 xcode-27 image). Do not consider Xcode 26 or older.
for app in \
  /Applications/Xcode_27.2.app \
  /Applications/Xcode_27.1.app \
  /Applications/Xcode_27.0.app \
  /Applications/Xcode_27.app \
  /Applications/Xcode.app
do
  if [[ -d "$app" ]]; then
    selected="$app"
    break
  fi
done

if [[ -z "$selected" ]]; then
  echo "::error::Xcode 27 was not found under /Applications. Use the xcode-27 runner; refusing to fall back to an older SDK."
  ls /Applications 2>/dev/null | grep -i Xcode || true
  exit 1
fi

sudo xcode-select -s "$selected"
echo "Selected $selected"
xcodebuild -version
echo "iphoneos SDK: $(xcrun --sdk iphoneos --show-sdk-version) ($(xcrun --sdk iphoneos --show-sdk-path))"
echo "iphonesimulator SDK: $(xcrun --sdk iphonesimulator --show-sdk-version) ($(xcrun --sdk iphonesimulator --show-sdk-path))"

xcode_version="$(xcodebuild -version | awk '/^Xcode / { print $2 }')"
ios_sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
sim_sdk="$(xcrun --sdk iphonesimulator --show-sdk-version)"

if [[ ! "$xcode_version" =~ ^27\. ]]; then
  echo "::error::Expected Xcode 27.x, got '${xcode_version}' from ${selected}."
  exit 1
fi
if [[ ! "$ios_sdk" =~ ^27\. ]]; then
  echo "::error::Expected iOS 27 SDK, got iphoneos '${ios_sdk}'."
  exit 1
fi
if [[ ! "$sim_sdk" =~ ^27\. ]]; then
  echo "::error::Expected iOS 27 simulator SDK, got iphonesimulator '${sim_sdk}'."
  exit 1
fi

echo "Xcode ${xcode_version} with iOS SDK ${ios_sdk} is ready."
