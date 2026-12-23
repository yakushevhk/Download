use reqwest::blocking::RequestBuilder;
use serde_json::{Value, json};
use std::time::Duration;
use swiftload_core::{DownloadItem, DownloadStatus, expand_batch_urls, format_bytes, format_speed};
use uuid::Uuid;

const DEFAULT_PORT: u16 = 46123;
const CLIENT_HEADER: &str = "swiftload-macos";

#[derive(Debug, Clone, PartialEq)]
enum Command {
    Help,
    Version,
    Ping,
    Add(Vec<String>),
    List,
    Stats,
    Get(String),
    Files(String),
    FileSelection(String, usize, bool),
    Stream(String),
    Link(String, String),
    Action(String, String),
    PauseAll,
    ResumeAll,
    ClearCompleted,
    Speed(String, u64),
    Priority(String, i32),
}

#[derive(Debug, Clone, PartialEq)]
struct Cli {
    port: u16,
    json: bool,
    command: Command,
}

fn usage() -> &'static str {
    "SwiftLoad command-line controller\n\nUSAGE:\n    swiftloadctl [--port PORT] [--json] <COMMAND> [ARGS]\n\nCOMMANDS:\n    ping                         Check the running app\n    add <URL> [URL...]           Add one or more downloads\n    list                         List downloads\n    get <ID>                     Show download details\n    stats                        Show aggregate transfer statistics\n    pause|resume|retry|cancel <ID>\n                                 Control a download\n    pause-all|resume-all           Control every matching download\n    clear-completed                Remove completed entries\n    remove <ID>                  Remove a download without deleting its file\n    speed <ID> <LIMIT>           Set a per-download limit; 0 clears it\n                                 LIMIT is bytes/sec or uses K, M or G suffixes\n    priority <ID> <PRIORITY>     Set queue priority\n    files <ID>                   List selective torrent files\n    file <ID> <INDEX> on|off     Include or exclude a torrent file\n    stream <ID>                  Print the torrent stream URL when available\n    link <ID> <URL>              Replace an expired HTTP link\n    version                      Print the CLI version\n    help                         Show this help\n\nIDs may be full UUIDs or unique prefixes. Numeric batch URL patterns such as file[001-100].zip are expanded. The port defaults to SWIFTLOAD_PORT or 46123."
}

fn parse_port(value: &str) -> Result<u16, String> {
    let port = value
        .parse::<u16>()
        .map_err(|_| format!("invalid port `{value}`"))?;
    if port == 0 {
        return Err("port must be between 1 and 65535".into());
    }
    Ok(port)
}

fn parse_speed_limit(value: &str) -> Result<u64, String> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return Err("invalid speed limit ``".into());
    }
    if let Ok(bytes) = trimmed.parse::<u64>() {
        return Ok(bytes);
    }
    let lower = trimmed.to_ascii_lowercase();
    let (number, multiplier) = [
        ("gb", 1_u128 << 30),
        ("mb", 1_u128 << 20),
        ("kb", 1_u128 << 10),
    ]
    .into_iter()
    .find_map(|(suffix, multiplier)| {
        lower
            .strip_suffix(suffix)
            .map(|number| (number, multiplier))
    })
    .or_else(|| {
        let suffix = lower.chars().last()?;
        let multiplier = match suffix {
            'g' => 1_u128 << 30,
            'm' => 1_u128 << 20,
            'k' => 1_u128 << 10,
            _ => return None,
        };
        Some((&lower[..lower.len() - suffix.len_utf8()], multiplier))
    })
    .ok_or_else(|| format!("invalid speed limit `{value}`"))?;
    let number = number
        .trim()
        .parse::<f64>()
        .map_err(|_| format!("invalid speed limit `{value}`"))?;
    if !number.is_finite() || number < 0.0 {
        return Err(format!("invalid speed limit `{value}`"));
    }
    let bytes = (number * multiplier as f64).round();
    if bytes > u64::MAX as f64 {
        return Err(format!("speed limit `{value}` is too large"));
    }
    Ok(bytes as u64)
}

