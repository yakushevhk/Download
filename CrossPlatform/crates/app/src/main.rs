#![cfg_attr(target_os = "windows", windows_subsystem = "windows")]

use chrono::Utc;
use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants};
use gpui_kit::component::input::{Input, InputEvent, InputState};
use gpui_kit::component::label::Label;
use gpui_kit::component::menu::{ContextMenuExt, PopupMenuItem};
use gpui_kit::component::notification::Notification;
use gpui_kit::component::progress::Progress;
use gpui_kit::component::{ActiveTheme, Sizable, Theme, ThemeMode, WindowExt as _};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use gpui_webview::WebView;
use regex::Regex;
use smol::Timer;
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use swiftload_core::{
    AddDownloadOptions, ApiServer, DownloadItem, DownloadManager, DownloadSettings,
    DownloadSnapshot, DownloadStatus, WebsiteCopyOptions, copy_website, expand_batch_urls,
    format_bytes, format_eta, format_speed,
};
use tray_icon::menu::{
    Menu as TrayMenu, MenuEvent as TrayMenuEvent, MenuItem as TrayMenuItem, PredefinedMenuItem,
};
use tray_icon::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use uuid::Uuid;

const APP_IDENTITY_IDENTIFIER: &str = "com.yakushev.swiftload.crossplatform";
const APP_DISPLAY_NAME: &str = "SwiftLoad";
const TRAY_SHOW: &str = "swiftload-show";
const TRAY_PAUSE_ALL: &str = "swiftload-pause-all";
const TRAY_RESUME_ALL: &str = "swiftload-resume-all";
const TRAY_QUIT: &str = "swiftload-quit";

gpui_kit::assets::icon_assets!(
    SwiftLoadIcons,
    [
        ClipboardPaste,
        Globe,
        Settings,
        List,
        Pause,
        Play,
        Magnet,
        Plus
    ]
);

struct SwiftLoadAssets;

impl AssetSource for SwiftLoadAssets {
    fn load(&self, path: &str) -> gpui_kit::Result<Option<std::borrow::Cow<'static, [u8]>>> {
        if let Some(bytes) = SwiftLoadIcons.load(path)? {
            return Ok(Some(bytes));
        }
        gpui_kit::assets::Assets.load(path)
    }

    fn list(&self, path: &str) -> gpui_kit::Result<Vec<gpui_kit::SharedString>> {
        let mut paths = gpui_kit::assets::Assets.list(path)?;
        paths.extend(SwiftLoadIcons.list(path)?);
        paths.sort();
        paths.dedup();
        Ok(paths)
    }
}

actions!(
    swiftload,
    [
        AddFromClipboard,
        AddTorrentFile,
        StartSiteCopy,
        UpdateLinkFromInput,
        CopySelectedUrl,
        SelectAllVisible,
        CancelSelected,
        FocusUrlInput,
        PauseOrResumeSelected,
        PauseAll,
        ResumeAll,
        RetrySelected,
        RemoveSelected,
        ToggleSettings,
        OpenProjectWebsite,
        OpenSelected,
        RevealSelected,
        ClearCompleted,
        FocusSearch,
        MoveSelectionUp,
        MoveSelectionDown,
        ExtendSelectionUp,
        ExtendSelectionDown,
        ClearSelectionOrSearch,
        IncreasePriority,
        DecreasePriority,
        ToggleMonochromeTheme,
        Quit,
    ]
);

fn open_url(url: &str) {
    #[cfg(target_os = "macos")]
    {
        let _ = Command::new("open").arg(url).spawn();
    }
    #[cfg(target_os = "windows")]
    {
        let _ = Command::new("explorer").arg(url).spawn();
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let _ = Command::new("xdg-open").arg(url).spawn();
    }
}

fn preview_image_path(path: &std::path::Path) -> std::path::PathBuf {
    use image::{GenericImageView as _, imageops::FilterType};

    let Ok(image) = image::open(path) else {
        return path.to_path_buf();
    };
    let (width, height) = image.dimensions();
    if width >= 16 && height >= 16 {
        return path.to_path_buf();
    }

    let scale = (32_u32 / width.max(height)).max(2);
    let width = width.saturating_mul(scale).max(1);
    let height = height.saturating_mul(scale).max(1);
    let resized = image
        .resize_exact(width, height, FilterType::Nearest)
        .to_rgba8();
    let mut composited = image::RgbaImage::new(width, height);
    for y in 0..height {
        for x in 0..width {
            let checker = if ((x / 4) + (y / 4)) % 2 == 0 {
                210_u8
            } else {
                245_u8
            };
            let source = resized.get_pixel(x, y);
            let alpha = source[3] as u32;
            let blend = |channel: u8| {
                ((channel as u32 * alpha + checker as u32 * (255 - alpha) + 127) / 255) as u8
            };
            composited.put_pixel(
                x,
                y,
                image::Rgba([blend(source[0]), blend(source[1]), blend(source[2]), 255]),
            );
        }
    }

    use std::hash::{Hash as _, Hasher as _};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    path.hash(&mut hasher);
    path.metadata()
        .and_then(|metadata| metadata.modified())
        .ok()
        .hash(&mut hasher);
    let cache_dir = dirs::config_dir()
        .unwrap_or_else(std::env::temp_dir)
        .join("SwiftLoad")
        .join("image-previews");
    if std::fs::create_dir_all(&cache_dir).is_err() {
        return path.to_path_buf();
    }
    let cache_path = cache_dir.join(format!("tiny-{:x}.png", hasher.finish()));
    if !cache_path.exists() && composited.save(&cache_path).is_err() {
        return path.to_path_buf();
    }
    cache_path
}

fn browser_preview_file(path: &Path) -> bool {
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    matches!(
        extension.as_str(),
        "mp4"
            | "m4v"
            | "mov"
            | "webm"
            | "mkv"
            | "avi"
            | "mp3"
            | "m4a"
            | "aac"
            | "wav"
            | "ogg"
            | "flac"
            | "pdf"
    )
}

fn text_preview_file(path: &Path) -> bool {
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    matches!(
        extension.as_str(),
        "txt" | "md" | "json" | "log" | "srt" | "csv" | "xml" | "html" | "htm" | "css" | "js"
    )
}

fn safe_torrent_relative_path(raw: &str) -> Option<PathBuf> {
    let mut output = PathBuf::new();
    for component in Path::new(raw).components() {
        match component {
            Component::Normal(part) => output.push(part),
            Component::CurDir => {}
            _ => return None,
        }
    }
    (!output.as_os_str().is_empty()).then_some(output)
}

fn torrent_directory_preview(item: &DownloadItem, root: &Path) -> Option<PathBuf> {
    let output_root = root.parent().unwrap_or(root);
    item.torrent_files
        .iter()
        .filter(|file| file.selected)
        .filter_map(|file| {
            let relative = safe_torrent_relative_path(&file.path)?;
            let candidate = output_root.join(relative);
            (candidate.is_file() && browser_preview_file(&candidate))
                .then_some((file.total, candidate))
        })
        .max_by_key(|(total, _)| *total)
        .map(|(_, candidate)| candidate)
}

fn media_preview_target(item: &DownloadItem) -> Option<String> {
    if item.status.is_active()
        && let Some(stream_url) = item.stream_url.as_ref().filter(|url| !url.is_empty())
    {
        return Some(stream_url.clone());
    }

    let path = item.final_path.as_ref().and_then(|path| {
        if path.is_file() {
            Some(path.clone())
        } else if path.is_dir() {
            torrent_directory_preview(item, path)
        } else {
            None
        }
    })?;
    browser_preview_file(&path).then(|| {
        url::Url::from_file_path(&path)
            .ok()
            .map(|url| url.to_string())
    })?
}

fn start_api(
    manager: &DownloadManager,
    enabled: bool,
    preferred_port: u16,
) -> (Option<ApiServer>, String) {
    if !enabled {
        return (None, "Local API disabled".into());
    }
    let api = ApiServer::start(manager.clone(), preferred_port)
        .or_else(|_| ApiServer::start(manager.clone(), 0))
        .ok();
    let status = match api.as_ref().map(ApiServer::port) {
        Some(port) if port == preferred_port => format!("Ready · API localhost:{port}"),
        Some(port) => format!("API port {preferred_port} is busy; using localhost port {port}"),
        None => "Local API unavailable".into(),
    };
    (api, status)
}

fn tray_icon_image() -> Option<tray_icon::Icon> {
    let size = 32_u32;
    let mut rgba = vec![0_u8; (size * size * 4) as usize];
    let mut put = |x: u32, y: u32| {
        if x < size && y < size {
            let index = ((y * size + x) * 4) as usize;
            rgba[index] = 0;
            rgba[index + 1] = 0;
            rgba[index + 2] = 0;
            rgba[index + 3] = 255;
        }
    };
    for y in 3_u32..19 {
        for x in 13_u32..19 {
            put(x, y);
        }
    }
    for y in 16_u32..25 {
        let inset = y.saturating_sub(16);
        for x in (6 + inset)..(26_u32.saturating_sub(inset)) {
            put(x, y);
        }
    }
    for x in 8_u32..24 {
        for y in 25_u32..28 {
            put(x, y);
        }
    }
    tray_icon::Icon::from_rgba(rgba, size, size).ok()
}

fn build_tray_icon() -> Option<TrayIcon> {
    let menu = TrayMenu::new();
    let show = TrayMenuItem::with_id(TRAY_SHOW, "Show SwiftLoad", true, None);
    let pause_all = TrayMenuItem::with_id(TRAY_PAUSE_ALL, "Pause All", true, None);
    let resume_all = TrayMenuItem::with_id(TRAY_RESUME_ALL, "Resume All", true, None);
    let separator = PredefinedMenuItem::separator();
    let quit = TrayMenuItem::with_id(TRAY_QUIT, "Quit SwiftLoad", true, None);
    if menu
        .append_items(&[&show, &pause_all, &resume_all, &separator, &quit])
        .is_err()
    {
        return None;
    }
    let icon = tray_icon_image()?;
    let builder = TrayIconBuilder::new()
        .with_menu(Box::new(menu))
        .with_menu_on_left_click(false)
        .with_tooltip("SwiftLoad")
        .with_title("");
    #[cfg(target_os = "macos")]
    let builder = builder.with_icon_templated(icon);
    #[cfg(not(target_os = "macos"))]
    let builder = builder.with_icon(icon);
    match builder.with_autosave_name("SwiftLoadCrossPlatform").build() {
        Ok(tray) => Some(tray),
        Err(error) => {
            log::warn!("system tray unavailable: {error}");
            None
        }
    }
}

fn configure_app_identity(cx: &mut App) {
    cx.set_app_identity(APP_IDENTITY_IDENTIFIER, APP_DISPLAY_NAME);
}

fn shortcut_hint_text() -> &'static str {
    if cfg!(target_os = "macos") {
        "⌘+V paste · ⌘+F search · Space pause/resume · ⌘+, settings"
    } else {
        "Ctrl+V paste · Ctrl+F search · Space pause/resume · Ctrl+, settings"
    }
}

fn api_footer_text(enabled: bool, actual_port: Option<u16>) -> String {
    if !enabled {
        "API off".into()
    } else if let Some(port) = actual_port {
        format!("API :{port}")
    } else {
        "API unavailable".into()
    }
}

fn main() {
    env_logger::init();
    #[cfg(target_os = "windows")]
    unsafe {
        std::env::set_var("GPUI_DISABLE_DIRECT_COMPOSITION", "true");
    }

    #[cfg(target_os = "linux")]
    let app = gpui_kit::platform::linux(WindowingModes::X11);
    #[cfg(not(target_os = "linux"))]
    let app = gpui_kit::application();

    app.with_assets(SwiftLoadAssets).run(|cx| {
        configure_app_identity(cx);
        gpui_kit::init(cx);
        apply_monochrome_theme(false, cx);
        bind_keys(cx);
        install_menus(cx);

        let manager = DownloadManager::new(DownloadManager::default_state_dir(), true)
            .expect("failed to initialize SwiftLoad state");
        if manager.snapshot().settings.monochrome_dark {
            apply_monochrome_theme(true, cx);
        }
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(Bounds::centered(
                None,
                size(px(1280.), px(820.)),
                cx,
            ))),
            window_min_size: Some(size(px(980.), px(640.))),
            app_id: Some("swiftload-crossplatform".into()),
            ..WindowOptions::default()
        };
        cx.on_action(|_: &Quit, cx: &mut App| cx.quit());
        cx.on_action(|_: &OpenProjectWebsite, _| {
            open_url("https://github.com/yakushevhk/Download");
        });
        cx.on_window_closed(|cx, _| {
            if cx.windows().is_empty() {
                cx.quit();
            }
        })
        .detach();
        gpui_kit::open_window(options, cx, |window, cx| {
            cx.new(|cx| SwiftLoadApp::new(manager, window, cx))
        })
        .detach_and_log_err(cx);
    });
}

fn install_menus(cx: &mut App) {
    cx.set_menus(vec![
        Menu::new("SwiftLoad").items([
            MenuItem::action("About SwiftLoad", OpenProjectWebsite),
            MenuItem::separator(),
            MenuItem::action("Settings…", ToggleSettings),
            MenuItem::separator(),
            MenuItem::action("Quit SwiftLoad", Quit),
        ]),
        Menu::new("File").items([
            MenuItem::action("Add Download…", FocusUrlInput),
            MenuItem::action("Add From Clipboard", AddFromClipboard),
            MenuItem::action("Add Torrent File…", AddTorrentFile),
            MenuItem::action("Copy Website", StartSiteCopy),
            MenuItem::separator(),
            MenuItem::action("Update Link From Input", UpdateLinkFromInput),
            MenuItem::action("Copy Download URL", CopySelectedUrl),
            MenuItem::separator(),
            MenuItem::action("Open Download", OpenSelected),
            MenuItem::action("Reveal in Folder", RevealSelected),
            MenuItem::separator(),
            MenuItem::action("Clear Completed", ClearCompleted),
        ]),
        Menu::new("Edit").items([
            MenuItem::action("Undo", gpui_kit::component::input::Undo),
            MenuItem::action("Redo", gpui_kit::component::input::Redo),
            MenuItem::separator(),
            MenuItem::action("Cut", gpui_kit::component::input::Cut),
            MenuItem::action("Copy", gpui_kit::component::input::Copy),
            MenuItem::action("Paste", gpui_kit::component::input::Paste),
            MenuItem::action("Select All", gpui_kit::component::input::SelectAll),
        ]),
        Menu::new("Transfers").items([
            MenuItem::action("Pause or Resume", PauseOrResumeSelected),
            MenuItem::action("Retry", RetrySelected),
            MenuItem::action("Cancel", CancelSelected),
            MenuItem::action("Remove", RemoveSelected),
            MenuItem::separator(),
            MenuItem::action("Select All Visible", SelectAllVisible),
            MenuItem::separator(),
            MenuItem::action("Pause All", PauseAll),
            MenuItem::action("Resume All", ResumeAll),
            MenuItem::separator(),
            MenuItem::action("Increase Priority", IncreasePriority),
            MenuItem::action("Decrease Priority", DecreasePriority),
        ]),
        Menu::new("View").items([
            MenuItem::action("Search", FocusSearch),
            MenuItem::action("Toggle Dark Theme", ToggleMonochromeTheme),
        ]),
    ]);
}

