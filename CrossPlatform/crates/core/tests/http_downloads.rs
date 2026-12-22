use chrono::Timelike;
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};
use swiftload_core::{
    AddDownloadOptions, DownloadManager, DownloadStatus, segments_for_size, sha256_file,
};

fn deterministic_bytes(len: usize) -> Vec<u8> {
    let pattern = b"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\n";
    pattern.iter().copied().cycle().take(len).collect()
}

fn start_range_server(data: Vec<u8>, throttle_micros: u64) -> u16 {
    start_range_server_mode(data, throttle_micros, None)
}

fn start_range_server_mode(
    data: Vec<u8>,
    throttle_micros: u64,
    lie_about_ranges: Option<Arc<AtomicBool>>,
) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let data = data.clone();
            let lie_about_ranges = lie_about_ranges.clone();
            thread::spawn(move || {
                let mut request = Vec::new();
                let mut byte = [0_u8; 1];
                while !request.windows(4).any(|window| window == b"\r\n\r\n") {
                    if stream.read(&mut byte).unwrap_or(0) == 0 {
                        return;
                    }
                    request.push(byte[0]);
                    if request.len() > 16 * 1024 {
                        return;
                    }
                }
                let request = String::from_utf8_lossy(&request);
                let line = request.lines().next().unwrap_or_default();
                let mut parts = line.split_whitespace();
                let method = parts.next().unwrap_or_default();
                let path = parts.next().unwrap_or_default();
                let is_head = method == "HEAD";
                let user_agent = request
                    .lines()
                    .find_map(|line| {
                        line.strip_prefix("User-Agent: ")
                            .or_else(|| line.strip_prefix("user-agent: "))
                    })
                    .unwrap_or_default();
                if path == "/uagent.bin" && user_agent != "SwiftLoad-Test-Agent/9.9" {
                    let _ = stream.write_all(
                        b"HTTP/1.1 403 Forbidden
Content-Length: 0
Connection: close

",
                    );
                    return;
                }
                let range = request
                    .lines()
                    .find_map(|line| {
                        line.strip_prefix("Range: bytes=")
                            .or_else(|| line.strip_prefix("range: bytes="))
                    })
                    .and_then(|value| value.split_once('-'))
                    .and_then(|(start, end)| {
                        let start = start.parse::<usize>().ok()?;
                        let end = if end.is_empty() {
                            data.len().saturating_sub(1)
                        } else {
                            end.parse::<usize>().ok()?
                        };
                        Some((start, end))
                    });
                let lying = lie_about_ranges
                    .as_ref()
                    .is_some_and(|flag| flag.load(Ordering::SeqCst));
                let (status, start, end) = if !lying && let Some((start, end)) = range {
                    let end = end.min(data.len().saturating_sub(1));
                    ("206 Partial Content", start, end)
                } else {
                    ("200 OK", 0, data.len().saturating_sub(1))
                };
                let body_len = if data.is_empty() { 0 } else { end + 1 - start };
                let content_range = if status.starts_with("206") {
                    format!("Content-Range: bytes {start}-{end}/{}\r\n", data.len())
                } else {
                    String::new()
                };
                let head = format!(
                    "HTTP/1.1 {status}\r\nContent-Length: {body_len}\r\nAccept-Ranges: bytes\r\n{content_range}Connection: close\r\n\r\n"
                );
                if stream.write_all(head.as_bytes()).is_err() {
                    return;
                }
                if is_head {
                    return;
                }
                let mut offset = start;
                while offset <= end && !data.is_empty() {
                    let chunk_end = (offset + 16 * 1024).min(end + 1);
                    if stream.write_all(&data[offset..chunk_end]).is_err() {
                        return;
                    }
                    offset = chunk_end;
                    if throttle_micros > 0 {
                        thread::sleep(Duration::from_micros(throttle_micros));
                    }
                }
            });
        }
    });
    port
}