fn parse_args(args: &[String]) -> Result<Cli, String> {
    let mut port = match std::env::var("SWIFTLOAD_PORT") {
        Ok(value) => parse_port(&value).map_err(|err| {
            if err.starts_with("invalid port") {
                format!("invalid SWIFTLOAD_PORT `{value}`")
            } else {
                format!("invalid SWIFTLOAD_PORT `{value}`: {err}")
            }
        })?,
        Err(std::env::VarError::NotPresent) => DEFAULT_PORT,
        Err(err) => return Err(format!("cannot read SWIFTLOAD_PORT: {err}")),
    };
    let mut json_output = false;
    let mut positional = Vec::new();
    let mut index = 0;
    while index < args.len() {
        let arg = &args[index];
        if arg == "--json" {
            json_output = true;
        } else if arg == "--port" {
            index += 1;
            let value = args
                .get(index)
                .ok_or_else(|| "--port requires a value".to_string())?;
            port = parse_port(value)?;
        } else if let Some(value) = arg.strip_prefix("--port=") {
            port = parse_port(value)?;
        } else if arg == "--help" || arg == "-h" {
            positional.insert(0, "help".into());
        } else if arg == "--version" || arg == "-V" {
            positional.insert(0, "version".into());
        } else {
            positional.push(arg.clone());
        }
        index += 1;
    }

    let Some(command) = positional.first().cloned() else {
        return Err(format!("missing command\n\n{}", usage()));
    };
    let rest = positional.iter().skip(1).cloned().collect::<Vec<_>>();
    let command = match command.as_str() {
        "help" => Command::Help,
        "version" => Command::Version,
        "ping" => Command::Ping,
        "add" if !rest.is_empty() => Command::Add(rest),
        "list" => Command::List,
        "stats" => Command::Stats,
        "get" if rest.len() == 1 => Command::Get(rest[0].clone()),
        "files" if rest.len() == 1 => Command::Files(rest[0].clone()),
        "file" if rest.len() == 3 => {
            let index = rest[1]
                .parse::<usize>()
                .map_err(|_| format!("invalid torrent file index `{}`", rest[1]))?;
            let selected = match rest[2].as_str() {
                "on" => true,
                "off" => false,
                _ => {
                    return Err(format!(
                        "torrent file selection must be `on` or `off`, not `{}`",
                        rest[2]
                    ));
                }
            };
            Command::FileSelection(rest[0].clone(), index, selected)
        }
        "stream" if rest.len() == 1 => Command::Stream(rest[0].clone()),
        "link" if rest.len() == 2 => Command::Link(rest[0].clone(), rest[1].clone()),
        "speed" if rest.len() == 2 => {
            let limit = parse_speed_limit(&rest[1])?;
            Command::Speed(rest[0].clone(), limit)
        }
        "priority" if rest.len() == 2 => {
            let priority = rest[1]
                .parse::<i32>()
                .map_err(|_| format!("invalid priority `{}`", rest[1]))?;
            Command::Priority(rest[0].clone(), priority)
        }
        "pause" | "resume" | "retry" | "cancel" | "remove" if rest.len() == 1 => {
            Command::Action(command, rest[0].clone())
        }
        "pause-all" if rest.is_empty() => Command::PauseAll,
        "resume-all" if rest.is_empty() => Command::ResumeAll,
        "clear-completed" if rest.is_empty() => Command::ClearCompleted,
        _ => {
            return Err(format!(
                "invalid or incomplete command `{command}`\n\n{}",
                usage()
            ));
        }
    };
    Ok(Cli {
        port,
        json: json_output,
        command,
    })
}

fn client() -> Result<reqwest::blocking::Client, String> {
    reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(8))
        .build()
        .map_err(|err| format!("cannot create HTTP client: {err}"))
}

fn url(port: u16, path: &str) -> String {
    format!("http://127.0.0.1:{port}{path}")
}

fn post_json(request: RequestBuilder, value: &Value) -> RequestBuilder {
    request
        .header("Content-Type", "application/json")
        .body(value.to_string())
}

fn send(request: RequestBuilder, port: u16) -> Result<Value, String> {
    let response = request
        .header("X-SwiftLoad-Client", CLIENT_HEADER)
        .send()
        .map_err(|err| {
            if err.is_connect() {
                format!("cannot reach SwiftLoad on 127.0.0.1:{port}; start the app or pass --port")
            } else {
                format!("SwiftLoad API request failed: {err}")
            }
        })?;
    let status = response.status();
    let text = response
        .text()
        .unwrap_or_else(|_| "{\"error\":\"cannot read response\"}".into());
    let value = serde_json::from_str::<Value>(&text).unwrap_or_else(|_| json!({"error":text}));
    if status.is_success() {
        Ok(value)
    } else {
        Err(value
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or(match status.as_u16() {
                404 => "not found",
                409 => "download is not in a valid state for that action",
                _ => "request failed",
            })
            .to_string())
    }
}

