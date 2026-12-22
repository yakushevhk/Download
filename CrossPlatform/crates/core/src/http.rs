use crate::model::{DownloadItem, DownloadStatus, SegmentState, segments_for_size};
use crate::util::{copy_file_contents, move_file_without_overwrite, sha256_file};
use parking_lot::Mutex;
use reqwest::blocking::{Client, Response};
use reqwest::header::{
    ACCEPT_RANGES, CONTENT_LENGTH, CONTENT_RANGE, HeaderMap, HeaderName, HeaderValue, RANGE,
};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Debug)]
pub enum DownloadOutcome {
    Completed { final_path: PathBuf, sha256: String },
    Paused,
    Failed(String),
}

#[derive(Debug)]
pub struct RateLimiter {
    limit: AtomicU64,
    state: Mutex<(Instant, f64)>,
}

impl RateLimiter {
    pub fn new(limit: Option<u64>) -> Self {
        Self {
            limit: AtomicU64::new(limit.unwrap_or(0)),
            state: Mutex::new((Instant::now(), 0.0)),
        }
    }

    pub fn set_limit(&self, bytes_per_second: Option<u64>) {
        self.limit
            .store(bytes_per_second.unwrap_or(0), Ordering::Relaxed);
        *self.state.lock() = (Instant::now(), 0.0);
    }

    pub fn acquire(&self, bytes: usize) {
        let limit = self.limit.load(Ordering::Relaxed);
        if limit == 0 || bytes == 0 {
            return;
        }
        let limit = limit as f64;
        let bytes = bytes as f64;
        loop {
            let wait = {
                let mut state = self.state.lock();
                let now = Instant::now();
                let elapsed = now.duration_since(state.0).as_secs_f64();
                state.0 = now;
                state.1 = (state.1 + elapsed * limit).min(limit);
                if state.1 >= bytes {
                    state.1 -= bytes;
                    None
                } else {
                    Some(Duration::from_secs_f64((bytes - state.1) / limit))
                }
            };
            match wait {
                Some(wait) if !wait.is_zero() => thread::sleep(wait.min(Duration::from_millis(25))),
                Some(_) => {}
                None => return,
            }
        }
    }
}

fn acquire_rate_limited(global: &RateLimiter, item: &RateLimiter, amount: usize) {
    global.acquire(amount);
    item.acquire(amount);
}

pub struct ProbeResult {
    pub total_size: Option<u64>,
    pub supports_ranges: bool,
    pub file_name: Option<String>,
}

pub fn build_client(user_agent: &str, proxy: Option<&str>) -> Result<Client, String> {
    let mut builder = Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs(60 * 60 * 4))
        .redirect(reqwest::redirect::Policy::limited(8))
        .user_agent(user_agent);
    if let Some(proxy) = proxy.filter(|value| !value.trim().is_empty()) {
        builder = builder.proxy(reqwest::Proxy::all(proxy).map_err(|err| err.to_string())?);
    }
    builder.build().map_err(|err| err.to_string())
}

pub fn probe(
    client: &Client,
    url: &str,
    headers: &std::collections::BTreeMap<String, String>,
) -> Result<ProbeResult, String> {
    let mut request = client.head(url);
    for (name, value) in headers {
        if let (Ok(name), Ok(value)) = (
            HeaderName::try_from(name.as_str()),
            HeaderValue::from_str(value),
        ) {
            request = request.header(name, value);
        }
    }
    match request.send() {
        Ok(response) if response.status().is_success() || response.status().is_redirection() => {
            let response_headers = response.headers();
            let total = response_headers
                .get(CONTENT_LENGTH)
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.parse::<u64>().ok());
            let ranges = response_headers
                .get(ACCEPT_RANGES)
                .and_then(|value| value.to_str().ok())
                .map(|value| value.eq_ignore_ascii_case("bytes"))
                .unwrap_or(false);
            let file_name = content_disposition_file_name(response_headers);
            if total.is_some() {
                let supports_ranges = ranges && validate_range_support(client, url, headers);
                return Ok(ProbeResult {
                    total_size: total,
                    supports_ranges,
                    file_name,
                });
            }
        }
        Ok(response)
            if response.status().is_client_error() || response.status().is_server_error() =>
        {
            return Err(format!("HTTP {}", response.status()));
        }
        _ => {}
    }

    let mut request = client.get(url).header(RANGE, "bytes=0-0");
    for (name, value) in headers {
        if let (Ok(name), Ok(value)) = (
            HeaderName::try_from(name.as_str()),
            HeaderValue::from_str(value),
        ) {
            request = request.header(name, value);
        }
    }
    let response = request.send().map_err(|err| err.to_string())?;
    if !response.status().is_success() {
        return Err(format!("HTTP {}", response.status()));
    }
    let headers = response.headers();
    let total = headers
        .get(CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range_total)
        .or_else(|| {
            headers
                .get(CONTENT_LENGTH)
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.parse::<u64>().ok())
        });
    let ranges = response.status() == reqwest::StatusCode::PARTIAL_CONTENT;
    Ok(ProbeResult {
        total_size: total,
        supports_ranges: ranges,
        file_name: content_disposition_file_name(headers),
    })
}

