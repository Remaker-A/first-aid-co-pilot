# Vendor — relocated dependencies

This directory holds binary/framework dependencies that the GemmaRunner Xcode
project links locally. They are **intentionally git-ignored** (large binaries)
and must be repopulated from the `/private/tmp` inspection copies before a
clean build, or rebuilt from source after a reboot wipes `/private/tmp`.

## LiteRT-LM

`LiteRT-LM/` is a local copy of Google's LiteRT-LM Swift package
(https://github.com/google-ai-edge/LiteRT-LM, Apache-2.0). It contains:

- `Package.swift` — the SPM manifest (unmodified). The binary target path
  `CLiteRTLM.xcframework` is **relative to the package root**, so the package
  is self-contained once the xcframework sits next to it.
- `swift/` — the Swift wrapper sources (`Engine`, `Conversation`, `Config`,
  `Message`, `Benchmark`, …).
- `CLiteRTLM.xcframework` — the **real, de-symlinked** binary (82 MB,
  `ios-arm64` + `ios-arm64-simulator` slices). Git-ignored.

### Repopulate after a reboot (`/private/tmp` is wiped on reboot)

```sh
cd ios/GemmaRunner
mkdir -p Vendor/LiteRT-LM
cp /private/tmp/firstaid-litert-lm-inspect/Package.swift Vendor/LiteRT-LM/Package.swift
cp -R /private/tmp/firstaid-litert-lm-inspect/swift Vendor/LiteRT-LM/swift
ditto /private/tmp/litert-lm-ios-binary/CLiteRTLM.xcframework \
      Vendor/LiteRT-LM/CLiteRTLM.xcframework
```

If the `/private/tmp` copies are gone (post-reboot and not rebuilt), rebuild
them from the LiteRT-LM repo per that project's iOS build instructions, then
copy as above. The committed `project.pbxproj` references this package by the
repo-relative path `Vendor/LiteRT-LM`, so no Xcode project edit is needed once
the files are in place.

### Why the relocation was necessary

The Xcode project previously pointed its `XCLocalSwiftPackageReference` at the
absolute path `/private/tmp/firstaid-litert-lm-inspect`, and the package's
`CLiteRTLM.xcframework` was a **symlink** into `/private/tmp/litert-lm-ios-binary`.
`/private/tmp` is cleared on every macOS reboot, so one reboot would break the
build with no error message pointing at the missing dependency. Relocating
into `Vendor/LiteRT-LM` (with a real, de-symlinked xcframework) makes the
build reproducible from the repo alone.