fn get_items(client: &reqwest::blocking::Client, port: u16) -> Result<Vec<DownloadItem>, String> {
    let value = send(client.get(url(port, "/downloads")), port)?;
    serde_json::from_value(value).map_err(|err| format!("invalid downloads response: {err}"))
}

fn resolve_id(items: &[DownloadItem], input: &str) -> Result<Uuid, String> {
    if let Ok(id) = Uuid::parse_str(input) {
        if items.iter().any(|item| item.id == id) {
            return Ok(id);
        }
        return Err(format!("download `{input}` was not found"));
    }
    let needle = input.to_ascii_lowercase();
    if needle.len() < 2 {
        return Err("download ID prefixes must contain at least two characters".into());
    }
    let matches = items
        .iter()
        .filter(|item| item.id.to_string().starts_with(&needle))
        .collect::<Vec<_>>();
    match matches.len() {
        0 => Err(format!("download `{input}` was not found")),
        1 => Ok(matches[0].id),
        _ => Err(format!(
            "download ID prefix `{input}` is ambiguous: {}",
            matches
                .iter()
                .map(|item| item.id.to_string()[..8].to_string())
                .collect::<Vec<_>>()
                .join(", ")
        )),
    }
}

fn short_id(id: Uuid) -> String {
    id.to_string()[..8].to_string()
}

fn truncate(input: &str, width: usize) -> String {
    let count = input.chars().count();
    if count <= width {
        return input.into();
    }
    let mut output = input
        .chars()
        .take(width.saturating_sub(1))
        .collect::<String>();
    output.push('…');
    output
}

fn status_name(status: DownloadStatus) -> &'static str {
    match status {
        DownloadStatus::Queued => "queued",
        DownloadStatus::Downloading => "downloading",
        DownloadStatus::Merging => "merging",
        DownloadStatus::Paused => "paused",
        DownloadStatus::WaitingRetry => "retry-waiting",
        DownloadStatus::Completed => "completed",
        DownloadStatus::Failed => "failed",
        DownloadStatus::Canceled => "canceled",
    }
}

fn list_output(items: &[DownloadItem]) -> String {
    if items.is_empty() {
        return "No downloads".into();
    }
    let mut output = format!(
        "{:<8} {:<13} {:>6} {:>11}  NAME\n",
        "ID", "STATUS", "PROGRESS", "SPEED"
    );
    for item in items {
        let progress = format!("{:.0}%", item.progress() * 100.0);
        output.push_str(&format!(
            "{:<8} {:<13} {:>6} {:>11}  {}\n",
            short_id(item.id),
            status_name(item.status),
            progress,
            format_speed(item.speed_bytes_per_second),
            truncate(item.display_name(), 72)
        ));
    }
    output.trim_end().into()
}

fn detail_output(item: &DownloadItem) -> String {
    let total = item
        .total_size
        .map(format_bytes)
        .unwrap_or_else(|| "unknown".into());
    let final_path = item
        .final_path
        .as_ref()
        .map(|path| path.display().to_string())
        .unwrap_or_else(|| "pending".into());
    let mut output = format!(
        "ID: {}\nName: {}\nURL: {}\nStatus: {}\nProgress: {:.1}%\nDownloaded: {} / {}\nSpeed: {}\nEngine: {:?}\nPriority: {}\nDestination: {}\nFinal path: {}",
        item.id,
        item.display_name(),
        item.url,
        status_name(item.status),
        item.progress() * 100.0,
        format_bytes(item.downloaded),
        total,
        format_speed(item.speed_bytes_per_second),
        item.engine,
        item.priority,
        item.destination.display(),
        final_path
    );
    if let Some(error) = item.error.as_ref().filter(|error| !error.is_empty()) {
        output.push_str(&format!("\nError: {error}"));
    }
    if let Some(sha256) = item.sha256.as_ref().filter(|value| !value.is_empty()) {
        output.push_str(&format!("\nSHA-256: {sha256}"));
    }
    output
}

