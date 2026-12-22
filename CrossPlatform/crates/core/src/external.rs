use crate::http::DownloadOutcome;
use crate::model::{DownloadItem, DownloadSettings, DownloadStatus};
use regex::Regex;
use serde_json::Value;
use std::fs;
use std::io::{BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, channel};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

const VIDEO_DOMAINS: &[&str] = &[
    "youtube.com",
    "youtu.be",
    "music.youtube.com",
    "vimeo.com",
    "tiktok.com",
    "twitch.tv",
    "dailymotion.com",
    "dai.ly",
    "facebook.com",
    "fb.watch",
    "fb.com",
    "instagram.com",
    "x.com",
    "twitter.com",
    "t.co",
    "reddit.com",
    "redd.it",
    "pinterest.com",
    "pin.it",
    "tumblr.com",
    "imgur.com",
    "9gag.com",
    "snapchat.com",
    "coub.com",
    "likee.video",
    "weibo.com",
    "weibo.cn",
    "t.me",
    "bsky.app",
    "linkedin.com",
    "substack.com",
    "rutube.ru",
    "vkvideo.ru",
    "vk.com",
    "vkplay.live",
    "ok.ru",
    "odnoklassniki.ru",
    "my.mail.ru",
    "video.mail.ru",
    "dzen.ru",
    "zen.yandex.ru",
    "music.yandex.ru",
    "bilibili.com",
    "bilibili.tv",
    "b23.tv",
    "nicovideo.jp",
    "nico.ms",
    "tv.naver.com",
    "youku.com",
    "iqiyi.com",
    "v.qq.com",
    "tv.kakao.com",
    "y.qq.com",
    "rumble.com",
    "odysee.com",
    "lbry.tv",
    "bitchute.com",
    "streamable.com",
    "loom.com",
    "wistia.com",
    "wistia.net",
    "brightcove.com",
    "brightcove.net",
    "soundcloud.com",
    "bandcamp.com",
    "mixcloud.com",
    "audiomack.com",
    "archive.org",
    "commons.wikimedia.org",
    "arte.tv",
    "arte.sky.it",
    "bbc.com",
    "bbc.co.uk",
    "imdb.com",
    "ted.com",
    "vox.com",
    "theverge.com",
    "kickstarter.com",
    "tubitv.com",
    "abc.net.au",
    "abcnews.go.com",
    "cbc.ca",
    "cnn.com",
    "cnbc.com",
    "foxnews.com",
    "nbc.com",
    "nbcnews.com",
    "nytimes.com",
    "washingtonpost.com",
    "pbs.org",
    "lemonde.fr",
    "dw.com",
    "zdf.de",
    "ardmediathek.de",
    "france.tv",
    "itv.com",
    "channel4.com",
    "raiplay.it",
    "nrk.no",
    "svt.se",
    "dr.dk",
    "yle.fi",
    "rtve.es",
];

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ExternalKind {
    Video,
    Magnet,
    Ftp,
}

pub(crate) fn torrent_file_path(raw: &str) -> Option<PathBuf> {
    let path = if raw.to_ascii_lowercase().starts_with("file://") {
        url::Url::parse(raw).ok()?.to_file_path().ok()?
    } else if raw.starts_with('~') {
        dirs::home_dir()?.join(raw.trim_start_matches('~').trim_start_matches('/'))
    } else {
        PathBuf::from(raw)
    };
    if path
        .extension()
        .is_some_and(|extension| extension == "torrent")
        && path.is_file()
    {
        Some(path)
    } else {
        None
    }
}

pub fn classify_url(raw: &str) -> Option<ExternalKind> {
    if raw.to_ascii_lowercase().starts_with("magnet:?") {
        return Some(ExternalKind::Magnet);
    }
    let url = url::Url::parse(raw).ok()?;
    let scheme = url.scheme().to_ascii_lowercase();
    if scheme == "ftp" || scheme == "ftps" {
        return Some(ExternalKind::Ftp);
    }
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let host = url.host_str()?.to_ascii_lowercase();
    if VIDEO_DOMAINS
        .iter()
        .any(|domain| host == *domain || host.ends_with(&format!(".{domain}")))
    {
        return Some(ExternalKind::Video);
    }
    if url.path().to_ascii_lowercase().starts_with("/video")
        && [
            "yandex.ru",
            "yandex.com",
            "yandex.ua",
            "yandex.by",
            "yandex.kz",
        ]
        .iter()
        .any(|domain| host == *domain || host.ends_with(&format!(".{domain}")))
    {
        return Some(ExternalKind::Video);
    }
    None
}

