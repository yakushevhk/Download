# Release Process

This document is for maintainers.

## Versioning

SwiftLoad uses simple semantic versions:

- patch — fixes and small refinements;
- minor — user-visible features;
- major — breaking architectural or compatibility changes.

The repository contains two separately versioned desktop clients:

| Client | Version source | Tag format | Current line |
| --- | --- | --- | --- |
| Native Swift macOS app | `project.yml` | `v0.7.6` | 0.7.x |
| Rust/GPUI cross-platform app | `CrossPlatform/crates/*/Cargo.toml` | `crossplatform-v0.2.3` | 0.2.x |

The tag examples below use the in-tree next cross-platform version (currently 0.2.3). Public install documentation must continue to name the newest release that is actually published until the new tag and assets exist.

For the native app update both values in `project.yml`:

```yaml
MARKETING_VERSION: "0.7.6"
CURRENT_PROJECT_VERSION: "16"
```

`CURRENT_PROJECT_VERSION` should increase monotonically. Also update `NetworkClientIdentity.defaultUserAgent` in `Sources/SwiftLoadCore/TorrentNetworkSupport.swift` so outbound app-identified requests do not advertise a stale release. For the cross-platform client keep the `version` fields in `crates/app/Cargo.toml` and `crates/core/Cargo.toml` in sync, then refresh `Cargo.lock`; the Rust default User-Agent is derived automatically from `CARGO_PKG_VERSION`.

## Release checklist

1. Update `CHANGELOG.md`.
2. Update README, installation docs and screenshots when UI, packaging or download versions changed.
3. Run the native test suite on macOS:

   ```sh
   ./scripts/test.sh
   ```

4. Run the cross-platform checks:

   ```sh
   cd CrossPlatform
   cargo fmt --all -- --check
   cargo clippy --workspace --all-targets -- -D warnings
   cargo test --workspace
   ./scripts/package.sh
   ```

5. Build native macOS release artifacts:

   ```sh
   ./scripts/package.sh
   ```

6. Validate native artifacts on macOS:

   ```sh
   hdiutil verify dist/SwiftLoad-0.7.6.dmg
   unzip -t dist/SwiftLoad-macOS.zip
   codesign --verify --deep --strict dist/SwiftLoad.app
   (cd dist && shasum -a256 -c SwiftLoad-0.7.6-SHA256SUMS.txt)
   ```

7. Mount the DMG and visually inspect icon, background, `Applications` link and window layout.
8. Launch each packaged app once and perform a smoke test; include `/ping` for the cross-platform packages.
9. Commit the release changes with a clean working tree and push `main`.
10. Wait for CI to finish successfully and download the CI-built release artifacts into a clean directory. Publish those exact artifacts rather than locally rebuilt files. Use the `swiftload-crossplatform-sha256sums` CI artifact as the combined cross-platform checksum file after confirming its three hashes match the exact downloaded Linux, macOS and Windows packages. Before tagging, verify the native checksum file, zip/tar readability, bundle versions and the packaged WebTorrent prebuild layout; do not publish artifacts that differ from the validated CI output.
11. Tag and push each client release after validating its artifacts. Use annotated tags consistently and push only the intended tags:

   ```sh
   RELEASE_COMMIT=<full-release-commit-sha>
   git tag -a crossplatform-v0.2.3 -m "SwiftLoad CrossPlatform 0.2.3" "$RELEASE_COMMIT"
   git tag -a v0.7.6 -m "SwiftLoad 0.7.6" "$RELEASE_COMMIT"
   git push origin refs/tags/crossplatform-v0.2.3 refs/tags/v0.7.6
   ```

12. Create the cross-platform GitHub Release first. When using the GitHub CLI, pass `--verify-tag --latest=false` so the secondary client cannot accidentally become the repository Latest release. Include:
    - `SwiftLoad-CrossPlatform-linux.tar.gz`;
    - `SwiftLoad-CrossPlatform-macOS.zip`;
    - `SwiftLoad-CrossPlatform-windows.zip`;
    - `SwiftLoad-CrossPlatform-0.2.3-SHA256SUMS.txt`;
    - platform/runtime caveats and Node.js 22+ notes.

13. Create the native macOS GitHub Release second. When using the GitHub CLI, pass `--verify-tag --latest=true` so the repository Latest release is explicitly the primary macOS product. Include:
    - `SwiftLoad-0.7.6.dmg`;
    - `SwiftLoad-macOS.zip`;
    - `SwiftLoad-0.7.6-SHA256SUMS.txt`;
    - SHA-256 hashes in the release notes;
    - Gatekeeper/signing caveat and external dependency notes.

14. Run the manual `Cross-platform runtime smoke` workflow against the new cross-platform tag/version.

## Hash generation

Native macOS artifacts:

```sh
(cd dist && shasum -a 256 SwiftLoad-0.7.6.dmg SwiftLoad-macOS.zip > SwiftLoad-0.7.6-SHA256SUMS.txt)
```

Cross-platform artifacts are normally hashed by CI. Each native package step also writes a sibling `.sha256` file, and the `crossplatform-checksums` job combines the three exact CI artifacts into `SwiftLoad-CrossPlatform-<version>-SHA256SUMS.txt`. The manual equivalent is:

```sh
shasum -a 256 \
  SwiftLoad-CrossPlatform-linux.tar.gz \
  SwiftLoad-CrossPlatform-macOS.zip \
  SwiftLoad-CrossPlatform-windows.zip \
  > SwiftLoad-CrossPlatform-0.2.3-SHA256SUMS.txt
```

## Signing caveat

Current public artifacts are ad-hoc signed and not notarized. If a developer certificate and notarization credentials become available, do not commit them to the repository; use local keychain or CI secrets.
