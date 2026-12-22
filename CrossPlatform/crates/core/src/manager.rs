use crate::external::{
    ExternalKind, can_use_webtorrent, classify_url, download_external, magnet_display_name,
};
use crate::http::{DownloadOutcome, RateLimiter, build_client, download_http};
use crate::model::{
    AddDownloadOptions, DownloadEngine, DownloadItem, DownloadSettings, DownloadSnapshot,
    DownloadStatus, PersistedState, file_name_from_url, sanitize_file_name,
};
use chrono::Timelike;
use parking_lot::Mutex;
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::ChildStdin;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};
use uuid::Uuid;

#[derive(Clone)]
pub struct DownloadManager {
    inner: Arc<Inner>,
}

struct Inner {
    state: Mutex<PersistedState>,
    state_path: PathBuf,
    running: Mutex<HashMap<Uuid, Arc<AtomicBool>>>,
    removed_destinations: Mutex<HashMap<Uuid, PathBuf>>,
    item_limiters: Mutex<HashMap<Uuid, Arc<RateLimiter>>>,
    external_controls: Mutex<HashMap<Uuid, Arc<std::sync::Mutex<Option<ChildStdin>>>>>,
    samples: Mutex<HashMap<Uuid, (Instant, u64)>>,
    limiter: Arc<RateLimiter>,
    last_persist: Mutex<Instant>,
}

fn remove_output_path(path: &Path, protected_root: &Path) {
    let is_symlink = path
        .symlink_metadata()
        .map(|metadata| metadata.file_type().is_symlink())
        .unwrap_or(false);
    if !is_symlink && path.is_dir() {
        if path != protected_root {
            let _ = fs::remove_dir_all(path);
        }
    } else {
        let _ = fs::remove_file(path);
    }
}

impl DownloadManager {
    pub fn new(state_dir: impl AsRef<Path>, start_runtime_services: bool) -> Result<Self, String> {
        let state_dir = state_dir.as_ref();
        fs::create_dir_all(state_dir)
            .map_err(|err| format!("Cannot create state directory: {err}"))?;
        let state_path = state_dir.join("downloads.json");
        let mut state = if state_path.exists() {
            let raw = fs::read_to_string(&state_path)
                .map_err(|err| format!("Cannot read state: {err}"))?;
            match serde_json::from_str::<PersistedState>(&raw) {
                Ok(state) => state,
                Err(_) => {
                    let backup = state_path.with_file_name(format!(
                        "downloads-corrupted-{}.json",
                        chrono::Utc::now().format("%Y%m%d%H%M%S")
                    ));
                    if let Ok(contents) = fs::read(&state_path) {
                        let _ = crate::util::write_private_file(&backup, contents);
                    }
                    PersistedState::default()
                }
            }
        } else {
            PersistedState::default()
        };
        for item in &mut state.items {
            match item.status {
                DownloadStatus::Downloading | DownloadStatus::Merging => {
                    item.status = DownloadStatus::Paused;
                    item.speed_bytes_per_second = 0.0;
                }
                DownloadStatus::WaitingRetry => {}
                _ => {}
            }
        }
        let limiter = Arc::new(RateLimiter::new(
            state.settings.global_speed_limit_bytes_per_second,
        ));
        let manager = Self {
            inner: Arc::new(Inner {
                state: Mutex::new(state),
                state_path,
                running: Mutex::new(HashMap::new()),
                removed_destinations: Mutex::new(HashMap::new()),
                item_limiters: Mutex::new(HashMap::new()),
                external_controls: Mutex::new(HashMap::new()),
                samples: Mutex::new(HashMap::new()),
                limiter,
                last_persist: Mutex::new(Instant::now() - Duration::from_secs(10)),
            }),
        };
        manager.persist(true);
        if start_runtime_services {
            manager.start_scheduler();
        }
        Ok(manager)
    }

    pub fn default_state_dir() -> PathBuf {
        dirs::data_dir()
            .unwrap_or_else(|| dirs::home_dir().unwrap_or_default())
            .join("SwiftLoad")
    }

    pub fn start_scheduler(&self) {
        let already_running = {
            let running = self.inner.running.lock();
            running.contains_key(&Uuid::nil())
        };
        if already_running {
            return;
        }
        let sentinel = Arc::new(AtomicBool::new(false));
        self.inner.running.lock().insert(Uuid::nil(), sentinel);
        let manager = self.clone();
        thread::spawn(move || {
            loop {
                manager.pump();
                thread::sleep(Duration::from_millis(250));
            }
        });
    }