fn files_output(item: &DownloadItem) -> String {
    if item.torrent_files.is_empty() {
        return "No selective torrent files".into();
    }
    let mut output = format!(
        "{:<5} {:<3} {:>8} {:>11}  PATH\n",
        "INDEX", "SEL", "PROGRESS", "SIZE"
    );
    for file in &item.torrent_files {
        output.push_str(&format!(
            "{:<5} {:<3} {:>7.0}% {:>11}  {}\n",
            file.index,
            if file.selected { "yes" } else { "no" },
            file.progress() * 100.0,
            format_bytes(file.total),
            truncate(&file.path, 88)
        ));
    }
    output.trim_end().into()
}

fn stats_output(value: &Value) -> String {
    let get_u64 = |name| value.get(name).and_then(Value::as_u64).unwrap_or(0);
    let speed = value
        .get("currentSpeedBytesPerSecond")
        .and_then(Value::as_f64)
        .unwrap_or(0.0);
    format!(
        "Active: {}\nCompleted: {}\nFailed: {}\nConnections: {}\nTorrent peers: {}\nSpeed: {}\nDownloaded: {}",
        get_u64("activeDownloads"),
        get_u64("completedDownloads"),
        get_u64("failedDownloads"),
        get_u64("activeConnections"),
        get_u64("torrentPeers"),
        format_speed(speed),
        format_bytes(get_u64("totalBytesDownloaded"))
    )
}

