# Local HTTP API

SwiftLoad exposes a small automation API bound to localhost only.

- Host: `127.0.0.1`
- Default port: `46123`
- Transport: plain HTTP on loopback
- Browser access: no permissive CORS; the bundled extension uses browser extension host permissions
- Protected endpoints require `X-SwiftLoad-Client: swiftload-macos` as a CSRF guard; this header is not authentication for local processes

Do not expose this port through a proxy or network tunnel without adding authentication.

## Health

```sh
curl http://127.0.0.1:46123/ping
```

```json
{"ok":true,"service":"SwiftLoad"}
```

The cross-platform client uses the same health endpoint but returns implementation metadata instead, for example:

```json
{"ok":true,"version":"0.2.3","app":"swiftload-crossplatform"}
```

Clients should treat every successful response with `"ok":true` as healthy and ignore unknown fields.

## Add a download

```sh
curl -X POST http://127.0.0.1:46123/downloads \
  -H 'Content-Type: application/json' \
  -H 'X-SwiftLoad-Client: swiftload-macos' \
  -d '{
    "url":"https://example.com/file.zip",
    "fileName":"file.zip",
    "category":"Other",
    "parts":8,
    "checksumSHA256":"optional-sha256",
    "referrer":"https://example.com/page",
    "speedLimitBytesPerSecond":524288,
    "headers":{"X-Example-Auth":"token"}
  }'
```

Required:

- `url` — HTTP/HTTPS/FTP/magnet/video URL accepted by the application.

Optional:

- `fileName`
- `category`
- `parts` — requested number of HTTP range parts, clamped by application settings
- `checksumSHA256`
- `referrer`
- `speedLimitBytesPerSecond`
- `headers` — object of extra HTTP headers forwarded to native HTTP downloads and `yt-dlp` video extraction/downloading; useful for cookie-protected sites

Response:

```json
{"ok":true,"id":"3D7D6A8C-..."}
```

Duplicate behavior is implementation-specific: the cross-platform client returns HTTP 409 for an exact duplicate URL, while the primary macOS client can contain duplicate entries. The bundled browser extension checks the list first and skips duplicates itself, so extension behavior is consistent across both clients.

## List downloads

```sh
curl -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads
```

Returns the serialized download list used by the browser extension and integrations. Fields can evolve with app versions; consumers should ignore unknown fields. Per-download header values are redacted as `•••` so cookies and tokens are not exposed back through the API (`customHeaders` in the primary client and `headers` in the cross-platform client).

## Control a download

Replace `<uuid>` with the identifier returned by add/list.

```sh
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/pause
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/resume
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/cancel
```

Restart/retry naming differs by implementation:

- primary macOS client: `POST /downloads/<uuid>/restart`;
- cross-platform client: `POST /downloads/<uuid>/retry`.

Both pause, resume and cancel endpoints are common to the two clients.

Successful response:

```json
{"ok":true}
```

## Resolve a streaming URL

```sh
curl -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/stream
```

For a torrent/video download that is ready to stream, returns a local or direct playback URL:

```json
{"ok":true,"url":"http://127.0.0.1:.../webtorrent/..."}
```

Returns 404 while the stream is not ready.

## Cross-platform extension endpoints

The Rust/GPUI client additionally exposes:

```text
GET    /downloads/<uuid>
DELETE /downloads/<uuid>
POST   /downloads/<uuid>/speed     {"bytesPerSecond": 0}
POST   /downloads/<uuid>/priority  {"priority": 0}
POST   /downloads/<uuid>/url       {"url": "https://example.com/replacement"}
POST   /downloads/<uuid>/files     {"index": 0, "selected": false}
```

A zero or omitted `bytesPerSecond` clears that download's speed limit. The `/url` endpoint replaces an expired HTTP link and preserves compatible partial progress; `/files` changes selective torrent-file inclusion. These endpoints are not currently implemented by the primary macOS API.

## Statistics

```sh
curl -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/stats
```

Returns persistent traffic state and live aggregate information used by the browser extension, including speeds and peer/connection counters when available.

## Diagnostics

```sh
curl -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/diagnostics
```

Runs or returns network diagnostics used by the in-app/browser speed-test views. Exact fields may evolve; treat the payload as diagnostic data rather than a stable schema.

## swiftloadctl

The cross-platform package includes `swiftloadctl`, a small command-line client for this API. It is intended for scripting and terminal-first control of an already running app:

```sh
swiftloadctl ping
swiftloadctl add https://example.com/file.zip
swiftloadctl list --json
swiftloadctl pause 3d7d6a8c
swiftloadctl get 3d7d6a8c
swiftloadctl files 3d7d6a8c
swiftloadctl file 3d7d6a8c 0 off
swiftloadctl speed 3d7d6a8c 1.5M
swiftloadctl pause-all
swiftloadctl stats
```

The CLI accepts full UUIDs or unique prefixes, expands the same numeric batch patterns as the desktop paste/add flow (for example `file[001-100].zip`), uses port `46123` by default, and honors `--port` or `SWIFTLOAD_PORT`. Speed limits accept bytes per second or binary `K`/`M`/`G` suffixes. `files` and `file` expose selective torrent-file inspection and inclusion control. It does not replace the desktop app: the app must already be running because the CLI is a thin universal controller rather than a second download backend.

## Error format

Errors use JSON with an `error` string:

```json
{"error":"valid url is required"}
```

## Security notes

- The server must remain bound to loopback.
- Treat every local process as trusted enough to control downloads.
- The API intentionally omits permissive CORS headers and requires the custom client header on protected endpoints so random websites cannot control it with simple browser requests; this is not authentication for non-browser local clients.
- Do not put credentials in URLs stored in SwiftLoad if other local users/processes should not see them.
