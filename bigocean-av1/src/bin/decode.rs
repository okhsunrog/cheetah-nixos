//! decode [-o OUT.yuv] FILE.ivf... : decode with the hardware and compare with FILE.md5 if there is one
use anyhow::Result;
use bigocean_av1::{decoder::Decoder, stream::ivf};
use std::io::Write;
use std::path::Path;

fn one(p: &Path, mut out: Option<std::fs::File>) -> Result<Option<bool>> {
    let data = std::fs::read(p)?;
    let (mut d, mut md5, mut n) = (Decoder::new()?, md5::Context::new(), 0);
    for tu in ivf(&data)? {
        d.unit(tu, |pic| {
            n += 1;
            let f = pic.i420();
            md5.consume(&f);
            if let Some(o) = &mut out { o.write_all(&f).unwrap(); }
        })?;
    }
    let sum = format!("{:x}", md5.finalize());
    let good = std::fs::read_to_string(p.with_extension("md5")).ok().map(|m| m.starts_with(&sum));
    println!("{:<32} {n:4} frames {:6.2} ms/frame {sum} {}", p.file_name().unwrap().to_string_lossy(), d.hw_time.as_secs_f64() * 1e3 / n.max(1) as f64,
        match good { Some(true) => "OK", Some(false) => "DIFFERENT", None => "" });
    Ok(good)
}

fn main() {
    let mut a = std::env::args().skip(1).peekable();
    let out = (a.peek().map(String::as_str) == Some("-o")).then(|| { a.next(); a.next().unwrap() });
    let (mut ok, mut all) = (0, 0);
    for f in a {
        all += 1;
        match one(Path::new(&f), out.as_ref().map(|o| std::fs::File::create(o).unwrap())) {
            Ok(g) => ok += (g != Some(false)) as u32,
            Err(e) => println!("{f}: {e:#}"),
        }
    }
    println!("{ok} of {all}");
}