    pub fn snapshot(&self) -> DownloadSnapshot {
        let state = self.inner.state.lock();
        DownloadSnapshot {
            items: state.items.clone(),
            settings: state.settings.clone(),
            stats: state.stats.clone(),
        }
    }

    pub fn contains_url(&self, url: &str) -> bool {
        self.inner
            .state
            .lock()
            .items
            .iter()
            .any(|item| item.url == url && !matches!(item.status, DownloadStatus::Canceled))
    }

    pub fn item(&self, id: Uuid) -> Option<DownloadItem> {
        self.inner
            .state
            .lock()
            .items
            .iter()
            .find(|item| item.id == id)
            .cloned()
    }

    pub fn add_download(&self, mut options: AddDownloadOptions) -> Result<Uuid, String> {
        let torrent_path = crate::external::torrent_file_path(&options.url);
        let is_magnet =
            options.url.to_ascii_lowercase().starts_with("magnet:?") || torrent_path.is_some();
        if let Some(path) = torrent_path {
            options.url = path.to_string_lossy().to_string();
        }
        let parsed = url::Url::parse(&options.url).ok();
        let scheme = parsed
            .as_ref()
            .map(|url| url.scheme().to_ascii_lowercase())
            .unwrap_or_default();
        if !is_magnet && !matches!(scheme.as_str(), "http" | "https" | "ftp" | "ftps") {
            return Err(format!("Unsupported URL scheme `{scheme}`"));
        }
        let (settings, retry_limit) = {
            let state = self.inner.state.lock();
            (state.settings.clone(), state.settings.retry_limit)
        };
        let file_name = sanitize_file_name(options.file_name.as_deref().unwrap_or(""));
        let file_name = if file_name == "download" && options.file_name.is_none() {
            magnet_display_name(&options.url).unwrap_or_else(|| {
                Path::new(&options.url)
                    .file_stem()
                    .and_then(|name| name.to_str())
                    .map(sanitize_file_name)
                    .filter(|name| !name.is_empty() && is_magnet)
                    .unwrap_or_else(|| file_name_from_url(&options.url))
            })
        } else {
            file_name
        };
        let engine = if is_magnet {
            if can_use_webtorrent() {
                DownloadEngine::WebTorrent
            } else {
                DownloadEngine::Aria2
            }
        } else {
            match classify_url(&options.url) {
                Some(ExternalKind::Video) => DownloadEngine::YtDlp,
                Some(ExternalKind::Ftp) => DownloadEngine::Curl,
                Some(ExternalKind::Magnet) if can_use_webtorrent() => DownloadEngine::WebTorrent,
                Some(ExternalKind::Magnet) => DownloadEngine::Aria2,
                None => DownloadEngine::Native,
            }
        };
        let video_like = matches!(engine, DownloadEngine::YtDlp);
        let category = options.category.clone().or_else(|| {
            settings.auto_categorize_downloads.then(|| {
                crate::model::infer_download_category(&options.url, &file_name, video_like)
            })
        });
        let explicit_destination = options.destination.is_some();
        let base_destination = options.destination.unwrap_or(settings.download_directory);
        let destination = match (
            &category,
            settings.use_category_subfolders,
            explicit_destination,
        ) {
            (Some(category), true, false) => base_destination.join(sanitize_file_name(category)),
            _ => base_destination,
        };
        let _ = fs::create_dir_all(&destination);
        let file_name = if engine == DownloadEngine::Curl && options.file_name.is_none() {
            crate::util::unique_destination(destination.join(&file_name))
                .file_name()
                .and_then(|name| name.to_str())
                .map(sanitize_file_name)
                .unwrap_or(file_name)
        } else {
            file_name
        };
        let now = chrono::Utc::now();
        let item = DownloadItem {
            id: Uuid::new_v4(),
            url: options.url,
            file_name,
            destination,
            engine,
            status: DownloadStatus::Queued,
            total_size: None,
            downloaded: 0,
            speed_bytes_per_second: 0.0,
            eta_seconds: None,
            segments: Vec::new(),
            supports_ranges: false,
            parts: options.parts.unwrap_or(settings.default_parts).clamp(1, 64),
            priority: options.priority,
            category,
            headers: options.headers,
            error: None,
            retry_count: 0,
            max_retries: retry_limit,
            next_retry_at: None,
            created_at: now,
            updated_at: now,
            completed_at: None,
            final_path: None,
            sha256: None,
            expected_sha256: options.expected_sha256.clone(),
            speed_limit_bytes_per_second: options.speed_limit_bytes_per_second,
            torrent_files: Vec::new(),
            piece_map: Vec::new(),
            torrent_peers: 0,
            stream_url: None,
            external_log: String::new(),
            sequence_group: None,
        };
        let id = item.id;
        let url = item.url.clone();
        let mut state = self.inner.state.lock();
        if state.items.iter().any(|existing| {
            existing.url == url && !matches!(existing.status, DownloadStatus::Canceled)
        }) {
            return Err("Duplicate download URL".into());
        }
        state.items.insert(0, item);
        drop(state);
        self.persist(true);
        Ok(id)
    }