fn validate_range_support(
    client: &Client,
    url: &str,
    headers: &std::collections::BTreeMap<String, String>,
) -> bool {
    let mut request = client.get(url).header(RANGE, "bytes=0-0");
    for (name, value) in headers {
        if let (Ok(name), Ok(value)) = (
            HeaderName::try_from(name.as_str()),
            HeaderValue::from_str(value),
        ) {
            request = request.header(name, value);
        }
    }
    request
        .send()
        .map(|response| response.status() == reqwest::StatusCode::PARTIAL_CONTENT)
        .unwrap_or(false)
}

fn content_disposition_file_name(headers: &HeaderMap) -> Option<String> {
    let value = headers
        .get(reqwest::header::CONTENT_DISPOSITION)?
        .to_str()
        .ok()?;
    for part in value.split(';') {
        let part = part.trim();
        if let Some(name) = part.strip_prefix("filename*=") {
            let name = name.trim_matches('"');
            if let Some(encoded) = name.strip_prefix("UTF-8''") {
                return Some(percent_decode(encoded));
            }
            return Some(name.into());
        }
        if let Some(name) = part.strip_prefix("filename=") {
            return Some(name.trim_matches('"').into());
        }
    }
    None
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%'
            && index + 2 < bytes.len()
            && let Ok(value) = u8::from_str_radix(&input[index + 1..index + 3], 16)
        {
            output.push(value);
            index += 3;
            continue;
        }
        output.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&output).into_owned()
}

fn parse_content_range_total(value: &str) -> Option<u64> {
    value.rsplit('/').next()?.parse().ok()
}

fn parse_content_range_bounds(value: &str) -> Option<(u64, u64)> {
    let range = value.strip_prefix("bytes ")?.split('/').next()?;
    let (start, end) = range.split_once('-')?;
    Some((start.parse().ok()?, end.parse().ok()?))
}

fn valid_content_range(headers: &HeaderMap, expected_start: u64, expected_end: u64) -> bool {
    headers
        .get(CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range_bounds)
        .is_some_and(|(start, end)| start == expected_start && end == expected_end)
}

const MIN_SEGMENTED_DOWNLOAD_SIZE: u64 = 1024 * 1024;

struct SegmentJob {
    segment: SegmentState,
    path: PathBuf,
}