pub fn magnet_display_name(raw: &str) -> Option<String> {
    let query = raw.split_once('?')?.1;
    for part in query.split('&') {
        if let Some(value) = part.strip_prefix("dn=") {
            let decoded = url::form_urlencoded::parse(format!("value={value}").as_bytes())
                .next()
                .map(|(_, value)| value.into_owned());
            if let Some(decoded) = decoded.filter(|value| !value.trim().is_empty()) {
                return Some(crate::model::sanitize_file_name(&decoded));
            }
        }
    }
    None
}

pub fn tool_path(executable: &str) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(path) = std::env::var_os("PATH") {
        candidates.extend(std::env::split_paths(&path).map(|dir| dir.join(executable)));
    }
    #[cfg(unix)]
    {
        candidates.extend([
            PathBuf::from("/opt/homebrew/bin").join(executable),
            PathBuf::from("/usr/local/bin").join(executable),
            PathBuf::from("/usr/bin").join(executable),
        ]);
    }
    candidates.into_iter().find(|path| path.is_file())
}

fn webtorrent_helper() -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("SWIFTLOAD_WEBTORRENT_BRIDGE")
        .map(PathBuf::from)
        .filter(|path| path.is_file())
    {
        return Some(path);
    }
    let mut roots = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        roots.extend(exe.ancestors().map(Path::to_path_buf));
    }
    if let Ok(cwd) = std::env::current_dir() {
        roots.extend(cwd.ancestors().map(Path::to_path_buf));
    }
    roots
        .into_iter()
        .map(|root| root.join("Resources/WebTorrentBridge/helper.mjs"))
        .find(|path| path.is_file())
}

fn node_major_version(version: &str) -> Option<u32> {
    version
        .trim()
        .strip_prefix('v')?
        .split('.')
        .next()?
        .parse()
        .ok()
}

fn node_supports_webtorrent(node: &Path) -> bool {
    let Ok(output) = Command::new(node).arg("--version").output() else {
        return false;
    };
    output.status.success()
        && node_major_version(&String::from_utf8_lossy(&output.stdout))
            .is_some_and(|major| major >= 22)
}

fn webtorrent_dependencies_installed(helper: &Path) -> bool {
    let Some(dir) = helper.parent() else {
        return false;
    };
    let module = dir.join("node_modules/webtorrent/package.json");
    if module.is_file() {
        return true;
    }
    let archive = dir.join("webtorrent-node_modules.tar.gz");
    if !archive.is_file() {
        return false;
    }
    let Ok(status) = Command::new("tar")
        .arg("-xzf")
        .arg(&archive)
        .arg("-C")
        .arg(dir)
        .status()
    else {
        return false;
    };
    status.success() && module.is_file()
}

pub fn can_use_webtorrent() -> bool {
    let Some(helper) = webtorrent_helper() else {
        return false;
    };
    webtorrent_dependencies_installed(&helper)
        && tool_path("node")
            .or_else(|| tool_path("node.exe"))
            .is_some_and(|node| node_supports_webtorrent(&node))
}