fn start_lied_range_server(data: Vec<u8>) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let data = data.clone();
            thread::spawn(move || {
                let mut request = Vec::new();
                let mut byte = [0_u8; 1];
                while !request.windows(4).any(|window| window == b"\r\n\r\n") {
                    if stream.read(&mut byte).unwrap_or(0) == 0 {
                        return;
                    }
                    request.push(byte[0]);
                    if request.len() > 16 * 1024 {
                        return;
                    }
                }
                let request = String::from_utf8_lossy(&request);
                let is_head = request
                    .lines()
                    .next()
                    .unwrap_or_default()
                    .starts_with("HEAD");
                let head = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n",
                    data.len()
                );
                if stream.write_all(head.as_bytes()).is_err() || is_head {
                    return;
                }
                let _ = stream.write_all(&data);
            });
        }
    });
    port
}

fn start_wrong_content_range_server(data: Vec<u8>) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let data = data.clone();
            thread::spawn(move || {
                let mut request = Vec::new();
                let mut byte = [0_u8; 1];
                while !request.windows(4).any(|window| window == b"\r\n\r\n") {
                    if stream.read(&mut byte).unwrap_or(0) == 0 {
                        return;
                    }
                    request.push(byte[0]);
                    if request.len() > 16 * 1024 {
                        return;
                    }
                }
                let request = String::from_utf8_lossy(&request);
                let is_head = request
                    .lines()
                    .next()
                    .unwrap_or_default()
                    .starts_with("HEAD");
                let range = request
                    .lines()
                    .find_map(|line| {
                        line.strip_prefix("Range: bytes=")
                            .or_else(|| line.strip_prefix("range: bytes="))
                    })
                    .and_then(|value| value.split_once('-'))
                    .and_then(|(start, end)| {
                        Some((start.parse::<usize>().ok()?, end.parse::<usize>().ok()?))
                    });
                let Some((start, end)) = range else {
                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n",
                        data.len()
                    );
                    if stream.write_all(head.as_bytes()).is_err() || is_head {
                        return;
                    }
                    let _ = stream.write_all(&data);
                    return;
                };
                let end = end.min(data.len().saturating_sub(1));
                let wrong_end = end.saturating_add(1);
                let head = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nContent-Range: bytes {start}-{wrong_end}/{}\r\nConnection: close\r\n\r\n",
                    end + 1 - start,
                    data.len()
                );
                if stream.write_all(head.as_bytes()).is_err() || is_head {
                    return;
                }
                let _ = stream.write_all(&data[start..=end]);
            });
        }
    });
    port
}

fn start_truncating_server(data: Vec<u8>, bytes_to_send: usize) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let data = data.clone();
            thread::spawn(move || {
                let mut request = Vec::new();
                let mut byte = [0_u8; 1];
                while !request.windows(4).any(|window| window == b"\r\n\r\n") {
                    if stream.read(&mut byte).unwrap_or(0) == 0 {
                        return;
                    }
                    request.push(byte[0]);
                    if request.len() > 16 * 1024 {
                        return;
                    }
                }
                let request = String::from_utf8_lossy(&request);
                let is_head = request
                    .lines()
                    .next()
                    .unwrap_or_default()
                    .starts_with("HEAD");
                let head = if is_head {
                    format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        data.len()
                    )
                } else {
                    "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".to_string()
                };
                if stream.write_all(head.as_bytes()).is_err() || is_head {
                    return;
                }
                let _ = stream.write_all(&data[..bytes_to_send.min(data.len())]);
            });
        }
    });
    port
}

fn wait_for(mut predicate: impl FnMut() -> bool, timeout: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        if predicate() {
            return true;
        }
        thread::sleep(Duration::from_millis(25));
    }
    false
}

#[test]
fn segment_layout_covers_exact_size() {
    let segments = segments_for_size(1000, 8);
    assert_eq!(segments.len(), 8);
    assert_eq!(segments.first().unwrap().start, 0);
    assert_eq!(segments.last().unwrap().end, 999);
    assert_eq!(
        segments.iter().map(|segment| segment.len()).sum::<u64>(),
        1000
    );
}

#[test]
fn segmented_download_completes_with_exact_hash() {
    let data = deterministic_bytes(2 * 1024 * 1024 + 123);
    let expected = {
        use sha2::{Digest, Sha256};
        hex::encode(Sha256::digest(&data))
    };
    let port = start_range_server(data.clone(), 0);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/big.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(20)
    ));
    let item = manager.item(id).unwrap();
    assert_eq!(item.downloaded, data.len() as u64);
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
    assert_eq!(
        sha256_file(item.final_path.as_ref().unwrap()).unwrap(),
        expected
    );
}