fn execute(cli: &Cli) -> Result<String, String> {
    match &cli.command {
        Command::Help => Ok(usage().into()),
        Command::Version => Ok(format!("swiftloadctl {}", env!("CARGO_PKG_VERSION"))),
        command => {
            let client = client()?;
            match command {
                Command::Ping => {
                    let value = send(client.get(url(cli.port, "/ping")), cli.port)?;
                    if cli.json {
                        Ok(serde_json::to_string_pretty(&value).unwrap())
                    } else {
                        Ok(format!(
                            "SwiftLoad {} is running on 127.0.0.1:{}",
                            value
                                .get("version")
                                .and_then(Value::as_str)
                                .unwrap_or("unknown"),
                            cli.port
                        ))
                    }
                }
                Command::Add(urls) => {
                    let mut ids = Vec::new();
                    let mut errors = Vec::new();
                    for download_url in urls.iter().flat_map(|input| expand_batch_urls(input, 5000))
                    {
                        match send(
                            post_json(
                                client.post(url(cli.port, "/downloads")),
                                &json!({"url": &download_url}),
                            ),
                            cli.port,
                        ) {
                            Ok(value) => {
                                let Some(id) = value.get("id").and_then(Value::as_str) else {
                                    errors.push((
                                        download_url.clone(),
                                        "SwiftLoad did not return a download ID".into(),
                                    ));
                                    continue;
                                };
                                ids.push(id.to_string());
                            }
                            Err(error) => errors.push((download_url, error)),
                        }
                    }
                    if cli.json {
                        let payload = json!({
                            "ids": ids,
                            "errors": errors.iter().map(|(url, error)| json!({"url":url,"error":error})).collect::<Vec<_>>()
                        });
                        if errors.is_empty() {
                            Ok(payload.to_string())
                        } else {
                            Err(payload.to_string())
                        }
                    } else {
                        let mut output = if ids.len() == 1 {
                            format!("added {}", ids[0])
                        } else if !ids.is_empty() {
                            format!("added {} downloads\n{}", ids.len(), ids.join("\n"))
                        } else {
                            String::new()
                        };
                        if errors.is_empty() {
                            Ok(output)
                        } else {
                            if !output.is_empty() {
                                output.push('\n');
                            }
                            output.push_str(
                                &errors
                                    .iter()
                                    .map(|(url, error)| format!("{url}: {error}"))
                                    .collect::<Vec<_>>()
                                    .join("\n"),
                            );
                            Err(output)
                        }
                    }
                }
                Command::List => {
                    let items = get_items(&client, cli.port)?;
                    if cli.json {
                        serde_json::to_string_pretty(&items)
                            .map_err(|err| format!("cannot encode downloads: {err}"))
                    } else {
                        Ok(list_output(&items))
                    }
                }
                Command::Get(input) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    let item = items
                        .iter()
                        .find(|item| item.id == id)
                        .ok_or_else(|| format!("download `{input}` was not found"))?;
                    if cli.json {
                        serde_json::to_string_pretty(item)
                            .map_err(|err| format!("cannot encode download: {err}"))
                    } else {
                        Ok(detail_output(item))
                    }
                }
                Command::Files(input) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    let item = items
                        .iter()
                        .find(|item| item.id == id)
                        .ok_or_else(|| format!("download `{input}` was not found"))?;
                    if cli.json {
                        serde_json::to_string_pretty(&item.torrent_files)
                            .map_err(|err| format!("cannot encode torrent files: {err}"))
                    } else {
                        Ok(files_output(item))
                    }
                }
                Command::FileSelection(input, index, selected) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    send(
                        post_json(
                            client.post(url(cli.port, &format!("/downloads/{id}/files"))),
                            &json!({"index": index, "selected": selected}),
                        ),
                        cli.port,
                    )?;
                    Ok(if cli.json {
                        json!({"ok":true,"id":id,"index":index,"selected":selected}).to_string()
                    } else {
                        format!(
                            "{} torrent file #{} in {}",
                            if *selected { "included" } else { "excluded" },
                            index,
                            short_id(id)
                        )
                    })
                }
                Command::Stats => {
                    let value = send(client.get(url(cli.port, "/stats")), cli.port)?;
                    if cli.json {
                        Ok(serde_json::to_string_pretty(&value).unwrap())
                    } else {
                        Ok(stats_output(&value))
                    }
                }
                Command::Stream(input) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    let value = send(
                        client.get(url(cli.port, &format!("/downloads/{id}/stream"))),
                        cli.port,
                    )?;
                    if cli.json {
                        Ok(serde_json::to_string_pretty(&value).unwrap())
                    } else {
                        value
                            .get("url")
                            .and_then(Value::as_str)
                            .map(str::to_string)
                            .ok_or_else(|| "stream is not available".into())
                    }
                }
                Command::Link(input, replacement) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    send(
                        post_json(
                            client.post(url(cli.port, &format!("/downloads/{id}/url"))),
                            &json!({"url": replacement}),
                        ),
                        cli.port,
                    )?;
                    Ok(if cli.json {
                        json!({"ok":true,"id":id}).to_string()
                    } else {
                        format!("updated link {}", short_id(id))
                    })
                }
                Command::Action(action, input) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    if action == "remove" {
                        send(
                            client.delete(url(cli.port, &format!("/downloads/{id}"))),
                            cli.port,
                        )?;
                    } else {
                        send(
                            post_json(
                                client.post(url(cli.port, &format!("/downloads/{id}/{action}"))),
                                &json!({}),
                            ),
                            cli.port,
                        )?;
                    }
                    Ok(if cli.json {
                        json!({"ok":true,"id":id,"action":action}).to_string()
                    } else {
                        let verb = match action.as_str() {
                            "pause" => "paused",
                            "resume" => "resumed",
                            "retry" => "retried",
                            "cancel" => "canceled",
                            "remove" => "removed",
                            _ => "updated",
                        };
                        format!("{verb} {}", short_id(id))
                    })
                }
                Command::PauseAll | Command::ResumeAll | Command::ClearCompleted => {
                    let items = get_items(&client, cli.port)?;
                    let (action, targets) = match command {
                        Command::PauseAll => (
                            "pause",
                            items
                                .iter()
                                .filter(|item| item.status.can_pause())
                                .map(|item| item.id)
                                .collect::<Vec<_>>(),
                        ),
                        Command::ResumeAll => (
                            "resume",
                            items
                                .iter()
                                .filter(|item| item.status.can_resume())
                                .map(|item| item.id)
                                .collect::<Vec<_>>(),
                        ),
                        Command::ClearCompleted => (
                            "remove",
                            items
                                .iter()
                                .filter(|item| item.status == DownloadStatus::Completed)
                                .map(|item| item.id)
                                .collect::<Vec<_>>(),
                        ),
                        _ => unreachable!(),
                    };
                    let mut succeeded = 0_usize;
                    let mut failures = Vec::new();
                    for id in &targets {
                        let result = if action == "remove" {
                            send(
                                client.delete(url(cli.port, &format!("/downloads/{id}"))),
                                cli.port,
                            )
                        } else {
                            send(
                                post_json(
                                    client
                                        .post(url(cli.port, &format!("/downloads/{id}/{action}"))),
                                    &json!({}),
                                ),
                                cli.port,
                            )
                        };
                        match result {
                            Ok(_) => succeeded += 1,
                            Err(error) => failures.push(format!("{}: {error}", short_id(*id))),
                        }
                    }
                    if cli.json {
                        let payload = json!({"ok":failures.is_empty(),"action":action,"matched":targets.len(),"succeeded":succeeded,"failed":failures.len(),"errors":failures}).to_string();
                        if failures.is_empty() {
                            Ok(payload)
                        } else {
                            Err(payload)
                        }
                    } else if targets.is_empty() {
                        Ok("no matching downloads".into())
                    } else if failures.is_empty() {
                        let noun = if targets.len() == 1 {
                            "download"
                        } else {
                            "downloads"
                        };
                        let verb = match action {
                            "pause" => "paused",
                            "resume" => "resumed",
                            _ => "removed",
                        };
                        Ok(format!("{verb} {succeeded} {noun}"))
                    } else {
                        Err(format!(
                            "{succeeded} succeeded, {} failed\n{}",
                            failures.len(),
                            failures.join("\n")
                        ))
                    }
                }
                Command::Speed(input, limit) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    send(
                        post_json(
                            client.post(url(cli.port, &format!("/downloads/{id}/speed"))),
                            &json!({"bytesPerSecond": limit}),
                        ),
                        cli.port,
                    )?;
                    Ok(if cli.json {
                        json!({"ok":true,"id":id,"bytesPerSecond":limit}).to_string()
                    } else if *limit == 0 {
                        format!("cleared speed limit {}", short_id(id))
                    } else {
                        format!("limited {} to {}/s", short_id(id), format_bytes(*limit))
                    })
                }
                Command::Priority(input, priority) => {
                    let items = get_items(&client, cli.port)?;
                    let id = resolve_id(&items, input)?;
                    send(
                        post_json(
                            client.post(url(cli.port, &format!("/downloads/{id}/priority"))),
                            &json!({"priority": priority}),
                        ),
                        cli.port,
                    )?;
                    Ok(if cli.json {
                        json!({"ok":true,"id":id,"priority":priority}).to_string()
                    } else {
                        format!("priority {} = {}", short_id(id), priority)
                    })
                }
                Command::Help | Command::Version => unreachable!(),
            }
        }
    }
}