pub fn download_external<FUpdate>(
    mut item: DownloadItem,
    cancel: Arc<AtomicBool>,
    settings: &DownloadSettings,
    control: Option<Arc<Mutex<Option<ChildStdin>>>>,
    mut update: FUpdate,
) -> DownloadOutcome
where
    FUpdate: FnMut(&DownloadItem, Option<&crate::model::SegmentState>) + Send,
{
    let started = SystemTime::now();
    let proxy = settings.proxy.as_deref();
    let video_quality = settings.video_quality.as_str();
    let video_subtitles = settings.video_subtitles;
    let video_thumbnail = settings.video_thumbnail;
    let user_agent = settings.user_agent.as_str();
    let mut stdin_configuration = None;
    let mut command = match item.engine {
        crate::model::DownloadEngine::YtDlp => {
            let Some(binary) = tool_path("yt-dlp").or_else(|| tool_path("yt-dlp.exe")) else {
                return DownloadOutcome::Failed("yt-dlp is not installed. Install it with `brew install yt-dlp`, `winget install yt-dlp`, or `pipx install yt-dlp`.".into());
            };
            let mut command = Command::new(binary);
            command
                .arg("--user-agent")
                .arg(user_agent)
                .arg("--newline")
                .arg("--no-playlist")
                .arg("--ignore-errors")
                .arg("--print")
                .arg("after_move:filepath")
                .arg("-f")
                .arg(yt_dlp_format(video_quality));
            if video_quality == "audio" {
                command.arg("-x").arg("--audio-format").arg("mp3");
            }
            if video_subtitles {
                command.arg("--write-subs").arg("--write-auto-subs");
            }
            if video_thumbnail {
                command.arg("--write-thumbnail");
            }
            command
                .arg("-o")
                .arg(item.destination.join("%(title)s.%(ext)s"));
            if let Some(limit) = item.speed_limit_bytes_per_second.filter(|limit| *limit > 0) {
                command.arg("--limit-rate").arg(limit.to_string());
            }
            if let Some(configuration) = yt_dlp_configuration(&item, proxy) {
                stdin_configuration = Some(configuration);
                command.arg("--config-locations").arg("-");
            }
            command.arg(&item.url);
            command
        }
        crate::model::DownloadEngine::Curl => {
            let Some(binary) = tool_path("curl").or_else(|| tool_path("curl.exe")) else {
                return DownloadOutcome::Failed(
                    "curl is not installed or not available in PATH.".into(),
                );
            };
            let output = curl_temporary_path(&item);
            if let Some(parent) = output.parent()
                && fs::create_dir_all(parent).is_err()
            {
                return DownloadOutcome::Failed(
                    "Cannot create temporary download directory".into(),
                );
            }
            let mut command = Command::new(binary);
            command
                .arg("--fail")
                .arg("--silent")
                .arg("--show-error")
                .arg("--location")
                .arg("--continue-at")
                .arg("-")
                .arg("--output")
                .arg(output)
                .arg("--user-agent")
                .arg(user_agent);
            if let Some(limit) = item.speed_limit_bytes_per_second.filter(|limit| *limit > 0) {
                command.arg("--limit-rate").arg(limit.to_string());
            }
            if let Some(configuration) = curl_configuration(&item, proxy) {
                stdin_configuration = Some(configuration);
                command.arg("--config").arg("-");
            } else {
                command.arg(&item.url);
            }
            command
        }
        crate::model::DownloadEngine::WebTorrent if can_use_webtorrent() => {
            let node = tool_path("node").or_else(|| tool_path("node.exe")).unwrap();
            let helper = webtorrent_helper().unwrap();
            let selected_indexes = if item.torrent_files.iter().any(|file| !file.selected) {
                item.torrent_files
                    .iter()
                    .filter(|file| file.selected)
                    .map(|file| file.index.to_string())
                    .collect::<Vec<_>>()
                    .join(",")
            } else {
                String::new()
            };
            let mut command = Command::new(node);
            command
                .arg(helper)
                .arg(&item.url)
                .arg(&item.destination)
                .arg(selected_indexes)
                .arg(item.speed_limit_bytes_per_second.unwrap_or(0).to_string())
                .arg(settings.torrent_seed_minutes.to_string())
                .arg(if settings.torrent_sequential {
                    "1"
                } else {
                    "0"
                })
                .arg(settings.custom_trackers.replace(',', "\n"))
                .arg(settings.torrent_port.to_string())
                .arg(settings.dht_port.to_string())
                .arg(if settings.torrent_upnp { "1" } else { "0" })
                .arg(if settings.torrent_nat_pmp { "1" } else { "0" })
                .arg(settings.torrent_max_connections.to_string());
            command
        }
        crate::model::DownloadEngine::Aria2 | crate::model::DownloadEngine::WebTorrent => {
            let Some(binary) = tool_path("aria2c").or_else(|| tool_path("aria2c.exe")) else {
                return DownloadOutcome::Failed("aria2 is not installed. Install it with `brew install aria2`, `winget install aria2`, or your Linux package manager.".into());
            };
            let mut command = Command::new(binary);
            command
                .arg(format!("--seed-time={}", settings.torrent_seed_minutes))
                .arg("--summary-interval=1")
                .arg("--continue=true")
                .arg("--dir")
                .arg(&item.destination)
                .arg(format!("--user-agent={user_agent}"));
            if let Some(limit) = item.speed_limit_bytes_per_second.filter(|limit| *limit > 0) {
                command.arg("--max-download-limit").arg(limit.to_string());
            }
            for (name, value) in external_headers(&item) {
                command.arg(format!("--header={name}: {value}"));
            }
            if let Some(proxy) = proxy.filter(|value| !value.trim().is_empty()) {
                command.arg("--all-proxy").arg(proxy);
            }
            command.arg(&item.url);
            command
        }
        crate::model::DownloadEngine::Native => {
            return DownloadOutcome::Failed("Internal engine selection error".into());
        }
    };

    if let Some(proxy) = proxy.filter(|value| !value.trim().is_empty()) {
        command.env("HTTP_PROXY", proxy);
        command.env("HTTPS_PROXY", proxy);
        command.env("ALL_PROXY", proxy);
    }
    command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(err) => {
            return DownloadOutcome::Failed(format!("Cannot launch external downloader: {err}"));
        }
    };
    match (stdin_configuration, child.stdin.take()) {
        (Some(configuration), Some(mut stdin)) => {
            let _ = stdin.write_all(configuration.as_bytes());
            drop(stdin);
            if let Some(control) = control {
                *control.lock().unwrap() = None;
            }
        }
        (_, stdin) => {
            if let Some(control) = control {
                *control.lock().unwrap() = stdin;
            }
        }
    }
    let output = Arc::new(Mutex::new(String::new()));
    let parsed = Arc::new(Mutex::new(ExternalProgress::default()));
    let stdout = child
        .stdout
        .take()
        .map(|stream| Box::new(stream) as Box<dyn std::io::Read + Send>);
    let stderr = child
        .stderr
        .take()
        .map(|stream| Box::new(stream) as Box<dyn std::io::Read + Send>);
    let mut output_readers = Vec::new();
    let (output_reader_done_tx, output_reader_done_rx) = channel();
    for stream in [stdout, stderr].into_iter().flatten() {
        let output = output.clone();
        let parsed = parsed.clone();
        let done = output_reader_done_tx.clone();
        output_readers.push(thread::spawn(move || {
            let mut pending = Vec::new();
            for byte in BufReader::new(stream).bytes().map_while(Result::ok) {
                if byte == b'\n' || byte == b'\r' {
                    if !pending.is_empty() {
                        let line = String::from_utf8_lossy(&pending).into_owned();
                        parse_external_line(&line, &parsed);
                        append_external_output(&mut output.lock().unwrap(), &line);
                        pending.clear();
                    }
                } else {
                    pending.push(byte);
                }
            }
            if !pending.is_empty() {
                let line = String::from_utf8_lossy(&pending).into_owned();
                parse_external_line(&line, &parsed);
                append_external_output(&mut output.lock().unwrap(), &line);
            }
            let _ = done.send(());
        }));
    }
    drop(output_reader_done_tx);

    let mut last_update = Instant::now() - Duration::from_secs(1);
    let mut curl_last_len = if item.engine == crate::model::DownloadEngine::Curl {
        fs::metadata(curl_temporary_path(&item))
            .map(|metadata| metadata.len())
            .unwrap_or(0)
    } else {
        0
    };
    let mut curl_last_at = Instant::now();
    loop {
        if cancel.load(Ordering::Relaxed) {
            let _ = child.kill();
            let _ = child.wait();
            wait_for_output_readers(&mut output_readers, &output_reader_done_rx);
            return DownloadOutcome::Paused;
        }
        if last_update.elapsed() >= Duration::from_millis(500) {
            if item.engine == crate::model::DownloadEngine::Curl {
                let len = fs::metadata(curl_temporary_path(&item))
                    .map(|metadata| metadata.len())
                    .unwrap_or(curl_last_len);
                let elapsed = curl_last_at.elapsed().as_secs_f64().max(0.001);
                let speed = if len > curl_last_len {
                    (len - curl_last_len) as f64 / elapsed
                } else {
                    0.0
                };
                curl_last_len = len;
                curl_last_at = Instant::now();
                let mut guard = parsed.lock().unwrap();
                guard.downloaded = len;
                guard.speed = speed;
            }
            let progress = parsed.lock().unwrap().clone();
            let output_snapshot = output.lock().unwrap().clone();
            item.external_log = output_snapshot
                .lines()
                .rev()
                .take(80)
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect::<Vec<_>>()
                .join("\n");
            if progress.total.is_some() || progress.downloaded > 0 || !item.external_log.is_empty()
            {
                item.total_size = progress.total.or(item.total_size);
                item.downloaded = progress.downloaded;
                item.speed_bytes_per_second = progress.speed;
                item.eta_seconds = match (item.total_size, item.speed_bytes_per_second > 0.1) {
                    (Some(total), true) => Some(
                        (total.saturating_sub(item.downloaded)) as f64
                            / item.speed_bytes_per_second,
                    ),
                    _ => None,
                };
                if let Some(path) = progress.final_path.clone() {
                    item.final_path = Some(path);
                }
                item.stream_url = progress.stream_url.clone().or(item.stream_url.clone());
                item.torrent_peers = progress.peers;
                item.torrent_files = progress.files.clone();
                item.piece_map = progress.piece_map.clone();
                update(&item, None);
            }
            last_update = Instant::now();
        }
        match child.try_wait() {
            Ok(Some(status)) => {
                wait_for_output_readers(&mut output_readers, &output_reader_done_rx);
                let progress = parsed.lock().unwrap().clone();
                let output_text = output.lock().unwrap().clone();
                item.external_log = output_text
                    .lines()
                    .rev()
                    .take(80)
                    .collect::<Vec<_>>()
                    .into_iter()
                    .rev()
                    .collect::<Vec<_>>()
                    .join("\n");
                if !status.success() {
                    let tail = output_text
                        .lines()
                        .rev()
                        .take(8)
                        .collect::<Vec<_>>()
                        .into_iter()
                        .rev()
                        .collect::<Vec<_>>()
                        .join("\n");
                    return DownloadOutcome::Failed(if tail.is_empty() {
                        format!("External downloader exited with {status}")
                    } else {
                        summarize_external_failure(&tail)
                    });
                }
                if item.engine == crate::model::DownloadEngine::Curl {
                    let temporary = curl_temporary_path(&item);
                    if temporary.is_file() {
                        let desired = item.destination.join(&item.file_name);
                        match crate::util::move_file_without_overwrite(&temporary, &desired) {
                            Ok(path) => item.final_path = Some(path),
                            Err(err) => {
                                return DownloadOutcome::Failed(format!(
                                    "Cannot move completed download into place: {err}"
                                ));
                            }
                        }
                    }
                    if let Some(part_dir) = temporary.parent() {
                        let _ = fs::remove_dir(part_dir);
                    }
                }
                item.status = DownloadStatus::Completed;
                item.total_size = progress.total.or(item.total_size);
                item.downloaded = progress.downloaded.max(item.downloaded);
                item.stream_url = progress.stream_url.clone().or(item.stream_url.clone());
                item.torrent_peers = progress.peers;
                item.torrent_files = progress.files.clone();
                item.piece_map = progress.piece_map.clone();
                let final_path = progress
                    .final_path
                    .or_else(|| item.final_path.clone())
                    .or_else(|| deterministic_external_path(&item))
                    .or_else(|| {
                        matches!(
                            item.engine,
                            crate::model::DownloadEngine::Aria2
                                | crate::model::DownloadEngine::WebTorrent
                        )
                        .then(|| newest_directory(&item.destination, started))
                        .flatten()
                    })
                    .or_else(|| newest_path(&item.destination, started));
                if let Some(path) = final_path.clone() {
                    item.final_path = Some(path.clone());
                    let current_has_extension = Path::new(&item.file_name).extension().is_some();
                    if (item.file_name == "download"
                        || item.file_name == "magnet"
                        || !current_has_extension)
                        && let Some(name) = path.file_name().and_then(|name| name.to_str())
                    {
                        item.file_name = crate::model::sanitize_file_name(name);
                    }
                    if item.total_size.is_none() || path.is_dir() {
                        item.total_size = if path.is_dir() {
                            directory_size(&path).filter(|len| *len > 0)
                        } else {
                            fs::metadata(&path)
                                .ok()
                                .map(|metadata| metadata.len())
                                .filter(|len| *len > 0)
                        };
                        if let Some(total) = item.total_size {
                            item.downloaded = total;
                        }
                    }
                }
                let sha256 = item
                    .final_path
                    .as_ref()
                    .filter(|path| path.is_file())
                    .and_then(|path| crate::util::sha256_file(path).ok())
                    .unwrap_or_default();
                item.sha256 = (!sha256.is_empty()).then_some(sha256.clone());
                update(&item, None);
                return DownloadOutcome::Completed {
                    final_path: final_path.unwrap_or_else(|| item.destination.clone()),
                    sha256,
                };
            }
            Ok(None) => thread::sleep(Duration::from_millis(120)),
            Err(err) => {
                return DownloadOutcome::Failed(format!("External downloader failed: {err}"));
            }
        }
    }
}