#[test]
fn retrying_completed_download_restarts_without_overwriting() {
    let data = deterministic_bytes(1024 * 1024 + 31);
    let expected = hex::encode(Sha256::digest(&data));
    let port = start_range_server(data, 0);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/restart.bin"),
            parts: Some(2),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(10),
    ));
    let first_path = manager.item(id).unwrap().final_path.unwrap();

    assert!(manager.retry(id));
    let reset = manager.item(id).unwrap();
    assert_eq!(reset.status, DownloadStatus::Queued);
    assert_eq!(reset.downloaded, 0);
    assert!(reset.final_path.is_none());

    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(10),
    ));
    let second = manager.item(id).unwrap();
    let second_path = second.final_path.unwrap();
    assert_ne!(first_path, second_path);
    assert!(first_path.exists());
    assert!(second_path.exists());
    assert_eq!(sha256_file(&second_path).unwrap(), expected);
}

#[test]
fn advertised_but_broken_ranges_fall_back_to_single_connection() {
    let data = deterministic_bytes(512 * 1024 + 17);
    let expected = hex::encode(Sha256::digest(&data));
    let port = start_lied_range_server(data.clone());
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/liedrange.bin"),
            parts: Some(8),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(20)
    ));
    let item = manager.item(id).unwrap();
    assert!(!item.supports_ranges);
    assert!(item.segments.is_empty());
    assert_eq!(item.downloaded, data.len() as u64);
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
}

#[test]
fn stale_segmented_state_falls_back_when_server_stops_honoring_ranges() {
    let data = deterministic_bytes(2 * 1024 * 1024);
    let expected = hex::encode(Sha256::digest(&data));
    let lying = Arc::new(AtomicBool::new(false));
    let port = start_range_server_mode(data.clone(), 12_000, Some(lying.clone()));
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/stale.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.downloaded > 32 * 1024),
        Duration::from_secs(10)
    ));
    assert!(manager.pause(id));
    lying.store(true, Ordering::SeqCst);
    assert!(manager.resume(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(25)
    ));
    let item = manager.item(id).unwrap();
    assert!(!item.supports_ranges);
    assert!(item.segments.is_empty());
    assert_eq!(item.downloaded, data.len() as u64);
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
}

#[test]
fn parallel_same_file_names_do_not_overwrite_each_other() {
    let data = deterministic_bytes(512 * 1024);
    let expected = hex::encode(Sha256::digest(&data));
    let port = start_range_server(data.clone(), 5_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let first = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/first.bin"),
            file_name: Some("collision.bin".into()),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    let second = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/second.bin"),
            file_name: Some("collision.bin".into()),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || [first, second].iter().all(|id| {
            manager
                .item(*id)
                .is_some_and(|item| item.status == DownloadStatus::Completed)
        }),
        Duration::from_secs(20)
    ));
    let first = manager.item(first).unwrap();
    let second = manager.item(second).unwrap();
    let first_path = first.final_path.unwrap();
    let second_path = second.final_path.unwrap();
    assert_ne!(first_path, second_path);
    assert_eq!(sha256_file(&first_path).unwrap(), expected);
    assert_eq!(sha256_file(&second_path).unwrap(), expected);
}

#[test]
fn pause_and_resume_preserves_downloaded_bytes() {
    let data = deterministic_bytes(8 * 1024 * 1024);
    let port = start_range_server(data.clone(), 20_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/pause.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    let observed_bytes = Arc::new(std::sync::atomic::AtomicU64::new(0));
    let observed = observed_bytes.clone();
    assert!(wait_for(
        || {
            let downloaded = manager.item(id).map(|item| item.downloaded).unwrap_or(0);
            if downloaded > 32 * 1024 {
                observed.store(downloaded, Ordering::SeqCst);
                true
            } else {
                false
            }
        },
        Duration::from_secs(5)
    ));
    assert!(manager.pause(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Paused),
        Duration::from_secs(5)
    ));
    let paused_bytes = observed_bytes
        .load(Ordering::SeqCst)
        .max(manager.item(id).unwrap().downloaded);
    assert!(paused_bytes > 0);
    assert!(paused_bytes < data.len() as u64);
    assert!(manager.resume(id));
    let completed = wait_for(
        || {
            manager
                .item(id)
                .is_some_and(|item| item.status == DownloadStatus::Completed)
        },
        Duration::from_secs(25),
    );
    let item = manager.item(id).unwrap();
    assert!(
        completed,
        "status={:?} error={:?} downloaded={} retry={}",
        item.status, item.error, item.downloaded, item.retry_count
    );
    assert_eq!(item.downloaded, data.len() as u64);
}