pub fn download_http<FUpdate>(
    mut item: DownloadItem,
    client: Client,
    cancel: Arc<AtomicBool>,
    limiter: Arc<RateLimiter>,
    item_limiter: Arc<RateLimiter>,
    mut update: FUpdate,
) -> DownloadOutcome
where
    FUpdate: FnMut(&DownloadItem, Option<&SegmentState>) + Send,
{
    if item.destination.as_os_str().is_empty() {
        return DownloadOutcome::Failed("Destination directory is empty".into());
    }
    if let Err(err) = fs::create_dir_all(&item.destination) {
        return DownloadOutcome::Failed(format!("Cannot create destination: {err}"));
    }

    if item.total_size.is_none() || item.segments.is_empty() || item.supports_ranges {
        match probe(&client, &item.url, &item.headers) {
            Ok(result) => {
                let previous_total = item.total_size;
                item.total_size = result.total_size;
                item.supports_ranges = result.supports_ranges;
                if item.file_name == "download"
                    && let Some(name) = result.file_name
                {
                    item.file_name = crate::model::sanitize_file_name(&name);
                }
                if let (Some(total), true) = (item.total_size, item.supports_ranges)
                    && total >= MIN_SEGMENTED_DOWNLOAD_SIZE
                {
                    if item.segments.is_empty() {
                        item.segments = segments_for_size(total, item.parts);
                    } else if previous_total != Some(total) {
                        item.segments.clear();
                        item.downloaded = 0;
                        let _ = fs::remove_dir_all(part_directory(&item));
                        item.segments = segments_for_size(total, item.parts);
                    }
                } else {
                    if !item.segments.is_empty() {
                        item.downloaded = 0;
                        let _ = fs::remove_dir_all(part_directory(&item));
                    }
                    item.supports_ranges = false;
                    item.segments.clear();
                }
                update(&item, None);
            }
            Err(err) => return DownloadOutcome::Failed(format!("Probe failed: {err}")),
        }
    }

    restore_segment_progress(&mut item);
    if item
        .total_size
        .is_some_and(|total| total < MIN_SEGMENTED_DOWNLOAD_SIZE)
    {
        item.supports_ranges = false;
        item.segments.clear();
    }
    if let Some(total) = item.total_size {
        let remaining = if item.segments.is_empty() {
            total.saturating_sub(item.downloaded)
        } else {
            item.segments
                .iter()
                .map(crate::model::SegmentState::remaining)
                .sum()
        };
        if remaining > 0 {
            let free = fs2::available_space(&item.destination).unwrap_or(u64::MAX);
            let required = remaining.saturating_add(64 * 1024 * 1024);
            if free < required {
                return DownloadOutcome::Failed(format!(
                    "Not enough disk space: {} free, {} required",
                    crate::util::format_bytes(free),
                    crate::util::format_bytes(required)
                ));
            }
        }
    }
    update(&item, None);

    if item.supports_ranges && item.total_size.is_some() && item.segments.len() > 1 {
        download_segmented(item, client, cancel, limiter, item_limiter, update)
    } else {
        download_single(item, client, cancel, limiter, item_limiter, update)
    }
}

fn part_directory(item: &DownloadItem) -> PathBuf {
    item.destination.join(format!(".swiftload-{}", item.id))
}

fn segment_path(item: &DownloadItem, index: usize) -> PathBuf {
    part_directory(item).join(format!("segment-{index:03}.part"))
}

fn restore_segment_progress(item: &mut DownloadItem) {
    let part_dir = part_directory(item);
    for segment in &mut item.segments {
        let path = part_dir.join(format!("segment-{:03}.part", segment.index));
        if let Ok(metadata) = fs::metadata(&path) {
            let actual_len = metadata.len();
            let trusted_len = segment.downloaded.min(segment.len());
            let len = if actual_len > trusted_len {
                let truncated = OpenOptions::new()
                    .write(true)
                    .open(&path)
                    .and_then(|file| file.set_len(trusted_len))
                    .is_ok();
                if truncated {
                    trusted_len
                } else {
                    let _ = fs::remove_file(&path);
                    0
                }
            } else {
                actual_len
            };
            segment.downloaded = len;
            segment.completed = len == segment.len();
        } else {
            segment.downloaded = 0;
            segment.completed = false;
        }
    }
    item.downloaded = item.segments.iter().map(|segment| segment.downloaded).sum();
}