fn bind_keys(cx: &mut App) {
    let keys = if cx.platform_info().is_mac() {
        vec![
            KeyBinding::new("cmd-v", AddFromClipboard, Some("SwiftLoad")),
            KeyBinding::new("cmd-t", AddTorrentFile, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-w", StartSiteCopy, Some("SwiftLoad")),
            KeyBinding::new("cmd-l", UpdateLinkFromInput, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-c", CopySelectedUrl, Some("SwiftLoad")),
            KeyBinding::new("cmd-a", SelectAllVisible, Some("SwiftLoad")),
            KeyBinding::new("cmd-alt-x", CancelSelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-n", FocusUrlInput, Some("SwiftLoad")),
            KeyBinding::new("cmd-f", FocusSearch, Some("SwiftLoad")),
            KeyBinding::new("cmd-,", ToggleSettings, Some("SwiftLoad")),
            KeyBinding::new("space", PauseOrResumeSelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-p", PauseOrResumeSelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-p", PauseAll, Some("SwiftLoad")),
            KeyBinding::new("cmd-alt-p", PauseAll, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-r", ResumeAll, Some("SwiftLoad")),
            KeyBinding::new("cmd-alt-r", ResumeAll, Some("SwiftLoad")),
            KeyBinding::new("cmd-r", RetrySelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-backspace", RemoveSelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-o", OpenSelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-o", RevealSelected, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-backspace", ClearCompleted, Some("SwiftLoad")),
            KeyBinding::new("up", MoveSelectionUp, Some("SwiftLoad")),
            KeyBinding::new("down", MoveSelectionDown, Some("SwiftLoad")),
            KeyBinding::new("shift-up", ExtendSelectionUp, Some("SwiftLoad")),
            KeyBinding::new("shift-down", ExtendSelectionDown, Some("SwiftLoad")),
            KeyBinding::new("escape", ClearSelectionOrSearch, Some("SwiftLoad")),
            KeyBinding::new("cmd-alt-up", IncreasePriority, Some("SwiftLoad")),
            KeyBinding::new("cmd-alt-down", DecreasePriority, Some("SwiftLoad")),
            KeyBinding::new("cmd-shift-d", ToggleMonochromeTheme, Some("SwiftLoad")),
            KeyBinding::new("cmd-q", Quit, None),
        ]
    } else {
        vec![
            KeyBinding::new("ctrl-v", AddFromClipboard, Some("SwiftLoad")),
            KeyBinding::new("ctrl-t", AddTorrentFile, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-w", StartSiteCopy, Some("SwiftLoad")),
            KeyBinding::new("ctrl-l", UpdateLinkFromInput, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-c", CopySelectedUrl, Some("SwiftLoad")),
            KeyBinding::new("ctrl-a", SelectAllVisible, Some("SwiftLoad")),
            KeyBinding::new("ctrl-alt-x", CancelSelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-n", FocusUrlInput, Some("SwiftLoad")),
            KeyBinding::new("ctrl-f", FocusSearch, Some("SwiftLoad")),
            KeyBinding::new("ctrl-,", ToggleSettings, Some("SwiftLoad")),
            KeyBinding::new("space", PauseOrResumeSelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-p", PauseOrResumeSelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-p", PauseAll, Some("SwiftLoad")),
            KeyBinding::new("ctrl-alt-p", PauseAll, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-r", ResumeAll, Some("SwiftLoad")),
            KeyBinding::new("ctrl-alt-r", ResumeAll, Some("SwiftLoad")),
            KeyBinding::new("ctrl-r", RetrySelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-backspace", RemoveSelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-o", OpenSelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-o", RevealSelected, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-backspace", ClearCompleted, Some("SwiftLoad")),
            KeyBinding::new("up", MoveSelectionUp, Some("SwiftLoad")),
            KeyBinding::new("down", MoveSelectionDown, Some("SwiftLoad")),
            KeyBinding::new("shift-up", ExtendSelectionUp, Some("SwiftLoad")),
            KeyBinding::new("shift-down", ExtendSelectionDown, Some("SwiftLoad")),
            KeyBinding::new("escape", ClearSelectionOrSearch, Some("SwiftLoad")),
            KeyBinding::new("ctrl-alt-up", IncreasePriority, Some("SwiftLoad")),
            KeyBinding::new("ctrl-alt-down", DecreasePriority, Some("SwiftLoad")),
            KeyBinding::new("ctrl-shift-d", ToggleMonochromeTheme, Some("SwiftLoad")),
            KeyBinding::new("ctrl-q", Quit, None),
            KeyBinding::new("alt-f4", Quit, None),
        ]
    };
    cx.bind_keys(keys);
}

fn apply_monochrome_theme(dark: bool, cx: &mut App) {
    Theme::change(
        if dark {
            ThemeMode::Dark
        } else {
            ThemeMode::Light
        },
        None,
        cx,
    );
    Theme::update(cx, |theme| {
        let (background, foreground, subtle, muted, inverse, active) = if dark {
            (
                rgb(0x111111),
                rgb(0xf2f2f2),
                rgb(0x1c1c1c),
                rgb(0x909090),
                rgb(0x050505),
                rgb(0x2f2f2f),
            )
        } else {
            (
                rgb(0xf7f7f7),
                rgb(0x161616),
                rgb(0xececec),
                rgb(0x6a6a6a),
                rgb(0xffffff),
                rgb(0xd9d9d9),
            )
        };
        theme.colors.background = background.into();
        theme.colors.foreground = foreground.into();
        theme.colors.sidebar = subtle.into();
        theme.colors.sidebar_foreground = foreground.into();
        theme.colors.sidebar_border = muted.into();
        theme.colors.popover = background.into();
        theme.colors.popover_foreground = foreground.into();
        theme.colors.border = muted.into();
        theme.colors.input = muted.into();
        theme.colors.muted = subtle.into();
        theme.colors.muted_foreground = muted.into();
        theme.colors.accent = subtle.into();
        theme.colors.accent_foreground = foreground.into();
        theme.colors.list = background.into();
        theme.colors.list_hover = subtle.into();
        theme.colors.list_active = active.into();
        theme.colors.list_active_border = foreground.into();
        theme.colors.primary = foreground.into();
        theme.colors.primary_foreground = inverse.into();
        theme.colors.primary_hover = muted.into();
        theme.colors.primary_active = muted.into();
        theme.colors.secondary = subtle.into();
        theme.colors.secondary_foreground = foreground.into();
        theme.colors.secondary_hover = muted.into();
        theme.colors.secondary_active = muted.into();
        theme.colors.button = subtle.into();
        theme.colors.button_foreground = foreground.into();
        theme.colors.button_hover = muted.into();
        theme.colors.button_active = muted.into();
        theme.colors.progress_bar = foreground.into();
        theme.colors.ring = foreground.into();
        theme.colors.caret = foreground.into();
        theme.colors.selection = muted.into();
        theme.colors.link = foreground.into();
        theme.colors.link_hover = muted.into();
        theme.colors.link_active = muted.into();
        theme.colors.success = foreground.into();
        theme.colors.success_foreground = inverse.into();
        theme.colors.warning = foreground.into();
        theme.colors.warning_foreground = inverse.into();
        theme.colors.danger = foreground.into();
        theme.colors.danger_foreground = inverse.into();
        theme.colors.info = foreground.into();
        theme.colors.info_foreground = inverse.into();
        theme.radius = px(5.);
        theme.radius_lg = px(7.);
        theme.shadow = false;
    });
}

#[derive(Clone)]
struct DragTransferRow {
    id: Uuid,
    name: SharedString,
}

impl Render for DragTransferRow {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .px_3()
            .py_2()
            .border_1()
            .border_color(cx.theme().border)
            .rounded_md()
            .bg(cx.theme().popover)
            .text_color(cx.theme().popover_foreground)
            .opacity(0.92)
            .shadow_md()
            .child(self.name.clone())
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum TransferSortMode {
    Queue,
    Name,
    Progress,
    Status,
    Size,
}

impl TransferSortMode {
    fn label(self) -> &'static str {
        match self {
            Self::Queue => "queue",
            Self::Name => "name",
            Self::Progress => "progress",
            Self::Status => "status",
            Self::Size => "size",
        }
    }

    fn next(self) -> Self {
        match self {
            Self::Queue => Self::Name,
            Self::Name => Self::Progress,
            Self::Progress => Self::Status,
            Self::Status => Self::Size,
            Self::Size => Self::Queue,
        }
    }
}

struct SwiftLoadApp {
    manager: DownloadManager,
    _api: Option<ApiServer>,
    snapshot: DownloadSnapshot,
    selected: Option<Uuid>,
    selected_items: BTreeSet<Uuid>,
    selection_anchor: Option<Uuid>,
    url_input: Entity<InputState>,
    search_input: Entity<InputState>,
    download_dir_input: Entity<InputState>,
    max_concurrent_input: Entity<InputState>,
    parts_input: Entity<InputState>,
    speed_limit_input: Entity<InputState>,
    retry_limit_input: Entity<InputState>,
    user_agent_input: Entity<InputState>,
    proxy_input: Entity<InputState>,
    video_quality_input: Entity<InputState>,
    torrent_seed_input: Entity<InputState>,
    torrent_port_input: Entity<InputState>,
    dht_port_input: Entity<InputState>,
    torrent_connections_input: Entity<InputState>,
    trackers_input: Entity<InputState>,
    schedule_start_input: Entity<InputState>,
    schedule_end_input: Entity<InputState>,
    remote_port_input: Entity<InputState>,
    media_webview: Option<Entity<WebView>>,
    tray_icon: Option<TrayIcon>,
    tray_speed_title: String,
    media_url: Option<String>,
    focus_handle: FocusHandle,
    speed_history: VecDeque<f64>,
    item_speed_history: HashMap<Uuid, VecDeque<f64>>,
    known_statuses: HashMap<Uuid, DownloadStatus>,
    last_clipboard_text: String,
    site_copy_result: Arc<Mutex<Option<String>>>,
    show_settings: bool,
    confirm_remove: Option<Uuid>,
    confirm_clear_completed: bool,
    sort_mode: TransferSortMode,
    status_message: SharedString,
    dark: bool,
}

impl SwiftLoadApp {
    fn new(manager: DownloadManager, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let snapshot = manager.snapshot();
        let (api, api_status) = start_api(
            &manager,
            snapshot.settings.remote_control_enabled,
            snapshot.settings.remote_control_port,
        );
        let url_input = cx.new(|cx| InputState::new(window, cx).placeholder("https://…"));
        cx.subscribe_in(
            &url_input,
            window,
            |this, input, event: &InputEvent, window, cx| {
                if matches!(event, InputEvent::PressEnter { .. }) {
                    let value = input.read(cx).value();
                    this.add_url(value.to_string(), window, cx);
                }
            },
        )
        .detach();
        let search_input = cx.new(|cx| InputState::new(window, cx).placeholder("Search downloads"));
        cx.subscribe(&search_input, |_, _, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                cx.notify();
            }
        })
        .detach();
        let download_dir_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("Download directory"));
        let max_concurrent_input = cx.new(|cx| InputState::new(window, cx).placeholder("3"));
        let parts_input = cx.new(|cx| InputState::new(window, cx).placeholder("8"));
        let speed_limit_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("0 = unlimited"));
        let retry_limit_input = cx.new(|cx| InputState::new(window, cx).placeholder("8"));
        let user_agent_input = cx.new(|cx| InputState::new(window, cx).placeholder("User-Agent"));
        let proxy_input = cx.new(|cx| {
            InputState::new(window, cx).placeholder("http://host:port or socks5://host:port")
        });
        let video_quality_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("best, mp4, 1080p, 720p, audio"));
        let torrent_seed_input = cx.new(|cx| InputState::new(window, cx).placeholder("0"));
        let torrent_port_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("0 = automatic"));
        let dht_port_input = cx.new(|cx| InputState::new(window, cx).placeholder("0 = automatic"));
        let torrent_connections_input = cx.new(|cx| InputState::new(window, cx).placeholder("55"));
        let trackers_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("Extra trackers, comma separated"));
        let schedule_start_input = cx.new(|cx| InputState::new(window, cx).placeholder("00:00"));
        let schedule_end_input = cx.new(|cx| InputState::new(window, cx).placeholder("00:00"));
        let remote_port_input = cx.new(|cx| InputState::new(window, cx).placeholder("46123"));
        download_dir_input.update(cx, |input, cx| {
            input.set_value(
                snapshot
                    .settings
                    .download_directory
                    .to_string_lossy()
                    .to_string(),
                window,
                cx,
            );
        });
        max_concurrent_input.update(cx, |input, cx| {
            input.set_value(
                snapshot.settings.max_concurrent_downloads.to_string(),
                window,
                cx,
            );
        });
        parts_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.default_parts.to_string(), window, cx);
        });
        speed_limit_input.update(cx, |input, cx| {
            input.set_value(
                format_megabytes_per_second(
                    snapshot
                        .settings
                        .global_speed_limit_bytes_per_second
                        .unwrap_or(0),
                ),
                window,
                cx,
            );
        });
        retry_limit_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.retry_limit.to_string(), window, cx);
        });
        user_agent_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.user_agent.clone(), window, cx);
        });
        proxy_input.update(cx, |input, cx| {
            input.set_value(
                snapshot.settings.proxy.clone().unwrap_or_default(),
                window,
                cx,
            );
        });
        video_quality_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.video_quality.clone(), window, cx);
        });
        torrent_seed_input.update(cx, |input, cx| {
            input.set_value(
                snapshot.settings.torrent_seed_minutes.to_string(),
                window,
                cx,
            );
        });
        torrent_port_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.torrent_port.to_string(), window, cx);
        });
        dht_port_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.dht_port.to_string(), window, cx);
        });
        torrent_connections_input.update(cx, |input, cx| {
            input.set_value(
                snapshot.settings.torrent_max_connections.to_string(),
                window,
                cx,
            );
        });
        trackers_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.custom_trackers.clone(), window, cx);
        });
        schedule_start_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.schedule_start.clone(), window, cx);
        });
        schedule_end_input.update(cx, |input, cx| {
            input.set_value(snapshot.settings.schedule_end.clone(), window, cx);
        });
        remote_port_input.update(cx, |input, cx| {
            input.set_value(
                snapshot.settings.remote_control_port.to_string(),
                window,
                cx,
            );
        });

        let media_webview = match WebView::build(
            wry::WebViewBuilder::new().with_javascript_disabled(),
            window,
            cx,
        ) {
            Ok(view) => {
                let view = cx.new(|_| view);
                view.update(cx, |view, _| view.hide());
                Some(view)
            }
            Err(error) => {
                log::warn!("embedded media preview unavailable: {error:#}");
                None
            }
        };

        let tray_icon = build_tray_icon();
        let initial_dark = snapshot.settings.monochrome_dark;
        let focus_handle = cx.focus_handle().tab_stop(true);
        focus_handle.focus(window, cx);
        cx.spawn(async move |this, cx| {
            loop {
                Timer::after(Duration::from_millis(500)).await;
                let result = this.update(cx, |this, cx| {
                    this.monitor_clipboard(cx);
                    this.poll_site_copy(cx);
                    this.poll_tray(cx);
                    this.refresh_snapshot();
                    this.sync_media_preview(cx);
                    cx.notify();
                });
                if result.is_err() {
                    break;
                }
            }
        })
        .detach();

        let known_statuses = snapshot
            .items
            .iter()
            .map(|item| (item.id, item.status))
            .collect();

        Self {
            manager,
            _api: api,
            snapshot,
            selected: None,
            selected_items: BTreeSet::new(),
            selection_anchor: None,
            url_input,
            search_input,
            download_dir_input,
            max_concurrent_input,
            parts_input,
            speed_limit_input,
            retry_limit_input,
            user_agent_input,
            proxy_input,
            video_quality_input,
            torrent_seed_input,
            torrent_port_input,
            dht_port_input,
            torrent_connections_input,
            trackers_input,
            schedule_start_input,
            schedule_end_input,
            remote_port_input,
            media_webview,
            tray_icon,
            tray_speed_title: String::new(),
            media_url: None,
            focus_handle,
            speed_history: VecDeque::with_capacity(120),
            item_speed_history: HashMap::new(),
            known_statuses,
            last_clipboard_text: String::new(),
            site_copy_result: Arc::new(Mutex::new(None)),
            show_settings: false,
            confirm_remove: None,
            confirm_clear_completed: false,
            sort_mode: TransferSortMode::Queue,
            status_message: api_status.into(),
            dark: initial_dark,
        }
    }

    fn start_site_copy(&mut self, cx: &mut Context<Self>) {
        let url = self.url_input.read(cx).value().trim().to_string();
        if !url.starts_with("http://") && !url.starts_with("https://") {
            self.status_message = "Enter an HTTP or HTTPS website URL first".into();
            cx.notify();
            return;
        }
        let settings = self.snapshot.settings.clone();
        let result_slot = self.site_copy_result.clone();
        self.status_message = "Website copy started".into();
        std::thread::spawn(move || {
            let host = url::Url::parse(&url)
                .ok()
                .and_then(|url| url.host_str().map(str::to_string))
                .unwrap_or_else(|| "site".into());
            let destination = settings
                .download_directory
                .join("Websites")
                .join(swiftload_core::sanitize_file_name(&host));
            let message = match reqwest::blocking::Client::builder()
                .user_agent(settings.user_agent)
                .build()
            {
                Ok(client) => {
                    match copy_website(&url, &destination, WebsiteCopyOptions::default(), &client) {
                        Ok(result) => format!(
                            "Website copied: {} pages, {} assets, {} errors — {}",
                            result.pages.len(),
                            result.assets.len(),
                            result.errors.len(),
                            destination.display()
                        ),
                        Err(err) => format!("Website copy failed: {err}"),
                    }
                }
                Err(err) => format!("Website copy failed: {err}"),
            };
            if let Ok(mut slot) = result_slot.lock() {
                *slot = Some(message);
            }
        });
        cx.notify();
    }

    fn poll_tray(&mut self, cx: &mut Context<Self>) {
        while let Ok(event) = TrayMenuEvent::receiver().try_recv() {
            match event.id.as_ref() {
                TRAY_SHOW => {
                    cx.activate(true);
                }
                TRAY_PAUSE_ALL => {
                    let ids: Vec<_> = self
                        .snapshot
                        .items
                        .iter()
                        .filter(|item| item.status.can_pause())
                        .map(|item| item.id)
                        .collect();
                    let count = ids.into_iter().filter(|id| self.manager.pause(*id)).count();
                    self.status_message = format!("Paused {count} downloads from tray").into();
                }
                TRAY_RESUME_ALL => {
                    let ids: Vec<_> = self
                        .snapshot
                        .items
                        .iter()
                        .filter(|item| item.status.can_resume())
                        .map(|item| item.id)
                        .collect();
                    let count = ids
                        .into_iter()
                        .filter(|id| self.manager.resume(*id))
                        .count();
                    self.status_message = format!("Resumed {count} downloads from tray").into();
                }
                TRAY_QUIT => cx.quit(),
                _ => {}
            }
        }
        while let Ok(event) = TrayIconEvent::receiver().try_recv() {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                cx.activate(true);
            }
        }

        let active = self
            .snapshot
            .items
            .iter()
            .filter(|item| item.status.is_active())
            .count();
        let speed = self
            .snapshot
            .items
            .iter()
            .map(|item| item.speed_bytes_per_second)
            .sum::<f64>();
        let title = if speed > 0.5 {
            format_speed(speed)
        } else {
            String::new()
        };
        if title != self.tray_speed_title {
            self.tray_speed_title = title.clone();
            if let Some(tray) = self.tray_icon.as_ref() {
                tray.set_title(Some(title));
                let _ = tray.set_tooltip(Some(format!(
                    "SwiftLoad — {active} active · {}",
                    format_speed(speed)
                )));
            }
        }
    }

    fn poll_site_copy(&mut self, cx: &mut Context<Self>) {
        let message = self
            .site_copy_result
            .lock()
            .ok()
            .and_then(|mut slot| slot.take());
        if let Some(message) = message {
            self.status_message = message.into();
            cx.notify();
        }
    }

    fn write_clipboard(&mut self, text: String, cx: &mut Context<Self>) {
        self.last_clipboard_text = text.clone();
        cx.write_to_clipboard(ClipboardItem::new_string(text));
    }

    fn monitor_clipboard(&mut self, cx: &mut Context<Self>) {
        if !self.snapshot.settings.monitor_clipboard {
            return;
        }
        let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) else {
            return;
        };
        if text == self.last_clipboard_text {
            return;
        }
        self.last_clipboard_text = text.clone();
        let urls = extract_downloadable_urls(&text);
        let urls: Vec<String> = urls
            .into_iter()
            .filter(|url| !self.manager.contains_url(url))
            .collect();
        if urls.is_empty() {
            return;
        }
        let mut added = 0usize;
        for url in urls {
            if self
                .manager
                .add_download(AddDownloadOptions::new(url))
                .is_ok()
            {
                added += 1;
            }
        }
        if added > 0 {
            self.status_message = format!("Added {added} download(s) from clipboard").into();
            cx.notify();
        }
    }

    fn add_dropped_paths(&mut self, paths: &ExternalPaths, cx: &mut Context<Self>) {
        let mut added = 0usize;
        let mut skipped = 0usize;
        for path in paths.paths() {
            if path.is_dir() {
                skipped += 1;
                continue;
            }
            let extension = path
                .extension()
                .and_then(|value| value.to_str())
                .unwrap_or_default()
                .to_ascii_lowercase();
            if extension == "torrent" {
                if self
                    .manager
                    .add_download(AddDownloadOptions::new(path.to_string_lossy().to_string()))
                    .is_ok()
                {
                    added += 1;
                } else {
                    skipped += 1;
                }
                continue;
            }
            let Ok(bytes) = std::fs::read(path) else {
                skipped += 1;
                continue;
            };
            if bytes.len() > 1024 * 1024 {
                skipped += 1;
                continue;
            }
            let text = String::from_utf8_lossy(&bytes);
            let mut file_added = 0usize;
            for url in extract_downloadable_urls(&text) {
                if self
                    .manager
                    .add_download(AddDownloadOptions::new(url))
                    .is_ok()
                {
                    file_added += 1;
                }
            }
            if file_added == 0 {
                skipped += 1;
            }
            added += file_added;
        }
        self.status_message = if added > 0 {
            format!("Added {added} dropped download(s)").into()
        } else {
            "Drop .torrent files or text files containing download URLs".into()
        };
        if skipped > 0 && added > 0 {
            self.status_message = format!("{} · {skipped} skipped", self.status_message).into();
        }
        self.refresh_snapshot();
        cx.notify();
    }

    fn sync_media_preview(&mut self, cx: &mut Context<Self>) {
        let target = if self.show_settings {
            None
        } else {
            self.selected_item().and_then(media_preview_target)
        };
        if target == self.media_url {
            return;
        }
        self.media_url = target.clone();
        if let Some(webview) = self.media_webview.as_ref() {
            webview.update(cx, |view, _| {
                if let Some(url) = target {
                    view.load_url(&url);
                    view.show();
                } else {
                    view.hide();
                }
            });
        }
    }

    fn refresh_snapshot(&mut self) {
        self.snapshot = self.manager.snapshot();
        let total_speed: f64 = self
            .snapshot
            .items
            .iter()
            .filter(|item| item.status.is_active())
            .map(|item| item.speed_bytes_per_second)
            .sum();
        self.speed_history.push_back(total_speed);
        while self.speed_history.len() > 120 {
            self.speed_history.pop_front();
        }
        for item in &self.snapshot.items {
            let history = self.item_speed_history.entry(item.id).or_default();
            history.push_back(if item.status.is_active() {
                item.speed_bytes_per_second
            } else {
                0.0
            });
            while history.len() > 120 {
                history.pop_front();
            }
        }
        self.item_speed_history
            .retain(|id, _| self.snapshot.items.iter().any(|item| item.id == *id));
        if let Some(selected) = self.selected
            && !self.snapshot.items.iter().any(|item| item.id == selected)
        {
            self.selected = None;
        }
        self.selected_items
            .retain(|id| self.snapshot.items.iter().any(|item| item.id == *id));
        if self
            .selection_anchor
            .is_some_and(|anchor| !self.snapshot.items.iter().any(|item| item.id == anchor))
        {
            self.selection_anchor = self.selected;
        }
    }

    fn pick_torrent_file(&mut self, cx: &mut Context<Self>) {
        self.status_message = "Choose a torrent file".into();
        cx.spawn(async move |this, cx| {
            let file = pick_torrent_file_dialog().await;
            if let Some(path) = file {
                let _ = this.update(cx, |this, cx| this.add_torrent_path(path, cx));
            } else {
                let _ = this.update(cx, |this, cx| {
                    this.status_message = "Torrent selection canceled".into();
                    cx.notify();
                });
            }
        })
        .detach();
        cx.notify();
    }

    fn add_torrent_path(&mut self, path: PathBuf, cx: &mut Context<Self>) {
        let value = path.to_string_lossy().to_string();
        match self
            .manager
            .add_download(AddDownloadOptions::new(value.clone()))
        {
            Ok(id) => {
                self.selected = Some(id);
                self.selected_items.clear();
                self.selected_items.insert(id);
                self.selection_anchor = Some(id);
                self.status_message = format!("Added torrent {}", path.display()).into();
            }
            Err(err) => {
                self.status_message = format!("Cannot add torrent: {err}").into();
            }
        }
        self.refresh_snapshot();
        cx.notify();
    }

    fn update_selected_link(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(id) = self.selected else {
            self.status_message = "Select a download before replacing its link".into();
            cx.notify();
            return;
        };
        let url = self.url_input.read(cx).value().to_string();
        if url.trim().is_empty() {
            self.status_message = "Paste the replacement URL into the top input first".into();
        } else {
            match self.manager.update_url(id, url.trim()) {
                Ok(()) => {
                    self.status_message =
                        "Download URL updated; preserved progress will resume".into();
                    self.url_input
                        .update(cx, |input, cx| input.set_value("", window, cx));
                }
                Err(err) => {
                    self.status_message = format!("Cannot update URL: {err}").into();
                }
            }
        }
        self.refresh_snapshot();
        cx.notify();
    }

    fn copy_selected_url(&mut self, cx: &mut Context<Self>) {
        if let Some(url) = self.selected_item().map(|item| item.url.clone()) {
            self.write_clipboard(url, cx);
            self.status_message = "URL copied".into();
        } else {
            self.status_message = "Select a download first".into();
        }
        cx.notify();
    }

    fn select_all_visible(&mut self, cx: &mut Context<Self>) {
        let ids: Vec<_> = self.visible_items(cx).iter().map(|item| item.id).collect();
        if ids.is_empty() {
            return;
        }
        self.selected = ids.first().copied();
        self.selection_anchor = self.selected;
        self.selected_items = ids.iter().copied().collect();
        self.status_message = format!("Selected {} visible downloads", ids.len()).into();
        cx.notify();
    }

    fn extend_selection(&mut self, delta: isize, cx: &mut Context<Self>) {
        let items = self.visible_items(cx);
        if items.is_empty() {
            return;
        }
        let anchor = self
            .selection_anchor
            .or(self.selected)
            .unwrap_or_else(|| items[0].id);
        let current = self.selected.unwrap_or(anchor);
        let Some(anchor_index) = items.iter().position(|item| item.id == anchor) else {
            return;
        };
        let current_index = items
            .iter()
            .position(|item| item.id == current)
            .unwrap_or(anchor_index);
        let target_index = current_index
            .saturating_add_signed(delta)
            .min(items.len().saturating_sub(1));
        let target = items[target_index].id;
        let (start, end) = if anchor_index <= target_index {
            (anchor_index, target_index)
        } else {
            (target_index, anchor_index)
        };
        self.selected_items = items[start..=end].iter().map(|item| item.id).collect();
        self.selection_anchor = Some(anchor);
        self.selected = Some(target);
        self.sync_media_preview(cx);
        cx.notify();
    }

    fn clear_selection_or_search(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if !self.selected_items.is_empty() || self.selected.is_some() {
            self.selected_items.clear();
            self.selection_anchor = None;
            self.selected = None;
            self.status_message = "Selection cleared".into();
        } else if !self.search_input.read(cx).value().is_empty() {
            self.search_input
                .update(cx, |input, cx| input.set_value("", window, cx));
            self.status_message = "Search cleared".into();
        } else {
            return;
        }
        self.sync_media_preview(cx);
        cx.notify();
    }

    fn cancel_selection(&mut self, cx: &mut Context<Self>) {
        let count = self
            .selection_ids()
            .into_iter()
            .filter(|id| self.manager.cancel(*id))
            .count();
        self.status_message = format!("Canceled {count} selected").into();
        self.refresh_snapshot();
        cx.notify();
    }

    fn add_url(&mut self, text: String, window: &mut Window, cx: &mut Context<Self>) {
        let urls = extract_downloadable_urls(&text);
        if urls.is_empty() {
            if !text.trim().is_empty() {
                self.status_message = "Paste a valid HTTP, HTTPS, FTP or magnet URL".into();
                cx.notify();
            }
            return;
        }
        let urls: Vec<String> = urls
            .iter()
            .flat_map(|url| expand_batch_urls(url, 5000))
            .collect();
        let mut added = 0_usize;
        let mut errors = Vec::new();
        for url in &urls {
            match self
                .manager
                .add_download(AddDownloadOptions::new(url.clone()))
            {
                Ok(id) => {
                    self.selected = Some(id);
                    self.selected_items.clear();
                    self.selected_items.insert(id);
                    self.selection_anchor = Some(id);
                    added += 1;
                }
                Err(err) => errors.push(err),
            }
        }
        if added > 0 {
            self.status_message = if urls.len() == 1 {
                format!("Added {}", urls[0])
            } else {
                format!("Added {added} downloads")
            }
            .into();
            self.url_input
                .update(cx, |input, cx| input.set_value("", window, cx));
        }
        if let Some(error) = errors.first() {
            self.status_message = format!("{} · {}", self.status_message, error).into();
        }
        self.refresh_snapshot();
        cx.notify();
    }

    fn add_from_input(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let value = self.url_input.read(cx).value().to_string();
        self.add_url(value, window, cx);
    }

    fn visible_items(&self, cx: &Context<Self>) -> Vec<DownloadItem> {
        let query = self
            .search_input
            .read(cx)
            .value()
            .to_string()
            .to_lowercase();
        let mut items: Vec<DownloadItem> = self.snapshot.items.to_vec();
        if !query.trim().is_empty() {
            items.retain(|item| {
                item.display_name().to_lowercase().contains(&query)
                    || item.url.to_lowercase().contains(&query)
                    || item
                        .category
                        .as_deref()
                        .unwrap_or("")
                        .to_lowercase()
                        .contains(&query)
                    || status_name(item.status).contains(&query)
            });
        }
        match self.sort_mode {
            TransferSortMode::Queue => {}
            TransferSortMode::Name => items.sort_by_key(|item| item.display_name().to_lowercase()),
            TransferSortMode::Progress => items.sort_by(|a, b| {
                b.progress()
                    .partial_cmp(&a.progress())
                    .unwrap_or(std::cmp::Ordering::Equal)
            }),
            TransferSortMode::Status => items.sort_by_key(|item| status_name(item.status)),
            TransferSortMode::Size => items.sort_by_key(|item| item.total_size.unwrap_or(0)),
        }
        items
    }

    fn selection_ids(&self) -> Vec<Uuid> {
        if self.selected_items.is_empty() {
            self.selected.into_iter().collect()
        } else {
            self.selected_items.iter().copied().collect()
        }
    }

    fn prepare_context_selection(&mut self, id: Uuid) {
        if !self.selected_items.contains(&id) {
            self.selected_items.clear();
            self.selected_items.insert(id);
            self.selection_anchor = Some(id);
        }
        self.selected = Some(id);
    }

    fn select_transfer(&mut self, id: Uuid, shift: bool, secondary: bool, cx: &mut Context<Self>) {
        if shift {
            let items = self.visible_items(cx);
            let anchor = self.selection_anchor.or(self.selected).unwrap_or(id);
            if let (Some(anchor_index), Some(target_index)) = (
                items.iter().position(|item| item.id == anchor),
                items.iter().position(|item| item.id == id),
            ) {
                let (start, end) = if anchor_index <= target_index {
                    (anchor_index, target_index)
                } else {
                    (target_index, anchor_index)
                };
                self.selected_items = items[start..=end].iter().map(|item| item.id).collect();
            } else {
                self.selected_items.clear();
                self.selected_items.insert(id);
            }
            self.selected = Some(id);
        } else if secondary {
            if !self.selected_items.insert(id) {
                self.selected_items.remove(&id);
                if self.selected == Some(id) {
                    self.selected = self.selected_items.iter().next().copied();
                }
            } else {
                self.selected = Some(id);
            }
            self.selection_anchor = Some(id);
        } else {
            self.selected_items.clear();
            self.selected_items.insert(id);
            self.selection_anchor = Some(id);
            self.selected = Some(id);
        }
        self.show_settings = false;
        self.sync_media_preview(cx);
    }

    fn pause_or_resume_selection(&mut self, cx: &mut Context<Self>) {
        let ids = self.selection_ids();
        let active_ids: Vec<_> = self
            .snapshot
            .items
            .iter()
            .filter(|item| ids.contains(&item.id))
            .filter(|item| item.status.can_pause())
            .map(|item| item.id)
            .collect();
        if !active_ids.is_empty() {
            let count = active_ids
                .into_iter()
                .filter(|id| self.manager.pause(*id))
                .count();
            self.status_message = format!("Paused {count} selected").into();
        } else {
            let count = ids
                .into_iter()
                .filter(|id| self.manager.resume(*id))
                .count();
            self.status_message = if count == 0 {
                "No selected downloads can be paused or resumed".into()
            } else {
                format!("Resumed {count} selected").into()
            };
        }
        self.refresh_snapshot();
        cx.notify();
    }

    fn move_selection(&mut self, direction: isize, cx: &mut Context<Self>) {
        let items = self.visible_items(cx);
        if items.is_empty() {
            return;
        }
        let current = self
            .selected
            .and_then(|id| items.iter().position(|item| item.id == id));
        let next = match current {
            Some(index) => (index as isize + direction).clamp(0, items.len() as isize - 1) as usize,
            None => 0,
        };
        self.selected = Some(items[next].id);
        self.selected_items.clear();
        self.selected_items.insert(items[next].id);
        self.selection_anchor = Some(items[next].id);
        self.show_settings = false;
        self.sync_media_preview(cx);
        cx.notify();
    }

    fn change_priority(&mut self, delta: i32, cx: &mut Context<Self>) {
        let Some(item) = self.selected_item().cloned() else {
            return;
        };
        let priority = (item.priority + delta).clamp(-10, 10);
        let ids = self.selection_ids();
        let count = ids.len();
        for id in ids {
            self.manager.set_priority(id, priority);
        }
        self.status_message = if count > 1 {
            format!("Priority {priority} for {count} selected")
        } else {
            format!("Priority {priority}")
        }
        .into();
        self.refresh_snapshot();
        cx.notify();
    }

    fn export_downloads(&mut self, cx: &mut Context<Self>) {
        let Some(path) = state_file_dialog(true) else {
            self.status_message = "Export cancelled or file picker unavailable".into();
            cx.notify();
            return;
        };
        self.status_message = match self.manager.export_state(&path) {
            Ok(()) => format!("Exported to {}", path.display()).into(),
            Err(err) => err.into(),
        };
        cx.notify();
    }

    fn import_downloads(&mut self, cx: &mut Context<Self>) {
        let Some(path) = state_file_dialog(false) else {
            self.status_message = "Import cancelled or file picker unavailable".into();
            cx.notify();
            return;
        };
        self.status_message = match self.manager.import_state(&path) {
            Ok(count) => format!("Imported {count} downloads").into(),
            Err(err) => err.into(),
        };
        self.refresh_snapshot();
        cx.notify();
    }

    fn selected_item(&self) -> Option<&DownloadItem> {
        self.selected
            .and_then(|id| self.snapshot.items.iter().find(|item| item.id == id))
    }

    fn pause_or_resume(&mut self, id: Uuid, cx: &mut Context<Self>) {
        if let Some(item) = self.snapshot.items.iter().find(|item| item.id == id) {
            match item.status {
                DownloadStatus::Downloading
                | DownloadStatus::Queued
                | DownloadStatus::Merging
                | DownloadStatus::WaitingRetry => {
                    self.manager.pause(id);
                    self.status_message = "Paused".into();
                }
                _ => {
                    self.manager.resume(id);
                    self.status_message = "Resumed".into();
                }
            }
            self.refresh_snapshot();
            cx.notify();
        }
    }

    fn remove_selected(&mut self, delete_file: bool, cx: &mut Context<Self>) {
        let ids = self.selection_ids();
        if ids.is_empty() {
            return;
        }
        let count = ids
            .into_iter()
            .filter(|id| self.manager.remove(*id, delete_file))
            .count();
        self.confirm_remove = None;
        self.selected = None;
        self.selected_items.clear();
        self.selection_anchor = None;
        self.status_message = if delete_file {
            format!("Removed {count} with files")
        } else {
            format!("Removed {count}")
        }
        .into();
        self.refresh_snapshot();
        cx.notify();
    }

    fn open_selected_path(&mut self, reveal: bool, cx: &mut Context<Self>) {
        let Some(item) = self.selected_item().cloned() else {
            return;
        };
        let path = item
            .final_path
            .clone()
            .unwrap_or_else(|| item.destination.join(&item.file_name));
        if !reveal && !path.exists() {
            self.status_message = "The file will be available after the download completes".into();
            cx.notify();
            return;
        }
        self.status_message = match open_path(&path, reveal) {
            Ok(()) => if reveal {
                "Revealed in file manager"
            } else {
                "Opened"
            }
            .into(),
            Err(err) => err.into(),
        };
        cx.notify();
    }

    fn restart_api(&mut self) {
        self._api = None;
        let settings = self.manager.snapshot().settings;
        let (api, status) = start_api(
            &self.manager,
            settings.remote_control_enabled,
            settings.remote_control_port,
        );
        self._api = api;
        self.status_message = status.into();
    }

    fn save_settings(&mut self, cx: &mut Context<Self>) {
        let dir = self.download_dir_input.read(cx).value().to_string();
        let max_concurrent = self.max_concurrent_input.read(cx).value().to_string();
        let parts = self.parts_input.read(cx).value().to_string();
        let speed_limit = self.speed_limit_input.read(cx).value().to_string();
        let retry_limit = self.retry_limit_input.read(cx).value().to_string();
        let user_agent = self.user_agent_input.read(cx).value().to_string();
        let proxy = self.proxy_input.read(cx).value().to_string();
        let video_quality = self.video_quality_input.read(cx).value().to_string();
        let torrent_seed = self.torrent_seed_input.read(cx).value().to_string();
        let torrent_port = self.torrent_port_input.read(cx).value().to_string();
        let dht_port = self.dht_port_input.read(cx).value().to_string();
        let torrent_connections = self.torrent_connections_input.read(cx).value().to_string();
        let trackers = self.trackers_input.read(cx).value().to_string();
        let schedule_start = self.schedule_start_input.read(cx).value().to_string();
        let schedule_end = self.schedule_end_input.read(cx).value().to_string();
        let remote_port = self.remote_port_input.read(cx).value().to_string();

        let mut validated = self.manager.snapshot().settings;
        if let Err(error) = apply_settings_form(
            &mut validated,
            SettingsFormValues {
                download_dir: &dir,
                max_concurrent: &max_concurrent,
                parts: &parts,
                speed_limit: &speed_limit,
                retry_limit: &retry_limit,
                user_agent: &user_agent,
                proxy: &proxy,
                video_quality: &video_quality,
                torrent_seed: &torrent_seed,
                torrent_port: &torrent_port,
                dht_port: &dht_port,
                torrent_connections: &torrent_connections,
                trackers: &trackers,
                schedule_start: &schedule_start,
                schedule_end: &schedule_end,
                remote_port: &remote_port,
            },
        ) {
            self.status_message = error.into();
            cx.notify();
            return;
        }

        let previous_port = self.manager.snapshot().settings.remote_control_port;
        let port_changed = validated.remote_control_port != previous_port;
        self.manager
            .update_settings(|settings| *settings = validated.clone());
        if port_changed {
            self.restart_api();
        } else {
            self.status_message = "Settings saved".into();
        }
        self.refresh_snapshot();
        cx.notify();
    }
}

