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

## List downloads

```sh
curl -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads
```

Returns the serialized download list used by the browser extension and integrations. Fields can evolve with app versions; consumers should ignore unknown fields. Values in `customHeaders` are redacted as `•••` so cookies and tokens are not exposed back through the API.

## Control a download

Replace `<uuid>` with the identifier returned by add/list.

```sh
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/pause
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/resume
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/cancel
curl -X POST -H 'X-SwiftLoad-Client: swiftload-macos' http://127.0.0.1:46123/downloads/<uuid>/restart
```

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
