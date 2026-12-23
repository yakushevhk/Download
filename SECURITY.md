# Security Policy

## Supported versions

Security fixes are applied to the latest release line.

| Release line | Supported |
| --- | --- |
| SwiftLoad for macOS 0.7.x | Yes |
| SwiftLoad CrossPlatform 0.2.x | Yes |
| Older release lines | No |

## Reporting a vulnerability

Please do **not** open a public GitHub issue for a vulnerability.

Use [GitHub private vulnerability reporting](https://github.com/yakushevhk/Download/security/advisories/new) for this repository, or contact the maintainer through the GitHub account [`yakushevhk`](https://github.com/yakushevhk) and include:

- affected client/version and operating system version;
- reproduction steps or proof of concept;
- impact and attack surface;
- whether the report may be credited after remediation.

You should receive an acknowledgement within a reasonable time. Please allow time for a fix before public disclosure.

## Security-sensitive areas

Reports are especially welcome for:

- localhost API authentication or cross-site request forgery;
- browser-extension privilege boundaries;
- command injection in external-tool invocation;
- path traversal in download filenames, website copying or torrent file selection;
- unsafe handling of redirects, proxies, custom headers or credentials;
- WebTorrent streaming server isolation;
- malicious archive/path behavior in packaging scripts.

## Hardening notes

- The control API is intended to bind only to `127.0.0.1`.
- The control API and media streaming server do not send permissive CORS headers. Protected control endpoints also require a custom client header, so unrelated websites cannot use simple browser requests as a confused deputy. The bundled extension sends that header and relies on its localhost host permission instead.
- The browser extension communicates only with localhost.
- curl and yt-dlp proxies/custom headers are supplied through stdin configuration rather than process arguments. Aria2 fallback options and URLs themselves can still be visible in local process listings, so users on shared machines should avoid embedding credentials in download URLs.
- SwiftLoad has no telemetry or analytics SDK.
- The cross-platform embedded preview disables JavaScript and does not browser-render downloaded HTML; such files are shown as source/text instead. Media and PDF rendering still depends on the platform WebView and codec stack.
- Prebuilt artifacts are ad-hoc signed and not notarized; verify release hashes and preferably build from source if you require a stricter supply chain. WebTorrent archive regeneration verifies project-pinned SHA-256 hashes for downloaded `node-datachannel` prebuilt binaries before packaging them.
- `npm audit` can currently report the upstream `ip` advisory through `bittorrent-tracker`. SwiftLoad uses WebTorrent as a client and does not run the bundled tracker-server code path where that dependency is used; re-check this transitive advisory whenever refreshing the vendored WebTorrent archive.
- Dependency scanning can also report the upstream `glib` `VariantStrIter` unsoundness through the Linux GTK 0.18 stack currently required by `gpui-webview`/`wry`. No direct `VariantStrIter` use exists in SwiftLoad code; upgrade the whole WebView/GTK dependency line together when `gpui-webview` supports the fixed GTK/glib series rather than patching one crate out of alignment.