fn open_path(path: &Path, reveal: bool) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    {
        let mut command = Command::new("open");
        if reveal {
            command.arg("-R");
        }
        command.arg(path);
        return command
            .spawn()
            .map(|_| ())
            .map_err(|err| format!("Cannot open path: {err}"));
    }
    #[cfg(target_os = "windows")]
    {
        let result = if reveal {
            Command::new("explorer")
                .arg(format!("/select,{}", path.display()))
                .spawn()
        } else {
            Command::new("explorer").arg(path).spawn()
        };
        return result
            .map(|_| ())
            .map_err(|err| format!("Cannot open path: {err}"));
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if reveal {
            return linux_reveal_path(path);
        }
        if linux_registered_handler_missing(path) {
            return Err(format!(
                "No application is registered to open {} files; use Reveal instead",
                path.extension()
                    .and_then(|value| value.to_str())
                    .filter(|value| !value.is_empty())
                    .unwrap_or("this type of")
            ));
        }
        Command::new("xdg-open")
            .arg(path)
            .spawn()
            .map(|_| ())
            .map_err(|err| format!("Cannot launch system opener: {err}"))
    }
}

#[cfg(all(unix, not(target_os = "macos")))]
fn linux_reveal_path(path: &Path) -> Result<(), String> {
    let parent = path.parent().unwrap_or(path);
    let file_managers: &[(&str, &[&str])] = &[
        ("dolphin", &["--select"]),
        ("nautilus", &["--select"]),
        ("nemo", &[]),
        ("thunar", &[]),
        ("pcmanfm", &[]),
    ];
    for (program, extra_args) in file_managers {
        let mut command = Command::new(program);
        command.args(*extra_args);
        if matches!(*program, "thunar" | "pcmanfm") {
            command.arg(parent);
        } else {
            command.arg(path);
        }
        if command.spawn().is_ok() {
            return Ok(());
        }
    }
    Command::new("xdg-open")
        .arg(parent)
        .spawn()
        .map(|_| ())
        .map_err(|err| format!("Cannot launch a file manager: {err}"))
}

