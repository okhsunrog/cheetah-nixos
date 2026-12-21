//! Run captured stock jobs on this kernel and compare every buffer the hardware wrote.
use anyhow::{Context, Result};
use bigocean_av1::{dev::*, pdec, regs::Regs};
use std::collections::BTreeMap;
use std::path::Path;

const PDEC_DESCR: usize = 0x1b4;
const STREAM: usize = 0x3c;

fn clip(dir: &Path, dev: &Device, verbose: bool) -> Result<bool> {
    let log = std::fs::read_to_string(dir.join("log.jsonl"))?;
    let mut bufs: BTreeMap<u32, (usize, Buffer)> = BTreeMap::new();
    let mut streams = std::collections::BTreeSet::<u32>::new();
    let mut maps = std::collections::BTreeSet::<u32>::new();
    for l in log.lines() {
        let j: serde_json::Value = serde_json::from_str(l)?;
        if j["t"] == "map" { maps.insert(j["iova"].as_u64().unwrap() as u32); }
        if j["t"] == "regs" && j["when"] == "pre" {
            let r = Regs::from_bytes(&std::fs::read(dir.join(j["file"].as_str().unwrap()))?);
            streams.extend(maps.range(..=r.0[STREAM / 4]).next_back());
        }
    }
    let mut regs: Option<Regs> = None;
    let mut last: BTreeMap<u32, Vec<u8>> = BTreeMap::new();
    let (mut frames, mut same, mut diff, mut failed) = (0, 0, 0, 0);
    let mut notes = String::new();
    let t = std::time::Instant::now();
    let mut hw = std::time::Duration::ZERO;
    for l in log.lines() {
        let j: serde_json::Value = serde_json::from_str(l)?;
        let s = |k: &str| j[k].as_str().unwrap_or("");
        let n = |k: &str| j[k].as_u64().unwrap_or(0) as u32;
        match (s("t"), s("when")) {
            ("map", _) => {
                let size = n("size") as usize;
                // The vendor library maps a buffer again for every use and gets the same address.
                if bufs.get(&n("iova")).is_some_and(|(_, b)| b.len >= size) { continue; }
                if let Some((_, b)) = bufs.remove(&n("iova")) { dev.free(b)?; }
                bufs.insert(n("iova"), (size, dev.alloc(size)?));
            }
            ("unmap", _) => {
                if let Some((_, b)) = bufs.remove(&n("iova")) { dev.free(b)?; }
            }
            ("regs", "pre") => regs = Some(Regs::from_bytes(&std::fs::read(dir.join(s("file")))?)),
            ("buf", "pre") => {
                let d = std::fs::read(dir.join(s("file")))?;
                let b = &mut bufs.get_mut(&n("iova")).context("dump of an unmapped buffer")?.1;
                b.write(|p| p[..d.len()].copy_from_slice(&d));
                last.insert(n("iova"), d);
            }
            ("regs", "post") => {
                let mut r = regs.take().context("no registers")?;
                let orig = r.clone();
                for a in Regs::addr_regs() {
                    let v = r.0[a / 4];
                    if v == 0 { continue; }
                    // Header sizes can put an address right at the end of its buffer.
                    match bufs.range(..=v).next_back() {
                        Some((base, (size, b))) if (v - base) as usize <= size.next_multiple_of(4096) => r.0[a / 4] = b.iova + (v - base),
                        _ => { notes += &format!(" f{frames}: {a:03x}={v:08x} unmapped"); r.0[a / 4] = 0; }
                    }
                }
                let descr = orig.0[PDEC_DESCR / 4];
                if descr != 0 {
                    // The decompressor's descriptor holds the reference addresses once more.
                    let mut d = last.get(&descr).context("no decompressor descriptor")?[..pdec::SIZE].to_vec();
                    for i in 0..pdec::ADDRS {
                        let v = pdec::get(&d, pdec::addr_bit(i), 32);
                        if v == 0 { continue; }
                        match bufs.range(..=v).next_back() {
                            Some((base, (size, b))) if (v - base) as usize <= size.next_multiple_of(4096) => pdec::set(&mut d, pdec::addr_bit(i), 32, b.iova + (v - base)),
                            _ => notes += &format!(" f{frames}: descriptor {i}={v:08x} unmapped"),
                        }
                    }
                    bufs.get_mut(&descr).context("descriptor")?.1.write(|p| p[..d.len()].copy_from_slice(&d));
                }
                let h = std::time::Instant::now();
                if let Err(e) = dev.run(&mut r, &Regs::default()) { failed += 1; notes += &format!(" f{frames}: {e} status {:#x}", r.0[2]); }
                hw += h.elapsed();
                if verbose { println!("  frame {frames} status {:#x}", r.0[2]); }
                frames += 1;
                if failed > 1 { break; }
            }
            ("buf", "post") => {
                let d = std::fs::read(dir.join(s("file")))?;
                if streams.contains(&n("iova")) {
                    // Not from the hardware: the next frame's data, queued by another thread.
                    bufs.get_mut(&n("iova")).unwrap().1.write(|p| p[..d.len()].copy_from_slice(&d));
                    continue;
                }
                let bad = bufs[&n("iova")].1.read(|p| p[..d.len()].iter().zip(&d).filter(|(a, b)| a != b).count());
                if bad == 0 { same += 1 } else {
                    diff += 1;
                    if diff <= 4 { notes += &format!(" f{}:{:08x}({}) {} differ", frames - 1, n("iova"), d.len(), bad); }
                }
            }
            _ => {}
        }
    }
    println!("{:<24} frames {frames:3} failed {failed} buffers same {same} differ {diff} hw {:.1} ms/frame total {:.1}s{notes}",
        dir.file_name().unwrap().to_string_lossy(), hw.as_secs_f64() * 1e3 / frames.max(1) as f64, t.elapsed().as_secs_f64());
    Ok(failed == 0 && diff == 0)
}

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let verbose = args.iter().any(|a| a == "-v");
    let (mut ok, mut all) = (0, 0);
    for d in args.iter().filter(|a| *a != "-v") {
        all += 1;
        ok += clip(Path::new(d), &Device::open()?, verbose).with_context(|| d.clone())? as u32;
    }
    println!("{ok} of {all} clips identical to the stock capture");
    Ok(())
}