    pub fn pause(&self, id: Uuid) -> bool {
        if let Some(cancel) = self.inner.running.lock().get(&id) {
            cancel.store(true, Ordering::SeqCst);
        }
        let mut state = self.inner.state.lock();
        if let Some(item) = state.items.iter_mut().find(|item| item.id == id)
            && matches!(
                item.status,
                DownloadStatus::Queued | DownloadStatus::Downloading | DownloadStatus::WaitingRetry
            )
        {
            item.status = DownloadStatus::Paused;
            item.speed_bytes_per_second = 0.0;
            item.eta_seconds = None;
            item.updated_at = chrono::Utc::now();
            drop(state);
            self.persist(true);
            return true;
        }
        false
    }

    pub fn resume(&self, id: Uuid) -> bool {
        let mut state = self.inner.state.lock();
        if let Some(item) = state.items.iter_mut().find(|item| item.id == id)
            && item.status.can_resume()
        {
            item.status = DownloadStatus::Queued;
            item.error = None;
            item.next_retry_at = None;
            item.updated_at = chrono::Utc::now();
            drop(state);
            self.persist(true);
            return true;
        }
        false
    }

    pub fn cancel(&self, id: Uuid) -> bool {
        if let Some(cancel) = self.inner.running.lock().get(&id) {
            cancel.store(true, Ordering::SeqCst);
        }
        let mut state = self.inner.state.lock();
        if let Some(item) = state.items.iter_mut().find(|item| item.id == id)
            && item.status != DownloadStatus::Completed
        {
            item.status = DownloadStatus::Canceled;
            item.speed_bytes_per_second = 0.0;
            item.eta_seconds = None;
            item.updated_at = chrono::Utc::now();
            let part_dir = item.destination.join(format!(".swiftload-{id}"));
            drop(state);
            let _ = fs::remove_dir_all(part_dir);
            self.persist(true);
            return true;
        }
        false
    }

    pub fn retry(&self, id: Uuid) -> bool {
        let mut state = self.inner.state.lock();
        let mut restart_part_dir = None;
        if let Some(item) = state.items.iter_mut().find(|item| item.id == id)
            && matches!(
                item.status,
                DownloadStatus::Failed
                    | DownloadStatus::Canceled
                    | DownloadStatus::Paused
                    | DownloadStatus::WaitingRetry
                    | DownloadStatus::Completed
            )
        {
            if item.status == DownloadStatus::Completed {
                item.downloaded = 0;
                item.total_size = None;
                item.supports_ranges = false;
                item.segments.clear();
                item.final_path = None;
                item.sha256 = None;
                item.completed_at = None;
                restart_part_dir = Some(item.destination.join(format!(".swiftload-{id}")));
            }
            item.status = DownloadStatus::Queued;
            item.error = None;
            item.retry_count = 0;
            item.next_retry_at = None;
            item.updated_at = chrono::Utc::now();
            drop(state);
            if let Some(part_dir) = restart_part_dir {
                let _ = fs::remove_dir_all(part_dir);
            }
            self.persist(true);
            return true;
        }
        false
    }

    pub fn remove(&self, id: Uuid, delete_files: bool) -> bool {
        let was_running = {
            let running = self.inner.running.lock();
            if let Some(cancel) = running.get(&id) {
                cancel.store(true, Ordering::SeqCst);
            }
            running.contains_key(&id)
        };
        let removed = {
            let mut state = self.inner.state.lock();
            let index = state.items.iter().position(|item| item.id == id);
            index.map(|index| state.items.remove(index))
        };
        if let Some(item) = removed {
            if delete_files && let Some(path) = item.final_path {
                remove_output_path(&path, &item.destination);
            }
            if was_running {
                self.inner
                    .removed_destinations
                    .lock()
                    .insert(id, item.destination.clone());
            }
            let _ = fs::remove_dir_all(item.destination.join(format!(".swiftload-{id}")));
            self.persist(true);
            true
        } else {
            false
        }
    }

