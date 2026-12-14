pub mod api;
mod external;
mod http;
mod manager;
mod model;
mod util;
mod website;

pub use api::ApiServer;
pub use external::{classify_url, magnet_display_name};
pub use manager::DownloadManager;
pub use model::{
    AddDownloadOptions, DownloadEngine, DownloadItem, DownloadSettings, DownloadSnapshot,
    DownloadStatus, PersistedState, SegmentState, TorrentFileState, TransferStats,
    file_name_from_url, sanitize_file_name, schedule_window_open, segments_for_size,
};
pub use util::{expand_batch_urls, format_bytes, format_eta, format_speed, sha256_file};

pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}
pub use website::{WebsiteCopyOptions, WebsiteCopyResult, copy_website, extract_links};
