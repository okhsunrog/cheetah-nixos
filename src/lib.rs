//! Decode the GS201 subset of DisplayColor and compare it with Exynos debugfs.
use anyhow::{Context, Result, ensure};
use prost::Message;
use std::collections::{BTreeMap, BTreeSet};

mod snapshot;
pub use snapshot::{Block, Snapshot};

#[derive(Message, PartialEq)]
struct Calibration {
    #[prost(message, optional, tag = "1")]
    metadata: Option<Metadata>,
    #[prost(btree_map = "string, message", tag = "3")]
    dqes: BTreeMap<String, Dqe>,
}
#[derive(Message, PartialEq)]
struct Metadata {
    #[prost(string, tag = "5")]
    panel: String,
}
#[derive(Message, PartialEq)]
struct Dqe {
    #[prost(message, optional, tag = "1")]
    ctrl: Option<Control>,
    #[prost(btree_map = "string, message", tag = "4")]
    cgcs: BTreeMap<String, Rgb>,
    #[prost(btree_map = "string, message", tag = "5")]
    regammas: BTreeMap<String, Rgb>,
}
#[derive(Message, PartialEq)]
pub struct Control {
    #[prost(bool, tag = "1")]
    pub force_10: bool,
    #[prost(bool, tag = "2")]
    pub override_cgc: bool,
    #[prost(uint32, tag = "3")]
    pub cgc: u32,
    #[prost(bool, tag = "4")]
    pub override_disp: bool,
    #[prost(uint32, tag = "5")]
    pub disp: u32,
}
#[derive(Message, PartialEq)]
struct Rgb {
    #[prost(message, optional, tag = "1")]
    r: Option<Vector>,
    #[prost(message, optional, tag = "2")]
    g: Option<Vector>,
    #[prost(message, optional, tag = "3")]
    b: Option<Vector>,
}
#[derive(Message, PartialEq)]
struct Vector {
    #[prost(int64, repeated, tag = "5")]
    d: Vec<i64>,
}

pub struct Profile {
    pub panel: String,
    pub controls: BTreeMap<String, Control>,
    pub tables: BTreeMap<String, Block>,
}
impl Profile {
    pub fn parse(bytes: &[u8]) -> Result<Self> {
        let data = Calibration::decode(bytes)?;
        let panel = data.metadata.context("missing metadata")?.panel;
        ensure!(panel == "sdc-s6e3hc4", "unexpected panel {panel:?}");
        let mut controls = BTreeMap::new();
        let mut tables = BTreeMap::new();
        for (mode, dqe) in data.dqes {
            controls.insert(mode.clone(), dqe.ctrl.context("missing DQE control")?);
            for (kind, len, map) in [("regamma", 65, dqe.regammas), ("cgc", 4913, dqe.cgcs)] {
                ensure!(!map.is_empty(), "missing {mode} {kind}");
                for (target, rgb) in map {
                    let key = format!("{kind}/{mode}/{target}");
                    let mut block = Block::default();
                    for (ch, channel) in [("Red", rgb.r), ("Green", rgb.g), ("Blue", rgb.b)] {
                        let values = channel.context("missing RGB channel")?.d;
                        ensure!(
                            values.len() == len && values.iter().all(|x| (0..=8191).contains(x)),
                            "invalid {key} {ch}"
                        );
                        block
                            .values
                            .insert(ch.into(), values.into_iter().map(|x| x as u32).collect());
                    }
                    block.on = true;
                    tables.insert(key, block);
                }
            }
        }
        ensure!(!tables.is_empty(), "no DQE tables");
        Ok(Self {
            panel,
            controls,
            tables,
        })
    }
}

#[derive(Default, Debug, PartialEq, Eq)]
pub struct Delta {
    pub missing: usize,
    pub count: usize,
    pub max: u32,
    pub at: usize,
    pub total: u64,
}

pub fn compare(a: &[u32], b: &[u32], transpose: bool) -> Result<Delta> {
    ensure!(a.len() == b.len() && !a.is_empty(), "size mismatch");
    ensure!(!transpose || a.len() == 4913, "transpose needs a 17³ table");
    let mut delta = Delta::default();
    for (i, x) in a.iter().enumerate() {
        let j = if transpose {
            i % 17 * 289 + (i / 17 % 17) * 17 + i / 289
        } else {
            i
        };
        if a.len() == 4913 && (*x > 8191 || b[j] > 8191) {
            delta.missing += 1;
            continue;
        }
        let diff = x.abs_diff(b[j]);
        if diff > 0 {
            delta.count += 1;
        }
        if diff > delta.max {
            delta.max = diff;
            delta.at = i;
        }
        delta.total += u64::from(diff);
    }
    Ok(delta)
}