#[cfg(all(unix, not(target_os = "macos")))]
fn linux_registered_handler_missing(path: &Path) -> bool {
    let Ok(filetype) = Command::new("xdg-mime")
        .args(["query", "filetype"])
        .arg(path)
        .output()
    else {
        return false;
    };
    if !filetype.status.success() {
        return false;
    }
    let mime = String::from_utf8_lossy(&filetype.stdout);
    let Some(mime) = mime
        .lines()
        .next()
        .map(str::trim)
        .filter(|mime| !mime.is_empty())
    else {
        return false;
    };
    let Ok(default) = Command::new("xdg-mime")
        .args(["query", "default", mime])
        .output()
    else {
        return false;
    };
    default.status.success() && String::from_utf8_lossy(&default.stdout).trim().is_empty()
}
impl SwiftLoadApp {
    fn notify_status_transitions(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        for item in &self.snapshot.items {
            let previous = self.known_statuses.insert(item.id, item.status);
            let new_fast_transition = previous.is_none()
                && Utc::now()
                    .signed_duration_since(item.created_at)
                    .num_seconds()
                    <= 10;
            let was_active = new_fast_transition
                || previous.is_some_and(|status| {
                    status.is_active()
                        || matches!(
                            status,
                            DownloadStatus::Queued | DownloadStatus::WaitingRetry
                        )
                });
            if !was_active {
                continue;
            }
            let name = item.display_name().to_string();
            match item.status {
                DownloadStatus::Completed => {
                    window.push_notification(
                        Notification::success(format!("{name} completed"))
                            .title("Download finished")
                            .placement(Anchor::BottomRight)
                            .in_app_and_system(),
                        cx,
                    );
                    if let Some(path) = item.final_path.clone() {
                        let result = match self.snapshot.settings.completion_action.as_str() {
                            "open" => Some(open_path(&path, false)),
                            "reveal" => Some(open_path(&path, true)),
                            _ => None,
                        };
                        if let Some(Err(err)) = result {
                            log::warn!("completion action failed: {err}");
                        }
                    }
                }
                DownloadStatus::Failed => window.push_notification(
                    Notification::error(format!("{name} failed"))
                        .title("Download failed")
                        .placement(Anchor::BottomRight)
                        .in_app_and_system(),
                    cx,
                ),
                _ => {}
            }
        }
    }
}

impl Render for SwiftLoadApp {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.refresh_snapshot();
        self.notify_status_transitions(window, cx);
        let query = self
            .search_input
            .read(cx)
            .value()
            .to_string()
            .to_lowercase();
        let items = self.visible_items(cx);
        if !query.trim().is_empty()
            && self
                .selected
                .is_some_and(|selected| !items.iter().any(|item| item.id == selected))
        {
            self.selected = items.first().map(|item| item.id);
        }
        let active = self
            .snapshot
            .items
            .iter()
            .filter(|item| item.status.is_active())
            .count();
        let completed = self
            .snapshot
            .items
            .iter()
            .filter(|item| item.status == DownloadStatus::Completed)
            .count();
        let total_speed: f64 = self
            .snapshot
            .items
            .iter()
            .map(|item| item.speed_bytes_per_second)
            .sum();
        let selected_id = self.selected;
        let selected_count = self
            .selected_items
            .len()
            .max(usize::from(self.selected.is_some()));