fn download_segmented<FUpdate>(
    mut item: DownloadItem,
    client: Client,
    cancel_outer: Arc<AtomicBool>,
    limiter: Arc<RateLimiter>,
    item_limiter: Arc<RateLimiter>,
    mut update: FUpdate,
) -> DownloadOutcome
where
    FUpdate: FnMut(&DownloadItem, Option<&SegmentState>) + Send,
{
    let Some(total) = item.total_size else {
        return DownloadOutcome::Failed("Missing total size".into());
    };
    let part_dir = part_directory(&item);
    if let Err(err) = fs::create_dir_all(&part_dir) {
        return DownloadOutcome::Failed(format!("Cannot create temporary directory: {err}"));
    }

    let jobs: Vec<_> = item
        .segments
        .iter()
        .filter(|segment| !segment.completed)
        .map(|segment| SegmentJob {
            segment: segment.clone(),
            path: segment_path(&item, segment.index),
        })
        .collect();

    if jobs.is_empty() {
        return finish_segmented(item, update);
    }

    let failure = Arc::new(Mutex::new(None::<String>));
    let paused = Arc::new(AtomicBool::new(false));
    let worker_cancel = Arc::new(AtomicBool::new(false));
    let progress_updates = Arc::new(Mutex::new(Vec::<SegmentState>::new()));

    thread::scope(|scope| {
        for job in jobs {
            let client = client.clone();
            let cancel = worker_cancel.clone();
            let external_cancel = cancel_outer.clone();
            let limiter = limiter.clone();
            let item_limiter = item_limiter.clone();
            let failure = failure.clone();
            let paused = paused.clone();
            let progress_updates = progress_updates.clone();
            let headers = item.headers.clone();
            let url = item.url.clone();
            scope.spawn(move || {
                let cancel_worker = cancel.clone();
                let cancel_on_error = cancel.clone();
                let result = download_segment(
                    &client,
                    &url,
                    &headers,
                    &job,
                    cancel_worker,
                    external_cancel,
                    limiter,
                    item_limiter,
                    progress_updates,
                );
                match result {
                    Ok(true) => {}
                    Ok(false) => {
                        paused.store(true, Ordering::SeqCst);
                    }
                    Err(err) => {
                        *failure.lock() = Some(err);
                        cancel_on_error.store(true, Ordering::SeqCst);
                    }
                }
            });
        }
    });

    for segment in progress_updates.lock().iter() {
        if let Some(target) = item
            .segments
            .iter_mut()
            .find(|target| target.index == segment.index)
        {
            *target = segment.clone();
        }
    }
    item.downloaded = item.segments.iter().map(|segment| segment.downloaded).sum();
    update(&item, None);

    if let Some(err) = failure.lock().clone() {
        if err.starts_with("__range_unsupported__:") && !cancel_outer.load(Ordering::SeqCst) {
            item.supports_ranges = false;
            item.segments.clear();
            item.downloaded = 0;
            let _ = fs::remove_dir_all(&part_dir);
            update(&item, None);
            return download_single(item, client, cancel_outer, limiter, item_limiter, update);
        }
        return DownloadOutcome::Failed(
            err.strip_prefix("__range_unsupported__:")
                .map_or(err.clone(), |status| {
                    format!("HTTP {status} while requesting a byte range")
                }),
        );
    }
    if cancel_outer.load(Ordering::SeqCst) || paused.load(Ordering::SeqCst) {
        return DownloadOutcome::Paused;
    }
    if item.downloaded < total {
        return DownloadOutcome::Paused;
    }
    finish_segmented(item, update)
}

#[allow(clippy::too_many_arguments)]
fn download_segment(
    client: &Client,
    url: &str,
    headers: &std::collections::BTreeMap<String, String>,
    job: &SegmentJob,
    cancel: Arc<AtomicBool>,
    external_cancel: Arc<AtomicBool>,
    limiter: Arc<RateLimiter>,
    item_limiter: Arc<RateLimiter>,
    progress_updates: Arc<Mutex<Vec<SegmentState>>>,
) -> Result<bool, String> {
    let mut segment = job.segment.clone();
    if segment.remaining() == 0 {
        segment.completed = true;
        progress_updates.lock().push(segment);
        return Ok(true);
    }

    let range_start = segment.start + segment.downloaded;
    let range = format!("bytes={range_start}-{}", segment.end);
    let mut request = client.get(url).header(RANGE, range);
    for (name, value) in headers {
        if let (Ok(name), Ok(value)) = (
            HeaderName::try_from(name.as_str()),
            HeaderValue::from_str(value),
        ) {
            request = request.header(name, value);
        }
    }
    let mut response = request.send().map_err(|err| err.to_string())?;
    if response.status() != reqwest::StatusCode::PARTIAL_CONTENT {
        return Err(format!("__range_unsupported__:{}", response.status()));
    }
    if !valid_content_range(response.headers(), range_start, segment.end) {
        return Err(format!(
            "Invalid Content-Range for bytes={range_start}-{}",
            segment.end
        ));
    }

    let mut output = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(&job.path)
        .map_err(|err| format!("Cannot open segment: {err}"))?;
    output
        .seek(SeekFrom::Start(segment.downloaded))
        .map_err(|err| format!("Cannot position segment output: {err}"))?;
    let mut buffer = vec![0_u8; 64 * 1024];
    let mut last_flush = Instant::now();

    loop {
        if cancel.load(Ordering::Relaxed) || external_cancel.load(Ordering::Relaxed) {
            flush_segment_progress(&progress_updates, &segment);
            return Ok(false);
        }
        if segment.remaining() == 0 {
            segment.completed = true;
            let _ = output.set_len(segment.len());
            flush_segment_progress(&progress_updates, &segment);
            return Ok(true);
        }
        let wanted = buffer.len().min(segment.remaining() as usize);
        let count = match response.read(&mut buffer[..wanted]) {
            Ok(0) => {
                flush_segment_progress(&progress_updates, &segment);
                return if segment.completed {
                    Ok(true)
                } else {
                    Err("Connection closed before segment completion".into())
                };
            }
            Ok(count) => count,
            Err(err) => {
                flush_segment_progress(&progress_updates, &segment);
                return Err(format!("Read failed: {err}"));
            }
        };
        if cancel.load(Ordering::Relaxed) || external_cancel.load(Ordering::Relaxed) {
            flush_segment_progress(&progress_updates, &segment);
            return Ok(false);
        }
        acquire_rate_limited(&limiter, &item_limiter, count);
        output
            .write_all(&buffer[..count])
            .map_err(|err| format!("Write failed: {err}"))?;
        segment.downloaded += count as u64;
        segment.completed = segment.downloaded == segment.len();
        if last_flush.elapsed() >= Duration::from_millis(120) || segment.completed {
            flush_segment_progress(&progress_updates, &segment);
            last_flush = Instant::now();
        }
    }
}

