//! Compare the register images built here with the captured ones.
//! regcheck RUNS_DIR VECTORS_DIR...
use anyhow::{Context, Result};
use bigocean_av1::{frame, regs::*, stream::*};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

/// Written by the hardware and only echoed by the vendor's software.
const HW: [usize; 20] = [0x000, 0x004, 0x010, 0x014, 0x018, 0x33c, 0x340, 0x344, 0x348, 0x34c, 0x350, 0x354, 0x358, 0x35c, 0x360, 0x364, 0x378, 0x544, 0x548, 0x54c];

fn main() -> Result<()> {
    let a: Vec<PathBuf> = std::env::args().skip(1).map(PathBuf::from).collect();
    let mut bits: BTreeMap<(usize, u32), (u32, String)> = BTreeMap::new();
    let (mut frames, mut good) = (0, 0);
    let mut dirs: Vec<_> = std::fs::read_dir(&a[0])?.map(|d| d.unwrap().path()).collect();
    dirs.sort();
    for d in dirs {
        let name = d.file_name().unwrap().to_str().unwrap().to_owned();
        let Some(ivf_path) = a[1..].iter().map(|v| v.join(format!("{name}.ivf"))).find(|p| p.exists()) else { continue };
        if let Err(e) = clip(&name, &d, &ivf_path, &a, &mut bits, &mut frames, &mut good) { println!("{name}: {e:#}"); }
    }
    let mut regs: BTreeMap<usize, Vec<String>> = BTreeMap::new();
    for ((r, b), (n, w)) in &bits { regs.entry(*r).or_default().push(format!("{b}({n} {w})")); }
    for (r, v) in regs { println!("{r:03x}: {}", v.join(" ")); }
    println!("{good} of {frames} frames have identical registers");
    Ok(())
}

fn clip(name: &str, dir: &Path, ivf_path: &Path, a: &[PathBuf], bits: &mut BTreeMap<(usize, u32), (u32, String)>, frames: &mut u32, good: &mut u32) -> Result<()> {
    let data = std::fs::read(ivf_path)?;
    let (mut st, mut i) = (Stream::default(), 0);
    // Buffer contents before each job, from the log.
    let log = std::fs::read_to_string(dir.join("log.jsonl"))?;
    let (mut mem, mut mems): (BTreeMap<u32, Vec<u8>>, Vec<[Vec<u8>; 2]>) = Default::default();
    let mut regs = Regs::default();
    for l in log.lines() {
        let j: serde_json::Value = serde_json::from_str(l)?;
        match (j["t"].as_str(), j["when"].as_str()) {
            (Some("buf"), _) => { mem.insert(j["iova"].as_u64().unwrap() as u32, std::fs::read(dir.join(j["file"].as_str().unwrap()))?); }
            (Some("regs"), Some("pre")) => regs = Regs::from_bytes(&std::fs::read(dir.join(j["file"].as_str().unwrap()))?),
            (Some("regs"), _) => mems.push([0x134, 0x164].map(|r| mem.get(&regs.0[r / 4]).cloned().unwrap_or_default())),
            _ => {}
        }
    }
    let out = frame::Output { afbc: a[0].to_string_lossy().contains("afbc") };
    for tu in ivf(&data)? {
        for e in st.unit(tu)? {
            let Event::Decode(f) = e else { continue };
            let want = Regs::from_bytes(&std::fs::read(dir.join(format!("{i:03}-pre-regs.bin"))).with_context(|| format!("frame {i}"))?);
            let (have, unused) = frame::build(&f, out);
            let mut ok = true;
            // The positions are relative to the vendor's own copy of the stream; compare the sizes.
            let (t, g) = (frame::tiles(&f), frame::global_motion(&f));
            let m = &mems[i];
            let tn = f.tiles.len();
            let u = |b: &[u8], k: usize| u32::from_le_bytes(b[0x100 + 4 * k..][..4].try_into().unwrap());
            let tok = m[0][..(2 * tn).min(256)] == t[..(2 * tn).min(256)] && (0..2 * tn).all(|k| u(&m[0], k) - u(&m[0], 0) == u(&t, k) - u(&t, 0));
            let gok = f.hdr.frame_is_intra || m[1][..224] == g;
            if !gok && std::env::var("V").is_ok() {
                for k in 0..7 { let (a, b) = (&m[1][32 * k..][..32], &g[32 * k..][..32]); if a != b {
                    let w = |x: &[u8]| (x[..24].chunks(4).map(|c| i32::from_le_bytes(c.try_into().unwrap())).collect::<Vec<_>>(), x[24..].chunks(2).map(|c| i16::from_le_bytes(c.try_into().unwrap())).collect::<Vec<_>>());
                    println!("  ref {k} want {:?} have {:?} type {:?}", w(a), w(b), f.hdr.global_motion_params.gm_type[k + 1]); } }
            }
            if !tok || !gok {
                println!("{name}/{i}: tiles {tok} global motion {gok}");
                if std::env::var("V").is_ok() { println!("  {:02x?} {:x?}\n  {:02x?} {:x?}", &m[0][..8], &m[0][0x100..0x110.min(m[0].len())], &t[..8], &t[0x100..]); }
            }
            for r in (0..SIZE).step_by(4) {
                // The stream position depends on the buffer the data is in.
                if HW.contains(&r) || r == 0x384 || (0x20..0x26c).contains(&r) { continue; }
                // The compression modes depend on the frame before; the counters after them are read back.
                let mask = match r { 0x330 | 0x334 | 0x338 => 0, 0x374 => 1, _ => !unused.0[r / 4] };
                let x = (want.0[r / 4] ^ have.0[r / 4]) & mask;
                for b in 0..32 {
                    if x >> b & 1 != 0 {
                        ok = false;
                        let e = bits.entry((r, b)).or_insert((0, format!("{name}/{i}{} want {}", if f.hdr.frame_is_intra { "I" } else { "" }, want.0[r / 4] >> b & 1)));
                        e.0 += 1;
                    }
                }
            }
            if !ok && std::env::var("V").is_ok() { println!("{name}/{i} {:?} primary {} {}x{} error_res {} refs {:?}", f.hdr.frame_type, f.hdr.primary_ref_frame, f.hdr.frame_width, f.hdr.frame_height, f.hdr.error_resilient_mode, f.refs.iter().map(|r| r.width).collect::<Vec<_>>()); }
            *frames += 1;
            *good += ok as u32;
            i += 1;
        }
    }
    Ok(())
}
