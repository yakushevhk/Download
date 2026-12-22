use swiftload_core::{
    AddDownloadOptions, ApiServer, DownloadEngine, DownloadManager, classify_url,
    magnet_display_name,
};

#[test]
fn classifies_video_magnet_ftp_and_plain_http() {
    assert!(classify_url("https://www.youtube.com/watch?v=abc").is_some());
    assert!(classify_url("https://rutube.ru/video/abc/").is_some());
    assert!(classify_url("magnet:?xt=urn:btih:abcdef&dn=Test%20File").is_some());
    assert!(classify_url("ftp://example.com/file.bin").is_some());
    assert!(classify_url("https://example.com/file.bin").is_none());
    assert_eq!(
        magnet_display_name("magnet:?xt=urn:btih:abcdef&dn=Test%20File").as_deref(),
        Some("Test File")
    );
}

#[test]
fn manager_selects_external_engines() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let video = manager
        .add_download(AddDownloadOptions::new("https://youtu.be/abc"))
        .unwrap();
    let ftp = manager
        .add_download(AddDownloadOptions::new("ftp://example.com/file.bin"))
        .unwrap();
    let magnet = manager
        .add_download(AddDownloadOptions::new(
            "magnet:?xt=urn:btih:abcdef&dn=Test%20File",
        ))
        .unwrap();
    assert_eq!(manager.item(video).unwrap().engine, DownloadEngine::YtDlp);
    assert_eq!(manager.item(ftp).unwrap().engine, DownloadEngine::Curl);
    assert!(matches!(
        manager.item(magnet).unwrap().engine,
        DownloadEngine::WebTorrent | DownloadEngine::Aria2
    ));
}

fn request(port: u16, method: &str, path: &str, body: &str) -> reqwest::blocking::Response {
    let client = reqwest::blocking::Client::new();
    let method = reqwest::Method::from_bytes(method.as_bytes()).unwrap();
    client
        .request(method, format!("http://127.0.0.1:{port}{path}"))
        .header("X-SwiftLoad-Client", "swiftload-macos")
        .body(body.to_string())
        .send()
        .unwrap()
}

#[test]
fn local_api_requires_client_header_and_accepts_downloads() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let api = ApiServer::start(manager.clone(), 0).unwrap();
    let port = api.port();
    assert!(port > 0);

    let unauthorized =
        reqwest::blocking::get(format!("http://127.0.0.1:{port}/downloads")).unwrap();
    assert_eq!(unauthorized.status(), 403);
    assert!(
        unauthorized
            .headers()
            .get("access-control-allow-origin")
            .is_none()
    );

    let ping = request(port, "GET", "/ping", "");
    assert_eq!(ping.status(), 200);
    assert!(ping.headers().get("access-control-allow-origin").is_none());
    assert!(ping.text().unwrap().contains("swiftload-crossplatform"));

    let created = request(
        port,
        "POST",
        "/downloads",
        r#"{"url":"https://example.com/file.bin","headers":{"Authorization":"secret-token"}}"#,
    );
    assert_eq!(created.status(), 200);
    let list = request(port, "GET", "/downloads", "").text().unwrap();
    assert!(list.contains("https://example.com/file.bin"), "{list}");
    assert!(!list.contains("secret-token"), "{list}");
    assert!(list.contains("•••"), "{list}");
    let stats = request(port, "GET", "/stats", "").text().unwrap();
    assert!(stats.contains("totalBytesDownloaded"), "{stats}");
}

#[test]
fn local_torrent_file_uses_torrent_engine_and_clean_name() {
    let temp = tempfile::tempdir().unwrap();
    let torrent = temp.path().join("big-buck-bunny.torrent");
    std::fs::write(&torrent, b"d8:announce0:ee").unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let id = manager
        .add_download(AddDownloadOptions::new(
            torrent.to_string_lossy().to_string(),
        ))
        .unwrap();
    let item = manager.item(id).unwrap();
    assert!(matches!(
        item.engine,
        swiftload_core::DownloadEngine::WebTorrent | swiftload_core::DownloadEngine::Aria2
    ));
    assert_eq!(item.file_name, "big-buck-bunny");
}

#[test]
fn automatic_category_uses_typed_subfolder() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path().join("state");
    let manager = DownloadManager::new(root, false).unwrap();
    let id = manager
        .add_download(AddDownloadOptions::new(
            "https://example.com/Movie File.mp4",
        ))
        .unwrap();
    let item = manager.item(id).unwrap();
    assert_eq!(item.category.as_deref(), Some("Video"));
    assert!(item.destination.ends_with("Video"));
}

#[cfg(unix)]
#[test]
fn state_and_export_files_are_user_private() {
    use std::os::unix::fs::PermissionsExt as _;
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    manager
        .add_download(AddDownloadOptions::new("https://example.com/private.bin"))
        .unwrap();
    let state_path = temp.path().join("state").join("downloads.json");
    assert_eq!(
        state_path.metadata().unwrap().permissions().mode() & 0o777,
        0o600
    );
    let export = temp.path().join("export.json");
    manager.export_state(&export).unwrap();
    assert_eq!(
        export.metadata().unwrap().permissions().mode() & 0o777,
        0o600
    );
}

