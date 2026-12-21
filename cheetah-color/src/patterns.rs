use anyhow::Result;
use std::{
    fs::{self, File},
    io::{BufWriter, Write},
    path::Path,
};

const W: u32 = 1440;
const H: u32 = 3120;

fn pixel(test: &str, x: u32, y: u32) -> [u16; 3] {
    let ramp = (x * 65535 / (W - 1)) as u16;
    match test {
        "primaries" => [0, 1, 2].map(|i| {
            if (y * 8 / H) & (1 << i) != 0 {
                65535
            } else {
                0
            }
        }),
        "shadows" => [ramp / (1 << (1 + y * 6 / H)); 3],
        _ => {
            let max = match y * 3 / H {
                0 => 255,
                1 => 1023,
                _ => 65535,
            };
            let index = (x * max + (W - 1) / 2) / (W - 1);
            [((index * 65535 + max / 2) / max) as u16; 3]
        }
    }
}

pub fn write(dir: &Path) -> Result<()> {
    fs::create_dir(dir)?;
    for name in ["primaries", "shadows", "gradient"] {
        let file = BufWriter::new(File::create_new(dir.join(format!("{name}.png")))?);
        let mut encoder = png::Encoder::new(file, W, H);
        encoder.set_color(png::ColorType::Rgb);
        encoder.set_depth(png::BitDepth::Sixteen);
        encoder.set_source_srgb(png::SrgbRenderingIntent::RelativeColorimetric);
        let mut writer = encoder.write_header()?;
        let mut stream = writer.stream_writer()?;
        for y in 0..H {
            let row: Vec<_> = (0..W)
                .flat_map(|x| pixel(name, x, y))
                .flat_map(u16::to_be_bytes)
                .collect();
            stream.write_all(&row)?;
        }
        stream.finish()?;
        writer.finish()?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn gradients_are_distinct() {
        for (y, n) in [(0, 256), (H / 3, 1024), (H - 1, W)] {
            let mut values: Vec<_> = (0..W).map(|x| pixel("gradient", x, y)[0]).collect();
            values.dedup();
            assert_eq!(values.len(), n as usize);
            assert_eq!(values.first(), Some(&0));
            assert_eq!(values.last(), Some(&65535));
        }
    }

    #[test]
    fn png_header() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let path = tmp.path().join("patterns");
        write(&path)?;
        assert!(write(&path).is_err());
        for name in ["primaries", "gradient", "shadows"] {
            let f = File::open(path.join(format!("{name}.png")))?;
            let reader = png::Decoder::new(std::io::BufReader::new(f)).read_info()?;
            assert_eq!(reader.info().size(), (W, H));
            assert_eq!(reader.info().bit_depth, png::BitDepth::Sixteen);
        }
        Ok(())
    }
}