pub fn diff(a: &Snapshot, b: &Snapshot) -> Result<Vec<String>> {
    let mut rows = Vec::new();
    if a.metadata != b.metadata {
        rows.push(format!("metadata\n{}\n→\n{}", a.metadata, b.metadata));
    }
    for key in a
        .blocks
        .keys()
        .chain(b.blocks.keys())
        .collect::<BTreeSet<_>>()
    {
        match (a.blocks.get(key), b.blocks.get(key)) {
            (Some(l), Some(r)) if l.on != r.on => {
                rows.push(format!("{key} enabled {} → {}", l.on, r.on))
            }
            (Some(l), Some(r)) => {
                for (ch, v) in &l.values {
                    let d = compare(v, r.values.get(ch).context("missing channel")?, false)?;
                    if d.missing != 0 {
                        rows.push(format!("{key}/{ch} {} unreadable pairs", d.missing));
                    }
                    if d.count != 0 {
                        rows.push(format!(
                            "{key}/{ch} {}/{} changed, max {} at {}",
                            d.count,
                            v.len() - d.missing,
                            d.max,
                            d.at
                        ));
                    }
                }
            }
            (Some(_), None) => rows.push(format!("- {key}")),
            _ => rows.push(format!("+ {key}")),
        }
    }
    Ok(rows)
}

/// Interpolate an already budgeted HDR target. This fit was observed on the
/// cheetah Settings preview. Thermal, panel and content caps belong upstream.
pub fn hdr_target_nits(sdr: f64, peak: f64, intensity: f64) -> Result<f64> {
    ensure!(
        sdr.is_finite() && sdr > 0. && peak.is_finite() && peak >= sdr,
        "invalid brightness range"
    );
    ensure!((0.0..=1.0).contains(&intensity), "invalid intensity");
    Ok(sdr + (peak - sdr) * intensity.powi(2))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pixel_hdr_preview() {
        for (level, observed) in [
            (0., 296.876648),
            (0.25, 315.763855),
            (0.5037461, 373.563538),
            (0.75, 466.866119),
            (1., 599.080750),
        ] {
            let prediction = hdr_target_nits(296.876648, 599.080750, level).unwrap();
            assert!(
                (prediction - observed).abs() < 0.01,
                "{level}: {prediction} vs {observed}"
            );
        }
        assert!(hdr_target_nits(400., 300., 1.).is_err());
        assert!(hdr_target_nits(200., 500., f64::NAN).is_err());
    }

    #[test]
    fn index_order_and_holes() {
        let a: Vec<_> = (0..4913).collect();
        let mut b = vec![0; 4913];
        for r in 0..17 {
            for g in 0..17 {
                for blue in 0..17 {
                    b[blue * 289 + g * 17 + r] = a[r * 289 + g * 17 + blue];
                }
            }
        }
        assert!(compare(&a, &b, false).unwrap().count > 0);
        assert_eq!(compare(&a, &b, true).unwrap(), Delta::default());
        b[0] = 0xc0de;
        b[1] = 0xdead;
        assert_eq!(compare(&a, &b, true).unwrap().missing, 2);
        assert!(compare(&a, &b[..4912], false).is_err());
    }

    #[test]
    fn reject_incomplete_calibration() {
        assert!(Profile::parse(&[]).is_err());
        let mut data = Calibration {
            metadata: Some(Metadata {
                panel: "sdc-s6e3hc4".into(),
            }),
            ..Default::default()
        };
        let mut dqe = Dqe {
            ctrl: Some(Control::default()),
            ..Default::default()
        };
        let rgb = |n| {
            let v = || Some(Vector { d: vec![4096; n] });
            Rgb {
                r: v(),
                g: v(),
                b: v(),
            }
        };
        dqe.cgcs.insert("test".into(), rgb(4913));
        dqe.regammas.insert("test".into(), rgb(65));
        data.dqes.insert("BM_NOMINAL".into(), dqe);
        assert_eq!(
            Profile::parse(&data.encode_to_vec()).unwrap().tables.len(),
            2
        );
        data.dqes
            .get_mut("BM_NOMINAL")
            .unwrap()
            .regammas
            .insert("test".into(), rgb(64));
        assert!(Profile::parse(&data.encode_to_vec()).is_err());
    }
}