    pub fn clear_completed(&self) -> usize {
        let mut state = self.inner.state.lock();
        let before = state.items.len();
        state
            .items
            .retain(|item| item.status != DownloadStatus::Completed);
        let removed = before - state.items.len();
        drop(state);
        if removed > 0 {
            self.persist(true);
        }
        removed
    }

    pub fn reorder(&self, id: Uuid, new_index: usize) -> bool {
        let mut state = self.inner.state.lock();
        let Some(old_index) = state.items.iter().position(|item| item.id == id) else {
            return false;
        };
        let item = state.items.remove(old_index);
        let index = new_index.min(state.items.len());
        state.items.insert(index, item);
        drop(state);
        self.persist(true);
        true
    }

    pub fn update_settings(&self, mutate: impl FnOnce(&mut DownloadSettings)) {
        let mut state = self.inner.state.lock();
        mutate(&mut state.settings);
        let limit = state.settings.global_speed_limit_bytes_per_second;
        let torrent_limits: Vec<(Uuid, u64)> = state
            .items
            .iter()
            .filter(|item| {
                item.engine == DownloadEngine::WebTorrent
                    && matches!(
                        item.status,
                        DownloadStatus::Downloading | DownloadStatus::Merging
                    )
            })
            .map(|item| {
                let item_limit = item.speed_limit_bytes_per_second.filter(|value| *value > 0);
                let global_limit = limit.filter(|value| *value > 0);
                let effective = match (item_limit, global_limit) {
                    (Some(item), Some(global)) => item.min(global),
                    (Some(item), None) => item,
                    (None, Some(global)) => global,
                    (None, None) => 0,
                };
                (item.id, effective)
            })
            .collect();
        drop(state);
        self.inner.limiter.set_limit(limit);
        use std::io::Write as _;
        for (id, effective) in torrent_limits {
            if let Some(control) = self.inner.external_controls.lock().get(&id)
                && let Some(stdin) = control.lock().unwrap().as_mut()
            {
                let _ = writeln!(
                    stdin,
                    "{}",
                    serde_json::json!({"type":"setDownloadLimit","rate":effective})
                );
            }
        }
        self.persist(true);
    }

    pub fn set_priority(&self, id: Uuid, priority: i32) -> bool {
        self.mutate_item(id, |item| item.priority = priority)
    }

    pub fn set_speed_limit(&self, id: Uuid, limit: Option<u64>) -> bool {
        let changed = self.mutate_item(id, |item| item.speed_limit_bytes_per_second = limit);
        if changed && let Some(limiter) = self.inner.item_limiters.lock().get(&id) {
            limiter.set_limit(limit);
        }
        if changed {
            let (engine, global_limit) = {
                let state = self.inner.state.lock();
                (
                    state
                        .items
                        .iter()
                        .find(|item| item.id == id)
                        .map(|item| item.engine),
                    state.settings.global_speed_limit_bytes_per_second,
                )
            };
            if engine == Some(DownloadEngine::WebTorrent)
                && let Some(control) = self.inner.external_controls.lock().get(&id)
                && let Some(stdin) = control.lock().unwrap().as_mut()
            {
                let item_limit = limit.filter(|value| *value > 0);
                let global_limit = global_limit.filter(|value| *value > 0);
                let effective = match (item_limit, global_limit) {
                    (Some(item), Some(global)) => item.min(global),
                    (Some(item), None) => item,
                    (None, Some(global)) => global,
                    (None, None) => 0,
                };
                use std::io::Write as _;
                let _ = writeln!(
                    stdin,
                    "{}",
                    serde_json::json!({"type":"setDownloadLimit","rate":effective})
                );
            }
        }
        changed
    }

