use anyhow::{Context, Result};
use cheetah_color::{Profile, Snapshot, compare, diff};
use clap::{Parser, Subcommand};
use std::{
    fs,
    io::{self, Write},
    path::{Path, PathBuf},
};

mod patterns;

#[derive(Parser)]
struct Cli {
    #[command(subcommand)]
    cmd: Cmd,
}
#[derive(Subcommand)]
enum Cmd {
    /// Decode the factory or golden DisplayColor profile without printing serial numbers.
    Inspect { profile: PathBuf },
    /// Compare every active RGB LUT against both brightness modes.
    Match { snapshot: PathBuf, profile: PathBuf },
    /// Report per-channel register changes.
    Diff { before: PathBuf, after: PathBuf },
    /// Generate 1440x3120 16-bit RGB PNGs.
    Patterns { directory: PathBuf },
}
fn read(path: &Path) -> Result<Snapshot> {
    Snapshot::parse(&fs::read_to_string(path)?).with_context(|| path.display().to_string())
}
fn main() -> Result<()> {
    match run() {
        Err(err)
            if err
                .downcast_ref::<io::Error>()
                .is_some_and(|e| e.kind() == io::ErrorKind::BrokenPipe) =>
        {
            Ok(())
        }
        result => result,
    }
}

fn run() -> Result<()> {
    let mut out = io::stdout().lock();
    macro_rules! report {
        ($($args:tt)*) => {writeln!(out, $($args)*)?};
    }
    match Cli::parse().cmd {
        Cmd::Inspect { profile } => {
            let p = Profile::parse(&fs::read(profile)?)?;
            report!("{}", p.panel);
            for (name, c) in p.controls {
                report!("{name} {c:?}");
            }
            for (name, t) in p.tables {
                report!(
                    "{name} RGB × {} endpoints {:?}",
                    t.values["Red"].len(),
                    ["Red", "Green", "Blue"].map(|ch| t.values[ch].last().unwrap())
                );
            }
        }
        Cmd::Diff { before, after } => {
            let rows = diff(&read(&before)?, &read(&after)?)?;
            if rows.is_empty() {
                report!("identical");
            }
            for row in rows {
                report!("{row}");
            }
        }
        Cmd::Match { snapshot, profile } => {
            let s = read(&snapshot)?;
            let p = Profile::parse(&fs::read(profile)?)?;
            report!("{}", s.metadata);
            for (name, b) in &s.blocks {
                if name.ends_with("_dither") {
                    report!("{name} {:#04x}", b.values["register"][0]);
                } else {
                    report!("{name} {}", if b.on { "on" } else { "off" });
                }
            }
            for kind in ["cgc", "regamma"] {
                let b = &s.blocks[kind];
                if !b.on {
                    continue;
                }
                if kind == "cgc" {
                    report!(
                        "CGC readback is not atomic. Excluding 0xdeadc0de, other samples may be unstable."
                    );
                }
                let mut rows = Vec::new();
                for (key, t) in &p.tables {
                    if !key.starts_with(kind) {
                        continue;
                    }
                    for &swap in if kind == "cgc" {
                        &[false, true][..]
                    } else {
                        &[false][..]
                    } {
                        let mut channels = Vec::new();
                        let mut total = 0;
                        for ch in ["Red", "Green", "Blue"] {
                            let d = compare(&b.values[ch], &t.values[ch], swap)?;
                            total += d.total;
                            let n = b.values[ch].len() - d.missing;
                            channels.push(format!("{}/{n} Δmax={}@{}", d.count, d.max, d.at));
                        }
                        rows.push((total, key, swap, channels));
                    }
                }
                rows.sort_by_key(|r| r.0);
                for (total, key, swap, channels) in rows {
                    report!(
                        "{total:>9} {key} {}  {}",
                        if swap { "R↔B indices" } else { "direct" },
                        channels.join(" / ")
                    );
                }
            }
        }
        Cmd::Patterns { directory } => patterns::write(&directory)?,
    }
    Ok(())
}
