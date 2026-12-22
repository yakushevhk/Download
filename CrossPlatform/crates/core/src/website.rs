use regex::Regex;
use reqwest::blocking::Client;
use std::collections::{HashSet, VecDeque};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct WebsiteCopyOptions {
    pub max_depth: usize,
    pub max_pages: usize,
    pub include_external_assets: bool,
}

impl Default for WebsiteCopyOptions {
    fn default() -> Self {
        Self {
            max_depth: 1,
            max_pages: 100,
            include_external_assets: true,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct WebsiteCopyResult {
    pub root_directory: PathBuf,
    pub pages: Vec<PathBuf>,
    pub assets: Vec<PathBuf>,
    pub errors: Vec<String>,
}

pub fn copy_website(
    root_url: &str,
    destination: &Path,
    options: WebsiteCopyOptions,
    client: &Client,
) -> Result<WebsiteCopyResult, String> {
    let root = url::Url::parse(root_url).map_err(|err| format!("Invalid website URL: {err}"))?;
    if !matches!(root.scheme(), "http" | "https") {
        return Err("Website copier supports only HTTP and HTTPS URLs".into());
    }
    let root_host = root
        .host_str()
        .ok_or_else(|| "Website URL has no host".to_string())?
        .to_ascii_lowercase();
    fs::create_dir_all(destination).map_err(|err| format!("Cannot create destination: {err}"))?;

    let mut queue = VecDeque::from([(normalize(&root), 0usize)]);
    let mut visited = HashSet::new();
    let mut result = WebsiteCopyResult {
        root_directory: destination.to_path_buf(),
        ..Default::default()
    };

    while let Some((url, depth)) = queue.pop_front() {
        if result.pages.len() >= options.max_pages.max(1) {
            break;
        }
        if !visited.insert(url.to_string()) {
            continue;
        }
        let response = match client.get(url.clone()).send() {
            Ok(response) => response,
            Err(err) => {
                result.errors.push(format!("{url}: {err}"));
                continue;
            }
        };
        if !response.status().is_success() {
            result
                .errors
                .push(format!("{url}: HTTP {}", response.status()));
            continue;
        }
        let content_type = response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .unwrap_or_default()
            .to_ascii_lowercase();
        let bytes = match read_response_capped(response, 64 * 1024 * 1024) {
            Ok(bytes) => bytes,
            Err(err) => {
                result.errors.push(format!("{url}: {err}"));
                continue;
            }
        };
        let is_html =
            content_type.contains("text/html") || Path::new(url.path()).extension().is_none();
        let local = local_file_path(&url, &root_host, destination, is_html);
        if let Some(parent) = local.parent() {
            let _ = fs::create_dir_all(parent);
        }
        if let Err(err) = fs::write(&local, &bytes) {
            result
                .errors
                .push(format!("{url}: cannot write file: {err}"));
            continue;
        }
        if is_html {
            result.pages.push(local);
        } else {
            result.assets.push(local);
        }
        if !is_html {
            continue;
        }
        let html = String::from_utf8_lossy(&bytes);
        for link in extract_links(&html) {
            let Ok(resolved) = url.join(&link) else {
                continue;
            };
            let resolved = normalize(&resolved);
            if !matches!(resolved.scheme(), "http" | "https") {
                continue;
            }
            let same_host = resolved
                .host_str()
                .is_some_and(|host| host.eq_ignore_ascii_case(&root_host));
            let extension = Path::new(resolved.path())
                .extension()
                .and_then(|value| value.to_str())
                .unwrap_or_default()
                .to_ascii_lowercase();
            let looks_like_page = extension.is_empty()
                || matches!(extension.as_str(), "html" | "htm" | "php" | "asp" | "aspx");
            let should_enqueue = if same_host && looks_like_page {
                depth < options.max_depth
            } else {
                same_host || options.include_external_assets
            };
            if should_enqueue
                && !visited.contains(resolved.as_str())
                && result.assets.len() + result.pages.len() < options.max_pages.max(1) * 20
            {
                queue.push_back((resolved, depth + 1));
            }
        }
    }
    Ok(result)
}

fn read_response_capped(
    response: reqwest::blocking::Response,
    limit: u64,
) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    response
        .take(limit.saturating_add(1))
        .read_to_end(&mut bytes)
        .map_err(|err| format!("Cannot read response: {err}"))?;
    if bytes.len() as u64 > limit {
        return Err(format!(
            "Response exceeds {} MiB limit",
            limit / 1024 / 1024
        ));
    }
    Ok(bytes)
}

pub fn extract_links(html: &str) -> Vec<String> {
    let regex = Regex::new(r#"(?i)(?:href|src)\s*=\s*[\"']([^\"']+)[\"']"#).unwrap();
    regex
        .captures_iter(html)
        .filter_map(|capture| capture.get(1).map(|value| value.as_str().to_string()))
        .filter(|value| {
            let lower = value.to_ascii_lowercase();
            !lower.starts_with("javascript:")
                && !lower.starts_with("mailto:")
                && !lower.starts_with("data:")
                && value != "#"
        })
        .collect()
}

fn normalize(url: &url::Url) -> url::Url {
    let mut url = url.clone();
    url.set_fragment(None);
    url
}

fn local_file_path(
    url: &url::Url,
    root_host: &str,
    destination: &Path,
    force_html: bool,
) -> PathBuf {
    let raw_host = url.host_str().unwrap_or(root_host).to_ascii_lowercase();
    let host = crate::model::sanitize_file_name(&raw_host);
    let mut path = if url.path().is_empty() || url.path() == "/" {
        "/index".to_string()
    } else {
        url.path().to_string()
    };
    if path.ends_with('/') {
        path.push_str("index");
    }
    let mut file_name = path
        .split('/')
        .filter(|part| !part.is_empty())
        .map(crate::model::sanitize_file_name)
        .filter(|part| !part.is_empty() && part != "." && part != "..")
        .collect::<Vec<_>>()
        .join("/");
    if file_name.is_empty() {
        file_name = "index".into();
    }
    if Path::new(&file_name).extension().is_none() {
        file_name.push_str(if force_html { ".html" } else { ".bin" });
    }
    if let Some(query) = url.query().filter(|query| !query.is_empty()) {
        let suffix: String = query
            .chars()
            .map(|character| {
                if character.is_ascii_alphanumeric() {
                    character
                } else {
                    '-'
                }
            })
            .take(40)
            .collect();
        let path = PathBuf::from(&file_name);
        let stem = path
            .file_stem()
            .and_then(|value| value.to_str())
            .unwrap_or("index");
        let extension = path
            .extension()
            .and_then(|value| value.to_str())
            .unwrap_or_default();
        file_name = if extension.is_empty() {
            format!("{stem}-{suffix}")
        } else {
            format!("{stem}-{suffix}.{extension}")
        };
    }
    let host_directory = if raw_host == root_host {
        destination.to_path_buf()
    } else {
        destination.join(format!("external-{host}"))
    };
    host_directory.join(file_name)
}

#[cfg(test)]
mod tests {
    use super::local_file_path;
    use std::path::Path;

    #[test]
    fn traversal_like_url_segments_stay_inside_destination() {
        let destination = Path::new("/tmp/swiftload-site");
        let url = url::Url::parse("https://example.com/../../etc/passwd").unwrap();
        let local = local_file_path(&url, "example.com", destination, false);
        assert!(local.starts_with(destination), "{local:?}");
        assert!(!local.to_string_lossy().contains(".."), "{local:?}");
    }
}