#[test]
fn replacement_link_preserves_resumable_progress_and_rejects_size_mismatch() {
    let data = deterministic_bytes(4 * 1024 * 1024);
    let expected = hex::encode(Sha256::digest(&data));
    let port = start_range_server(data.clone(), 8_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/original.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.downloaded > 32 * 1024),
        Duration::from_secs(5)
    ));
    assert!(manager.pause(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Paused),
        Duration::from_secs(5)
    ));
    let before = manager.item(id).unwrap().downloaded;
    assert!(before > 0);

    let smaller = deterministic_bytes(1024);
    let mismatch_port = start_range_server(smaller, 0);
    assert!(
        manager
            .update_url(id, &format!("http://127.0.0.1:{mismatch_port}/wrong.bin"))
            .is_err()
    );

    manager
        .update_url(id, &format!("http://127.0.0.1:{port}/replacement.bin"))
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(20)
    ));
    let item = manager.item(id).unwrap();
    assert_eq!(item.url, format!("http://127.0.0.1:{port}/replacement.bin"));
    assert_eq!(item.downloaded, data.len() as u64);
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
}

#[test]
fn single_connection_pause_and_resume_is_byte_exact() {
    let data = deterministic_bytes(4 * 1024 * 1024);
    let port = start_range_server(data.clone(), 15_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/single.bin"),
            parts: Some(1),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.downloaded > 32 * 1024),
        Duration::from_secs(5)
    ));
    assert!(manager.pause(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Paused),
        Duration::from_secs(5)
    ));
    let paused_bytes = manager.item(id).unwrap().downloaded;
    assert!(paused_bytes > 0);
    assert!(paused_bytes < data.len() as u64);
    assert!(manager.resume(id));
    let completed = wait_for(
        || {
            manager
                .item(id)
                .is_some_and(|item| item.status == DownloadStatus::Completed)
        },
        Duration::from_secs(20),
    );
    let item = manager.item(id).unwrap();
    assert!(
        completed,
        "status={:?} error={:?} downloaded={}",
        item.status, item.error, item.downloaded
    );
    let expected = hex::encode(sha2::Sha256::digest(&data));
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
    assert_eq!(item.downloaded, data.len() as u64);
}

#[test]
fn per_item_speed_limit_is_enforced() {
    let data = deterministic_bytes(256 * 1024);
    let port = start_range_server(data.clone(), 0);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/limited.bin"),
            parts: Some(1),
            speed_limit_bytes_per_second: Some(128 * 1024),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    let started = std::time::Instant::now();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(8)
    ));
    assert!(
        started.elapsed() >= Duration::from_millis(1400),
        "completed too fast: {:?}",
        started.elapsed()
    );
}

#[test]
fn persisted_paused_download_restores_without_restarting() {
    let temp = tempfile::tempdir().unwrap();
    let state_dir = temp.path().join("state");
    let id = {
        let manager = DownloadManager::new(&state_dir, false).unwrap();
        let id = manager
            .add_download(AddDownloadOptions::new("https://example.com/file.bin"))
            .unwrap();
        assert!(manager.pause(id));
        id
    };
    let restored = DownloadManager::new(&state_dir, false).unwrap();
    let item = restored.item(id).unwrap();
    assert_eq!(item.status, DownloadStatus::Paused);
    assert_eq!(item.url, "https://example.com/file.bin");
}

#[test]
fn checksum_mismatch_marks_download_failed() {
    let data = deterministic_bytes(512 * 1024);
    let port = start_range_server(data.clone(), 0);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/checksum.bin"),
            parts: Some(2),
            destination: Some(temp.path().to_path_buf()),
            expected_sha256: Some("0000".repeat(16)),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Failed),
        Duration::from_secs(10),
    ));
    let item = manager.item(id).unwrap();
    assert!(item.error.unwrap().contains("SHA-256 mismatch"));
    assert!(item.final_path.is_none());
    assert!(!temp.path().join("checksum.bin").exists());
}

