use anyhow::{Context, Result, bail, ensure};
use regex::Regex;
use std::{collections::BTreeMap, sync::LazyLock};

const STAGES: [&str; 7] = [
    "gamma_matrix",
    "degamma",
    "linear_matrix",
    "cgc",
    "regamma",
    "cgc_dither",
    "disp_dither",
];

#[derive(Default, Debug)]
pub struct Block {
    pub on: bool,
    pub values: BTreeMap<String, Vec<u32>>,
}
#[derive(Debug)]
pub struct Snapshot {
    pub metadata: String,
    pub blocks: BTreeMap<String, Block>,
}

impl Snapshot {
    pub fn parse(text: &str) -> Result<Self> {
        let mut sections = text.split("\n=== ");
        let metadata = sections.next().unwrap().trim().to_owned();
        ensure!(!metadata.is_empty(), "missing metadata");
        let mut blocks = BTreeMap::new();
        let mut ended = false;
        for section in sections {
            ensure!(!ended, "extra data after end");
            let (name, body) = section.split_once('\n').context("empty section")?;
            if name == "end" {
                ensure!(metadata == body.trim(), "metadata changed during capture");
                ended = true;
                continue;
            }
            let block = parse_block(name, body).with_context(|| format!("reading {name}"))?;
            ensure!(
                blocks.insert(name.into(), block).is_none(),
                "duplicate {name}"
            );
        }
        ensure!(ended, "incomplete capture");
        for name in STAGES {
            ensure!(blocks.contains_key(name), "missing {name}");
        }
        Ok(Self { metadata, blocks })
    }
}

fn parse_block(name: &str, body: &str) -> Result<Block> {
    static SAMPLE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^\[\s*(\d+)\]\s*([0-9a-fA-F]+)\s*").unwrap());
    let mut lines = body
        .lines()
        .map(|line| line.split_once(") ").map_or(line, |(_, s)| s).trim());
    let header = lines.next().context("empty dump, panel in self-refresh?")?;
    let (label, status) = header.rsplit_once(' ').context("invalid header")?;
    let on = match status {
        "on" => true,
        "off" => false,
        _ => bail!("unknown state"),
    };
    let (prefix, kind) = match name.split_once('/') {
        Some((plane, stage)) => {
            ensure!(
                matches!(
                    plane
                        .strip_prefix("plane-")
                        .and_then(|i| i.parse::<u8>().ok()),
                    Some(0..=5)
                ),
                "invalid plane"
            );
            ("HDR", stage)
        }
        None => ("DQE", name),
    };
    ensure!(
        label.eq_ignore_ascii_case(&format!("{prefix}: {}", kind.replace('_', " "))),
        "unexpected header {header}"
    );
    let mut block = Block {
        on,
        ..Default::default()
    };
    let spec = match (prefix, kind) {
        ("DQE", "cgc_dither" | "disp_dither") => {
            let value = dither(on, &lines.collect::<Vec<_>>().join("\n"))?;
            block.values.insert("register".into(), vec![value]);
            return Ok(block);
        }
        ("DQE", "gamma_matrix" | "linear_matrix") => vec![("COEFFS", 9), ("OFFSETS", 3)],
        ("HDR", "tone_mapping") => vec![
            ("COEFF", 1),
            ("RNGX", 1),
            ("RNGY", 1),
            ("POSX", 33),
            ("POSY", 33),
        ],
        ("HDR", "eotf" | "gammut" | "oetf") | ("DQE", "degamma" | "regamma" | "cgc") if !on => {
            vec![]
        }
        ("HDR", "gammut") => vec![("COEFFS", 9), ("OFFSETS", 3)],
        ("HDR", "eotf") => vec![("POSX", 129), ("POSY", 129)],
        ("HDR", "oetf") => vec![("POSX", 33), ("POSY", 33)],
        ("DQE", "cgc" | "regamma") => ["Red", "Green", "Blue"]
            .map(|k| (k, if kind == "cgc" { 4913 } else { 65 }))
            .to_vec(),
        ("DQE", "degamma") => vec![("Shared", 65)],
        _ => bail!("unknown stage"),
    };
    let mut ch = "Shared";
    for mut line in lines {
        if matches!(line, "[Red]" | "[Green]" | "[Blue]") {
            ch = &line[1..line.len() - 1];
        } else if let Some(key) = line.strip_suffix(':') {
            ch = key;
        } else if let Some((key, val)) = line.split_once(": 0x") {
            ensure!(
                block
                    .values
                    .insert(key.to_owned(), vec![u32::from_str_radix(val, 16)?])
                    .is_none(),
                "duplicate {key}"
            );
        } else {
            let v = block.values.entry(ch.to_owned()).or_default();
            while !line.is_empty() {
                let caps = SAMPLE.captures(line).context("invalid sample")?;
                ensure!(
                    caps[1].parse::<usize>()? == v.len(),
                    "non-contiguous {ch} index"
                );
                v.push(u32::from_str_radix(&caps[2], 16)?);
                line = &line[caps[0].len()..];
            }
        }
    }
    for (key, len) in &spec {
        let v = block
            .values
            .get(*key)
            .with_context(|| format!("missing {key}"))?;
        ensure!(
            v.len() == *len,
            "{key} has {} entries, expected {len}",
            v.len()
        );
        if matches!(kind, "cgc" | "degamma" | "regamma") {
            // CGC SRAM reads can return 0xdeadc0de part-way through a live frame.
            // Retain these holes for coverage reporting, never as calibration values.
            ensure!(
                v.iter().enumerate().all(|(i, &n)| n <= 8191
                    || (kind == "cgc" && n == if i % 2 == 0 { 0xc0de } else { 0xdead })),
                "invalid LUT value"
            );
        }
    }
    ensure!(block.values.len() == spec.len(), "unexpected channel");
    Ok(block)
}