        div()
            .flex()
            .flex_col()
            .size_full()
            .bg(cx.theme().background)
            .text_color(cx.theme().foreground)
            .track_focus(&self.focus_handle)
            .key_context("SwiftLoad")
            .on_drop(cx.listener(|this, paths: &ExternalPaths, _, cx| {
                this.add_dropped_paths(paths, cx);
            }))
            .on_action(cx.listener(|this, _: &AddFromClipboard, window, cx| {
                if let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) {
                    this.add_url(text.to_string(), window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &AddTorrentFile, _, cx| {
                this.pick_torrent_file(cx);
            }))
            .on_action(cx.listener(|this, _: &StartSiteCopy, _, cx| {
                this.start_site_copy(cx);
            }))
            .on_action(cx.listener(|this, _: &UpdateLinkFromInput, window, cx| {
                this.update_selected_link(window, cx);
            }))
            .on_action(cx.listener(|this, _: &CopySelectedUrl, _, cx| {
                this.copy_selected_url(cx);
            }))
            .on_action(cx.listener(|this, _: &SelectAllVisible, _, cx| {
                this.select_all_visible(cx);
            }))
            .on_action(cx.listener(|this, _: &CancelSelected, _, cx| {
                this.cancel_selection(cx);
            }))
            .on_action(cx.listener(|this, _: &FocusUrlInput, window, cx| {
                this.url_input
                    .update(cx, |input, cx| input.focus(window, cx));
            }))
            .on_action(cx.listener(|this, _: &FocusSearch, window, cx| {
                this.search_input
                    .update(cx, |input, cx| input.focus(window, cx));
            }))
            .on_action(cx.listener(|this, _: &ToggleSettings, _, cx| {
                this.show_settings = !this.show_settings;
                this.sync_media_preview(cx);
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &PauseOrResumeSelected, _, cx| {
                this.pause_or_resume_selection(cx);
            }))
            .on_action(cx.listener(|this, _: &PauseAll, _, cx| {
                let ids: Vec<_> = this
                    .snapshot
                    .items
                    .iter()
                    .filter(|item| item.status.can_pause())
                    .map(|item| item.id)
                    .collect();
                let count = ids.into_iter().filter(|id| this.manager.pause(*id)).count();
                this.status_message = if count == 0 {
                    "No active downloads to pause".into()
                } else {
                    format!("Paused {count} downloads").into()
                };
                this.refresh_snapshot();
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &ResumeAll, _, cx| {
                let ids: Vec<_> = this
                    .snapshot
                    .items
                    .iter()
                    .filter(|item| item.status.can_resume())
                    .map(|item| item.id)
                    .collect();
                let count = ids
                    .into_iter()
                    .filter(|id| this.manager.resume(*id))
                    .count();
                this.status_message = if count == 0 {
                    "No paused downloads to resume".into()
                } else {
                    format!("Resumed {count} downloads").into()
                };
                this.refresh_snapshot();
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &RetrySelected, _, cx| {
                let count = this
                    .selection_ids()
                    .into_iter()
                    .filter(|id| this.manager.retry(*id))
                    .count();
                this.status_message = format!("Retried {count} selected").into();
                this.refresh_snapshot();
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &RemoveSelected, _, cx| {
                if !this.selection_ids().is_empty() {
                    this.confirm_remove = this.selected;
                    cx.notify();
                }
            }))
            .on_action(
                cx.listener(|this, _: &OpenSelected, _, cx| this.open_selected_path(false, cx)),
            )
            .on_action(
                cx.listener(|this, _: &RevealSelected, _, cx| this.open_selected_path(true, cx)),
            )
            .on_action(cx.listener(|this, _: &ClearCompleted, _, cx| {
                this.confirm_clear_completed = true;
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &MoveSelectionUp, _, cx| {
                this.move_selection(-1, cx);
            }))
            .on_action(cx.listener(|this, _: &MoveSelectionDown, _, cx| {
                this.move_selection(1, cx);
            }))
            .on_action(cx.listener(|this, _: &ExtendSelectionUp, _, cx| {
                this.extend_selection(-1, cx);
            }))
            .on_action(cx.listener(|this, _: &ExtendSelectionDown, _, cx| {
                this.extend_selection(1, cx);
            }))
            .on_action(cx.listener(|this, _: &ClearSelectionOrSearch, window, cx| {
                this.clear_selection_or_search(window, cx);
            }))
            .on_action(cx.listener(|this, _: &IncreasePriority, _, cx| {
                this.change_priority(1, cx);
            }))
            .on_action(cx.listener(|this, _: &DecreasePriority, _, cx| {
                this.change_priority(-1, cx);
            }))
            .on_action(cx.listener(|this, _: &ToggleMonochromeTheme, _, cx| {
                this.dark = !this.dark;
                let dark = this.dark;
                this.manager.update_settings(|settings| {
                    settings.monochrome_dark = dark;
                });
                apply_monochrome_theme(dark, cx);
                cx.notify();
            }))
            .child(self.render_toolbar(active, completed, total_speed, cx))
            .when_some(self.confirm_remove, |this, _id| {
                this.child(
                    div()
                        .flex()
                        .items_center()
                        .gap_2()
                        .px_4()
                        .py_2()
                        .bg(cx.theme().secondary)
                        .child(if self.selection_ids().len() > 1 {
                            format!("Remove {} selected downloads?", self.selection_ids().len())
                        } else {
                            "Remove this download?".into()
                        })
                        .child(
                            Button::new("remove-entry")
                                .small()
                                .label("Remove entry")
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.remove_selected(false, cx)
                                })),
                        )
                        .child(
                            Button::new("remove-file")
                                .small()
                                .danger()
                                .label("Remove + file")
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.remove_selected(true, cx)
                                })),
                        )
                        .child(
                            Button::new("cancel-remove")
                                .small()
                                .ghost()
                                .label("Cancel")
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.confirm_remove = None;
                                    cx.notify();
                                })),
                        ),
                )
            })
            .when(self.confirm_clear_completed, |this| {
                this.child(
                    div()
                        .flex()
                        .items_center()
                        .gap_2()
                        .px_4()
                        .py_2()
                        .bg(cx.theme().secondary)
                        .child("Clear all completed entries? Downloaded files stay on disk.")
                        .child(
                            Button::new("confirm-clear-completed")
                                .small()
                                .danger()
                                .label("Clear completed")
                                .on_click(cx.listener(|this, _, _, cx| {
                                    let count = this.manager.clear_completed();
                                    this.confirm_clear_completed = false;
                                    this.status_message =
                                        format!("Cleared {count} completed").into();
                                    this.refresh_snapshot();
                                    cx.notify();
                                })),
                        )
                        .child(
                            Button::new("cancel-clear-completed")
                                .small()
                                .ghost()
                                .label("Cancel")
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.confirm_clear_completed = false;
                                    cx.notify();
                                })),
                        ),
                )
            })
            .child(
                div()
                    .flex()
                    .flex_1()
                    .min_h_0()
                    .child(self.render_transfer_list(items, selected_id, selected_count, cx))
                    .child(self.render_detail_or_settings(cx)),
            )
            .child(self.render_footer(cx))
    }
}

