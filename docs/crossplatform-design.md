# Cross-platform GPUI design direction

This document records how the Rust desktop client applies the two references requested for the cross-platform UI: [GPUI Kit](https://gpui-kit.com/) and [Spotifast](https://github.com/crmne/spotifast).

## References

### GPUI Kit

The client uses the published `gpui-kit`/`gpui-webview` 1.1.x component stack rather than copying visual mockups pixel-by-pixel. The important GPUI Kit ideas are architectural:

- real retained application state with disposable element trees;
- accessible components such as `Button`, `Input`, `Label`, `Progress`, menus and notifications;
- semantic theme tokens instead of hard-coded per-control colors;
- bundled Lucide iconography, with application-selected extra icons composed beside the default component asset bundle rather than shipping the entire 1,818-icon catalog;
- light/dark themes through one design system;
- keyboard and focus behavior built into components;
- desktop-native menus and shell integration;
- embedded WebView only where it is the right tool for media/PDF preview.

### Spotifast

Spotifast is not a GPUI application, but its desktop UX direction is relevant:

- a dense information-first main window instead of marketing-style empty space;
- immediate local control feedback while backend work continues in the background;
- a persistent bottom status/playback surface with live progress;
- keyboard-first operation and desktop shell integration;
- Lucide-style iconography paired with short text labels;
- honest platform notes rather than pretending every codec/desktop behaves the same;
- no telemetry or browser-shell application wrapper.

## SwiftLoad application of those principles

The cross-platform client intentionally keeps its monochrome identity. It does not clone Spotifast's green Spotify branding; it applies the density, immediacy and native-desktop discipline while retaining SwiftLoad's own visual system.

Implemented in the GPUI client:

- compact transfer rows with status chips, progress bars, transfer metadata and immediate row actions;
- Lucide icons on primary actions, pause/resume controls and onboarding actions;
- a detail inspector beside the queue rather than modal-only details;
- a bottom status bar with live aggregate transfer progress and throughput while downloads are active;
- light/dark monochrome semantic themes with persisted preference;
- full keyboard shortcuts for adding, searching, selection, priority, pause/resume, removal and file actions;
- native menus, context menus, drag reorder, multi-select and tray/menu-bar control;
- optimistic local actions: pressing pause/resume changes the visible state immediately while the engine applies it asynchronously;
- media preview embedded only in the detail inspector, with explicit codec/platform caveats;
- first-run empty state focused on the three real input paths: paste links, add torrent, drop files.

## Layout contract

```text
┌────────────────────────────────────────────────────────────────────┐
│ brand + aggregate state │ URL command input │ actions │ search     │
├───────────────────────────┼──────────────────────────────────────────┤
│ transfer queue            │ detail inspector or grouped settings     │
│ - status and progress     │ - metadata, speed graph, segments/pieces │
│ - dense multi-select rows │ - files, logs, preview, actions          │
├───────────────────────────┴──────────────────────────────────────────┤
│ status message │ active aggregate progress/speed │ shortcut hints   │
└────────────────────────────────────────────────────────────────────┘
```

The queue remains the source of truth. The inspector changes with selection, and settings temporarily replace the inspector rather than hiding the queue in a separate window.

## Non-goals

- No Electron/browser-shell clone of the whole application.
- No telemetry, account system or hosted control plane.
- No visual clone of Spotify/Spotifast branding.
- No migration of the primary macOS app away from Swift/SwiftUI. The GPUI client is the cross-platform alternative; the native macOS app remains Swift.

## Review checklist for future UI changes

1. Capture light and dark appearances at a normal desktop width.
2. Verify keyboard-only operation for every added action.
3. Keep rows readable at the minimum window width.
4. Use semantic theme tokens; do not introduce one-off colors unless the theme system is extended deliberately.
5. Use GPUI Kit components or documented application-owned primitives instead of ad-hoc clickable text.
6. Update screenshots and this document when visible behavior changes.
