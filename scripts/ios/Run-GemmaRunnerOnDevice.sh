#!/bin/zsh
set -euo pipefail

# Builds, installs, seeds, and launches the standalone iPhone Gemma harness.
# Required: DEVELOPMENT_TEAM from an Apple ID configured in Xcode and DEVICE_ID from xcrun devicectl list devices.
# Optional: GEMMA_MODEL_FILE pointing to the licensed .litertlm weights.

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
project="$repo_root/ios/GemmaRunner/GemmaRunner.xcodeproj"
derived_data="$repo_root/ios/GemmaRunner/.derived-data"
device_id="${DEVICE_ID:?Set DEVICE_ID to the target iPhone identifier from xcrun devicectl list devices}"
bundle_id="com.firstaidcopilot.gemmarunner"

if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  print -u2 "Set DEVELOPMENT_TEAM to the Apple signing team identifier configured in Xcode."
  exit 2
fi

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild \
  -project "$project" \
  -scheme GemmaRunner \
  -configuration Debug \
  -destination "platform=iOS,id=$device_id" \
  -derivedDataPath "$derived_data" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates \
  build

app="$derived_data/Build/Products/Debug-iphoneos/GemmaRunner.app"
if [[ ! -d "$app" ]]; then
  print -u2 "Expected built app at $app"
  exit 3
fi

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcrun devicectl device install app --device "$device_id" "$app"

if [[ -n "${GEMMA_MODEL_FILE:-}" ]]; then
  if [[ ! -f "$GEMMA_MODEL_FILE" || "${GEMMA_MODEL_FILE:e:l}" != "litertlm" ]]; then
    print -u2 "GEMMA_MODEL_FILE must point to a .litertlm file."
    exit 4
  fi
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun devicectl device copy to \
    --device "$device_id" \
    --domain-type appDataContainer \
    --domain-identifier "$bundle_id" \
    --source "$GEMMA_MODEL_FILE" \
    --destination "Library/Application Support/Models"
fi

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcrun devicectl device process launch \
  --device "$device_id" \
  --terminate-existing \
  "$bundle_id"
