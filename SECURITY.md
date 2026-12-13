# Security Policy

## Supported versions

Security fixes are applied to the latest release line.

| Version | Supported |
| --- | --- |
| 0.4.x | Yes |
| < 0.4 | No |

## Reporting a vulnerability

Please do **not** open a public GitHub issue for a vulnerability.

Use GitHub's private vulnerability reporting for this repository when available, or contact the maintainer through the GitHub account [`yakushevhk`](https://github.com/yakushevhk) and include:

- affected version and macOS version;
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
- The browser extension communicates only with localhost.
- SwiftLoad has no telemetry or analytics SDK.
- Prebuilt artifacts are ad-hoc signed and not notarized; verify release hashes and preferably build from source if you require a stricter supply chain.
