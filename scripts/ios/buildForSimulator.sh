#!/usr/bin/env bash
#
# Type-check the whole package against the iOS SDK.
#
# Why this exists alongside swiftTest.sh
# --------------------------------------
# `swift build` on macOS compiles every `#if os(iOS)` body away, so it reports
# success on a UI target it never looked at -- the SwiftUI half of this package
# is invisible to it. That makes a green macOS build actively misleading: it is
# the state you are in right after writing a screen full of type errors.
#
# This cross-compiles to the simulator triple instead, which is the cheapest way
# to actually type-check the iOS-only sources.
#
# The `-Xcc` flags are not redundant with the `-Xswiftc` ones. `-Xswiftc -sdk`
# retargets Swift itself, but the ClangImporter keeps its own header search
# paths, so it goes on resolving AVFoundation and friends out of MacOSX.sdk and
# the build dies on `could not build Objective-C module 'AVFAudio'` -- an error
# that names Apple's headers and none of this project's files, which makes it
# look like an SDK installation problem rather than a missing flag. Passing
# `-isysroot` and `-target` through to clang as well is what fixes it.
#
# Separate build path from the macOS one so the two do not invalidate each
# other's module cache on every switch.
#
# Usage:
#   scripts/ios/buildForSimulator.sh                    # FirstAidLive
#   FIRSTAID_PACKAGE=FirstAidCore scripts/ios/buildForSimulator.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PACKAGE_NAME="${FIRSTAID_PACKAGE:-FirstAidLive}"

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

XCODE_DEV="/Applications/Xcode.app/Contents/Developer"
if [[ ! -d "$XCODE_DEV" ]]; then
  echo "error: full Xcode required at $XCODE_DEV (Command Line Tools cannot build for iOS)" >&2
  exit 1
fi

SDK="$XCODE_DEV/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"
if [[ ! -d "$SDK" ]]; then
  echo "error: iPhoneSimulator SDK not found at $SDK" >&2
  exit 1
fi

# Deployment target matches Package.swift's `.iOS(.v17)`.
TRIPLE="arm64-apple-ios17.0-simulator"

cd "$PACKAGE_DIR"
exec swift build \
  --build-path .build-ios \
  -Xswiftc -target -Xswiftc "$TRIPLE" \
  -Xswiftc -sdk -Xswiftc "$SDK" \
  -Xcc -isysroot -Xcc "$SDK" \
  -Xcc -target -Xcc "$TRIPLE" \
  "$@"
