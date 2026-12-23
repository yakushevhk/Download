# Cross-platform client documentation

The alternative GPUI/Rust client lives in [`CrossPlatform/`](../../CrossPlatform/README.md). It targets macOS, Windows and Linux while the Swift/SwiftUI application remains the primary macOS implementation.

## Documentation map

- [CrossPlatform README](../../CrossPlatform/README.md) — features, screenshots, build, packaging, API and shortcuts
- [GPUI design direction](../crossplatform-design.md) — how GPUI Kit and Spotifast UX principles map to the client
- [Root README](../../README.md) — primary Swift client, download links and feature gallery
- [API reference](../api.md) — connector API concepts shared by both clients
- [Architecture](../architecture.md) — primary Swift architecture; the Rust workspace has its own crate layout documented in its README

## Repository layout

```text
CrossPlatform/
  crates/core/   portable engine, persistence, queueing and API
  crates/app/    GPUI desktop interface
  scripts/       build, test and native package scripts
Resources/WebTorrentBridge/
  shared WebTorrent helper used by both implementations
```

## Verification expectations

Before publishing changes to the cross-platform client, run:

```bash
cd CrossPlatform
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
./scripts/package.sh
```

CI runs formatting, Clippy and Rust tests on Ubuntu 22.04, then builds native packages on macOS, Ubuntu 22.04 and Windows runners. The manual runtime-smoke workflow verifies published artifact SHA-256 hashes, then checks Linux artifacts on both the Ubuntu 22.04 compatibility baseline and the current Ubuntu runner plus the Windows artifact on Windows.