    pub fn update_url(&self, id: Uuid, new_url: &str) -> Result<(), String> {
        let parsed = url::Url::parse(new_url).map_err(|err| format!("Invalid URL: {err}"))?;
        if !matches!(parsed.scheme(), "http" | "https") {
            return Err("Replacement links support only HTTP and HTTPS".into());
        }
        let (item, settings) = {
            let state = self.inner.state.lock();
            let Some(item) = state.items.iter().find(|item| item.id == id).cloned() else {
                return Err("Download not found".into());
            };
            (item, state.settings.clone())
        };
        if item.engine != DownloadEngine::Native {
            return Err("Only native HTTP downloads support replacement links".into());
        }
        if matches!(
            item.status,
            DownloadStatus::Downloading | DownloadStatus::Merging
        ) {
            return Err("Pause the download before replacing its link".into());
        }
        if item.url == new_url {
            return Err("The replacement URL is identical to the current URL".into());
        }
        let client = build_client(&settings.user_agent, settings.proxy.as_deref())?;
        let probe = crate::http::probe(&client, new_url, &item.headers)
            .map_err(|err| format!("Cannot probe replacement link: {err}"))?;
        if let (Some(existing), Some(replacement)) = (item.total_size, probe.total_size)
            && existing != replacement
        {
            return Err(format!(
                "Replacement size differs: current {}, new {}",
                crate::util::format_bytes(existing),
                crate::util::format_bytes(replacement)
            ));
        }
        if item.downloaded > 0 && item.supports_ranges && !probe.supports_ranges {
            return Err(
                "Replacement link does not support byte ranges; progress cannot be preserved"
                    .into(),
            );
        }
        let mut state = self.inner.state.lock();
        let Some(item) = state.items.iter_mut().find(|item| item.id == id) else {
            return Err("Download not found".into());
        };
        item.url = new_url.to_string();
        item.error = None;
        item.next_retry_at = None;
        if item.status.can_resume() || item.status == DownloadStatus::WaitingRetry {
            item.status = DownloadStatus::Queued;
        }
        item.updated_at = chrono::Utc::now();
        drop(state);
        self.persist(true);
        Ok(())
    }

    pub fn set_torrent_file_selected(&self, id: Uuid, file_index: usize, selected: bool) -> bool {
        let restart_token = {
            let state = self.inner.state.lock();
            let Some(item) = state.items.iter().find(|item| item.id == id) else {
                return false;
            };
            let would_deselect_all = !selected
                && item
                    .torrent_files
                    .iter()
                    .filter(|other| other.index != file_index)
                    .all(|other| !other.selected);
            let file_exists = item
                .torrent_files
                .iter()
                .any(|file| file.index == file_index);
            if would_deselect_all || !file_exists {
                return false;
            }
            let is_active = matches!(
                item.status,
                DownloadStatus::Downloading | DownloadStatus::Merging
            );
            is_active
                .then(|| self.inner.running.lock().get(&id).cloned())
                .flatten()
        };
        if let Some(cancel) = &restart_token {
            cancel.store(true, Ordering::SeqCst);
        }
        let mut state = self.inner.state.lock();
        let Some(item) = state.items.iter_mut().find(|item| item.id == id) else {
            return false;
        };
        let Some(file) = item
            .torrent_files
            .iter_mut()
            .find(|file| file.index == file_index)
        else {
            return false;
        };
        file.selected = selected;
        if restart_token.is_some() {
            item.status = DownloadStatus::Queued;
            item.error = None;
            item.next_retry_at = None;
        }
        item.updated_at = chrono::Utc::now();
        drop(state);
        self.persist(true);
        true
    }

    pub fn export_state(&self, path: impl AsRef<Path>) -> Result<(), String> {
        let state = self.inner.state.lock().clone();
        let json = serde_json::to_string_pretty(&state).map_err(|err| err.to_string())?;
        crate::util::write_private_file(path.as_ref(), json).map_err(|err| err.to_string())
    }

    pub fn import_state(&self, path: impl AsRef<Path>) -> Result<usize, String> {
        let raw = fs::read_to_string(path).map_err(|err| err.to_string())?;
        let imported: PersistedState = serde_json::from_str(&raw).map_err(|err| err.to_string())?;
        let mut state = self.inner.state.lock();
        let mut added = 0;
        let mut used_ids = state
            .items
            .iter()
            .map(|item| item.id)
            .collect::<std::collections::HashSet<_>>();
        for mut item in imported.items {
            if state.items.iter().any(|existing| existing.url == item.url) {
                continue;
            }
            if !used_ids.insert(item.id) {
                item.id = Uuid::new_v4();
                used_ids.insert(item.id);
            }
            if matches!(
                item.status,
                DownloadStatus::Downloading | DownloadStatus::Merging
            ) {
                item.status = DownloadStatus::Paused;
            }
            state.items.push(item);
            added += 1;
        }
        drop(state);
        self.persist(true);
        Ok(added)
    }

