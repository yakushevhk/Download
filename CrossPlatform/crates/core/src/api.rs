use crate::manager::DownloadManager;
use crate::model::{AddDownloadOptions, DownloadItem, DownloadStatus};
use serde_json::json;
use std::io::Read as _;
use std::thread;
use tiny_http::{Header, Method, Response, Server};
use uuid::Uuid;

pub struct ApiServer {
    port: u16,
    server: std::sync::Arc<Server>,
    shutdown: std::sync::Arc<std::sync::atomic::AtomicBool>,
    thread: Option<thread::JoinHandle<()>>,
}

impl ApiServer {
    pub fn start(manager: DownloadManager, port: u16) -> Result<Self, String> {
        let server = std::sync::Arc::new(
            Server::http(("127.0.0.1", port))
                .map_err(|err| format!("Cannot bind local API on {port}: {err}"))?,
        );
        let thread_server = server.clone();
        let actual_port = server
            .server_addr()
            .to_ip()
            .map(|ip| ip.port())
            .unwrap_or(port);
        let shutdown = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let thread_shutdown = shutdown.clone();
        let thread = thread::spawn(move || {
            for mut request in thread_server.incoming_requests() {
                if thread_shutdown.load(std::sync::atomic::Ordering::Relaxed) {
                    break;
                }
                let method = request.method().clone();
                let url = request.url().to_string();
                let authorized = request.headers().iter().any(|header| {
                    header.field.equiv("x-swiftload-client")
                        && header.value.as_str() == "swiftload-macos"
                });
                const MAX_JSON_BODY_BYTES: u64 = 256 * 1024;
                let mut body = String::new();
                let mut body_too_large = false;
                if matches!(method, Method::Post | Method::Put | Method::Patch) {
                    let mut limited = request
                        .as_reader()
                        .take(MAX_JSON_BODY_BYTES.saturating_add(1));
                    if limited.read_to_string(&mut body).is_err() {
                        body.clear();
                    }
                    body_too_large = body.len() as u64 > MAX_JSON_BODY_BYTES;
                }
                let public_ping = method == Method::Get && url.split('?').next() == Some("/ping");
                let (status, payload) = if body_too_large {
                    (
                        413,
                        json!({"error":"request body is too large"}).to_string(),
                    )
                } else if method == Method::Options {
                    (204, String::new())
                } else if !authorized && !public_ping {
                    (
                        403,
                        json!({"error":"missing SwiftLoad client header"}).to_string(),
                    )
                } else {
                    route(&manager, method, &url, &body)
                };
                let mut response = Response::from_string(payload).with_status_code(status);
                if let Ok(header) =
                    Header::from_bytes("Content-Type", "application/json; charset=utf-8")
                {
                    response.add_header(header);
                }
                if let Ok(header) = Header::from_bytes("Connection", "close") {
                    response.add_header(header);
                }
                let _ = request.respond(response);
            }
        });
        Ok(Self {
            port: actual_port,
            server,
            shutdown,
            thread: Some(thread),
        })
    }

    pub fn port(&self) -> u16 {
        self.port
    }
}