impl SwiftLoadApp {
    fn render_toolbar(
        &mut self,
        active: usize,
        completed: usize,
        total_speed: f64,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        div()
            .flex()
            .items_center()
            .gap_3()
            .px_4()
            .py_3()
            .border_b_1()
            .border_color(cx.theme().border)
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .w(px(232.))
                    .child(
                        div()
                            .size(px(28.))
                            .rounded(px(6.))
                            .bg(cx.theme().foreground)
                            .text_color(cx.theme().background)
                            .flex()
                            .items_center()
                            .justify_center()
                            .text_sm()
                            .child("↓"),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .child(Label::new("SwiftLoad").text_lg())
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(cx.theme().muted_foreground)
                                    .child(format!(
                                        "{active} active · {completed} done · {}",
                                        format_speed(total_speed)
                                    )),
                            ),
                    ),
            )
            .child(div().flex_1().child(Input::new(&self.url_input)))
            .child(
                Button::new("add")
                    .primary()
                    .label("Add")
                    .icon(IconName::Plus)
                    .on_click(cx.listener(|this, _, window, cx| this.add_from_input(window, cx))),
            )
            .child(
                Button::new("paste-add")
                    .outline()
                    .icon(IconName::ClipboardPaste)
                    .label("Paste")
                    .on_click(cx.listener(|this, _, window, cx| {
                        if let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) {
                            this.add_url(text.to_string(), window, cx);
                        }
                    })),
            )
            .child(
                Button::new("copy-site")
                    .outline()
                    .icon(IconName::Globe)
                    .label("Copy site")
                    .on_click(cx.listener(|this, _, _, cx| this.start_site_copy(cx))),
            )
            .child(div().w(px(210.)).child(Input::new(&self.search_input)))
            .child(
                Button::new("settings-toggle")
                    .ghost()
                    .icon(if self.show_settings {
                        IconName::List
                    } else {
                        IconName::Settings
                    })
                    .label(if self.show_settings {
                        "Details"
                    } else {
                        "Settings"
                    })
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.show_settings = !this.show_settings;
                        this.sync_media_preview(cx);
                        cx.notify();
                    })),
            )
    }

    fn render_transfer_list(
        &mut self,
        items: Vec<DownloadItem>,
        selected_id: Option<Uuid>,
        selected_count: usize,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let row_count = items.len();
        let view = cx.entity();
        let rows =
            items.into_iter().map(|item| {
                let id = item.id;
                let selected = self.selected_items.contains(&id)
                    || (self.selected_items.is_empty() && selected_id == Some(id));
                let status = status_name(item.status);
                let menu_view = view.clone();
                let copy_url = item.url.clone();
                let copy_path = item.final_path.clone();
                div()
                    .id(format!("download-{}", id))
                    .flex()
                    .flex_col()
                    .gap_1()
                    .px_3()
                    .py_2()
                    .border_b_1()
                    .border_color(cx.theme().border)
                    .when(selected, |this| this.bg(cx.theme().list_active))
                    .on_drag(
                        DragTransferRow {
                            id,
                            name: item.display_name().into(),
                        },
                        |drag, _, _, cx| {
                            cx.stop_propagation();
                            cx.new(|_| drag.clone())
                        },
                    )
                    .drag_over::<DragTransferRow>(|style, _, _, cx| style.bg(cx.theme().list_hover))
                    .on_drop(cx.listener(move |this, drag: &DragTransferRow, _, cx| {
                        if drag.id == id {
                            return;
                        }
                        if let Some(target_index) =
                            this.snapshot.items.iter().position(|item| item.id == id)
                            && this.manager.reorder(drag.id, target_index)
                        {
                            this.status_message = "Queue order updated".into();
                            this.refresh_snapshot();
                            cx.notify();
                        }
                    }))
                    .on_click(cx.listener(move |this, event: &ClickEvent, window, cx| {
                        let secondary = if cx.platform_info().is_mac() {
                            event.modifiers().platform
                        } else {
                            event.modifiers().control
                        };
                        this.select_transfer(id, event.modifiers().shift, secondary, cx);
                        let focus = this.focus_handle.clone();
                        focus.focus(window, cx);
                        cx.notify();
                    }))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .flex_1()
                                    .text_sm()
                                    .child(item.display_name().to_string()),
                            )
                            .child(
                                div()
                                    .px_2()
                                    .py_0p5()
                                    .rounded(cx.theme().radius)
                                    .bg(cx.theme().secondary)
                                    .text_xs()
                                    .child(status),
                            )
                            .when(item.status.is_active(), |this| {
                                this.child(
                                    Button::new(format!("row-pause-{id}"))
                                        .small()
                                        .ghost()
                                        .icon(IconName::Pause)
                                        .label("Pause")
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.manager.pause(id);
                                            this.refresh_snapshot();
                                            cx.notify();
                                        })),
                                )
                            })
                            .when(item.status.can_resume(), |this| {
                                this.child(
                                    Button::new(format!("row-resume-{id}"))
                                        .small()
                                        .ghost()
                                        .icon(IconName::Play)
                                        .label("Resume")
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.manager.resume(id);
                                            this.refresh_snapshot();
                                            cx.notify();
                                        })),
                                )
                            })
                            .child(
                                Button::new(format!("row-remove-{id}"))
                                    .small()
                                    .ghost()
                                    .label("×")
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        if !this.selected_items.contains(&id) {
                                            this.selected_items.clear();
                                            this.selected_items.insert(id);
                                            this.selection_anchor = Some(id);
                                        }
                                        this.selected = Some(id);
                                        this.confirm_remove = Some(id);
                                        cx.notify();
                                    })),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(
                                div().flex_1().child(
                                    Progress::new(format!("progress-{id}"))
                                        .small()
                                        .color(cx.theme().muted_foreground)
                                        .value(item.progress() * 100.),
                                ),
                            )
                            .child(
                                div()
                                    .w(px(170.))
                                    .text_xs()
                                    .text_color(cx.theme().muted_foreground)
                                    .child(transfer_row_meta(&item)),
                            ),
                    )
                    .context_menu({
                        let can_cancel = matches!(
                            item.status,
                            DownloadStatus::Queued
                                | DownloadStatus::Downloading
                                | DownloadStatus::Merging
                                | DownloadStatus::WaitingRetry
                        );
                        let can_retry = matches!(
                            item.status,
                            DownloadStatus::Failed
                                | DownloadStatus::Canceled
                                | DownloadStatus::WaitingRetry
                                | DownloadStatus::Completed
                        );
                        let can_open = item.final_path.as_ref().is_some_and(|path| path.is_file());
                        move |menu, window, _| {
                            menu.item(PopupMenuItem::new("Pause / Resume").on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    this.pause_or_resume_selection(cx);
                                }),
                            ))
                            .item(PopupMenuItem::new("Cancel").disabled(!can_cancel).on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    this.cancel_selection(cx);
                                }),
                            ))
                            .item(PopupMenuItem::new("Retry").disabled(!can_retry).on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    let count = this
                                        .selection_ids()
                                        .into_iter()
                                        .filter(|selected| this.manager.retry(*selected))
                                        .count();
                                    this.status_message =
                                        format!("Retried {count} selected").into();
                                    this.refresh_snapshot();
                                    cx.notify();
                                }),
                            ))
                            .separator()
                            .item(PopupMenuItem::new("Open").disabled(!can_open).on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    this.open_selected_path(false, cx);
                                }),
                            ))
                            .item(PopupMenuItem::new("Reveal in Folder").on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    this.open_selected_path(true, cx);
                                }),
                            ))
                            .separator()
                            .item({
                                let copy_url = copy_url.clone();
                                PopupMenuItem::new("Copy URL").on_click(window.listener_for(
                                    &menu_view,
                                    move |this, _, _, cx| {
                                        this.write_clipboard(copy_url.clone(), cx);
                                        this.status_message = "URL copied".into();
                                        cx.notify();
                                    },
                                ))
                            })
                            .item({
                                let copy_path = copy_path.clone();
                                PopupMenuItem::new("Copy File Path")
                                    .disabled(copy_path.is_none())
                                    .on_click(window.listener_for(
                                        &menu_view,
                                        move |this, _, _, cx| {
                                            if let Some(path) = copy_path.as_ref() {
                                                this.write_clipboard(
                                                    path.to_string_lossy().to_string(),
                                                    cx,
                                                );
                                                this.status_message = "File path copied".into();
                                                cx.notify();
                                            }
                                        },
                                    ))
                            })
                            .separator()
                            .item(PopupMenuItem::new("Increase Priority").on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    this.change_priority(1, cx);
                                }),
                            ))
                            .item(PopupMenuItem::new("Decrease Priority").on_click(
                                window.listener_for(&menu_view, move |this, _, _, cx| {
                                    this.prepare_context_selection(id);
                                    this.change_priority(-1, cx);
                                }),
                            ))
                            .separator()
                            .item(
                                PopupMenuItem::new("Remove…").danger().on_click(
                                    window.listener_for(&menu_view, move |this, _, _, cx| {
                                        this.prepare_context_selection(id);
                                        this.confirm_remove = Some(id);
                                        cx.notify();
                                    }),
                                ),
                            )
                        }
                    })
            });
        div()
            .flex()
            .flex_col()
            .w(relative(0.34))
            .min_w(px(360.))
            .max_w(px(560.))
            .h_full()
            .border_r_1()
            .border_color(cx.theme().border)
            .child(
                div()
                    .flex()
                    .items_center()
                    .px_3()
                    .py_2()
                    .border_b_1()
                    .border_color(cx.theme().border)
                    .text_sm()
                    .child(div().flex_1().child(if selected_count > 1 {
                        format!("Transfers ({row_count}) · {selected_count} selected")
                    } else {
                        format!("Transfers ({row_count})")
                    }))
                    .child(
                        Button::new("cycle-sort")
                            .small()
                            .ghost()
                            .label(format!("Sort: {}", self.sort_mode.label()))
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.sort_mode = this.sort_mode.next();
                                cx.notify();
                            })),
                    ),
            )
            .child(
                div()
                    .id("transfer-list")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .on_click(cx.listener(|this, _, window, cx| {
                        let focus = this.focus_handle.clone();
                        focus.focus(window, cx);
                    }))
                    .children(rows),
            )
    }

    fn render_detail_or_settings(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        if self.show_settings {
            return self.render_settings(cx).into_any_element();
        }
        self.render_detail(cx).into_any_element()
    }

    fn render_settings(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .id("settings-scroll")
            .flex()
            .flex_col()
            .gap_4()
            .flex_1()
            .min_w_0()
            .w_full()
            .max_w(px(980.))
            .mx_auto()
            .h_full()
            .min_h_0()
            .overflow_y_scroll()
            .p_4()
            .child(
                div()
                    .flex()
                    .items_center()
                    .child(div().flex_1().child(Label::new("Settings").text_lg()))
                    .child(
                        Button::new("save-settings-top")
                            .primary()
                            .label("Save settings")
                            .on_click(cx.listener(|this, _, _, cx| this.save_settings(cx))),
                    ),
            )
            .child(settings_section("Downloads", cx))
            .child(setting_row("Download directory", Input::new(&self.download_dir_input).into_any_element()))
            .child(setting_row("Concurrent downloads", Input::new(&self.max_concurrent_input).into_any_element()))
            .child(setting_row("Segments per download", Input::new(&self.parts_input).into_any_element()))
            .child(setting_row("Global speed limit, MB/s", Input::new(&self.speed_limit_input).into_any_element()))
            .child(setting_row("Automatic retry limit", Input::new(&self.retry_limit_input).into_any_element()))
            .child(settings_section("Network and automation", cx))
            .child(setting_row("User-Agent", Input::new(&self.user_agent_input).into_any_element()))
            .child(setting_row("Proxy", Input::new(&self.proxy_input).into_any_element()))
            .child(setting_row("Local API port", Input::new(&self.remote_port_input).into_any_element()))
            .child(settings_section("Torrents and video", cx))
            .child(setting_row("Video quality", Input::new(&self.video_quality_input).into_any_element()))
            .child(setting_row("Torrent seed minutes", Input::new(&self.torrent_seed_input).into_any_element()))
            .child(setting_row("Torrent TCP port", Input::new(&self.torrent_port_input).into_any_element()))
            .child(setting_row("Torrent DHT port", Input::new(&self.dht_port_input).into_any_element()))
            .child(setting_row("Torrent peer limit", Input::new(&self.torrent_connections_input).into_any_element()))
            .child(setting_row("Extra trackers", Input::new(&self.trackers_input).into_any_element()))
            .child(setting_row("Schedule start HH:MM", Input::new(&self.schedule_start_input).into_any_element()))
            .child(setting_row("Schedule end HH:MM", Input::new(&self.schedule_end_input).into_any_element()))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .gap_2()
                    .w_full()
                    .min_w_0()
                    .child(
                        Button::new("save-settings")
                            .primary()
                            .label("Save settings")
                            .on_click(cx.listener(|this, _, _, cx| this.save_settings(cx))),
                    )
                    .child(
                        Button::new("auto-retry-toggle")
                            .outline()
                            .label(if self.snapshot.settings.auto_retry { "Auto retry on" } else { "Auto retry off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.auto_retry;
                                this.manager.update_settings(|settings| {
                                    settings.auto_retry = enabled;
                                });
                                this.status_message = if enabled { "Auto retry enabled" } else { "Auto retry disabled" }.into();
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("remote-api-toggle")
                            .outline()
                            .label(if self.snapshot.settings.remote_control_enabled { "Local API on" } else { "Local API off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.remote_control_enabled;
                                this.manager.update_settings(|settings| {
                                    settings.remote_control_enabled = enabled;
                                });
                                this.restart_api();
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("clipboard-monitor-toggle")
                            .outline()
                            .label(if self.snapshot.settings.monitor_clipboard { "Clipboard monitor on" } else { "Clipboard monitor off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.monitor_clipboard;
                                this.manager.update_settings(|settings| {
                                    settings.monitor_clipboard = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("auto-categorize-toggle")
                            .outline()
                            .label(if self.snapshot.settings.auto_categorize_downloads { "Auto categories on" } else { "Auto categories off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.auto_categorize_downloads;
                                this.manager.update_settings(|settings| {
                                    settings.auto_categorize_downloads = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("category-subfolders-toggle")
                            .outline()
                            .label(if self.snapshot.settings.use_category_subfolders { "Category folders on" } else { "Category folders off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.use_category_subfolders;
                                this.manager.update_settings(|settings| {
                                    settings.use_category_subfolders = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("completion-action-toggle")
                            .outline()
                            .label(format!("Completion: {}", self.snapshot.settings.completion_action))
                            .on_click(cx.listener(|this, _, _, cx| {
                                let next = match this.snapshot.settings.completion_action.as_str() {
                                    "none" => "reveal",
                                    "reveal" => "open",
                                    _ => "none",
                                };
                                this.manager.update_settings(|settings| {
                                    settings.completion_action = next.into();
                                });
                                this.status_message = format!("Completion action: {next}").into();
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("schedule-toggle")
                            .outline()
                            .label(if self.snapshot.settings.schedule_enabled { "Schedule on" } else { "Schedule off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.schedule_enabled;
                                this.manager.update_settings(|settings| {
                                    settings.schedule_enabled = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("torrent-sequential-toggle")
                            .outline()
                            .label(if self.snapshot.settings.torrent_sequential { "Sequential on" } else { "Sequential off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.torrent_sequential;
                                this.manager.update_settings(|settings| {
                                    settings.torrent_sequential = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("torrent-upnp-toggle")
                            .outline()
                            .label(if self.snapshot.settings.torrent_upnp { "UPnP on" } else { "UPnP off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.torrent_upnp;
                                this.manager.update_settings(|settings| {
                                    settings.torrent_upnp = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("torrent-natpmp-toggle")
                            .outline()
                            .label(if self.snapshot.settings.torrent_nat_pmp { "NAT-PMP on" } else { "NAT-PMP off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.torrent_nat_pmp;
                                this.manager.update_settings(|settings| {
                                    settings.torrent_nat_pmp = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("video-subtitles-toggle")
                            .outline()
                            .label(if self.snapshot.settings.video_subtitles { "Subtitles on" } else { "Subtitles off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.video_subtitles;
                                this.manager.update_settings(|settings| {
                                    settings.video_subtitles = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("video-thumbnail-toggle")
                            .outline()
                            .label(if self.snapshot.settings.video_thumbnail { "Thumbnails on" } else { "Thumbnails off" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                let enabled = !this.snapshot.settings.video_thumbnail;
                                this.manager.update_settings(|settings| {
                                    settings.video_thumbnail = enabled;
                                });
                                this.refresh_snapshot();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("theme-toggle")
                            .outline()
                            .label(if self.dark { "Light monochrome" } else { "Dark monochrome" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.dark = !this.dark;
                                let dark = this.dark;
                                this.manager.update_settings(|settings| {
                                    settings.monochrome_dark = dark;
                                });
                                apply_monochrome_theme(dark, cx);
                                cx.notify();
                            })),
                    ),
            )
            .child(
                div()
                    .flex()
                    .gap_2()
                    .child(
                        Button::new("import-downloads")
                            .outline()
                            .label("Import JSON")
                            .on_click(cx.listener(|this, _, _, cx| this.import_downloads(cx))),
                    )
                    .child(
                        Button::new("export-downloads")
                            .outline()
                            .label("Export JSON")
                            .on_click(cx.listener(|this, _, _, cx| this.export_downloads(cx))),
                    ),
            )
            .child(
                div()
                    .text_xs()
                    .text_color(cx.theme().muted_foreground)
                    .child("The alternative client is intentionally monochrome: state is carried by text, position and motion rather than accent color. Paste several URLs at once for batch adding; import/export uses the portable JSON state format."),
            )
    }

    fn render_detail(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let has_items = !self.snapshot.items.is_empty();
        let Some(item) = self.selected_item().cloned() else {
            return div()
                .flex()
                .flex_col()
                .flex_1()
                .items_center()
                .justify_center()
                .gap_3()
                .child(
                    Label::new(if has_items {
                        "Select a transfer"
                    } else {
                        "Downloads start here"
                    })
                    .text_lg(),
                )
                .child(
                    div()
                        .text_sm()
                        .text_color(cx.theme().muted_foreground)
                        .max_w(px(430.))
                        .child(if has_items {
                            "Choose a download in the list to inspect progress, segments, files and actions."
                        } else {
                            "Paste one or many links into the field above, drop a .torrent or URL-list file into the window, then press Enter."
                        }),
                )
                .when(!has_items, |this| {
                    this.child(
                        div()
                            .flex()
                            .gap_2()
                            .child(
                                Button::new("empty-paste-add")
                                    .primary()
                                    .icon(IconName::ClipboardPaste)
                                    .label("Paste link")
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        if let Some(text) =
                                            cx.read_from_clipboard().and_then(|item| item.text())
                                        {
                                            this.add_url(text.to_string(), window, cx);
                                        }
                                    })),
                            )
                            .child(
                                Button::new("empty-add-torrent")
                                    .outline()
                                    .icon(IconName::Magnet)
                                    .label("Add torrent")
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.pick_torrent_file(cx)
                                    })),
                            ),
                    )
                });
        };
        let id = item.id;
        let copy_url = item.url.clone();
        let stream_active = matches!(
            item.status,
            DownloadStatus::Downloading | DownloadStatus::Merging
        );
        let raw_speeds: Vec<f64> = self
            .item_speed_history
            .get(&id)
            .map(|history| history.iter().copied().collect())
            .unwrap_or_default();
        let active_speeds = speed_graph_samples(&raw_speeds);
        let show_speed_graph = stream_active || active_speeds.iter().any(|speed| *speed > 0.0);
        let max_speed = active_speeds.iter().copied().fold(1.0_f64, f64::max);
        let graph_bars = active_speeds
            .iter()
            .enumerate()
            .map(|(index, speed)| {
                let height = 4.0 + (speed / max_speed * 48.0);
                let label = format!("Speed sample {}: {}", index + 1, format_speed(*speed));
                div()
                    .id(format!("speed-sample-{index}"))
                    .w(px(3.))
                    .h(px(height as f32))
                    .rounded(px(1.))
                    .bg(if *speed > 0.0 {
                        cx.theme().foreground
                    } else {
                        cx.theme().muted
                    })
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.status_message = label.clone().into();
                        cx.notify();
                    }))
                    .child("")
                    .into_any_element()
            })
            .collect::<Vec<_>>();

        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .h_full()
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .px_4()
                    .py_3()
                    .border_b_1()
                    .border_color(cx.theme().border)
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .child(Label::new(item.display_name().to_string()).text_lg()),
                    )
                    .when(
                        matches!(
                            item.status,
                            DownloadStatus::Downloading
                                | DownloadStatus::Queued
                                | DownloadStatus::Merging
                                | DownloadStatus::WaitingRetry
                        ),
                        |this| {
                            this.child(action_button(
                                "pause",
                                "Pause",
                                cx.listener(move |this, _, _, cx| this.pause_or_resume(id, cx)),
                            ))
                        },
                    )
                    .when(
                        matches!(
                            item.status,
                            DownloadStatus::Paused
                                | DownloadStatus::Failed
                                | DownloadStatus::Canceled
                        ),
                        |this| {
                            this.child(action_button(
                                "resume",
                                "Resume",
                                cx.listener(move |this, _, _, cx| this.pause_or_resume(id, cx)),
                            ))
                        },
                    )
                    .when(
                        matches!(
                            item.status,
                            DownloadStatus::Downloading
                                | DownloadStatus::Queued
                                | DownloadStatus::Merging
                                | DownloadStatus::WaitingRetry
                        ),
                        |this| {
                            this.child(action_button(
                                "cancel",
                                "Cancel",
                                cx.listener(move |this, _, _, cx| {
                                    this.manager.cancel(id);
                                    this.status_message = "Download canceled".into();
                                    this.refresh_snapshot();
                                    cx.notify();
                                }),
                            ))
                        },
                    )
                    .when(
                        matches!(
                            item.status,
                            DownloadStatus::Failed
                                | DownloadStatus::Canceled
                                | DownloadStatus::WaitingRetry
                                | DownloadStatus::Completed
                        ),
                        |this| {
                            this.child(action_button(
                                "retry",
                                "Retry",
                                cx.listener(move |this, _, _, cx| {
                                    this.manager.retry(id);
                                    this.refresh_snapshot();
                                    cx.notify();
                                }),
                            ))
                        },
                    )
                    .when(
                        item.final_path
                            .as_ref()
                            .is_some_and(|path| path.is_file()),
                        |this| {
                            this.child(action_button(
                                "open",
                                "Open",
                                cx.listener(move |this, _, _, cx| {
                                    this.open_selected_path(false, cx)
                                }),
                            ))
                        },
                    )
                    .when_some(
                        item.stream_url.clone().filter(|_| stream_active),
                        |this, stream_url| {
                            this.child(action_button(
                                "stream",
                                "Stream",
                                cx.listener(move |this, _, _, cx| {
                                    open_url(&stream_url);
                                    this.status_message = "Opened torrent stream".into();
                                    cx.notify();
                                }),
                            ))
                        },
                    )
                    .child(action_button(
                        "reveal",
                        "Reveal",
                        cx.listener(move |this, _, _, cx| this.open_selected_path(true, cx)),
                    ))
                    .child(action_button(
                        "delete",
                        "Delete",
                        cx.listener(move |this, _, _, cx| {
                            this.confirm_remove = Some(id);
                            cx.notify();
                        }),
                    )),
            )
            .when_some(
                self.media_webview
                    .clone()
                    .filter(|_| self.media_url.is_some()),
                |this, webview| {
                    this.child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_2()
                            .px_4()
                            .py_2()
                            .border_b_1()
                            .border_color(cx.theme().border)
                            .child(Label::new("Embedded media preview").text_xs())
                            .child(
                                div()
                                    .w_full()
                                    .h(px(220.))
                                    .border_1()
                                    .border_color(cx.theme().border)
                                    .rounded_md()
                                    .child(webview),
                            ),
                    )
                },
            )
            .child(
                div()
                    .id("detail-scroll")
                    .flex()
                    .flex_col()
                    .gap_4()
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .p_4()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(Label::new("Speed limit").text_xs())
                            .child(
                                Button::new("limit-none")
                                    .outline()
                                    .label("Unlimited")
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.manager.set_speed_limit(id, None);
                                        this.status_message = "Speed limit removed".into();
                                        this.refresh_snapshot();
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("limit-512k")
                                    .outline()
                                    .label("512 KB/s")
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.manager.set_speed_limit(id, Some(512 * 1024));
                                        this.status_message = "Speed limit set to 512 KB/s".into();
                                        this.refresh_snapshot();
                                        cx.notify();
                                    })),
                            )
                            .child(Button::new("limit-1m").outline().label("1 MB/s").on_click(
                                cx.listener(move |this, _, _, cx| {
                                    this.manager.set_speed_limit(id, Some(1024 * 1024));
                                    this.status_message = "Speed limit set to 1 MB/s".into();
                                    this.refresh_snapshot();
                                    cx.notify();
                                }),
                            ))
                            .child(Button::new("limit-5m").outline().label("5 MB/s").on_click(
                                cx.listener(move |this, _, _, cx| {
                                    this.manager.set_speed_limit(id, Some(5 * 1024 * 1024));
                                    this.status_message = "Speed limit set to 5 MB/s".into();
                                    this.refresh_snapshot();
                                    cx.notify();
                                }),
                            )),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(Label::new("Copy").text_xs())
                            .child(
                                Button::new("copy-url")
                                    .outline()
                                    .label("URL")
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.write_clipboard(copy_url.clone(), cx);
                                        this.status_message = "URL copied".into();
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("update-link")
                                    .outline()
                                    .label("Use input as new URL")
                                    .on_click(cx.listener(move |this, _, window, cx| {
                                        this.update_selected_link(window, cx);
                                    })),
                            )
                            .when_some(item.final_path.clone(), |this, path| {
                                this.child(
                                    Button::new("copy-path")
                                        .outline()
                                        .label("Path")
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.write_clipboard(path.to_string_lossy().to_string(), cx);
                                            this.status_message = "Path copied".into();
                                            cx.notify();
                                        })),
                                )
                            })
                            .when_some(item.sha256.clone(), |this, hash| {
                                this.child(
                                    Button::new("copy-sha")
                                        .outline()
                                        .label("SHA-256")
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.write_clipboard(hash.clone(), cx);
                                            this.status_message = "SHA-256 copied".into();
                                            cx.notify();
                                        })),
                                )
                            }),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_2()
                            .child(info_line("Status", status_name(item.status).into(), cx))
                            .child(info_line(
                                "Progress",
                                format!(
                                    "{:.1}% · {} / {}",
                                    item.progress() * 100.0,
                                    format_bytes(item.downloaded),
                                    item.total_size
                                        .map(format_bytes)
                                        .unwrap_or_else(|| "unknown".into())
                                ),
                                cx,
                            ))
                            .child(info_line(
                                "Speed / ETA",
                                format!(
                                    "{} · {}",
                                    format_speed(item.speed_bytes_per_second),
                                    format_eta(item.eta_seconds)
                                ),
                                cx,
                            ))
                            .when(
                                item.engine == swiftload_core::DownloadEngine::WebTorrent
                                    || item.engine == swiftload_core::DownloadEngine::Aria2,
                                |this| {
                                    this.child(info_line(
                                        "Torrent",
                                        format!(
                                            "{} peers · {} files · stream {}",
                                            item.torrent_peers,
                                            item.torrent_files.len(),
                                            if item.stream_url.is_some() {
                                                "ready"
                                            } else {
                                                "not ready"
                                            }
                                        ),
                                        cx,
                                    ))
                                },
                            )
                            .child(info_line("URL", item.url.clone(), cx))
                            .child(info_line(
                                "Destination",
                                item.destination
                                    .join(&item.file_name)
                                    .to_string_lossy()
                                    .to_string(),
                                cx,
                            ))
                            .child(info_line(
                                "Free disk",
                                fs2::available_space(&item.destination)
                                    .map(format_bytes)
                                    .unwrap_or_else(|_| "unknown".into()),
                                cx,
                            ))
                            .when_some(item.final_path.as_ref(), |this, path| {
                                this.child(info_line(
                                    "Final file",
                                    path.to_string_lossy().to_string(),
                                    cx,
                                ))
                            })
                            .when_some(item.sha256.as_ref(), |this, hash| {
                                this.child(info_line("SHA-256", hash.clone(), cx))
                            })
                            .when_some(item.expected_sha256.as_ref(), |this, hash| {
                                this.child(info_line("Expected SHA-256", hash.clone(), cx))
                            })
                            .when_some(item.error.as_ref(), |this, error| {
                                this.child(info_line("Error", error.clone(), cx))
                            }),
                    )
                    .when(!item.external_log.is_empty(), |this| {
                        let log_text = item
                            .external_log
                            .lines()
                            .rev()
                            .take(8)
                            .collect::<Vec<_>>()
                            .into_iter()
                            .rev()
                            .collect::<Vec<_>>()
                            .join("\n");
                        let full_log = item.external_log.clone();
                        this.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_2()
                                .child(
                                    div()
                                        .flex()
                                        .items_center()
                                        .gap_2()
                                        .child(Label::new("Engine log").text_sm())
                                        .child(
                                            Button::new("copy-engine-log")
                                                .outline()
                                                .label("Copy")
                                                .on_click(cx.listener(move |this, _, _, cx| {
                                                    this.write_clipboard(full_log.clone(), cx);
                                                    this.status_message = "Engine log copied".into();
                                                    cx.notify();
                                                })),
                                        ),
                                )
                                .child(
                                    div()
                                        .p_2()
                                        .border_1()
                                        .border_color(cx.theme().border)
                                        .rounded_md()
                                        .text_xs()
                                        .text_color(cx.theme().muted_foreground)
                                        .child(log_text),
                                ),
                        )
                    })
                    .when_some(item.final_path.clone().filter(|path| path.is_file()), |this, path| {
                        let extension = path
                            .extension()
                            .and_then(|value| value.to_str())
                            .unwrap_or_default()
                            .to_ascii_lowercase();
                        let is_image = matches!(extension.as_str(), "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "svg" | "avif");
                        let is_text = text_preview_file(&path);
                        this.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_2()
                                .child(Label::new("Preview").text_sm())
                                .child(
                                    div()
                                        .p_2()
                                        .border_1()
                                        .border_color(cx.theme().border)
                                        .rounded_md()
                                        .when(is_image, |this| {
                                            this.child(
                                                div()
                                                    .w_full()
                                                    .h(px(180.))
                                                    .overflow_hidden()
                                                    .child(
                                                        img(preview_image_path(&path))
                                                            .id(format!("preview-image-{}", item.id))
                                                            .w_full()
                                                            .h_full()
                                                            .object_fit(ObjectFit::Contain)
                                                    .with_loading(|| {
                                                        div().child("Loading preview…").into_any_element()
                                                    })
                                                    .with_fallback(|| {
                                                        div().child("Preview unavailable").into_any_element()
                                                    }),
                                                ),
                                            )
                                        })
                                        .when(is_text, |this| {
                                            let text = std::fs::File::open(&path)
                                                .ok()
                                                .map(|mut file| {
                                                    use std::io::Read as _;
                                                    let mut bytes = vec![0_u8; 4096];
                                                    let count = file.read(&mut bytes).unwrap_or(0);
                                                    bytes.truncate(count);
                                                    String::from_utf8_lossy(&bytes).to_string()
                                                })
                                                .unwrap_or_else(|| "Cannot read preview".into());
                                            this.child(
                                                div()
                                                    .text_xs()
                                                    .text_color(cx.theme().muted_foreground)
                                                    .child(text),
                                            )
                                        })
                                        .when(!is_image && !is_text, |this| {
                                            this.child(
                                                div()
                                                    .text_xs()
                                                    .text_color(cx.theme().muted_foreground)
                                                    .child("Use Open to preview this file type in the system viewer."),
                                            )
                                        }),
                                ),
                        )
                    })
                    .when(show_speed_graph, |this| {
                        this.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_2()
                                .child(Label::new("Speed").text_sm())
                                .child(
                                    div()
                                        .flex()
                                        .items_end()
                                        .gap(px(1.))
                                        .h(px(56.))
                                        .px_2()
                                        .py_1()
                                        .border_1()
                                        .border_color(cx.theme().border)
                                        .rounded(cx.theme().radius)
                                        .children(graph_bars),
                                ),
                        )
                    })
                    .child(self.render_segment_map(&item, cx))
                    .child(self.render_torrent_details(&item, cx))
                    .child(
                        div()
                            .text_xs()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!(
                                "Engine {:?} · {} parts · priority {} · retries {}/{}",
                                item.engine,
                                item.parts,
                                item.priority,
                                item.retry_count,
                                item.max_retries
                            )),
                    ),
            )
    }

    fn render_segment_map(
        &mut self,
        item: &DownloadItem,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        if item.segments.is_empty() {
            return div()
                .flex()
                .flex_col()
                .gap_2()
                .child(Label::new("Transfer map").text_sm())
                .child(
                    div()
                        .text_xs()
                        .text_color(cx.theme().muted_foreground)
                        .child("The server did not advertise range support or metadata has not been probed yet."),
                );
        }
        let cells = item
            .segments
            .iter()
            .cloned()
            .map(|segment| {
                let color = if segment.completed {
                    cx.theme().foreground
                } else if segment.downloaded > 0 {
                    cx.theme().muted_foreground
                } else {
                    cx.theme().muted
                };
                div()
                    .id(format!("segment-{}-{}", item.id, segment.index))
                    .flex_1()
                    .h(px(22.))
                    .border_1()
                    .border_color(cx.theme().border)
                    .bg(color.opacity(if segment.completed {
                        1.0
                    } else {
                        0.35 + segment.progress() * 0.65
                    }))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.status_message = format!(
                            "Segment {}: {} / {} ({:.1}%)",
                            segment.index,
                            format_bytes(segment.downloaded),
                            format_bytes(segment.len()),
                            segment.progress() * 100.0
                        )
                        .into();
                        cx.notify();
                    }))
                    .into_any_element()
            })
            .collect::<Vec<_>>();
        div()
            .flex()
            .flex_col()
            .gap_2()
            .child(Label::new("Transfer map").text_sm())
            .child(div().flex().gap(px(2.)).children(cells))
            .child(
                div()
                    .text_xs()
                    .text_color(cx.theme().muted_foreground)
                    .child(format!(
                        "{} segments · black is complete, gray is partial",
                        item.segments.len()
                    )),
            )
    }

    fn render_torrent_details(
        &mut self,
        item: &DownloadItem,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let has_torrent_data = !item.torrent_files.is_empty()
            || !item.piece_map.is_empty()
            || item.stream_url.is_some()
            || item.torrent_peers > 0;
        let piece_cells = item
            .piece_map
            .iter()
            .enumerate()
            .map(|(index, progress)| {
                let progress = *progress;
                let label = format!("Piece group {index}: {:.1}% complete", progress * 100.0);
                div()
                    .id(format!("piece-{}-{index}", item.id))
                    .flex_1()
                    .h(px(18.))
                    .min_w(px(2.))
                    .border_1()
                    .border_color(cx.theme().border)
                    .bg(cx.theme().foreground.opacity(progress.clamp(0.05, 1.0)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.status_message = label.clone().into();
                        cx.notify();
                    }))
                    .into_any_element()
            })
            .collect::<Vec<_>>();
        let file_rows = item
            .torrent_files
            .iter()
            .take(80)
            .map(|file| {
                let item_id = item.id;
                let file_index = file.index;
                let selected = file.selected;
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(
                        div()
                            .id(format!("torrent-select-{}-{file_index}", item.id))
                            .w(px(24.))
                            .h(px(20.))
                            .border_1()
                            .border_color(cx.theme().border)
                            .rounded(px(3.))
                            .text_xs()
                            .child(if selected { "✓" } else { "" })
                            .on_click(cx.listener(move |this, _, _, cx| {
                                if this.manager.set_torrent_file_selected(item_id, file_index, !selected) {
                                    this.status_message = format!(
                                        "Torrent file #{file_index} {} — active torrents restart with the new selection",
                                        if selected { "excluded" } else { "included" }
                                    )
                                    .into();
                                } else {
                                    this.status_message = "At least one torrent file must stay selected".into();
                                }
                                cx.notify();
                            })),
                    )
                    .child(
                        div()
                            .w(px(34.))
                            .text_xs()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!("#{}", file.index)),
                    )
                    .child(div().flex_1().min_w_0().text_xs().child(file.path.clone()))
                    .child(
                        div().w(px(150.)).child(
                            Progress::new(format!("torrent-file-{}-{}", item.id, file.index))
                                .small()
                                .color(cx.theme().muted_foreground)
                                .value(file.progress() * 100.),
                        ),
                    )
                    .child(
                        div()
                            .w(px(112.))
                            .text_xs()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!(
                                "{:.0}% · {}",
                                file.progress() * 100.,
                                format_bytes(file.total)
                            )),
                    )
                    .into_any_element()
            })
            .collect::<Vec<_>>();
        div()
            .flex()
            .flex_col()
            .gap_2()
            .when(has_torrent_data, |this| {
                this.child(Label::new("Torrent").text_sm())
                    .child(
                        div()
                            .text_xs()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!(
                                "{} peers · {} files · click a piece group for exact progress",
                                item.torrent_peers,
                                item.torrent_files.len()
                            )),
                    )
                    .when(!piece_cells.is_empty(), |this| {
                        this.child(div().flex().gap(px(1.)).children(piece_cells))
                    })
                    .when(!file_rows.is_empty(), |this| {
                        this.child(div().flex().flex_col().gap_1().children(file_rows))
                    })
            })
    }

    fn render_footer(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let active_items = self
            .snapshot
            .items
            .iter()
            .filter(|item| item.status.is_active())
            .collect::<Vec<_>>();
        let active_count = active_items.len();
        let total_speed = active_items
            .iter()
            .map(|item| item.speed_bytes_per_second)
            .sum::<f64>();
        let active_total = active_items
            .iter()
            .filter_map(|item| item.total_size)
            .fold(0_u64, u64::saturating_add);
        let active_downloaded = active_items
            .iter()
            .filter_map(|item| item.total_size.map(|total| item.downloaded.min(total)))
            .fold(0_u64, u64::saturating_add);
        let aggregate_progress = if active_total > 0 {
            (active_downloaded as f32 / active_total as f32).clamp(0.0, 1.0) * 100.0
        } else {
            0.0
        };
        let transfer_summary = if active_total > 0 {
            format!(
                "{active_count} active · {aggregate_progress:.0}% · {}",
                format_speed(total_speed)
            )
        } else {
            format!("{active_count} active · {}", format_speed(total_speed))
        };
        let api_summary = api_footer_text(
            self.snapshot.settings.remote_control_enabled,
            self._api.as_ref().map(ApiServer::port),
        );

        div()
            .flex()
            .items_center()
            .gap_3()
            .px_4()
            .py_2()
            .border_t_1()
            .border_color(cx.theme().border)
            .text_xs()
            .text_color(cx.theme().muted_foreground)
            .child(div().flex_1().child(self.status_message.clone()))
            .when(active_count > 0, |this| {
                this.child(
                    div()
                        .flex()
                        .items_center()
                        .gap_2()
                        .child(
                            div().w(px(110.)).child(
                                Progress::new("aggregate-transfer-progress")
                                    .small()
                                    .color(cx.theme().foreground)
                                    .value(aggregate_progress),
                            ),
                        )
                        .child(transfer_summary),
                )
            })
            .child(api_summary)
            .child(shortcut_hint_text())
    }
}

async fn pick_torrent_file_dialog() -> Option<PathBuf> {
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if linux_portal_unavailable() {
            return smol::unblock(|| {
                let home = dirs::home_dir().unwrap_or_default();
                let output = Command::new("kdialog")
                    .arg("--getopenfilename")
                    .arg(home)
                    .arg("*.torrent")
                    .output()
                    .ok()?;
                if !output.status.success() {
                    return None;
                }
                let path = String::from_utf8_lossy(&output.stdout).trim().to_string();
                (!path.is_empty()).then_some(PathBuf::from(path))
            })
            .await;
        }
    }
    rfd::AsyncFileDialog::new()
        .add_filter("Torrent", &["torrent"])
        .pick_file()
        .await
        .map(|file| file.path().to_path_buf())
}

fn state_file_dialog(save: bool) -> Option<PathBuf> {
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if linux_portal_unavailable() {
            let home = dirs::home_dir().unwrap_or_default();
            let default_path = home.join("swiftload-downloads.json");
            let mut command = Command::new("kdialog");
            if save {
                command
                    .arg("--getsavefilename")
                    .arg(default_path)
                    .arg("*.json");
            } else {
                command.arg("--getopenfilename").arg(home).arg("*.json");
            }
            if let Ok(output) = command.output()
                && output.status.success()
            {
                let path = String::from_utf8_lossy(&output.stdout).trim().to_string();
                if !path.is_empty() {
                    return Some(PathBuf::from(path));
                }
            }
            return None;
        }
    }

    if save {
        rfd::FileDialog::new()
            .set_title("Export SwiftLoad downloads")
            .set_file_name("swiftload-downloads.json")
            .save_file()
    } else {
        rfd::FileDialog::new()
            .set_title("Import SwiftLoad downloads")
            .add_filter("SwiftLoad state", &["json"])
            .pick_file()
    }
}

#[cfg(all(unix, not(target_os = "macos")))]
fn linux_portal_unavailable() -> bool {
    std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_none_or(|value| {
        let value = value.to_string_lossy();
        value
            .strip_prefix("unix:path=")
            .is_some_and(|path| !Path::new(path).exists())
    })
}

fn extract_downloadable_urls(text: &str) -> Vec<String> {
    let starts = Regex::new(r"(?i)(?:https?|ftps?)://|magnet:\?").unwrap();
    let positions: Vec<_> = starts.find_iter(text).map(|value| value.start()).collect();
    positions
        .iter()
        .enumerate()
        .filter_map(|(index, start)| {
            let end = positions.get(index + 1).copied().unwrap_or(text.len());
            let mut slice = &text[*start..end];
            if let Some(whitespace) = slice.find(char::is_whitespace) {
                slice = &slice[..whitespace];
            }
            let trimmed = slice.trim_matches(|character| {
                char::is_whitespace(character)
                    || matches!(character, '<' | '>' | '"' | '\'' | ',' | ';' | '{' | '}')
            });
            (!trimmed.is_empty()).then(|| trimmed.to_string())
        })
        .collect()
}

fn status_name(status: DownloadStatus) -> &'static str {
    match status {
        DownloadStatus::Queued => "queued",
        DownloadStatus::Downloading => "downloading",
        DownloadStatus::Merging => "merging",
        DownloadStatus::Paused => "paused",
        DownloadStatus::WaitingRetry => "retrying",
        DownloadStatus::Completed => "completed",
        DownloadStatus::Failed => "failed",
        DownloadStatus::Canceled => "canceled",
    }
}

fn transfer_row_meta(item: &DownloadItem) -> String {
    let percent = item.progress() * 100.0;
    if item.status.is_active() {
        return format!(
            "{percent:.0}% · {}",
            format_speed(item.speed_bytes_per_second)
        );
    }
    if item.status == DownloadStatus::Completed {
        return item
            .total_size
            .map(format_bytes)
            .unwrap_or_else(|| format_bytes(item.downloaded));
    }
    if let Some(total) = item.total_size {
        return format!("{percent:.0}% of {}", format_bytes(total));
    }
    format_bytes(item.downloaded)
}

fn speed_graph_samples(samples: &[f64]) -> Vec<f64> {
    const TARGET_BARS: usize = 48;
    if samples.len() <= TARGET_BARS {
        return samples.to_vec();
    }
    let bucket_size = samples.len().div_ceil(TARGET_BARS);
    samples
        .chunks(bucket_size)
        .map(|chunk| chunk.iter().sum::<f64>() / chunk.len() as f64)
        .collect()
}

struct SettingsFormValues<'a> {
    download_dir: &'a str,
    max_concurrent: &'a str,
    parts: &'a str,
    speed_limit: &'a str,
    retry_limit: &'a str,
    user_agent: &'a str,
    proxy: &'a str,
    video_quality: &'a str,
    torrent_seed: &'a str,
    torrent_port: &'a str,
    dht_port: &'a str,
    torrent_connections: &'a str,
    trackers: &'a str,
    schedule_start: &'a str,
    schedule_end: &'a str,
    remote_port: &'a str,
}

fn parse_form_number<T: std::str::FromStr>(raw: &str, label: &str) -> Result<T, String> {
    raw.trim()
        .parse::<T>()
        .map_err(|_| format!("{label} must be a number"))
}

fn apply_settings_form(
    settings: &mut DownloadSettings,
    values: SettingsFormValues<'_>,
) -> Result<(), String> {
    let download_dir = values.download_dir.trim();
    if download_dir.is_empty() {
        return Err("Download directory cannot be empty".into());
    }
    let max_concurrent =
        parse_form_number::<usize>(values.max_concurrent, "Concurrent downloads")?.clamp(1, 16);
    let parts = parse_form_number::<usize>(values.parts, "Segments per download")?.clamp(1, 64);
    let speed_limit = parse_megabytes_per_second(values.speed_limit)?;
    let retry_limit =
        parse_form_number::<u32>(values.retry_limit, "Automatic retry limit")?.clamp(0, 100);
    let user_agent = values.user_agent.trim();
    if user_agent.is_empty() {
        return Err("User-Agent cannot be empty".into());
    }
    if user_agent.chars().any(char::is_control) {
        return Err("User-Agent cannot contain control characters".into());
    }
    let proxy = values.proxy.trim();
    if !proxy.is_empty() {
        let valid_proxy = url::Url::parse(proxy).ok().is_some_and(|url| {
            matches!(url.scheme(), "http" | "https" | "socks5" | "socks5h")
                && url.host_str().is_some()
        });
        if !valid_proxy {
            return Err("Proxy must be a valid http, https, socks5 or socks5h URL".into());
        }
    }
    let video_quality = match values.video_quality.trim().to_ascii_lowercase().as_str() {
        "best" | "mp4" | "1080p" | "720p" | "audio" => {
            values.video_quality.trim().to_ascii_lowercase()
        }
        _ => return Err("Video quality must be best, mp4, 1080p, 720p or audio".into()),
    };
    let torrent_seed = parse_form_number::<u32>(values.torrent_seed, "Torrent seed minutes")?;
    let torrent_port = parse_form_number::<u16>(values.torrent_port, "Torrent TCP port")?;
    let dht_port = parse_form_number::<u16>(values.dht_port, "Torrent DHT port")?;
    let torrent_connections =
        parse_form_number::<u32>(values.torrent_connections, "Torrent peer limit")?.clamp(1, 500);
    if !valid_clock(values.schedule_start) || !valid_clock(values.schedule_end) {
        return Err("Schedule times must use HH:MM, for example 22:30".into());
    }
    let remote_port = parse_form_number::<u16>(values.remote_port, "Local API port")?;
    if remote_port < 1024 {
        return Err("Local API port must be 1024 or higher".into());
    }

    settings.download_directory = PathBuf::from(download_dir);
    settings.max_concurrent_downloads = max_concurrent;
    settings.default_parts = parts;
    settings.global_speed_limit_bytes_per_second = speed_limit;
    settings.retry_limit = retry_limit;
    settings.user_agent = user_agent.into();
    settings.proxy = (!proxy.is_empty()).then(|| proxy.into());
    settings.video_quality = video_quality;
    settings.torrent_seed_minutes = torrent_seed;
    settings.torrent_port = torrent_port;
    settings.dht_port = dht_port;
    settings.torrent_max_connections = torrent_connections;
    settings.custom_trackers = values.trackers.trim().into();
    settings.schedule_start = values.schedule_start.trim().into();
    settings.schedule_end = values.schedule_end.trim().into();
    settings.remote_control_port = remote_port;
    Ok(())
}

fn format_megabytes_per_second(bytes: u64) -> String {
    if bytes == 0 {
        return "0".into();
    }
    let value = bytes as f64 / (1024.0 * 1024.0);
    let mut formatted = format!("{value:.2}");
    while formatted.contains('.') && formatted.ends_with('0') {
        formatted.pop();
    }
    if formatted.ends_with('.') {
        formatted.pop();
    }
    formatted
}

fn parse_megabytes_per_second(input: &str) -> Result<Option<u64>, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    let value = trimmed
        .parse::<f64>()
        .map_err(|_| "Global speed limit must be a number of MB/s".to_string())?;
    if !value.is_finite() || value < 0.0 || value > 1024.0 * 1024.0 {
        return Err("Global speed limit must be between 0 and 1 TB/s".into());
    }
    let bytes = (value * 1024.0 * 1024.0).round() as u64;
    Ok((bytes > 0).then_some(bytes))
}

fn valid_clock(value: &str) -> bool {
    let Some((hour, minute)) = value.trim().split_once(':') else {
        return false;
    };
    matches!(hour.parse::<u32>(), Ok(0..=23)) && matches!(minute.parse::<u32>(), Ok(0..=59))
}

fn settings_section(label: &str, cx: &mut Context<SwiftLoadApp>) -> impl IntoElement {
    div()
        .pt_2()
        .text_sm()
        .text_color(cx.theme().foreground)
        .child(label.to_string())
}

fn setting_row(label: &str, control: AnyElement) -> impl IntoElement {
    div()
        .flex()
        .items_center()
        .gap_3()
        .child(div().w(px(190.)).text_sm().child(label.to_string()))
        .child(div().flex_1().child(control))
}

fn info_line(label: &str, value: String, cx: &mut Context<SwiftLoadApp>) -> impl IntoElement {
    div()
        .flex()
        .gap_3()
        .child(
            div()
                .w(px(110.))
                .text_xs()
                .text_color(cx.theme().muted_foreground)
                .child(label.to_string()),
        )
        .child(div().flex_1().min_w_0().text_xs().child(value))
}

fn action_button(
    id: &'static str,
    label: &'static str,
    on_click: impl Fn(&gpui_kit::ClickEvent, &mut Window, &mut App) + 'static,
) -> Button {
    Button::new(id)
        .small()
        .outline()
        .label(label)
        .on_click(on_click)
}

#[cfg(test)]
mod tests {
    use super::{
        APP_DISPLAY_NAME, APP_IDENTITY_IDENTIFIER, SettingsFormValues, SwiftLoadAssets,
        api_footer_text, apply_settings_form, browser_preview_file, configure_app_identity,
        extract_downloadable_urls, format_megabytes_per_second, media_preview_target,
        parse_megabytes_per_second, safe_torrent_relative_path, shortcut_hint_text,
        speed_graph_samples, text_preview_file, valid_clock,
    };
    use chrono::Utc;
    use gpui_kit::AssetSource;
    use std::collections::BTreeMap;
    use std::path::PathBuf;
    use swiftload_core::{
        DownloadEngine, DownloadItem, DownloadSettings, DownloadStatus, TorrentFileState,
    };
    use uuid::Uuid;

    fn valid_form() -> SettingsFormValues<'static> {
        SettingsFormValues {
            download_dir: "/tmp/downloads",
            max_concurrent: "3",
            parts: "8",
            speed_limit: "1",
            retry_limit: "8",
            user_agent: "SwiftLoad test",
            proxy: "",
            video_quality: "best",
            torrent_seed: "0",
            torrent_port: "0",
            dht_port: "0",
            torrent_connections: "55",
            trackers: "",
            schedule_start: "00:00",
            schedule_end: "00:00",
            remote_port: "46123",
        }
    }

    #[gpui_kit::test]
    async fn app_identity_is_registered_before_notifications(cx: &mut gpui_kit::TestAppContext) {
        cx.update(configure_app_identity);
        assert_eq!(
            cx.app_identity(),
            Some((APP_IDENTITY_IDENTIFIER.into(), APP_DISPLAY_NAME.into()))
        );
    }

    #[test]
    fn api_footer_shows_the_actual_bound_port() {
        assert_eq!(api_footer_text(true, Some(46123)), "API :46123");
        assert_eq!(api_footer_text(true, Some(51234)), "API :51234");
        assert_eq!(api_footer_text(true, None), "API unavailable");
        assert_eq!(api_footer_text(false, None), "API off");
    }

    #[test]
    fn shortcut_hints_match_the_host_platform() {
        let hint = shortcut_hint_text();
        assert!(!hint.contains("Ctrl/⌘"));
        if cfg!(target_os = "macos") {
            assert!(hint.contains('⌘'));
            assert!(!hint.contains("Ctrl"));
        } else {
            assert!(hint.contains("Ctrl"));
            assert!(!hint.contains('⌘'));
        }
    }

    #[test]
    fn concatenated_urls_are_split() {
        assert_eq!(
            extract_downloadable_urls("http://a.test/1.binhttp://a.test/2.binhttps://a.test/3.bin"),
            vec![
                "http://a.test/1.bin",
                "http://a.test/2.bin",
                "https://a.test/3.bin"
            ]
        );
    }

    #[test]
    fn batch_series_brackets_are_preserved() {
        assert_eq!(
            extract_downloadable_urls("get http://a.test/file-[01-03].bin now"),
            vec!["http://a.test/file-[01-03].bin"]
        );
    }

    #[test]
    fn json_wrapped_url_excludes_object_punctuation() {
        assert_eq!(
            extract_downloadable_urls(r#"{"type":"stream","url":"http://a.test/preview.mp4"}"#),
            vec!["http://a.test/preview.mp4"]
        );
    }

    #[test]
    fn megabyte_speed_limits_round_trip() {
        assert_eq!(format_megabytes_per_second(0), "0");
        assert_eq!(format_megabytes_per_second(512 * 1024), "0.5");
        assert_eq!(format_megabytes_per_second(1024 * 1024), "1");
        assert_eq!(
            parse_megabytes_per_second("1.5").unwrap(),
            Some(1536 * 1024)
        );
        assert_eq!(parse_megabytes_per_second("").unwrap(), None);
        assert!(parse_megabytes_per_second("fast").is_err());
    }

    #[test]
    fn clock_validation_is_strict() {
        assert!(valid_clock("00:00"));
        assert!(valid_clock("23:59"));
        assert!(!valid_clock("24:00"));
        assert!(!valid_clock("12:60"));
        assert!(!valid_clock("noon"));
    }

    #[test]
    fn speed_graph_is_resampled_for_wide_views() {
        let samples = vec![10.0; 120];
        let buckets = speed_graph_samples(&samples);
        assert!(buckets.len() <= 48);
        assert!(buckets.iter().all(|value| *value == 10.0));
        assert_eq!(speed_graph_samples(&[1.0, 2.0]), vec![1.0, 2.0]);
    }

    #[test]
    fn settings_form_validation_preserves_values() {
        let mut settings = DownloadSettings::default();
        apply_settings_form(&mut settings, valid_form()).unwrap();
        assert_eq!(settings.max_concurrent_downloads, 3);
        assert_eq!(settings.default_parts, 8);
        assert_eq!(
            settings.global_speed_limit_bytes_per_second,
            Some(1024 * 1024)
        );
        assert_eq!(settings.remote_control_port, 46123);
    }

    #[test]
    fn settings_form_validation_rejects_bad_input() {
        let mut settings = DownloadSettings::default();
        let mut form = valid_form();
        form.parts = "many";
        assert!(apply_settings_form(&mut settings, form).is_err());

        let mut settings = DownloadSettings::default();
        let mut form = valid_form();
        form.schedule_start = "25:00";
        assert!(apply_settings_form(&mut settings, form).is_err());

        let mut settings = DownloadSettings::default();
        let mut form = valid_form();
        form.video_quality = "4k";
        assert!(apply_settings_form(&mut settings, form).is_err());

        let mut settings = DownloadSettings::default();
        let mut form = valid_form();
        form.user_agent = "bad\nagent";
        assert!(apply_settings_form(&mut settings, form).is_err());

        let mut settings = DownloadSettings::default();
        let mut form = valid_form();
        form.proxy = "not-a-proxy";
        assert!(apply_settings_form(&mut settings, form).is_err());
        let valid_proxy_form = SettingsFormValues {
            proxy: "socks5://127.0.0.1:1080",
            ..valid_form()
        };
        assert!(apply_settings_form(&mut settings, valid_proxy_form).is_ok());
    }

    fn completed_item() -> DownloadItem {
        let now = Utc::now();
        DownloadItem {
            id: Uuid::new_v4(),
            url: "magnet:test".into(),
            file_name: "test".into(),
            destination: PathBuf::from("/tmp"),
            engine: DownloadEngine::WebTorrent,
            status: DownloadStatus::Completed,
            total_size: Some(1),
            downloaded: 1,
            speed_bytes_per_second: 0.0,
            eta_seconds: None,
            segments: Vec::new(),
            supports_ranges: false,
            parts: 1,
            priority: 0,
            category: None,
            headers: BTreeMap::new(),
            error: None,
            retry_count: 0,
            max_retries: 0,
            next_retry_at: None,
            created_at: now,
            updated_at: now,
            completed_at: Some(now),
            final_path: None,
            sha256: None,
            expected_sha256: None,
            speed_limit_bytes_per_second: None,
            torrent_files: Vec::new(),
            piece_map: Vec::new(),
            torrent_peers: 0,
            stream_url: None,
            external_log: String::new(),
            sequence_group: None,
        }
    }

    fn test_root(name: &str) -> PathBuf {
        let root =
            std::env::temp_dir().join(format!("swiftload-media-test-{}-{}", name, Uuid::new_v4()));
        std::fs::create_dir_all(&root).unwrap();
        root
    }

    #[test]
    fn stale_completed_stream_is_not_previewed() {
        let root = test_root("stale");
        let file = root.join("sample.bin");
        std::fs::write(&file, b"bin").unwrap();
        let mut item = completed_item();
        item.final_path = Some(file);
        item.stream_url = Some("http://127.0.0.1:1/sample.bin".into());
        assert_eq!(media_preview_target(&item), None);
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn completed_torrent_directory_previews_largest_selected_media_file() {
        let output_root = test_root("directory");
        let root = output_root.join("Big Buck Bunny");
        std::fs::create_dir_all(root.join("nested")).unwrap();
        std::fs::write(root.join("small.mp4"), b"small").unwrap();
        std::fs::write(root.join("nested/big.mp4"), b"big-video").unwrap();
        std::fs::write(root.join("notes.txt"), b"notes").unwrap();
        let mut item = completed_item();
        item.final_path = Some(root.clone());
        item.stream_url = Some("http://127.0.0.1:1/stale".into());
        item.torrent_files = vec![
            TorrentFileState {
                index: 0,
                path: "Big Buck Bunny/small.mp4".into(),
                downloaded: 5,
                total: 5,
                selected: true,
            },
            TorrentFileState {
                index: 1,
                path: "Big Buck Bunny/nested/big.mp4".into(),
                downloaded: 9,
                total: 9,
                selected: true,
            },
            TorrentFileState {
                index: 2,
                path: "Big Buck Bunny/notes.txt".into(),
                downloaded: 5,
                total: 5,
                selected: true,
            },
        ];
        let expected = url::Url::from_file_path(root.join("nested/big.mp4"))
            .unwrap()
            .to_string();
        assert_eq!(media_preview_target(&item), Some(expected));
        let _ = std::fs::remove_dir_all(output_root);
    }

    #[test]
    fn torrent_preview_paths_cannot_escape_the_download_directory() {
        assert!(safe_torrent_relative_path("../evil.mp4").is_none());
        assert!(safe_torrent_relative_path("nested/video.mp4").is_some());
    }

    #[test]
    fn html_files_are_not_browser_previewed() {
        assert!(!browser_preview_file(std::path::Path::new("page.html")));
        assert!(!browser_preview_file(std::path::Path::new("page.htm")));
        assert!(browser_preview_file(std::path::Path::new("video.mp4")));
    }

    #[test]
    fn html_extensions_are_text_previewed() {
        assert!(text_preview_file(std::path::Path::new("page.html")));
        assert!(text_preview_file(std::path::Path::new("page.htm")));
    }

    #[test]
    fn extra_action_icons_are_embedded() {
        for icon in [
            gpui_kit::assets::IconName::ClipboardPaste,
            gpui_kit::assets::IconName::Magnet,
            gpui_kit::assets::IconName::Pause,
            gpui_kit::assets::IconName::Play,
        ] {
            let path = icon.path();
            assert!(SwiftLoadAssets.load(&path).unwrap().is_some());
        }
    }
}