    fn mutate_item(&self, id: Uuid, mutate: impl FnOnce(&mut DownloadItem)) -> bool {
        let mut state = self.inner.state.lock();
        if let Some(item) = state.items.iter_mut().find(|item| item.id == id) {
            mutate(item);
            item.updated_at = chrono::Utc::now();
            drop(state);
            self.persist(true);
            true
        } else {
            false
        }
    }

    pub fn pump(&self) {
        self.refresh_running_progress();
        self.start_due_retries();
        self.start_queued();
    }

    fn start_due_retries(&self) {
        let now = chrono::Utc::now();
        let mut changed = false;
        {
            let mut state = self.inner.state.lock();
            for item in &mut state.items {
                if item.status == DownloadStatus::WaitingRetry
                    && item.next_retry_at.is_some_and(|at| at <= now)
                {
                    item.status = DownloadStatus::Queued;
                    item.next_retry_at = None;
                    changed = true;
                }
            }
        }
        if changed {
            self.persist(true);
        }
    }

    fn start_queued(&self) {
        let now = chrono::Local::now();
        let current_minutes = (now.hour() * 60 + now.minute()) as i32;
        let within_schedule = {
            let settings = &self.inner.state.lock().settings;
            crate::model::schedule_window_open(
                settings.schedule_enabled,
                &settings.schedule_start,
                &settings.schedule_end,
                current_minutes,
            )
        };
        if !within_schedule {
            return;
        }
        loop {
            let candidate = {
                let running_ids: std::collections::HashSet<_> =
                    self.inner.running.lock().keys().copied().collect();
                let state = self.inner.state.lock();
                let active = running_ids.iter().filter(|id| **id != Uuid::nil()).count();
                if active >= state.settings.max_concurrent_downloads.max(1) {
                    None
                } else {
                    state
                        .items
                        .iter()
                        .enumerate()
                        .filter(|(_, item)| {
                            item.status == DownloadStatus::Queued && !running_ids.contains(&item.id)
                        })
                        .max_by_key(|(index, item)| {
                            (item.priority, std::cmp::Reverse(*index), item.created_at)
                        })
                        .map(|(_, item)| item.id)
                }
            };
            let Some(id) = candidate else { break };
            if !self.spawn_download(id) {
                break;
            }
        }
    }

    fn spawn_download(&self, id: Uuid) -> bool {
        let (item, settings) = {
            let mut state = self.inner.state.lock();
            let Some(item) = state.items.iter_mut().find(|item| item.id == id) else {
                return false;
            };
            if item.status != DownloadStatus::Queued {
                return false;
            }
            item.status = DownloadStatus::Downloading;
            item.error = None;
            item.next_retry_at = None;
            item.updated_at = chrono::Utc::now();
            (item.clone(), state.settings.clone())
        };
        let cancel = Arc::new(AtomicBool::new(false));
        self.inner.running.lock().insert(id, cancel.clone());
        self.inner
            .samples
            .lock()
            .insert(id, (Instant::now(), item.downloaded));
        self.persist(true);

        let inner = self.inner.clone();
        let limiter = self.inner.limiter.clone();
        thread::spawn(move || {
            let client = match build_client(&settings.user_agent, settings.proxy.as_deref()) {
                Ok(client) => client,
                Err(err) => {
                    finish_download(
                        &inner,
                        id,
                        DownloadOutcome::Failed(format!("Cannot create HTTP client: {err}")),
                        &cancel,
                    );
                    return;
                }
            };
            let inner_update = inner.clone();
            let update =
                move |updated: &DownloadItem, _segment: Option<&crate::model::SegmentState>| {
                    let mut state = inner_update.state.lock();
                    if let Some(target) = state.items.iter_mut().find(|target| target.id == id) {
                        target.total_size = updated.total_size;
                        target.supports_ranges = updated.supports_ranges;
                        target.file_name = updated.file_name.clone();
                        target.segments = updated.segments.clone();
                        target.downloaded = updated.downloaded;
                        if updated.status == DownloadStatus::Merging
                            && target.status == DownloadStatus::Downloading
                        {
                            target.status = DownloadStatus::Merging;
                        }
                        target.final_path = updated.final_path.clone();
                        target.sha256 = updated.sha256.clone();
                        target.expected_sha256 = updated.expected_sha256.clone();
                        let selection: HashMap<usize, bool> = target
                            .torrent_files
                            .iter()
                            .map(|file| (file.index, file.selected))
                            .collect();
                        target.torrent_files = updated.torrent_files.clone();
                        for file in &mut target.torrent_files {
                            if let Some(selected) = selection.get(&file.index) {
                                file.selected = *selected;
                            }
                        }
                        target.piece_map = updated.piece_map.clone();
                        target.torrent_peers = updated.torrent_peers;
                        target.stream_url = updated.stream_url.clone();
                        target.external_log = updated.external_log.clone();
                        target.updated_at = chrono::Utc::now();
                    }
                    drop(state);
                    persist_inner(&inner_update, false);
                };
            let token = cancel.clone();
            let outcome = match item.engine {
                DownloadEngine::Native => {
                    let item_limiter =
                        Arc::new(RateLimiter::new(item.speed_limit_bytes_per_second));
                    inner.item_limiters.lock().insert(id, item_limiter.clone());
                    download_http(item, client, cancel, limiter, item_limiter, update)
                }
                DownloadEngine::Aria2
                | DownloadEngine::YtDlp
                | DownloadEngine::Curl
                | DownloadEngine::WebTorrent => {
                    let mut external_item = item;
                    let global_limit = settings
                        .global_speed_limit_bytes_per_second
                        .filter(|limit| *limit > 0);
                    external_item.speed_limit_bytes_per_second = match (
                        external_item
                            .speed_limit_bytes_per_second
                            .filter(|limit| *limit > 0),
                        global_limit,
                    ) {
                        (Some(item_limit), Some(global_limit)) => {
                            Some(item_limit.min(global_limit))
                        }
                        (Some(item_limit), None) => Some(item_limit),
                        (None, Some(global_limit)) => Some(global_limit),
                        (None, None) => None,
                    };
                    let control = Arc::new(std::sync::Mutex::new(None));
                    inner.external_controls.lock().insert(id, control.clone());
                    download_external(external_item, cancel, &settings, Some(control), update)
                }
            };
            finish_download(&inner, id, outcome, &token);
        });
        true
    }

