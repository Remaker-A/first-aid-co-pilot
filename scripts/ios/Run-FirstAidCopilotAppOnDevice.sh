#!/bin/zsh
set -euo pipefail

# Builds, installs, and launches the First Aid Copilot app on a physical iPhone.
#
# Sibling of Run-GemmaRunnerOnDevice.sh, which does the same for the standalone
# Gemma feasibility harness.
#
# Required: DEVELOPMENT_TEAM from an Apple ID configured in Xcode and DEVICE_ID from xcrun devicectl list devices.
#
# Optional:
#   SELF_TEST=1  launch with --self-test, which replays the scripted scenario and
#                exits instead of showing UI. This environment has no UI-automation
#                tooling (no idb, no accessibility-granted osascript), so the
#                self-test is the only way to exercise the real pipeline end to end.
#   NLU=1        launch with --nlu, turning on the on-device Gemma NLU pass.
#                Requires the model to have been pushed at least once (below).
#                Without it the app is byte-for-byte the deterministic build.
#   OPEN_QUESTION=1
#                launch with --open-question, independently enabling the
#                controlled open-question supplement without NLU write-back.
#   GEMMA_DEMO=1 build the installable GemmaDemo configuration. All four Gemma
#                seams stay enabled when the app is opened later from its icon;
#                no launch argument is required.
#   HANDOVER_NARRATIVE=1 independently enable the S9 narrative seam.
#   GEMMA_NLU_SUITE=1 run the 140-case staged NLU suite and stream NDJSON.
#   GEMMA_MODEL_FILE
#                push a .litertlm model into the app's data container before
#                launching. Sideloaded rather than bundled on purpose: the model
#                is ~2.4 GB, so bundling it would make every build and every
#                reinstall move that much, and the free-provisioning certificate
#                expires weekly. `ModelStore.importedModelURL` scans
#                `Library/Application Support/Models` and then Application
#                Support itself, so seeding the root works and needs no
#                pre-existing directory. Push once; it survives reinstalls of
#                the same bundle id.
#
#                The destination is the **full file path**, not a directory.
#                `devicectl device copy to` does not create intermediate
#                directories: pointing it at `…/Application Support/Models` on a
#                container that has no `Models/` yet writes a 2.4 GB *file*
#                literally named `Models`, which `isUsableModel` then rejects for
#                having no `.litertlm` extension — a silent
#                `model_not_found` that looks exactly like never having pushed at
#                all, and which also blocks `Models/` from ever becoming a
#                directory. Only an uninstall clears it.
#                Typical: GEMMA_MODEL_FILE=models/gemma/gemma-4-E2B-it-litert-lm/gemma-4-E2B-it.litertlm

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
project="$repo_root/ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj"
derived_data="$repo_root/ios/FirstAidCopilotApp/.derived-data"
device_id="${DEVICE_ID:?Set DEVICE_ID to the target iPhone identifier from xcrun devicectl list devices}"
configuration="Debug"
if [[ -n "${GEMMA_DEMO:-}" ]]; then
  configuration="GemmaDemo"
fi
bundle_id="com.firstaidcopilot.app"
if [[ "$configuration" == "GemmaDemo" ]]; then
  bundle_id="com.firstaidcopilot.app.gemmademo"
fi

if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  print -u2 "Set DEVELOPMENT_TEAM to the Apple signing team identifier configured in Xcode."
  exit 2
fi

# Keep the knowledge/*.json copy inside FirstAidCore current before building, for
# the same reason swiftTest.sh does it: a stale copy would ship yesterday's
# protocol tables to the device while the tests pass against today's.
"$repo_root/scripts/ios/syncSharedAssets.sh" --quiet

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild \
  -project "$project" \
  -scheme FirstAidCopilotApp \
  -configuration "$configuration" \
  -destination "platform=iOS,id=$device_id" \
  -derivedDataPath "$derived_data" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates \
  build

app="$derived_data/Build/Products/$configuration-iphoneos/FirstAidCopilotApp.app"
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
  print "Pushing $(basename "$GEMMA_MODEL_FILE") into the app container (this takes a while)…"
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun devicectl device copy to \
    --device "$device_id" \
    --domain-type appDataContainer \
    --domain-identifier "$bundle_id" \
    --source "$GEMMA_MODEL_FILE" \
    --destination "Library/Application Support/$(basename "$GEMMA_MODEL_FILE")"
fi

launch_flags=()
app_args=()
if [[ -n "${NLU:-}" ]]; then
  app_args+=(--nlu)
fi
if [[ -n "${OPEN_QUESTION:-}" ]]; then
  app_args+=(--open-question)
fi
if [[ -n "${HANDOVER_NARRATIVE:-}" ]]; then
  app_args+=(--handover-narrative)
fi
if [[ -n "${GEMMA_NLU_SUITE:-}" ]]; then
  launch_flags+=(--console)
  app_args+=(--self-test --gemma-nlu-suite)
fi
if [[ -n "${SELF_TEST:-}" ]]; then
  # Two different positions, and they are not interchangeable. `devicectl`'s own
  # flags go *before* the bundle identifier; everything after it is forwarded to
  # the app. Passing `--console -- --self-test` before the identifier makes
  # devicectl read `--self-test` as the bundle id and fail with "The requested
  # application --self-test is not installed".
  if [[ " ${launch_flags[*]} " != *" --console "* ]]; then
    launch_flags+=(--console)
  fi
  app_args+=(--self-test)
fi

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcrun devicectl device process launch \
  --device "$device_id" \
  --terminate-existing \
  "${launch_flags[@]}" \
  "$bundle_id" \
  "${app_args[@]}"