fn wait_for_output_readers(readers: &mut Vec<thread::JoinHandle<()>>, done: &Receiver<()>) {
    let deadline = Instant::now() + Duration::from_millis(750);
    for _ in 0..readers.len() {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            break;
        }
        if done.recv_timeout(remaining).is_err() {
            break;
        }
    }
    readers.clear();
}

fn curl_temporary_path(item: &DownloadItem) -> PathBuf {
    item.destination
        .join(format!(".swiftload-{}", item.id))
        .join("body.part")
}

fn append_external_output(output: &mut String, line: &str) {
    output.push_str(line);
    output.push('\n');
    const MAX_BYTES: usize = 64 * 1024;
    const KEEP_BYTES: usize = 48 * 1024;
    if output.len() > MAX_BYTES {
        let mut start = output.len() - KEEP_BYTES;
        while !output.is_char_boundary(start) {
            start += 1;
        }
        output.drain(..start);
    }
}

fn shell_quoted(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\"'\"'"))
}

fn yt_dlp_configuration(item: &DownloadItem, proxy: Option<&str>) -> Option<String> {
    let mut lines = Vec::new();
    if let Some(proxy) = proxy.filter(|value| !value.trim().is_empty()) {
        lines.push(format!("--proxy {}", shell_quoted(proxy)));
    }
    lines.extend(external_headers(item).map(|(name, value)| {
        format!(
            "--add-headers {}",
            shell_quoted(&format!("{name}: {value}"))
        )
    }));
    (!lines.is_empty()).then(|| lines.join("\n") + "\n")
}