#[test]
fn batch_series_expansion_supports_padding_steps_and_reverse_ranges() {
    assert_eq!(
        swiftload_core::expand_batch_urls("https://example.com/file[001-003].zip", 5000),
        [
            "https://example.com/file001.zip",
            "https://example.com/file002.zip",
            "https://example.com/file003.zip"
        ]
    );
    assert_eq!(
        swiftload_core::expand_batch_urls("https://example.com/file[1-5:2].bin", 5000),
        [
            "https://example.com/file1.bin",
            "https://example.com/file3.bin",
            "https://example.com/file5.bin"
        ]
    );
    assert_eq!(
        swiftload_core::expand_batch_urls("https://example.com/file[3-1].bin", 5000),
        [
            "https://example.com/file3.bin",
            "https://example.com/file2.bin",
            "https://example.com/file1.bin"
        ]
    );
}

#[test]
fn schedule_window_matches_overnight_and_disabled_behavior() {
    assert!(swiftload_core::schedule_window_open(
        false, "23:00", "07:00", 120
    ));
    assert!(swiftload_core::schedule_window_open(
        true,
        "23:00",
        "07:00",
        23 * 60 + 30
    ));
    assert!(swiftload_core::schedule_window_open(
        true,
        "23:00",
        "07:00",
        6 * 60
    ));
    assert!(!swiftload_core::schedule_window_open(
        true,
        "23:00",
        "07:00",
        12 * 60
    ));
    assert!(swiftload_core::schedule_window_open(
        true,
        "08:00",
        "20:00",
        12 * 60
    ));
    assert!(!swiftload_core::schedule_window_open(
        true,
        "08:00",
        "20:00",
        21 * 60
    ));
    assert!(swiftload_core::schedule_window_open(
        true,
        "00:00",
        "00:00",
        12 * 60
    ));
}

#[test]
fn website_copier_extracts_links() {
    let links = swiftload_core::extract_links(
        r#"<html><a href="/about">About</a><img src='img/logo.png'><a href="mailto:x@y.z">x</a></html>"#,
    );
    assert_eq!(links, vec!["/about", "img/logo.png"]);
}

#[test]
fn configured_user_agent_is_used_for_probe_and_segments() {
    let data = deterministic_bytes(512 * 1024 + 17);
    let port = start_range_server(data.clone(), 0);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    manager.update_settings(|settings| {
        settings.user_agent = "SwiftLoad-Test-Agent/9.9".into();
        settings.use_category_subfolders = false;
    });
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/uagent.bin"),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(15)
    ));
    let item = manager.item(id).unwrap();
    assert_eq!(item.sha256.unwrap(), {
        use sha2::{Digest, Sha256};
        hex::encode(Sha256::digest(&data))
    });
}

#[test]
fn disabled_schedule_window_keeps_download_queued() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let now = chrono::Local::now();
    let current = now.hour() as i32 * 60 + now.minute() as i32;
    let start = (current + 120) % 1440;
    let end = (current + 180) % 1440;
    manager.update_settings(|settings| {
        settings.schedule_enabled = true;
        settings.schedule_start = format!("{:02}:{:02}", start / 60, start % 60);
        settings.schedule_end = format!("{:02}:{:02}", end / 60, end % 60);
    });
    let id = manager
        .add_download(AddDownloadOptions::new("https://example.com/scheduled.bin"))
        .unwrap();
    manager.pump();
    assert_eq!(manager.item(id).unwrap().status, DownloadStatus::Queued);
}

#[test]
fn reorder_moves_items_in_visible_queue_order_and_persists() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path(), false).unwrap();
    let first = manager
        .add_download(AddDownloadOptions::new("http://127.0.0.1/one.bin"))
        .unwrap();
    let second = manager
        .add_download(AddDownloadOptions::new("http://127.0.0.1/two.bin"))
        .unwrap();
    let third = manager
        .add_download(AddDownloadOptions::new("http://127.0.0.1/three.bin"))
        .unwrap();

    let initial: Vec<_> = manager
        .snapshot()
        .items
        .iter()
        .map(|item| item.id)
        .collect();
    assert_eq!(initial, vec![third, second, first]);
    assert!(manager.reorder(first, 0));
    let reordered: Vec<_> = manager
        .snapshot()
        .items
        .iter()
        .map(|item| item.id)
        .collect();
    assert_eq!(reordered, vec![first, third, second]);

    let restored = DownloadManager::new(temp.path(), false).unwrap();
    let persisted: Vec<_> = restored
        .snapshot()
        .items
        .iter()
        .map(|item| item.id)
        .collect();
    assert_eq!(persisted, vec![first, third, second]);
}

