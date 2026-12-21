//! mockcheck RUNS_DIR VECTORS_DIR : run the decoder against stock captures, without hardware
use bigocean_av1::{decoder::Decoder, dev::Device, stream::ivf};
use std::path::PathBuf;

fn main() -> anyhow::Result<()> {
    let a: Vec<PathBuf> = std::env::args().skip(1).map(PathBuf::from).collect();
    let mut names: Vec<_> = std::fs::read_dir(&a[0])?.map(|d| d.unwrap().file_name()).collect();
    names.sort();
    let (mut ok, mut all) = (0, 0);
    for n in names {
        let name = n.to_str().unwrap();
        let Ok(data) = std::fs::read(a[1].join(format!("{name}.ivf"))) else { continue };
        all += 1;
        let mut d = Decoder::with(Device::mock(&a[0].join(name))?)?;
        let r: anyhow::Result<()> = (|| { for tu in ivf(&data)? { d.unit(tu, |_| ())?; } Ok(()) })();
        let mut p = d.dev.problems();
        if let Err(e) = r { p.push(format!("{e:#}")); }
        if p.is_empty() { ok += 1; } else { println!("{name}: {} problems: {}", p.len(), p[..p.len().min(3)].join("; ")); }
    }
    println!("{ok} of {all} clips prepared like stock");
    Ok(())
}
