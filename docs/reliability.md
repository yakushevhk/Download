# Reliability and interruption behavior

SwiftLoad keeps download state on disk and updates it while downloads progress. This page defines what the application is expected to do when downloads are paused, canceled, removed or interrupted.

## Pause and resume

- Native HTTP/HTTPS downloads write each byte-range segment to a temporary file.
- **Pause** stops the active connections and preserves those segment files.
- **Resume** validates the persisted cursor and partial-file length for every segment, discards untrusted excess bytes, restarts missing segment files and sends a new `Range` request from the trusted offset.
- Servers must return the exact requested `Content-Range`; mismatches and premature EOF for a known size are treated as errors rather than valid data.
- When all segments are complete, SwiftLoad validates their sizes and total merged byte count, merges them into the final file and optionally verifies SHA-256 before publishing the output.

## App quit or crash

- Download state is persisted in Application Support.
- On the next launch, incomplete active downloads are normalized to a safe resumable state instead of being treated as completed.
- Resuming continues from the temporary segment data still present in the cache.

## Network interruption

- Temporary network failures are retried automatically with exponential backoff. The retry count is configurable from 0 to 20 in **Settings → Network → HTTP** and defaults to 8, covering roughly a minute of intermittent connectivity at the default value.
- Permanent HTTP failures such as `401`, `403`, `404`, `410` and `416` do not enter a retry loop.
- If automatic retries are exhausted, the download becomes **failed**, but partial segment data is preserved. Use **Resume**/`⌘R` after the network or server is available again.

## Expired or replaced links

Use **Update link…** from the context menu, the details panel, or `⌘L` to replace an expired HTTP/HTTPS URL.

- If the replacement file has the same size and the server supports ranges, existing partial segments are reused.
- If the size differs or range support is unavailable, partial data is discarded and the download starts cleanly from zero.
- Always make sure the replacement URL points to the same file/content; identical byte size alone does not prove identical content unless SHA-256 is also configured.

## Cancel versus remove

- **Pause** means “keep partial data for later”.
- **Cancel** is terminal for the current attempt: active connections stop and temporary segment files are removed so they do not leak disk space. The download entry remains in the list as canceled.
- **Remove** deletes the list entry and temporary segment data. The completed output file is deleted only when the explicit delete-file action/option is used.

## Disk and integrity protection

- Before starting or resuming a download with a known remaining size, SwiftLoad checks available disk space.
- A server that claims range support but ignores `Range` is automatically switched to a single clean stream instead of corrupting the output.
- Optional SHA-256 verification rejects corrupted or mismatched completed files.