#[test]
fn truncated_single_connection_eof_fails_instead_of_completing_short_file() {
    let data = deterministic_bytes(512 * 1024);
    let port = start_truncating_server(data, 128 * 1024);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    manager.update_settings(|settings| settings.auto_retry = false);
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/truncated.bin"),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Failed),
        Duration::from_secs(10)
    ));
    let item = manager.item(id).unwrap();
    assert!(item.final_path.is_none());
    assert!(item.error.unwrap_or_default().contains("Connection closed"));
    assert!(!temp.path().join("truncated.bin").exists());
}

#[test]
fn invalid_segment_content_range_is_rejected() {
    let data = deterministic_bytes(2 * 1024 * 1024);
    let port = start_wrong_content_range_server(data);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    manager.update_settings(|settings| settings.auto_retry = false);
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/bad-range.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Failed),
        Duration::from_secs(10)
    ));
    let item = manager.item(id).unwrap();
    assert!(item.final_path.is_none());
    assert!(!temp.path().join("bad-range.bin").exists());
}

#[test]
fn oversized_stale_segment_is_trimmed_and_resume_stays_byte_exact() {
    let data = deterministic_bytes(2 * 1024 * 1024 + 99);
    let expected = hex::encode(Sha256::digest(&data));
    let port = start_range_server(data.clone(), 5_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/oversized-resume.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    let part = temp
        .path()
        .join(format!(".swiftload-{id}/segment-000.part"));
    assert!(wait_for(|| part.exists(), Duration::from_secs(5)));
    assert!(manager.pause(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Paused),
        Duration::from_secs(5)
    ));
    std::fs::OpenOptions::new()
        .append(true)
        .open(&part)
        .unwrap()
        .write_all(&vec![b'X'; 1024 * 1024])
        .unwrap();
    assert!(manager.resume(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(15)
    ));
    let item = manager.item(id).unwrap();
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
}

#[test]
fn cancel_removes_temporary_part_directory() {
    let data = deterministic_bytes(4 * 1024 * 1024);
    let port = start_range_server(data, 15_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/cancel.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    let part_dir = temp.path().join(format!(".swiftload-{id}"));
    assert!(wait_for(|| part_dir.exists(), Duration::from_secs(5)));
    assert!(manager.cancel(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Canceled)
            && !part_dir.exists(),
        Duration::from_secs(5)
    ));
}

#[test]
fn missing_segment_file_is_restarted_instead_of_leaving_sparse_hole() {
    let data = deterministic_bytes(2 * 1024 * 1024 + 17);
    let expected = hex::encode(Sha256::digest(&data));
    let port = start_range_server(data, 5_000);
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), true).unwrap();
    let id = manager
        .add_download(AddDownloadOptions {
            url: format!("http://127.0.0.1:{port}/missing-resume.bin"),
            parts: Some(4),
            destination: Some(temp.path().to_path_buf()),
            ..AddDownloadOptions::new("")
        })
        .unwrap();
    let part = temp
        .path()
        .join(format!(".swiftload-{id}/segment-000.part"));
    assert!(wait_for(
        || part.exists() && std::fs::metadata(&part).is_ok_and(|metadata| metadata.len() > 0),
        Duration::from_secs(5)
    ));
    assert!(manager.pause(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Paused),
        Duration::from_secs(5)
    ));
    std::fs::remove_file(&part).unwrap();
    assert!(manager.resume(id));
    assert!(wait_for(
        || manager
            .item(id)
            .is_some_and(|item| item.status == DownloadStatus::Completed),
        Duration::from_secs(15)
    ));
    let item = manager.item(id).unwrap();
    assert_eq!(item.sha256.as_deref(), Some(expected.as_str()));
}