impl Drop for ApiServer {
    fn drop(&mut self) {
        self.shutdown
            .store(true, std::sync::atomic::Ordering::Relaxed);
        self.server.unblock();
        let _ = std::net::TcpStream::connect(("127.0.0.1", self.port));
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

fn redacted_item(item: &DownloadItem) -> DownloadItem {
    let mut item = item.clone();
    for value in item.headers.values_mut() {
        if !value.is_empty() {
            value.replace_range(.., "•••");
        }
    }
    item
}

fn route(manager: &DownloadManager, method: Method, url: &str, body: &str) -> (u16, String) {
    let path = url.split('?').next().unwrap_or(url);
    match (method, path) {
        (Method::Get, "/ping") => (
            200,
            json!({"ok":true,"version":crate::version(),"app":"swiftload-crossplatform"})
                .to_string(),
        ),
        (Method::Get, "/downloads") => (
            200,
            serde_json::to_string(
                &manager
                    .snapshot()
                    .items
                    .iter()
                    .map(redacted_item)
                    .collect::<Vec<_>>(),
            )
            .unwrap_or_else(|_| "[]".into()),
        ),
        (Method::Post, "/downloads") => {
            let value: serde_json::Value = match serde_json::from_str(body) {
                Ok(value) => value,
                Err(err) => {
                    return (
                        400,
                        json!({"error":format!("invalid json: {err}")}).to_string(),
                    );
                }
            };
            let Some(url) = value.get("url").and_then(|value| value.as_str()) else {
                return (400, json!({"error":"url is required"}).to_string());
            };
            let mut options = AddDownloadOptions::new(url);
            if let Some(parts) = value.get("parts").and_then(|value| value.as_u64()) {
                options.parts = Some(parts as usize);
            }
            if let Some(category) = value.get("category").and_then(|value| value.as_str()) {
                options.category = Some(category.into());
            }
            if let Some(file_name) = value.get("fileName").and_then(|value| value.as_str()) {
                options.file_name = Some(file_name.into());
            }
            if let Some(limit) = value
                .get("speedLimitBytesPerSecond")
                .and_then(|value| value.as_u64())
            {
                options.speed_limit_bytes_per_second = Some(limit);
            }
            if let Some(expected) = value.get("checksumSHA256").and_then(|value| value.as_str()) {
                options.expected_sha256 = Some(expected.into());
            }
            if let Some(headers) = value.get("headers").and_then(|value| value.as_object()) {
                for (name, header_value) in headers {
                    if let Some(header_value) = header_value.as_str() {
                        options.headers.insert(name.clone(), header_value.into());
                    }
                }
            }
            if let Some(referrer) = value
                .get("referrer")
                .and_then(|value| value.as_str())
                .filter(|value| !value.is_empty())
            {
                options
                    .headers
                    .entry("Referer".into())
                    .or_insert_with(|| referrer.into());
            }
            match manager.add_download(options) {
                Ok(id) => (200, json!({"ok":true,"id":id.to_string()}).to_string()),
                Err(err) if err == "Duplicate download URL" => {
                    (409, json!({"error":err}).to_string())
                }
                Err(err) => (500, json!({"error":err}).to_string()),
            }
        }
        (Method::Get, "/stats") => {
            let snapshot = manager.snapshot();
            let active = snapshot
                .items
                .iter()
                .filter(|item| item.status.is_active())
                .count();
            let speed: f64 = snapshot
                .items
                .iter()
                .map(|item| item.speed_bytes_per_second)
                .sum();
            let peers: u32 = snapshot.items.iter().map(|item| item.torrent_peers).sum();
            let failed = snapshot
                .items
                .iter()
                .filter(|item| item.status == DownloadStatus::Failed)
                .count();
            let connections: usize = snapshot
                .items
                .iter()
                .filter(|item| item.status.is_active())
                .map(|item| {
                    item.segments
                        .iter()
                        .filter(|segment| !segment.completed)
                        .count()
                })
                .sum();
            (
                200,
                json!({
                    "totalBytesDownloaded": snapshot.stats.bytes_downloaded,
                    "activeDownloads": active,
                    "currentSpeedBytesPerSecond": speed,
                    "failedDownloads": failed,
                    "activeConnections": connections,
                    "torrentPeers": peers,
                    "completedDownloads": snapshot.stats.completed_count
                })
                .to_string(),
            )
        }
        (Method::Get, "/diagnostics") => {
            let snapshot = manager.snapshot();
            let connections: usize = snapshot
                .items
                .iter()
                .filter(|item| item.status.is_active())
                .map(|item| {
                    item.segments
                        .iter()
                        .filter(|segment| !segment.completed)
                        .count()
                })
                .sum();
            let peers: u32 = snapshot.items.iter().map(|item| item.torrent_peers).sum();
            let probe = std::time::Instant::now();
            let probe_result = reqwest::blocking::Client::builder()
                .timeout(std::time::Duration::from_millis(1500))
                .build()
                .ok()
                .and_then(|client| {
                    client
                        .get("https://speed.cloudflare.com/__down?bytes=100000")
                        .send()
                        .ok()
                })
                .and_then(|mut response| {
                    let mut bytes = Vec::new();
                    std::io::Read::read_to_end(&mut response, &mut bytes)
                        .ok()
                        .map(|_| (response.status().is_success(), bytes.len()))
                });
            let elapsed = probe.elapsed().as_secs_f64().max(0.001);
            let reachable = probe_result.map(|(ok, _)| ok).unwrap_or(false);
            let measured = probe_result
                .filter(|(ok, bytes)| *ok && *bytes > 0)
                .map(|(_, bytes)| bytes as f64 / elapsed);
            (
                200,
                json!({
                    "internetReachable": reachable,
                    "measuredBytesPerSecond": measured,
                    "activeConnections": connections,
                    "torrentPeers": peers
                })
                .to_string(),
            )
        }
        (method, path) if path.starts_with("/downloads/") => {
            let parts: Vec<_> = path.trim_matches('/').split('/').collect();
            if parts.len() < 2 {
                return (404, json!({"error":"not found"}).to_string());
            }
            let Ok(id) = Uuid::parse_str(parts[1]) else {
                return (404, json!({"error":"not found"}).to_string());
            };
            if parts.len() == 2 && method == Method::Get {
                return match manager.item(id) {
                    Some(item) => (
                        200,
                        serde_json::to_string(&redacted_item(&item))
                            .unwrap_or_else(|_| "{}".into()),
                    ),
                    None => (404, json!({"error":"not found"}).to_string()),
                };
            }
            if parts.len() == 2 && method == Method::Delete {
                let ok = manager.remove(id, false);
                return (if ok { 200 } else { 404 }, json!({"ok":ok}).to_string());
            }
            if parts.len() == 3 && parts[2] == "stream" && method == Method::Get {
                return match manager.item(id).and_then(|item| item.stream_url) {
                    Some(url) => (200, json!({"ok":true,"url":url}).to_string()),
                    None => (404, json!({"error":"stream is not available"}).to_string()),
                };
            }
            if parts.len() == 3 && method == Method::Post {
                if parts[2] == "speed" {
                    let value: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
                    let limit = value
                        .get("bytesPerSecond")
                        .and_then(|value| value.as_u64())
                        .filter(|value| *value > 0);
                    let ok = manager.set_speed_limit(id, limit);
                    return (if ok { 200 } else { 404 }, json!({"ok":ok}).to_string());
                }
                if parts[2] == "priority" {
                    let value: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
                    let priority = value
                        .get("priority")
                        .and_then(|value| value.as_i64())
                        .unwrap_or(0) as i32;
                    let ok = manager.set_priority(id, priority);
                    return (if ok { 200 } else { 404 }, json!({"ok":ok}).to_string());
                }
                if parts[2] == "url" {
                    let value: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
                    let Some(url) = value.get("url").and_then(|value| value.as_str()) else {
                        return (400, json!({"error":"url is required"}).to_string());
                    };
                    return match manager.update_url(id, url) {
                        Ok(()) => (200, json!({"ok":true}).to_string()),
                        Err(err) => (409, json!({"error":err}).to_string()),
                    };
                }
                if parts[2] == "files" {
                    let value: serde_json::Value = serde_json::from_str(body).unwrap_or_default();
                    let Some(index) = value.get("index").and_then(|value| value.as_u64()) else {
                        return (400, json!({"error":"index is required"}).to_string());
                    };
                    let selected = value
                        .get("selected")
                        .and_then(|value| value.as_bool())
                        .unwrap_or(true);
                    let ok = manager.set_torrent_file_selected(id, index as usize, selected);
                    return (if ok { 200 } else { 409 }, json!({"ok":ok}).to_string());
                }
                let ok = match parts[2] {
                    "pause" => manager.pause(id),
                    "resume" => manager.resume(id),
                    "retry" => manager.retry(id),
                    "cancel" => manager.cancel(id),
                    _ => return (404, json!({"error":"not found"}).to_string()),
                };
                return (if ok { 200 } else { 409 }, json!({"ok":ok}).to_string());
            }
            (404, json!({"error":"not found"}).to_string())
        }
        _ => (404, json!({"error":"not found"}).to_string()),
    }
}
