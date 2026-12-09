#!/usr/bin/env bash
#
# Run the FirstAidCore test suite.
#
# Why this wrapper exists
# ----------------------
# The plan requires that core logic tests run on macOS with no Xcode, no
# simulator and no code signing -- so that a free-provisioning certificate
# expiring every 7 days never blocks correctness work.
#
# Command Line Tools ships the swift-testing framework but does NOT put it on
# the default search path, and does not ship XCTest at all. Four extra flags
# make `swift test` work:
#
#   -F <frameworks>          find Testing.swiftmodule at compile time
#   -Xlinker -F <frameworks> link against Testing.framework
#   -rpath <frameworks>      load Testing.framework at runtime
#   -rpath <usr/lib>         load lib_TestingInterop.dylib, which
#                            Testing.framework itself depends on
#
# When a full Xcode is installed, `swift test` works without any of this; the
# flags stay harmless, so this script is correct in both environments. That
# means CI and a developer laptop run the identical command.
#
# Usage:
#   scripts/ios/swiftTest.sh                    # run everything
#   scripts/ios/swiftTest.sh --filter Knowledge # forward args to swift test
#   FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh
#   FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh
#
# FIRSTAID_PACKAGE selects which package to test, defaulting to FirstAidCore.
# The app layer (FirstAidLive) and the on-device Gemma stack (GemmaRunner) need
# the identical framework search-path flags, and duplicating this script to get
# them would mean several copies of the Command Line Tools workaround above
# drifting apart.
#
# GemmaRunner lives at ios/GemmaRunner rather than ios/Packages/GemmaRunner --
# it predates the packages directory -- hence the lookup over two roots instead
# of one path template.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PACKAGE_NAME="${FIRSTAID_PACKAGE:-FirstAidCore}"

PACKAGE_DIR=""
for CANDIDATE in "$REPO_ROOT/ios/Packages/$PACKAGE_NAME" "$REPO_ROOT/ios/$PACKAGE_NAME"; do
  if [[ -f "$CANDIDATE/Package.swift" ]]; then
    PACKAGE_DIR="$CANDIDATE"
    break
  fi
done

if [[ -z "$PACKAGE_DIR" ]]; then
  echo "error: package '$PACKAGE_NAME' not found under ios/Packages/ or ios/" >&2
  exit 1
fi

# Resolve the active developer dir rather than hardcoding a CLT path, so this
# keeps working after `xcode-select -s /Applications/Xcode.app/...`.
#
# Honour an inherited DEVELOPER_DIR first, so a caller can pin a toolchain
# explicitly. No package needs that any more: every test target across all three
# packages is swift-testing, which Command Line Tools does ship. Keep it
# swift-testing-only -- a single XCTest file anywhere in a package forces the
# whole package onto Xcode, because SwiftPM compiles every test target regardless
# of `--filter`, so the run dies at compile time before any test executes,
# including the swift-testing ones. One file costs the package its CLT-fast
# property; `--filter` cannot buy it back.
DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
export DEVELOPER_DIR
FRAMEWORKS="$DEVELOPER_DIR/Library/Developer/Frameworks"
INTEROP_LIB="$DEVELOPER_DIR/Library/Developer/usr/lib"

SWIFT_FLAGS=()
if [[ -d "$FRAMEWORKS" ]]; then
  SWIFT_FLAGS+=(
    -Xswiftc -F -Xswiftc "$FRAMEWORKS"
    -Xlinker -F -Xlinker "$FRAMEWORKS"
    -Xlinker -rpath -Xlinker "$FRAMEWORKS"
  )
fi
if [[ -d "$INTEROP_LIB" ]]; then
  SWIFT_FLAGS+=(-Xlinker -rpath -Xlinker "$INTEROP_LIB")
fi

# Keep shared assets current. A stale knowledge/ copy inside the package would
# make tests pass against yesterday's protocol tables.
"$REPO_ROOT/scripts/ios/syncSharedAssets.sh" --quiet

cd "$PACKAGE_DIR"
# `${arr[@]+"${arr[@]}"}` rather than `"${arr[@]}"`: under `set -u`, bash 3.2 --
# which is what /bin/bash still is on macOS -- treats an empty array expansion as
# an unbound variable and aborts. Both flag groups are conditional, so an
# environment where neither path exists (a full Xcode, whose frameworks live
# elsewhere) leaves the array empty and the script would die before running a
# single test.
exec swift test ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} "$@"