fn main() {
    let args = std::env::args().skip(1).collect::<Vec<_>>();
    let result = parse_args(&args).and_then(|cli| execute(&cli));
    match result {
        Ok(output) => println!("{output}"),
        Err(error) => {
            eprintln!("swiftloadctl: {error}");
            std::process::exit(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use swiftload_core::{ApiServer, DownloadManager};

    fn args(input: &[&str]) -> Vec<String> {
        input.iter().map(|value| value.to_string()).collect()
    }

    fn test_server() -> (ApiServer, std::path::PathBuf) {
        let directory = std::env::temp_dir().join(format!("swiftloadctl-test-{}", Uuid::new_v4()));
        let manager = DownloadManager::new(&directory, false).unwrap();
        let server = ApiServer::start(manager, 0).unwrap();
        (server, directory)
    }

    #[test]
    fn parses_commands_and_global_options() {
        let cli = parse_args(&args(&["--port", "1234", "--json", "pause", "abc"])).unwrap();
        assert_eq!(cli.port, 1234);
        assert!(cli.json);
        assert_eq!(cli.command, Command::Action("pause".into(), "abc".into()));

        let cli = parse_args(&args(&["add", "https://a", "https://b"])).unwrap();
        assert_eq!(
            cli.command,
            Command::Add(vec!["https://a".into(), "https://b".into()])
        );

        let cli = parse_args(&args(&["get", "abcd1234"])).unwrap();
        assert_eq!(cli.command, Command::Get("abcd1234".into()));

        let cli = parse_args(&args(&["files", "abcd1234"])).unwrap();
        assert_eq!(cli.command, Command::Files("abcd1234".into()));

        let cli = parse_args(&args(&["file", "abcd1234", "7", "off"])).unwrap();
        assert_eq!(
            cli.command,
            Command::FileSelection("abcd1234".into(), 7, false)
        );
    }

    #[test]
    fn parses_human_readable_speed_limits() {
        assert_eq!(parse_speed_limit("0"), Ok(0));
        assert_eq!(parse_speed_limit("512K"), Ok(512 * 1024));
        assert_eq!(parse_speed_limit("1.5m"), Ok(1_572_864));
        assert_eq!(parse_speed_limit("2gb"), Ok(2 * 1024 * 1024 * 1024));
        assert!(parse_speed_limit("fast").is_err());
        assert!(parse_speed_limit("-1M").is_err());
        assert!(parse_speed_limit("NaNM").is_err());

        let cli = parse_args(&args(&["speed", "abcd1234", "1.5M"])).unwrap();
        assert_eq!(cli.command, Command::Speed("abcd1234".into(), 1_572_864));
    }

    #[test]
    fn rejects_incomplete_commands() {
        assert!(parse_args(&args(&["add"])).is_err());
        assert!(parse_args(&args(&["speed", "abc"])).is_err());
        assert!(parse_args(&args(&[])).is_err());
        assert!(parse_args(&args(&["--port", "0", "ping"])).is_err());
        assert!(parse_args(&args(&["--port=0", "ping"])).is_err());
        assert!(parse_args(&args(&["file", "abc", "0", "maybe"])).is_err());
    }

    #[test]
    fn truncates_unicode_names_without_splitting_characters() {
        assert_eq!(truncate("abcdef", 4), "abc…");
        assert_eq!(truncate("ééééé", 4), "ééé…");
    }

    #[test]
    fn cli_ping_add_list_and_prefix_actions_work_against_api() {
        let (server, directory) = test_server();
        let port = server.port();

        let ping = execute(&Cli {
            port,
            json: false,
            command: Command::Ping,
        })
        .unwrap();
        assert!(ping.contains("is running"));

        let added = execute(&Cli {
            port,
            json: false,
            command: Command::Add(vec!["http://127.0.0.1/file.bin".into()]),
        })
        .unwrap();
        let id = added.strip_prefix("added ").unwrap().to_string();
        let prefix = id[..8].to_string();

        let list = execute(&Cli {
            port,
            json: false,
            command: Command::List,
        })
        .unwrap();
        assert!(list.contains(&prefix));
        assert!(list.contains("file.bin"));

        let detail = execute(&Cli {
            port,
            json: false,
            command: Command::Get(prefix.clone()),
        })
        .unwrap();
        assert!(detail.contains("Name: file.bin"));
        assert!(detail.contains("URL: http://127.0.0.1/file.bin"));

        let files = execute(&Cli {
            port,
            json: false,
            command: Command::Files(prefix.clone()),
        })
        .unwrap();
        assert_eq!(files, "No selective torrent files");

        let paused = execute(&Cli {
            port,
            json: false,
            command: Command::Action("pause".into(), prefix.clone()),
        })
        .unwrap();
        assert_eq!(paused, format!("paused {prefix}"));

        let resumed = execute(&Cli {
            port,
            json: false,
            command: Command::Action("resume".into(), prefix.clone()),
        })
        .unwrap();
        assert_eq!(resumed, format!("resumed {prefix}"));

        let paused_all = execute(&Cli {
            port,
            json: false,
            command: Command::PauseAll,
        })
        .unwrap();
        assert_eq!(paused_all, "paused 1 download");

        let stats = execute(&Cli {
            port,
            json: true,
            command: Command::Stats,
        })
        .unwrap();
        assert!(stats.contains("activeDownloads"));

        let duplicate = execute(&Cli {
            port,
            json: false,
            command: Command::Add(vec!["http://127.0.0.1/file.bin".into()]),
        })
        .unwrap_err();
        assert!(duplicate.contains("Duplicate download URL"));

        let batch = execute(&Cli {
            port,
            json: false,
            command: Command::Add(vec!["http://127.0.0.1/part[001-002].bin".into()]),
        })
        .unwrap();
        assert!(batch.starts_with("added 2 downloads"));

        let missing = execute(&Cli {
            port,
            json: false,
            command: Command::Action("pause".into(), "zz".into()),
        })
        .unwrap_err();
        assert!(missing.contains("was not found"));

        drop(server);
        let _ = std::fs::remove_dir_all(directory);
    }
}
