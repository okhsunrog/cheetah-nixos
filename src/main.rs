use anyhow::{Context, Result};
use cheetah_color::{Profile, Snapshot, compare, diff};
use clap::{Parser, Subcommand};
use std::{
    fs,
    io::{self, Write},
    path::{Path, PathBuf},
};

mod patterns;
mod wake;

#[derive(Parser)]
struct Cli {
    #[command(subcommand)]
    cmd: Cmd,
}
#[derive(Subcommand)]
enum Cmd {
    /// Export a stable sRGB HWC capture for this panel only.
    Export {
        snapshot: PathBuf,
        banks: PathBuf,
        output: PathBuf,
    },
    /// Decode the factory or golden DisplayColor profile without printing serial numbers.
    Inspect { profile: PathBuf },
    /// Compare every active RGB LUT against both brightness modes.
    Match {
        snapshot: PathBuf,
        profile: PathBuf,
        #[arg(long)]
        banks: Option<PathBuf>,
    },
    /// Summarize passive GS201 sleep and wake history from debugfs.
    Wake { history: PathBuf },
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
        Cmd::Wake { history } => {
            let raw =
                fs::read_to_string(&history).with_context(|| history.display().to_string())?;
            wake::report(&raw, &mut out)?;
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
        Cmd::Export {
            snapshot,
            banks,
            output,
        } => {
            use std::os::unix::fs::OpenOptionsExt;
            let data = export(&read(&snapshot)?, &fs::read(banks)?)?;
            let mut file = fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(output)?;
            file.write_all(&data)?;
        }
        Cmd::Match {
            snapshot,
            profile,
            banks,
        } => {
            let mut s = read(&snapshot)?;
            if let Some(path) = &banks {
                let rgb = cube(&fs::read(path)?)?;
                for (i, key) in ["Red", "Green", "Blue"].into_iter().enumerate() {
                    s.blocks
                        .get_mut("cgc")
                        .unwrap()
                        .values
                        .insert(key.into(), rgb.iter().skip(i).step_by(3).copied().collect());
                }
            }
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
                if kind == "cgc" && banks.is_none() {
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

fn cube(bytes: &[u8]) -> Result<Vec<u32>> {
    anyhow::ensure!(bytes.len() == 4913 * 3 * 2 * 2, "expected two RGB17 banks");
    let (a, b) = bytes.split_at(bytes.len() / 2);
    anyhow::ensure!(a == b, "HWC banks differ, recapture after a stable frame");
    let data: Vec<_> = a
        .as_chunks::<2>()
        .0
        .iter()
        .map(|p| u16::from_le_bytes([p[0], p[1]]) as u32)
        .collect();
    anyhow::ensure!(
        data.iter().all(|v| *v <= 4096) && data.starts_with(&[0; 3]) && data.ends_with(&[4096; 3]),
        "invalid cube endpoints or samples"
    );
    Ok(data)
}

fn export(s: &Snapshot, bytes: &[u8]) -> Result<Vec<u8>> {
    use anyhow::ensure;
    let b = &s.blocks;
    let natural = b["degamma"].on;
    let intent = if natural {
        "COLORIMETRIC (0)"
    } else {
        "ENHANCE (1)"
    };
    ensure!(
        s.metadata
            .contains(&format!("colorMode=SRGB (7) renderIntent={intent}"))
            && s.metadata.contains("mIsHdrLayerPresent=false")
            && s.metadata.contains("Night display:\n    Activated: false"),
        "expected SDR sRGB with Night Light off"
    );
    ensure!(
        b["regamma"].on
            && b["cgc"].on
            && !b["gamma_matrix"].on
            && !b["linear_matrix"].on
            && b["cgc_dither"].values["register"] == [0x45]
            && b["disp_dither"].values["register"] == [0xa5],
        "unexpected DQE stages"
    );
    let mut out = b"GS201v1".to_vec();
    out.push(natural as u8);
    let mut values = if natural {
        b["degamma"].values["Shared"].clone()
    } else {
        vec![0; 65]
    };
    let rgb = &b["regamma"].values;
    for ((r, g), b) in rgb["Red"].iter().zip(&rgb["Green"]).zip(&rgb["Blue"]) {
        values.extend([*r, *g, *b]);
    }
    values.extend(cube(bytes)?);
    for v in values {
        ensure!(v <= 4096, "sample out of range");
        out.extend((v as u16).to_le_bytes());
    }
    let checksum = out
        .iter()
        .fold(2166136261u32, |h, &v| (h ^ v as u32).wrapping_mul(16777619));
    out.extend(checksum.to_le_bytes());
    Ok(out)
}

#[test]
fn validate_banks() {
    let mut data = vec![0; 4913 * 6];
    for c in data.as_chunks_mut::<6>().0.iter_mut().rev().take(1) {
        c.copy_from_slice(&[0, 16, 0, 16, 0, 16]);
    }
    assert!(cube(&data).is_err());
    data.extend_from_within(..);
    assert_eq!(cube(&data).unwrap().len(), 4913 * 3);
    data[8] = 1;
    assert!(cube(&data).is_err());
}