    fn refresh_running_progress(&self) {
        let ids: Vec<_> = self
            .inner
            .running
            .lock()
            .keys()
            .copied()
            .filter(|id| *id != Uuid::nil())
            .collect();
        for id in ids {
            let cancel_requested = self
                .inner
                .running
                .lock()
                .get(&id)
                .is_some_and(|cancel| cancel.load(Ordering::SeqCst));
            let mut state = self.inner.state.lock();
            if let Some(item) = state.items.iter_mut().find(|item| item.id == id) {
                if !item.segments.is_empty() && !cancel_requested {
                    let mut downloaded = 0_u64;
                    let part_dir = item.destination.join(format!(".swiftload-{id}"));
                    for segment in &mut item.segments {
                        let path = part_dir.join(format!("segment-{:03}.part", segment.index));
                        if let Ok(metadata) = fs::metadata(path) {
                            let len = metadata.len().min(segment.len());
                            segment.downloaded = len;
                            segment.completed = len == segment.len();
                        }
                        downloaded += segment.downloaded;
                    }
                    item.downloaded = downloaded;
                }
                let mut samples = self.inner.samples.lock();
                let (last_at, last_bytes) = samples
                    .entry(id)
                    .or_insert((Instant::now(), item.downloaded));
                let elapsed = last_at.elapsed().as_secs_f64();
                if elapsed >= 1.0 {
                    let delta = item.downloaded.saturating_sub(*last_bytes);
                    item.speed_bytes_per_second = delta as f64 / elapsed;
                    item.eta_seconds = match (item.total_size, item.speed_bytes_per_second > 0.1) {
                        (Some(total), true) => Some(
                            (total.saturating_sub(item.downloaded)) as f64
                                / item.speed_bytes_per_second,
                        ),
                        _ => None,
                    };
                    *last_at = Instant::now();
                    *last_bytes = item.downloaded;
                }
            }
        }
        self.persist(false);
    }

    fn persist(&self, force: bool) {
        persist_inner(&self.inner, force);
    }
}

