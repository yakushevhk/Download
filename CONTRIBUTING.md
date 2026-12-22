# Contributing to SwiftLoad

Thanks for helping improve SwiftLoad.

## Ground rules

- Keep changes focused and explain user-visible behavior in the pull request.
- Follow the existing Swift/SwiftUI style and prefer small, composable changes in `SwiftLoadCore`.
- Do not commit credentials, personal download state, rendered `dist/` artifacts or DerivedData.
- Do not weaken localhost-only API isolation or introduce telemetry without explicit discussion.
- Update documentation and tests when behavior changes.

## Development setup

```sh
brew install xcodegen node aria2 yt-dlp ffmpeg
./scripts/build.sh
./scripts/test.sh
```

Node.js 22 or newer is required for WebTorrent integration tests. For the Rust/GPUI client, also see [`CrossPlatform/README.md`](CrossPlatform/README.md):

```sh
cd CrossPlatform
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

The integration suite starts local HTTP/FTP/proxy fixtures itself. Some optional tests are skipped automatically when external engines or explicit torrent E2E marker files are unavailable.

## Pull request checklist

- [ ] `./scripts/build.sh` passes.
- [ ] `./scripts/test.sh` passes on macOS, or every skip/failure is explained.
- [ ] Cross-platform Rust changes pass `cargo fmt --check`, `cargo clippy -D warnings` and `cargo test --workspace`.
- [ ] New behavior has XCTest coverage where practical.
- [ ] User-visible changes are documented in `README.md` or `docs/`.
- [ ] No secrets or machine-specific paths were added.
- [ ] Screenshots are included for UI changes.

## Commit style

Use concise imperative commit messages, for example:

```text
Add per-download bandwidth editing
Fix WebTorrent far-seek recovery
Document browser extension filters
```

## Reporting bugs

Use the bug-report issue template and include:

- operating system/version and CPU architecture (macOS, Windows or Linux, plus desktop shell where relevant);
- SwiftLoad or SwiftLoad CrossPlatform version/build;
- exact URL type (HTTP, FTP, magnet, `.torrent`, video page) if safe to share;
- reproduction steps;
- expected and actual behavior;
- logs or screenshots with private URLs/tokens removed.

## Security reports

Do not open public issues for vulnerabilities. Follow [SECURITY.md](SECURITY.md).