#[test]
fn duplicate_url_add_is_rejected_atomically() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    assert!(
        manager
            .add_download(AddDownloadOptions::new("https://example.com/same.bin"))
            .is_ok()
    );
    assert!(
        manager
            .add_download(AddDownloadOptions::new("https://example.com/same.bin"))
            .is_err()
    );
}

#[test]
fn export_and_import_state_deduplicates_urls() {
    let temp = tempfile::tempdir().unwrap();
    let source = DownloadManager::new(temp.path().join("source"), false).unwrap();
    source
        .add_download(AddDownloadOptions::new("https://example.com/file.bin"))
        .unwrap();
    let export = temp.path().join("export.json");
    source.export_state(&export).unwrap();

    let target = DownloadManager::new(temp.path().join("target"), false).unwrap();
    assert_eq!(target.import_state(&export).unwrap(), 1);
    assert_eq!(target.import_state(&export).unwrap(), 0);
    assert_eq!(target.snapshot().items.len(), 1);
}

#[test]
fn local_api_rejects_oversized_json_and_reports_delete_failure_truthfully() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let api = ApiServer::start(manager.clone(), 0).unwrap();
    let port = api.port();

    let oversized = format!(
        r#"{{"url":"https://example.com/{}"}}"#,
        "x".repeat(300 * 1024)
    );
    let response = request(port, "POST", "/downloads", &oversized);
    assert_eq!(response.status(), 413);

    let missing = request(
        port,
        "DELETE",
        "/downloads/00000000-0000-0000-0000-000000000000",
        "",
    );
    assert_eq!(missing.status(), 404);
    assert!(missing.text().unwrap().contains(r#""ok":false"#));
}

#[test]
fn queued_download_can_be_paused_before_it_starts() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let id = manager
        .add_download(AddDownloadOptions::new("https://example.com/queued.bin"))
        .unwrap();
    assert_eq!(
        manager.item(id).unwrap().status,
        swiftload_core::DownloadStatus::Queued
    );
    assert!(manager.pause(id));
    assert_eq!(
        manager.item(id).unwrap().status,
        swiftload_core::DownloadStatus::Paused
    );
}

#[test]
fn remove_without_deleting_output_still_removes_temporary_parts() {
    let temp = tempfile::tempdir().unwrap();
    let manager = DownloadManager::new(temp.path().join("state"), false).unwrap();
    let id = manager
        .add_download(AddDownloadOptions::new("https://example.com/partial.bin"))
        .unwrap();
    let item = manager.item(id).unwrap();
    let part_dir = item.destination.join(format!(".swiftload-{id}"));
    std::fs::create_dir_all(&part_dir).unwrap();
    std::fs::write(part_dir.join("segment-000.part"), b"partial").unwrap();
    assert!(manager.remove(id, false));
    assert!(!part_dir.exists());
}

#[test]
fn remove_with_file_deletes_torrent_output_directory_without_deleting_category_root() {
    let temp = tempfile::tempdir().unwrap();
    let state_dir = temp.path().join("state");
    let seed = DownloadManager::new(&state_dir, false).unwrap();
    let directory_id = seed
        .add_download(AddDownloadOptions::new(
            "magnet:?xt=urn:btih:abcdef&dn=MediaFixture",
        ))
        .unwrap();
    let root_id = seed
        .add_download(AddDownloadOptions::new(
            "https://example.com/root-output.bin",
        ))
        .unwrap();
    let directory_item = seed.item(directory_id).unwrap();
    let output_dir = directory_item.destination.join("MediaFixture");
    std::fs::create_dir_all(output_dir.join("nested")).unwrap();
    std::fs::write(output_dir.join("nested/preview.mp4"), b"video").unwrap();

    let state_path = state_dir.join("downloads.json");
    let mut persisted: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&state_path).unwrap()).unwrap();
    for item in persisted["items"].as_array_mut().unwrap() {
        if item["id"] == directory_id.to_string() {
            item["finalPath"] =
                serde_json::Value::String(output_dir.to_string_lossy().into_owned());
        } else if item["id"] == root_id.to_string() {
            item["finalPath"] = serde_json::Value::String(
                directory_item.destination.to_string_lossy().into_owned(),
            );
        }
    }
    std::fs::write(&state_path, serde_json::to_string(&persisted).unwrap()).unwrap();
    drop(seed);

    let manager = DownloadManager::new(&state_dir, false).unwrap();
    assert!(manager.remove(directory_id, true));
    assert!(!output_dir.exists());
    assert!(directory_item.destination.exists());
    assert!(manager.remove(root_id, true));
    assert!(directory_item.destination.exists());
}

#[test]
fn import_preserves_download_ids_for_resumable_parts() {
    let first_temp = tempfile::tempdir().unwrap();
    let first = DownloadManager::new(first_temp.path().join("state"), false).unwrap();
    let id = first
        .add_download(AddDownloadOptions::new("https://example.com/import.bin"))
        .unwrap();
    let export_path = first_temp.path().join("export.json");
    first.export_state(&export_path).unwrap();

    let second_temp = tempfile::tempdir().unwrap();
    let second = DownloadManager::new(second_temp.path().join("state"), false).unwrap();
    assert_eq!(second.import_state(&export_path).unwrap(), 1);
    assert!(second.item(id).is_some());
}
