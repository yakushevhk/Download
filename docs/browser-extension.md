# SwiftLoad Browser Extension

SwiftLoad Connector is a Manifest V3 browser extension that sends downloads and magnet links to the native macOS app or the cross-platform client through the localhost API.

![SwiftLoad Connector](screenshots/browser-extension.png)

## Install in Chrome, Edge or Chromium

1. Keep SwiftLoad running.
2. Open `chrome://extensions`.
3. Enable **Developer mode**.
4. Choose **Load unpacked**.
5. Select the `BrowserExtension/` directory from this repository.

The extension does not need a remote server. It talks only to `127.0.0.1`, default port `46123`.

## Features

- Context-menu action **Download with SwiftLoad** for HTTP links, magnet links, media and pages.
- Button for sending the current page or link to SwiftLoad.
- Page scanner for file/media links: candidates are shown with checkboxes and selected URLs are sent to SwiftLoad in batches. Select-all and clear-selection controls support large batches. URLs already present in SwiftLoad are skipped and reported instead of failing as duplicate additions.
- Optional interception of normal browser downloads. The browser transfer is cancelled before handoff to reduce small-file races; if SwiftLoad is unavailable, the original browser download is restarted once as a fallback.
- Interception filters by file extension, minimum file size and audio/video MIME type.
- Configurable local API port.
- Popup status, traffic statistics, active connection and torrent peer counts.
- Bulk **Pause all** and **Start all** controls.
- Badge feedback for successful or failed handoff.
- Popup colors follow the browser/system light or dark color scheme.

## Permissions and privacy

The extension uses least-privilege host access: network host permissions are limited to `127.0.0.1`/`localhost`, while `activeTab` grants temporary page access only after the user invokes the extension for the page scanner. The `downloads` permission is required for optional browser-download interception. The extension does not send browsing data to a third-party server; requests are made only to the local SwiftLoad API.

## Safari

The source is a WebExtension-compatible Manifest V3 extension. Convert it with:

```sh
xcrun safari-web-extension-converter BrowserExtension --project-location SafariExtension
```

Then open the generated Xcode project, build it and enable the extension in Safari settings. Safari packaging/signing is outside the scope of the current release artifacts.

## Troubleshooting

### Popup says the app is unavailable

- Confirm SwiftLoad is running.
- Confirm **Settings → Integrations → Local API** is enabled.
- Confirm the extension port matches the app port.
- Test manually:

```sh
curl http://127.0.0.1:46123/ping
```

### Browser downloads are not intercepted

- Open the extension popup and enable browser-download interception.
- Review extension, size and MIME filters.
- Some browser-internal downloads cannot be intercepted reliably by extensions.

### Extension appears stale after development changes

Reload it from `chrome://extensions`. Chromium may silently keep an older unpacked extension active until reload.