fn curl_configuration(item: &DownloadItem, proxy: Option<&str>) -> Option<String> {
    let escape = |value: &str| value.replace('\\', "\\\\").replace('"', "\\\"");
    let mut lines = vec![format!("url = \"{}\"", escape(&item.url))];
    if let Some(proxy) = proxy.filter(|value| !value.trim().is_empty()) {
        lines.push(format!("proxy = \"{}\"", escape(proxy)));
    }
    lines.extend(
        external_headers(item)
            .map(|(name, value)| format!("header = \"{}: {}\"", escape(name), escape(value))),
    );
    (!lines.is_empty()).then(|| lines.join("\n") + "\n")
}

fn external_headers(item: &DownloadItem) -> impl Iterator<Item = (&str, &str)> {
    item.headers.iter().filter_map(|(name, value)| {
        let name = name.trim();
        let value = value.trim();
        (!name.is_empty()
            && !value.is_empty()
            && !name.contains([':', '\r', '\n'])
            && !value.contains(['\r', '\n']))
        .then_some((name, value))
    })
}

fn summarize_external_failure(output: &str) -> String {
    let lines: Vec<&str> = output
        .lines()
        .filter(|line| !line.trim().is_empty())
        .collect();
    for prefix in ["curl:", "ERROR:", "aria2c:", "error:"] {
        if let Some(line) = lines
            .iter()
            .rev()
            .find(|line| line.trim_start().starts_with(prefix))
        {
            return line.trim().chars().take(500).collect();
        }
    }
    lines
        .last()
        .unwrap_or(&"External downloader failed")
        .trim()
        .chars()
        .take(500)
        .collect()
}

