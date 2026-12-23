# SwiftLoad Connector

Manifest V3 browser extension for sending downloads, pages, media links and magnet links to the native SwiftLoad macOS app or the Rust/GPUI cross-platform client through the localhost API at `127.0.0.1:46123`.

Full documentation: [`docs/browser-extension.md`](../docs/browser-extension.md)

## Chrome / Edge / Chromium

1. Open `chrome://extensions`.
2. Enable **Developer mode**.
3. Choose **Load unpacked** and select this directory.
4. Keep SwiftLoad running.

## Features

- context-menu handoff for HTTP/magnet links, media and pages;
- page scan with checkboxes for batch sending file/media links;
- optional browser-download interception;
- filters by extension, minimum size and MIME type;
- configurable local API port;
- popup statistics and pause-all/start-all controls;
- select-all/clear-selection batch scan controls and light/dark popup colors;
- localhost-only host permissions plus temporary `activeTab` access for the user-invoked page scanner.

## Development checks

```sh
node --check BrowserExtension/popup.js
node --check BrowserExtension/background.js
node --test BrowserExtension/tests/popup.test.js
```

## Safari

```sh
xcrun safari-web-extension-converter BrowserExtension --project-location SafariExtension
```

Run the command from the repository root or adjust the input path accordingly, then build the generated Xcode project.
