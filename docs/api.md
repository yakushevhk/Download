# Local HTTP API

SwiftLoad exposes a small automation API bound to localhost only.

- Host: `127.0.0.1`
- Default port: `46123`
- Transport: plain HTTP on loopback
- CORS: intended for the bundled browser extension and local integrations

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
  -d '{
    "url":"https://example.com/file.zip",
    "fileName":"file.zip",
    "category":"Other",
    "parts":8,
    "checksumSHA256":"optional-sha256",
    "referrer":"https://example.com/page",
    "speedLimitBytesPerSecond":524288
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

Response:

```json
{"ok":true,"id":"3D7D6A8C-..."}
```

## List downloads

```sh
curl http://127.0.0.1:46123/downloads
```

Returns the serialized download list used by the browser extension and integrations. Fields can evolve with app versions; consumers should ignore unknown fields.

## Control a download

Replace `<uuid>` with the identifier returned by add/list.

```sh
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/pause
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/resume
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/cancel
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/restart
```

Successful response:

```json
{"ok":true}
```

## Resolve a streaming URL

```sh
curl http://127.0.0.1:46123/downloads/<uuid>/stream
```

For a torrent/video download that is ready to stream, returns a local or direct playback URL:

```json
{"ok":true,"url":"http://127.0.0.1:.../webtorrent/..."}
```

Returns 404 while the stream is not ready.

## Statistics

```sh
curl http://127.0.0.1:46123/stats
```

Returns persistent traffic state and live aggregate information used by the browser extension, including speeds and peer/connection counters when available.

## Diagnostics

```sh
curl http://127.0.0.1:46123/diagnostics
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
- Browser extensions are isolated by CORS, but CORS is not authentication for non-browser local clients.
- Do not put credentials in URLs stored in SwiftLoad if other local users/processes should not see them.