fn yt_dlp_format(quality: &str) -> &'static str {
    match quality {
        "audio" => "bestaudio/best",
        "720p" => "bestvideo[height<=720]+bestaudio/best[height<=720]/best",
        "1080p" => "bestvideo[height<=1080]+bestaudio/best[height<=1080]/best",
        "mp4" => "bestvideo[ext=mp4]+bestaudio[ext=m4a]/best[ext=mp4]/best",
        _ => "bestvideo+bestaudio/best",
    }
}

#[cfg(test)]
mod tests {
    use super::{ExternalProgress, node_major_version, parse_external_line, yt_dlp_format};
    use std::sync::{Arc, Mutex};

    #[test]
    fn aria_progress_lines_are_parsed() {
        let progress = Arc::new(Mutex::new(ExternalProgress::default()));
        parse_external_line(
            "[#f076f4 63MiB/263MiB(24%) CN:1 SD:0 DL:57MiB ETA:3s]",
            &progress,
        );
        let progress = progress.lock().unwrap();
        assert_eq!(progress.downloaded, 63 * 1024 * 1024);
        assert_eq!(progress.total, Some(263 * 1024 * 1024));
        assert_eq!(progress.speed as u64, 57 * 1024 * 1024);
    }

    #[test]
    fn node_versions_are_parsed() {
        assert_eq!(node_major_version("v22.11.0\n"), Some(22));
        assert_eq!(node_major_version("v12.22.9\n"), Some(12));
        assert_eq!(node_major_version("22.11.0"), None);
    }