fn dither(on: bool, lines: &str) -> Result<u32> {
    static MODE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
        r"^(Shift|Dither) mode, frame control (on|off), frame offset: ([0-3])\nTable red\(([AB])\) green\(([AB])\) blue\(([AB])\)$"
    ).unwrap()
    });
    let c = MODE.captures(lines).context("invalid dither")?;
    Ok(u32::from(on)
        | (u32::from(&c[1] == "Shift") << 1)
        | (u32::from(&c[2] == "on") << 2)
        | (c[3].parse::<u32>()? << 3)
        | (u32::from(&c[4] == "B") << 5)
        | (u32::from(&c[5] == "B") << 6)
        | (u32::from(&c[6] == "B") << 7))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn android_registers() {
        let text = "dqe_reg_print_dither(#0) DQE: DISP dither on\ndqe_reg_print_dither(#0) Dither mode, frame control on, frame offset: 0\ndqe_reg_print_dither(#0) Table red(B) green(A) blue(B)";
        assert_eq!(
            parse_block("disp_dither", text).unwrap().values["register"],
            [0xa5]
        );
        assert_eq!(
            parse_block(
                "cgc_dither",
                &text
                    .replace("DISP", "CGC")
                    .replace("(B)", "(X)")
                    .replace("(A)", "(B)")
                    .replace("(X)", "(A)")
            )
            .unwrap()
            .values["register"],
            [0x45]
        );
        let line = (0..65)
            .map(|i| format!("[{i:4}]{i:4x} "))
            .collect::<String>();
        let text =
            format!("dqe_reg_print_degamma_lut(#0) DQE: degamma on\ndqe_reg_print_lut(#0) {line}");
        assert_eq!(
            parse_block("degamma", &text).unwrap().values["Shared"][16],
            16
        );
        assert!(parse_block("degamma", &text.replace("[  15]", "[  14]")).is_err());
        assert!(parse_block("degamma", "").is_err());
        assert!(parse_block("degamma", "DQE: degamma on").is_err());
        assert!(parse_block("plane-0/gammut", "HDR: gammut off").is_ok());
    }
    #[test]
    fn reject_partial_or_mixed_modes() {
        assert!(Snapshot::parse("test\n=== regamma\nDQE: regamma off\n=== end\ntest").is_err());
        assert!(
            Snapshot::parse("test\n=== end\nchanged")
                .unwrap_err()
                .to_string()
                .contains("metadata")
        );
    }
}
