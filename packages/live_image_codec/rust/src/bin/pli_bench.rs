//! Benchmark of the decoder, without any test framework.
//!
//! ```text
//! cargo run --release --bin pli_bench -- benchmark/corpus [--iters 15] [--max-dim 0] [--threads 0]
//! ```
//!
//! Every file is decoded `--iters` times after one warm-up; the table reports
//! the median, the best run and the throughput of the median. `--max-dim`
//! measures decoding straight to a cover-sized buffer (what the app asks for).

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use live_image_codec::{decode_animation, decode_into, is_animation, pli_set_threads, probe};

fn main() {
    let mut weights = 0u32;
    let mut iters = 15usize;
    let mut max_dim = 0u32;
    let mut paths: Vec<PathBuf> = Vec::new();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut index = 0;
    while index < args.len() {
        match args[index].as_str() {
            "--iters" => {
                iters = args
                    .get(index + 1)
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(15);
                index += 2;
            }
            "--max-dim" => {
                max_dim = args
                    .get(index + 1)
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(0);
                index += 2;
            }
            "--threads" => {
                weights = args
                    .get(index + 1)
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(0);
                index += 2;
            }
            other => {
                paths.push(PathBuf::from(other));
                index += 1;
            }
        }
    }
    if weights > 0 {
        let _ = pli_set_threads(weights);
    }
    let files = collect(&paths);
    if files.is_empty() {
        eprintln!("no images found in {paths:?}");
        std::process::exit(2);
    }
    println!(
        "threads={} iters={iters} max_dim={max_dim}\n",
        rayon::current_num_threads()
    );
    println!(
        "{:<26} {:>10} {:>11} {:>9} {:>9} {:>9} {:>8}",
        "file", "bytes", "pixels", "median", "best", "MPix/s", "MiB/s"
    );
    let mut total_bytes = 0u64;
    let mut total_pixels = 0u64;
    let mut total_time = Duration::ZERO;
    for path in &files {
        let bytes = match std::fs::read(path) {
            Ok(bytes) => bytes,
            Err(error) => {
                eprintln!("{}: {error}", path.display());
                continue;
            }
        };
        let (width, height) = match probe(&bytes) {
            Ok(size) => size,
            Err(error) => {
                eprintln!("{}: {error}", path.display());
                continue;
            }
        };
        let mut out = vec![0u8; width as usize * height as usize * 4];
        if decode_into(&bytes, &mut out, max_dim).is_err() {
            // A picture the target size makes larger than the buffer: size the
            // buffer from the decode itself once, then measure.
            if let Ok((buffer, _)) = live_image_codec::decode(&bytes, max_dim) {
                out = vec![0u8; buffer.len()];
            }
        }
        // Warm-up: page cache, rayon pool, branch predictors.
        let _ = decode_into(&bytes, &mut out, max_dim);
        let mut samples = Vec::with_capacity(iters);
        for _ in 0..iters {
            let started = Instant::now();
            match decode_into(&bytes, &mut out, max_dim) {
                Ok(_) => samples.push(started.elapsed()),
                Err(error) => {
                    eprintln!("{}: {error}", path.display());
                    break;
                }
            }
        }
        if samples.is_empty() {
            continue;
        }
        samples.sort();
        let median = samples[samples.len() / 2];
        let best = samples[0];
        let pixels = width as f64 * height as f64;
        total_bytes += bytes.len() as u64;
        total_pixels += pixels as u64;
        total_time += median;
        println!(
            "{:<26} {:>10} {:>11} {:>9} {:>9} {:>9.1} {:>8.1}",
            path.file_name().and_then(|n| n.to_str()).unwrap_or("?"),
            bytes.len(),
            format!("{width}x{height}"),
            format!("{:.2}ms", median.as_secs_f64() * 1e3),
            format!("{:.2}ms", best.as_secs_f64() * 1e3),
            pixels / median.as_secs_f64() / 1e6,
            bytes.len() as f64 / median.as_secs_f64() / (1024.0 * 1024.0),
        );
    }
    bench_animations(&files, iters, max_dim);
    if total_time > Duration::ZERO {
        println!(
            "\ntotal: {} files, {:.1} MiB, {:.2} MPix, {:.1} ms, {:.1} MPix/s, {:.1} MiB/s",
            files.len(),
            total_bytes as f64 / (1024.0 * 1024.0),
            total_pixels as f64 / 1e6,
            total_time.as_secs_f64() * 1e3,
            total_pixels as f64 / total_time.as_secs_f64() / 1e6,
            total_bytes as f64 / total_time.as_secs_f64() / (1024.0 * 1024.0),
        );
    }
}

/// Second table: whole-sequence decode of every GIF/APNG in the corpus.
///
/// The still table above measures one picture; an animation is `frames`
/// decodes plus the composition the container does for us, so it gets its own
/// numbers instead of being averaged into the still ones.
fn bench_animations(files: &[PathBuf], iters: usize, max_dim: u32) {
    let animated: Vec<&PathBuf> = files
        .iter()
        .filter(|path| {
            std::fs::read(path)
                .map(|b| is_animation(&b))
                .unwrap_or(false)
        })
        .collect();
    if animated.is_empty() {
        return;
    }
    println!(
        "\n{:<26} {:>10} {:>7} {:>11} {:>11} {:>9}",
        "animated file", "bytes", "frames", "total", "per frame", "MPix/s"
    );
    for path in animated {
        let bytes = std::fs::read(path).unwrap();
        let animation = match decode_animation(&bytes, max_dim, max_dim) {
            Ok(animation) => animation,
            Err(error) => {
                eprintln!("{}: {error}", path.display());
                continue;
            }
        };
        let frames = animation.frames.len();
        let mut samples = Vec::with_capacity(iters);
        for _ in 0..iters {
            let started = Instant::now();
            let _ = decode_animation(&bytes, max_dim, max_dim);
            samples.push(started.elapsed());
        }
        samples.sort();
        let median = samples[samples.len() / 2];
        let pixels = (animation.width as f64 * animation.height as f64) * frames as f64;
        println!(
            "{:<26} {:>10} {:>7} {:>11} {:>11} {:>9.1}",
            path.file_name().and_then(|n| n.to_str()).unwrap_or("?"),
            bytes.len(),
            frames,
            format!("{:.2}ms", median.as_secs_f64() * 1e3),
            format!("{:.2}ms", median.as_secs_f64() * 1e3 / frames as f64),
            pixels / median.as_secs_f64() / 1e6,
        );
    }
}

fn collect(paths: &[PathBuf]) -> Vec<PathBuf> {
    let mut files = Vec::new();
    for path in paths {
        if path.is_dir() {
            collect_dir(path, &mut files);
        } else if path.is_file() {
            files.push(path.clone());
        }
    }
    files.sort();
    files
}

fn collect_dir(dir: &Path, files: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            collect_dir(&path, files);
        } else if path.is_file() {
            files.push(path);
        }
    }
}