    #[test]
    fn yt_dlp_quality_formats_cover_expected_modes() {
        assert_eq!(yt_dlp_format("audio"), "bestaudio/best");
        assert!(yt_dlp_format("720p").contains("height<=720"));
        assert!(yt_dlp_format("1080p").contains("height<=1080"));
        assert!(yt_dlp_format("mp4").contains("ext=mp4"));
        assert_eq!(yt_dlp_format("best"), "bestvideo+bestaudio/best");
    }
}

#[derive(Clone, Default)]
struct ExternalProgress {
    downloaded: u64,
    total: Option<u64>,
    speed: f64,
    final_path: Option<PathBuf>,
    stream_url: Option<String>,
    peers: u32,
    files: Vec<crate::model::TorrentFileState>,
    piece_map: Vec<f32>,
}

fn parse_external_line(line: &str, progress: &Arc<Mutex<ExternalProgress>>) {
    if line.trim_start().starts_with('{') {
        if let Ok(value) = serde_json::from_str::<Value>(line) {
            let mut progress = progress.lock().unwrap();
            match value.get("type").and_then(Value::as_str) {
                Some("progress") => {
                    progress.downloaded = value
                        .get("downloaded")
                        .and_then(Value::as_u64)
                        .unwrap_or(progress.downloaded);
                    progress.total = value
                        .get("total")
                        .and_then(Value::as_u64)
                        .or(progress.total);
                    progress.speed = value
                        .get("speed")
                        .and_then(Value::as_f64)
                        .unwrap_or(progress.speed);
                    progress.peers = value
                        .get("peers")
                        .and_then(Value::as_u64)
                        .unwrap_or(progress.peers as u64)
                        as u32;
                    if let Some(files) = value.get("files").and_then(Value::as_array) {
                        progress.files = files
                            .iter()
                            .filter_map(|file| {
                                Some(crate::model::TorrentFileState {
                                    index: file.get("index")?.as_u64()? as usize,
                                    path: file.get("path")?.as_str()?.to_string(),
                                    downloaded: file.get("downloaded")?.as_u64()?,
                                    total: file.get("total")?.as_u64()?,
                                    selected: file.get("selected")?.as_bool()?,
                                })
                            })
                            .collect();
                    }
                    if let Some(map) = value.get("pieceMap").and_then(Value::as_array) {
                        progress.piece_map = map
                            .iter()
                            .filter_map(Value::as_f64)
                            .map(|value| value as f32)
                            .collect();
                    }
                }
                Some("stream") => {
                    if let Some(url) = value.get("url").and_then(Value::as_str) {
                        progress.stream_url = Some(url.to_string());
                    }
                }
                Some("finalPath") | Some("done") => {
                    if let Some(path) = value.get("path").and_then(Value::as_str) {
                        progress.final_path = Some(PathBuf::from(path));
                    }
                }
                _ => {}
            }
        }
        return;
    }
    let aria = Regex::new(
        r"([0-9.]+)(KiB|MiB|GiB|TiB)/([0-9.]+)(KiB|MiB|GiB|TiB)\(\d+%\).*DL:([0-9.]+)(KiB|MiB|GiB|TiB)",
    )
    .unwrap();
    {
        let mut guard = progress.lock().unwrap();
        if let Some(captures) = aria.captures(line) {
            if let (Some(downloaded), Some(total)) = (
                parse_size(&captures[1], &captures[2]),
                parse_size(&captures[3], &captures[4]),
            ) {
                guard.downloaded = downloaded;
                guard.total = Some(total);
            }
            guard.speed = parse_size(&captures[5], &captures[6]).unwrap_or(0) as f64;
            return;
        }
    }
    let percent = Regex::new(r"(\d+(?:\.\d+)?)%\s+of\s+~?\s*([0-9.]+)\s*([KMGT]i?B)").unwrap();
    let speed = Regex::new(r"at\s+([0-9.]+)\s*([KMGT]i?B)/s").unwrap();
    let mut guard = progress.lock().unwrap();
    if let (Some(percent_caps), Some(speed_caps)) = (percent.captures(line), speed.captures(line)) {
        let percent_value: f64 = percent_caps[1].parse().unwrap_or(0.0);
        let total = parse_size(&percent_caps[2], &percent_caps[3]);
        let speed_value = parse_size(&speed_caps[1], &speed_caps[2]);
        if let Some(total) = total {
            guard.total = Some(total);
            guard.downloaded = ((total as f64) * percent_value / 100.0) as u64;
        }
        guard.speed = speed_value.unwrap_or(0) as f64;
    }
}