fn flush_segment_progress(
    progress_updates: &Arc<Mutex<Vec<SegmentState>>>,
    segment: &SegmentState,
) {
    let mut updates = progress_updates.lock();
    if let Some(existing) = updates
        .iter_mut()
        .find(|existing| existing.index == segment.index)
    {
        *existing = segment.clone();
    } else {
        updates.push(segment.clone());
    }
}

fn finish_segmented<FUpdate>(mut item: DownloadItem, mut update: FUpdate) -> DownloadOutcome
where
    FUpdate: FnMut(&DownloadItem, Option<&SegmentState>) + Send,
{
    item.status = DownloadStatus::Merging;
    update(&item, None);
    let desired = item.destination.join(&item.file_name);
    let part_dir = part_directory(&item);
    let temporary = part_dir.join("merged.part");
    let result = (|| -> Result<(PathBuf, String), String> {
        let mut output =
            File::create(&temporary).map_err(|err| format!("Cannot create output: {err}"))?;
        let segments = item.segments.clone();
        let mut written = 0_u64;
        for segment in &segments {
            let path = segment_path(&item, segment.index);
            let actual_len = fs::metadata(&path)
                .map_err(|err| format!("Merge failed: missing segment {}: {err}", segment.index))?
                .len();
            if actual_len != segment.len() {
                return Err(format!(
                    "Merge failed: segment {} has {} of {} bytes",
                    segment.index,
                    actual_len,
                    segment.len()
                ));
            }
            written += copy_file_contents(&path, &mut output)
                .map_err(|err| format!("Merge failed: {err}"))?;
        }
        if Some(written) != item.total_size {
            return Err(format!(
                "Merge failed: wrote {} of {} bytes",
                written,
                item.total_size.unwrap_or(0)
            ));
        }
        output.flush().map_err(|err| err.to_string())?;
        let target = move_file_without_overwrite(&temporary, &desired)
            .map_err(|err| format!("Cannot move output into place: {err}"))?;
        let hash = sha256_file(&target).map_err(|err| format!("Hash failed: {err}"))?;
        Ok((target, hash))
    })();
    let _ = fs::remove_file(&temporary);
    match result {
        Ok((target, hash)) => {
            let _ = fs::remove_dir_all(part_directory(&item));
            item.final_path = Some(target.clone());
            item.sha256 = Some(hash.clone());
            item.status = DownloadStatus::Completed;
            update(&item, None);
            DownloadOutcome::Completed {
                final_path: target,
                sha256: hash,
            }
        }
        Err(err) => DownloadOutcome::Failed(err),
    }
}

