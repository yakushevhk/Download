use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};

pub fn unique_destination(path: PathBuf) -> PathBuf {
    if !path.exists() {
        return path;
    }
    let parent = path.parent().map(Path::to_path_buf).unwrap_or_default();
    let stem = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("download")
        .to_string();
    let extension = path.extension().and_then(|s| s.to_str()).unwrap_or("");
    for index in 1..10_000 {
        let name = if extension.is_empty() {
            format!("{stem} ({index})")
        } else {
            format!("{stem} ({index}).{extension}")
        };
        let candidate = parent.join(name);
        if !candidate.exists() {
            return candidate;
        }
    }
    path
}

pub fn write_private_file(path: &Path, contents: impl AsRef<[u8]>) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        let mut file = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(path)?;
        file.write_all(contents.as_ref())?;
        file.flush()?;
        Ok(())
    }
    #[cfg(not(unix))]
    {
        fs::write(path, contents)
    }
}

pub fn move_file_without_overwrite(from: &Path, desired: &Path) -> io::Result<PathBuf> {
    let parent = desired.parent().map(Path::to_path_buf).unwrap_or_default();
    let stem = desired
        .file_stem()
        .and_then(|value| value.to_str())
        .unwrap_or("download");
    let extension = desired
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or("");
    for index in 0..10_000 {
        let candidate = if index == 0 {
            desired.to_path_buf()
        } else {
            let name = if extension.is_empty() {
                format!("{stem} ({index})")
            } else {
                format!("{stem} ({index}).{extension}")
            };
            parent.join(name)
        };
        match fs::hard_link(from, &candidate) {
            Ok(()) => {
                fs::remove_file(from)?;
                return Ok(candidate);
            }
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(_) => {
                let mut input = File::open(from)?;
                let mut output = match OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .open(&candidate)
                {
                    Ok(output) => output,
                    Err(err) if err.kind() == io::ErrorKind::AlreadyExists => continue,
                    Err(err) => return Err(err),
                };
                let copy_result = io::copy(&mut input, &mut output).and_then(|_| output.flush());
                drop(output);
                if let Err(copy_err) = copy_result {
                    let _ = fs::remove_file(&candidate);
                    return Err(copy_err);
                }
                fs::remove_file(from)?;
                return Ok(candidate);
            }
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "no unique destination available",
    ))
}

pub fn copy_file_contents(from: &Path, to: &mut File) -> io::Result<u64> {
    let mut input = File::open(from)?;
    let mut buffer = vec![0_u8; 1024 * 1024];
    let mut total = 0_u64;
    loop {
        let count = input.read(&mut buffer)?;
        if count == 0 {
            break;
        }
        to.write_all(&buffer[..count])?;
        total += count as u64;
    }
    Ok(total)
}

pub fn sha256_file(path: &Path) -> io::Result<String> {
    let mut input = File::open(path)?;
    let mut buffer = vec![0_u8; 1024 * 1024];
    let mut hasher = Sha256::new();
    loop {
        let count = input.read(&mut buffer)?;
        if count == 0 {
            break;
        }
        hasher.update(&buffer[..count]);
    }
    Ok(hex::encode(hasher.finalize()))
}

pub fn format_bytes(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KiB", "MiB", "GiB", "TiB"];
    if bytes == 0 {
        return "0 B".into();
    }
    let exponent = (bytes as f64).log(1024.0).floor().min(4.0) as usize;
    let value = bytes as f64 / 1024_f64.powi(exponent as i32);
    if exponent == 0 {
        format!("{bytes} B")
    } else if value >= 100.0 {
        format!("{value:.0} {}", UNITS[exponent])
    } else if value >= 10.0 {
        format!("{value:.1} {}", UNITS[exponent])
    } else {
        format!("{value:.2} {}", UNITS[exponent])
    }
}

pub fn format_speed(bytes_per_second: f64) -> String {
    if bytes_per_second <= 0.0 {
        "—".into()
    } else {
        format!("{}/s", format_bytes(bytes_per_second as u64))
    }
}

pub fn format_eta(seconds: Option<f64>) -> String {
    let Some(seconds) = seconds else {
        return "—".into();
    };
    if !seconds.is_finite() || seconds <= 0.0 {
        return "—".into();
    }
    let seconds = seconds.round() as u64;
    let hours = seconds / 3600;
    let minutes = (seconds % 3600) / 60;
    let rest = seconds % 60;
    if hours > 0 {
        format!("{hours}h {minutes:02}m")
    } else if minutes > 0 {
        format!("{minutes}m {rest:02}s")
    } else {
        format!("{rest}s")
    }
}

pub fn expand_batch_urls(input: &str, maximum: usize) -> Vec<String> {
    let maximum = maximum.max(1);
    let pattern = regex::Regex::new(r"\[(-?\d+)-(-?\d+)(?::(\d+))?\]").unwrap();
    let mut results = vec![input.trim().to_string()];
    let mut position = 0;
    while position < results.len() {
        let current = results[position].clone();
        let Some(captures) = pattern.captures(&current) else {
            position += 1;
            continue;
        };
        let token = captures.get(0).unwrap();
        let start_text = captures.get(1).unwrap().as_str();
        let end_text = captures.get(2).unwrap().as_str();
        let (Ok(start), Ok(end)) = (start_text.parse::<i64>(), end_text.parse::<i64>()) else {
            position += 1;
            continue;
        };
        let step = captures
            .get(3)
            .and_then(|value| value.as_str().parse::<i64>().ok())
            .filter(|value| *value > 0)
            .unwrap_or(1);
        let width = start_text.len().max(end_text.len());
        let direction = if start <= end { 1_i64 } else { -1_i64 };
        let mut expansion = Vec::new();
        let mut number = start;
        loop {
            let formatted = if width > 1 && number >= 0 {
                format!("{number:0width$}")
            } else {
                number.to_string()
            };
            expansion.push(format!(
                "{}{}{}",
                &current[..token.start()],
                formatted,
                &current[token.end()..]
            ));
            if expansion.len() >= maximum {
                break;
            }
            let Some(next) = number.checked_add(direction * step) else {
                break;
            };
            number = next;
            let in_range = if direction > 0 {
                number <= end
            } else {
                number >= end
            };
            if !in_range {
                break;
            }
        }
        results.remove(position);
        for value in expansion.into_iter().rev() {
            results.insert(position, value);
        }
        if results.len() > maximum {
            results.truncate(maximum);
            break;
        }
    }
    results.truncate(maximum);
    results
}