fn parse_size(value: &str, unit: &str) -> Option<u64> {
    let number: f64 = value.parse().ok()?;
    let multiplier = match unit {
        "KiB" => 1024.0,
        "MiB" => 1024.0 * 1024.0,
        "GiB" => 1024.0 * 1024.0 * 1024.0,
        "TiB" => 1024.0_f64.powi(4),
        "KB" => 1000.0,
        "MB" => 1000.0 * 1000.0,
        "GB" => 1000.0 * 1000.0 * 1000.0,
        "TB" => 1000.0_f64.powi(4),
        _ => 1.0,
    };
    Some((number * multiplier) as u64)
}

fn deterministic_external_path(item: &DownloadItem) -> Option<PathBuf> {
    if item.engine == crate::model::DownloadEngine::Curl {
        return Some(item.destination.join(&item.file_name));
    }
    if matches!(
        item.engine,
        crate::model::DownloadEngine::Aria2 | crate::model::DownloadEngine::WebTorrent
    ) {
        let content_directory = item.destination.join(&item.file_name);
        if content_directory.is_dir() {
            return Some(content_directory);
        }
    }
    None
}

fn directory_size(root: &Path) -> Option<u64> {
    fn visit(path: &Path, total: &mut u64, depth: usize) {
        if depth > 16 {
            return;
        }
        let Ok(entries) = fs::read_dir(path) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let Ok(metadata) = entry.metadata() else {
                continue;
            };
            if metadata.is_file() {
                *total += metadata.len();
            } else if metadata.is_dir()
                && !entry
                    .file_name()
                    .to_string_lossy()
                    .starts_with(".swiftload")
            {
                visit(&path, total, depth + 1);
            }
        }
    }
    let mut total = 0;
    visit(root, &mut total, 0);
    Some(total)
}

fn newest_directory(root: &Path, since: SystemTime) -> Option<PathBuf> {
    let mut best: Option<(SystemTime, PathBuf)> = None;
    let Ok(entries) = fs::read_dir(root) else {
        return None;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(metadata) = entry.metadata() else {
            continue;
        };
        if !metadata.is_dir()
            || entry
                .file_name()
                .to_string_lossy()
                .starts_with(".swiftload")
        {
            continue;
        }
        if let Ok(modified) = metadata.modified()
            && modified >= since
            && best.as_ref().is_none_or(|(time, _)| modified >= *time)
        {
            best = Some((modified, path));
        }
    }
    best.map(|(_, path)| path)
}

fn newest_path(root: &Path, since: SystemTime) -> Option<PathBuf> {
    fn visit(
        path: &Path,
        since: SystemTime,
        best: &mut Option<(SystemTime, PathBuf)>,
        depth: usize,
    ) {
        if depth > 8 {
            return;
        }
        let Ok(entries) = fs::read_dir(path) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if let Ok(metadata) = entry.metadata() {
                if metadata.is_file() {
                    if let Ok(modified) = metadata.modified()
                        && modified >= since
                        && best.as_ref().is_none_or(|(time, _)| modified >= *time)
                    {
                        *best = Some((modified, path.clone()));
                    }
                } else if metadata.is_dir()
                    && !entry
                        .file_name()
                        .to_string_lossy()
                        .starts_with(".swiftload")
                {
                    visit(&path, since, best, depth + 1);
                }
            }
        }
    }
    let mut best = None;
    visit(root, since, &mut best, 0);
    best.map(|(_, path)| path)
}
