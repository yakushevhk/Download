use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;
use uuid::Uuid;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DownloadStatus {
    #[serde(rename = "waiting", alias = "queued")]
    Queued,
    Downloading,
    Merging,
    Paused,
    #[serde(rename = "scheduled", alias = "waitingRetry")]
    WaitingRetry,
    Completed,
    Failed,
    Canceled,
}

impl DownloadStatus {
    pub fn is_active(self) -> bool {
        matches!(self, Self::Downloading | Self::Merging)
    }

    pub fn can_pause(self) -> bool {
        matches!(self, Self::Queued | Self::Downloading | Self::WaitingRetry)
    }

    pub fn can_resume(self) -> bool {
        matches!(self, Self::Paused | Self::Failed | Self::WaitingRetry)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DownloadEngine {
    Native,
    Aria2,
    YtDlp,
    Curl,
    WebTorrent,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SegmentState {
    pub index: usize,
    pub start: u64,
    pub end: u64,
    pub downloaded: u64,
    #[serde(default)]
    pub completed: bool,
}

impl SegmentState {
    pub fn len(&self) -> u64 {
        self.end.saturating_sub(self.start) + 1
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub fn remaining(&self) -> u64 {
        self.len().saturating_sub(self.downloaded)
    }

    pub fn progress(&self) -> f32 {
        let len = self.len();
        if len == 0 {
            1.0
        } else {
            (self.downloaded as f32 / len as f32).clamp(0.0, 1.0)
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TorrentFileState {
    pub index: usize,
    pub path: String,
    pub downloaded: u64,
    pub total: u64,
    pub selected: bool,
}

impl TorrentFileState {
    pub fn progress(&self) -> f32 {
        if self.total == 0 {
            1.0
        } else {
            (self.downloaded as f32 / self.total as f32).clamp(0.0, 1.0)
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadItem {
    pub id: Uuid,
    pub url: String,
    pub file_name: String,
    pub destination: PathBuf,
    pub engine: DownloadEngine,
    pub status: DownloadStatus,
    pub total_size: Option<u64>,
    pub downloaded: u64,
    pub speed_bytes_per_second: f64,
    pub eta_seconds: Option<f64>,
    pub segments: Vec<SegmentState>,
    pub supports_ranges: bool,
    pub parts: usize,
    pub priority: i32,
    pub category: Option<String>,
    pub headers: BTreeMap<String, String>,
    pub error: Option<String>,
    pub retry_count: u32,
    pub max_retries: u32,
    pub next_retry_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub completed_at: Option<DateTime<Utc>>,
    pub final_path: Option<PathBuf>,
    pub sha256: Option<String>,
    #[serde(default)]
    pub expected_sha256: Option<String>,
    pub speed_limit_bytes_per_second: Option<u64>,
    #[serde(default)]
    pub torrent_files: Vec<TorrentFileState>,
    #[serde(default)]
    pub piece_map: Vec<f32>,
    #[serde(default)]
    pub torrent_peers: u32,
    #[serde(default)]
    pub stream_url: Option<String>,
    #[serde(default)]
    pub external_log: String,
    pub sequence_group: Option<String>,
}

impl DownloadItem {
    pub fn progress(&self) -> f32 {
        match self.total_size {
            Some(total) if total > 0 => (self.downloaded as f32 / total as f32).clamp(0.0, 1.0),
            _ if self.status == DownloadStatus::Completed => 1.0,
            _ => 0.0,
        }
    }

    pub fn display_name(&self) -> &str {
        if self.file_name.is_empty() {
            self.url.as_str()
        } else {
            self.file_name.as_str()
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadSettings {
    pub download_directory: PathBuf,
    pub max_concurrent_downloads: usize,
    pub default_parts: usize,
    pub global_speed_limit_bytes_per_second: Option<u64>,
    pub retry_limit: u32,
    pub auto_retry: bool,
    #[serde(default = "default_true")]
    pub auto_categorize_downloads: bool,
    #[serde(default = "default_true")]
    pub use_category_subfolders: bool,
    #[serde(default = "default_true")]
    pub monitor_clipboard: bool,
    pub user_agent: String,
    pub proxy: Option<String>,
    #[serde(default = "default_video_quality")]
    pub video_quality: String,
    #[serde(default)]
    pub video_subtitles: bool,
    #[serde(default)]
    pub video_thumbnail: bool,
    #[serde(default)]
    pub torrent_seed_minutes: u32,
    #[serde(default = "default_true")]
    pub torrent_sequential: bool,
    #[serde(default)]
    pub torrent_port: u16,
    #[serde(default)]
    pub dht_port: u16,
    #[serde(default = "default_true")]
    pub torrent_upnp: bool,
    #[serde(default = "default_true")]
    pub torrent_nat_pmp: bool,
    #[serde(default = "default_torrent_max_connections")]
    pub torrent_max_connections: u32,
    #[serde(default)]
    pub custom_trackers: String,
    #[serde(default)]
    pub schedule_enabled: bool,
    #[serde(default = "default_schedule_start")]
    pub schedule_start: String,
    #[serde(default = "default_schedule_end")]
    pub schedule_end: String,
    #[serde(default = "default_completion_action")]
    pub completion_action: String,
    #[serde(default = "default_true")]
    pub remote_control_enabled: bool,
    #[serde(default = "default_remote_control_port")]
    pub remote_control_port: u16,
    pub monochrome_dark: bool,
}

fn default_remote_control_port() -> u16 {
    46123
}

fn default_schedule_start() -> String {
    "00:00".into()
}

fn default_completion_action() -> String {
    "none".into()
}

fn default_schedule_end() -> String {
    "00:00".into()
}

fn default_true() -> bool {
    true
}

fn default_torrent_max_connections() -> u32 {
    55
}

fn default_video_quality() -> String {
    "best".into()
}

pub fn default_download_directory() -> std::path::PathBuf {
    if let Some(directory) = dirs::download_dir() {
        return directory;
    }
    let home = dirs::home_dir().unwrap_or_default();
    if home.as_os_str().is_empty() {
        home
    } else {
        home.join("Downloads")
    }
}

impl Default for DownloadSettings {
    fn default() -> Self {
        Self {
            download_directory: default_download_directory(),
            max_concurrent_downloads: 3,
            default_parts: 8,
            global_speed_limit_bytes_per_second: None,
            retry_limit: 8,
            auto_retry: true,
            auto_categorize_downloads: true,
            use_category_subfolders: true,
            monitor_clipboard: true,
            user_agent: format!(
                "SwiftLoad/{} (+https://github.com/yakushevhk/Download)",
                env!("CARGO_PKG_VERSION")
            ),
            proxy: None,
            video_quality: default_video_quality(),
            video_subtitles: false,
            video_thumbnail: false,
            torrent_seed_minutes: 0,
            torrent_sequential: true,
            torrent_port: 0,
            dht_port: 0,
            torrent_upnp: true,
            torrent_nat_pmp: true,
            torrent_max_connections: 55,
            custom_trackers: String::new(),
            schedule_enabled: false,
            schedule_start: default_schedule_start(),
            schedule_end: default_schedule_end(),
            completion_action: default_completion_action(),
            remote_control_enabled: true,
            remote_control_port: default_remote_control_port(),
            monochrome_dark: false,
        }
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TransferStats {
    pub completed_count: u64,
    pub failed_count: u64,
    pub bytes_downloaded: u64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersistedState {
    pub items: Vec<DownloadItem>,
    pub settings: DownloadSettings,
    pub stats: TransferStats,
}

#[derive(Clone, Debug)]
pub struct AddDownloadOptions {
    pub url: String,
    pub destination: Option<PathBuf>,
    pub file_name: Option<String>,
    pub parts: Option<usize>,
    pub category: Option<String>,
    pub headers: BTreeMap<String, String>,
    pub priority: i32,
    pub speed_limit_bytes_per_second: Option<u64>,
    pub expected_sha256: Option<String>,
}

impl AddDownloadOptions {
    pub fn new(url: impl Into<String>) -> Self {
        Self {
            url: url.into(),
            destination: None,
            file_name: None,
            parts: None,
            category: None,
            headers: BTreeMap::new(),
            priority: 0,
            speed_limit_bytes_per_second: None,
            expected_sha256: None,
        }
    }
}

#[derive(Clone, Debug)]
pub struct DownloadSnapshot {
    pub items: Vec<DownloadItem>,
    pub settings: DownloadSettings,
    pub stats: TransferStats,
}

pub fn segments_for_size(total: u64, parts: usize) -> Vec<SegmentState> {
    let parts = parts.clamp(1, 64).min(total.max(1) as usize);
    if total == 0 {
        return Vec::new();
    }
    let base = total / parts as u64;
    let extra = total % parts as u64;
    let mut segments = Vec::with_capacity(parts);
    let mut offset = 0_u64;
    for index in 0..parts {
        let len = base + u64::from((index as u64) < extra);
        if len == 0 {
            continue;
        }
        let end = offset + len - 1;
        segments.push(SegmentState {
            index,
            start: offset,
            end,
            downloaded: 0,
            completed: false,
        });
        offset = end + 1;
    }
    segments
}

pub fn sanitize_file_name(input: &str) -> String {
    let cleaned: String = input
        .chars()
        .map(|ch| match ch {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '_',
            ch if ch.is_control() => '_',
            ch => ch,
        })
        .collect();
    let trimmed = cleaned.trim_matches([' ', '.']).trim();
    if trimmed.is_empty() {
        "download".into()
    } else {
        trimmed.chars().take(180).collect()
    }
}

pub fn file_name_from_url(url: &str) -> String {
    url::Url::parse(url)
        .ok()
        .and_then(|url| {
            url.path_segments()?
                .rfind(|part| !part.is_empty())
                .map(str::to_owned)
        })
        .map(|name| sanitize_file_name(&name))
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "download".into())
}

fn parse_schedule_minutes(value: &str) -> Option<i32> {
    let (hour, minute) = value.trim().split_once(':')?;
    let hour = hour.parse::<i32>().ok()?.clamp(0, 23);
    let minute = minute.parse::<i32>().ok()?.clamp(0, 59);
    Some(hour * 60 + minute)
}

pub fn schedule_window_open(enabled: bool, start: &str, end: &str, current_minutes: i32) -> bool {
    if !enabled {
        return true;
    }
    let Some(start) = parse_schedule_minutes(start) else {
        return true;
    };
    let Some(end) = parse_schedule_minutes(end) else {
        return true;
    };
    if start == end {
        return true;
    }
    if start < end {
        current_minutes >= start && current_minutes < end
    } else {
        current_minutes >= start || current_minutes < end
    }
}

pub fn infer_download_category(url: &str, file_name: &str, video_like: bool) -> String {
    if video_like {
        return "Video".into();
    }
    let extension = std::path::Path::new(file_name)
        .extension()
        .and_then(|value| value.to_str())
        .map(str::to_ascii_lowercase)
        .or_else(|| {
            url::Url::parse(url).ok().and_then(|url| {
                std::path::Path::new(url.path())
                    .extension()
                    .and_then(|value| value.to_str())
                    .map(str::to_ascii_lowercase)
            })
        })
        .unwrap_or_default();
    match extension.as_str() {
        "mp4" | "mkv" | "mov" | "avi" | "webm" | "m4v" | "ts" | "flv" | "wmv" => "Video",
        "mp3" | "flac" | "aac" | "m4a" | "ogg" | "opus" | "wav" | "wma" => "Audio",
        "zip" | "rar" | "7z" | "tar" | "gz" | "bz2" | "xz" | "dmg" | "iso" => "Archives",
        "jpg" | "jpeg" | "png" | "gif" | "webp" | "avif" | "heic" | "svg" | "bmp" | "tiff" => {
            "Images"
        }
        "pdf" | "doc" | "docx" | "xls" | "xlsx" | "ppt" | "pptx" | "txt" | "md" | "epub" => {
            "Documents"
        }
        "exe" | "msi" | "pkg" | "deb" | "rpm" | "appimage" | "apk" => "Programs",
        _ => "Other",
    }
    .into()
}