fn download_single<FUpdate>(
    mut item: DownloadItem,
    client: Client,
    cancel: Arc<AtomicBool>,
    limiter: Arc<RateLimiter>,
    item_limiter: Arc<RateLimiter>,
    mut update: FUpdate,
) -> DownloadOutcome
where
    FUpdate: FnMut(&DownloadItem, Option<&SegmentState>) + Send,
{
    let desired = item.destination.join(&item.file_name);
    let part_dir = part_directory(&item);
    if let Err(err) = fs::create_dir_all(&part_dir) {
        return DownloadOutcome::Failed(format!("Cannot create temporary directory: {err}"));
    }
    let temporary = part_dir.join("body.part");
    let result = (|| -> Result<(PathBuf, String, u64), String> {
        let mut request = client.get(&item.url);
        for (name, value) in &item.headers {
            if let (Ok(name), Ok(value)) = (
                HeaderName::try_from(name.as_str()),
                HeaderValue::from_str(value),
            ) {
                request = request.header(name, value);
            }
        }
        let mut existing = fs::metadata(&temporary)
            .ok()
            .map(|metadata| metadata.len())
            .unwrap_or(0);
        let trusted_existing = item
            .total_size
            .map_or(item.downloaded, |total| item.downloaded.min(total));
        if existing > trusted_existing {
            let truncated = OpenOptions::new()
                .write(true)
                .open(&temporary)
                .and_then(|file| file.set_len(trusted_existing))
                .is_ok();
            if truncated {
                existing = trusted_existing;
            } else {
                let _ = fs::remove_file(&temporary);
                existing = 0;
            }
        }
        if item.total_size.is_some_and(|total| existing > total) {
            let _ = fs::remove_file(&temporary);
            existing = 0;
        }
        if existing > 0 {
            request = request.header(RANGE, format!("bytes={existing}-"));
        }
        let mut response: Response = request.send().map_err(|err| err.to_string())?;
        if !response.status().is_success() {
            return Err(format!("HTTP {}", response.status()));
        }
        let resumed = existing > 0 && response.status() == reqwest::StatusCode::PARTIAL_CONTENT;
        if resumed {
            let valid_resume_range = response
                .headers()
                .get(CONTENT_RANGE)
                .and_then(|value| value.to_str().ok())
                .and_then(parse_content_range_bounds)
                .is_some_and(|(start, _)| start == existing);
            if !valid_resume_range {
                return Err(format!(
                    "Invalid Content-Range while resuming at byte {existing}"
                ));
            }
        }
        if item.total_size.is_none() {
            item.total_size = response
                .content_length()
                .map(|length| if resumed { length + existing } else { length });
        }
        let mut output = if resumed {
            let mut output = OpenOptions::new()
                .write(true)
                .open(&temporary)
                .map_err(|err| format!("Cannot resume output: {err}"))?;
            output
                .seek(SeekFrom::Start(existing))
                .map_err(|err| format!("Cannot position output: {err}"))?;
            output
        } else {
            File::create(&temporary).map_err(|err| format!("Cannot create output: {err}"))?
        };
        let mut buffer = vec![0_u8; 64 * 1024];
        let mut downloaded = if resumed { existing } else { 0_u64 };
        loop {
            if cancel.load(Ordering::Relaxed) {
                item.downloaded = downloaded;
                update(&item, None);
                return Err("__paused__".into());
            }
            let count = response
                .read(&mut buffer)
                .map_err(|err| format!("Read failed: {err}"))?;
            if count == 0 {
                break;
            }
            acquire_rate_limited(&limiter, &item_limiter, count);
            output
                .write_all(&buffer[..count])
                .map_err(|err| format!("Write failed: {err}"))?;
            downloaded += count as u64;
            item.downloaded = downloaded;
            update(&item, None);
        }
        output.flush().map_err(|err| err.to_string())?;
        if let Some(total) = item.total_size
            && downloaded != total
        {
            return Err(format!(
                "Connection closed after {downloaded} of {total} bytes"
            ));
        }
        let target = move_file_without_overwrite(&temporary, &desired)
            .map_err(|err| format!("Cannot move output into place: {err}"))?;
        let hash = sha256_file(&target).map_err(|err| format!("Hash failed: {err}"))?;
        Ok((target, hash, downloaded))
    })();
    match result {
        Ok((target, hash, downloaded)) => {
            let _ = fs::remove_dir_all(&part_dir);
            item.downloaded = downloaded;
            item.final_path = Some(target.clone());
            item.sha256 = Some(hash.clone());
            item.status = DownloadStatus::Completed;
            update(&item, None);
            DownloadOutcome::Completed {
                final_path: target,
                sha256: hash,
            }
        }
        Err(err) if err == "__paused__" => DownloadOutcome::Paused,
        Err(err) => DownloadOutcome::Failed(err),
    }
}

#[cfg(test)]
mod tests {
    use super::RateLimiter;
    use std::sync::Arc;
    use std::thread;
    use std::time::{Duration, Instant};

    #[test]
    fn shared_rate_limiter_applies_across_parallel_workers() {
        let limiter = Arc::new(RateLimiter::new(Some(1024 * 1024)));
        let started = Instant::now();
        let mut workers = Vec::new();
        for _ in 0..16 {
            let limiter = limiter.clone();
            workers.push(thread::spawn(move || {
                limiter.acquire(64 * 1024);
            }));
        }
        for worker in workers {
            worker.join().unwrap();
        }
        assert!(
            started.elapsed() >= Duration::from_millis(850),
            "parallel workers finished a shared 1 MiB allowance too quickly: {:?}",
            started.elapsed()
        );
    }
}