fn finish_download(
    inner: &Arc<Inner>,
    id: Uuid,
    outcome: DownloadOutcome,
    token: &Arc<AtomicBool>,
) {
    let is_current = inner
        .running
        .lock()
        .get(&id)
        .is_some_and(|current| Arc::ptr_eq(current, token));
    if !is_current {
        return;
    }
    inner.running.lock().remove(&id);
    let removed_destination = inner.removed_destinations.lock().remove(&id);
    inner.samples.lock().remove(&id);
    inner.item_limiters.lock().remove(&id);
    inner.external_controls.lock().remove(&id);
    let mut state = inner.state.lock();
    let mut completed_bytes = None;
    let mut count_failure = false;
    let completed_output_path = match &outcome {
        DownloadOutcome::Completed { final_path, .. } => Some(final_path.clone()),
        _ => None,
    };
    let mut discard_completed_output = false;
    let auto_retry = state.settings.auto_retry;
    let item_exists = state.items.iter().any(|item| item.id == id);
    if !item_exists {
        discard_completed_output = completed_output_path.is_some();
    }
    if let Some(item) = state.items.iter_mut().find(|item| item.id == id) {
        item.speed_bytes_per_second = 0.0;
        item.eta_seconds = None;
        item.updated_at = chrono::Utc::now();
        match outcome {
            DownloadOutcome::Completed { final_path, sha256 } => {
                if item.status == DownloadStatus::Canceled {
                    discard_completed_output = true;
                } else {
                    let checksum_mismatch = item
                        .expected_sha256
                        .clone()
                        .filter(|expected| !expected.trim().is_empty())
                        .filter(|expected| !sha256.eq_ignore_ascii_case(expected.trim()));
                    if let Some(expected) = checksum_mismatch {
                        remove_output_path(&final_path, &item.destination);
                        item.final_path = None;
                        item.status = DownloadStatus::Failed;
                        item.error = Some(format!(
                            "SHA-256 mismatch: expected {}, got {}",
                            expected.trim(),
                            sha256
                        ));
                        count_failure = true;
                    } else {
                        item.status = DownloadStatus::Completed;
                        item.final_path = Some(final_path);
                        item.sha256 = Some(sha256);
                        item.error = None;
                        item.completed_at = Some(chrono::Utc::now());
                        if let Some(total) = item.total_size {
                            item.downloaded = total;
                        }
                        completed_bytes = Some(item.downloaded);
                    }
                }
            }
            DownloadOutcome::Paused => {
                if !matches!(
                    item.status,
                    DownloadStatus::Canceled | DownloadStatus::Queued | DownloadStatus::Downloading
                ) {
                    item.status = DownloadStatus::Paused;
                }
            }
            DownloadOutcome::Failed(err) => {
                if item.status == DownloadStatus::Canceled {
                    // Explicit user cancellation wins over a racing worker error.
                } else if auto_retry && item.retry_count < item.max_retries {
                    item.retry_count += 1;
                    let delay = (2_u64.pow(item.retry_count.min(6))).min(120);
                    item.status = DownloadStatus::WaitingRetry;
                    item.next_retry_at =
                        Some(chrono::Utc::now() + chrono::Duration::seconds(delay as i64));
                    item.error = Some(err);
                } else {
                    item.status = DownloadStatus::Failed;
                    item.error = Some(err);
                    count_failure = true;
                }
            }
        }
    }
    if let Some(bytes) = completed_bytes {
        state.stats.completed_count += 1;
        state.stats.bytes_downloaded += bytes;
    }
    if count_failure {
        state.stats.failed_count += 1;
    }
    let output_protected_root = state
        .items
        .iter()
        .find(|item| item.id == id)
        .map(|item| item.destination.clone())
        .or_else(|| removed_destination.clone());
    let canceled_part_dir = state
        .items
        .iter()
        .find(|item| item.id == id && item.status == DownloadStatus::Canceled)
        .map(|item| item.destination.join(format!(".swiftload-{id}")))
        .or_else(|| {
            removed_destination.map(|destination| destination.join(format!(".swiftload-{id}")))
        });
    drop(state);
    if discard_completed_output && let Some(path) = completed_output_path {
        if let Some(root) = output_protected_root {
            remove_output_path(&path, &root);
        } else {
            let _ = fs::remove_file(path);
        }
    }
    if let Some(part_dir) = canceled_part_dir {
        let _ = fs::remove_dir_all(part_dir);
    }
    persist_inner(inner, true);
}

fn persist_inner(inner: &Arc<Inner>, force: bool) {
    if !force && inner.last_persist.lock().elapsed() < Duration::from_millis(700) {
        return;
    }
    let state = inner.state.lock().clone();
    let Ok(json) = serde_json::to_string_pretty(&state) else {
        return;
    };
    let temporary = inner.state_path.with_extension("tmp");
    if crate::util::write_private_file(&temporary, json).is_ok() {
        let _ = fs::rename(temporary, &inner.state_path);
    }
    *inner.last_persist.lock() = Instant::now();
}
