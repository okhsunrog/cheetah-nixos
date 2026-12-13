//! Summarize the S6E3HC4 command and DECON history without probing the panel.
use anyhow::{Context, Result, bail, ensure};
use std::io::Write;

struct Event<'a> {
    ns: u64,
    name: &'a str,
    value: i64,
    tx: Option<&'a str>,
    duration_us: Option<u32>,
}

impl<'a> Event<'a> {
    fn parse(line: &'a str) -> Result<Self> {
        let fields: Vec<_> = line.split_whitespace().collect();
        let (ns, name, value, tx, duration_us) = match *fields.as_slice() {
            [ns, "tx", value, duration, data] => {
                ensure!(
                    data == "pps"
                        || ((2..=12).contains(&data.len())
                            && data.len().is_multiple_of(2)
                            && data.bytes().all(|c| c.is_ascii_hexdigit())),
                    "invalid DCS prefix"
                );
                (ns, "tx", value, Some(data), Some(duration.parse()?))
            }
            [ns, name, value] if name != "tx" => (ns, name, value, None, None),
            _ => bail!("invalid wake event"),
        };
        let value = match value.strip_prefix("0x") {
            Some(hex) => i64::from(u32::from_str_radix(hex, 16)?),
            None => value.parse()?,
        };
        Ok(Self {
            ns: ns.parse()?,
            name,
            value,
            tx,
            duration_us,
        })
    }
}

fn delta(a: Option<&Event>, b: Option<&Event>) -> String {
    match a.zip(b).and_then(|(a, b)| b.ns.checked_sub(a.ns)) {
        Some(ns) => format!("{:.3}", ns as f64 / 1e6),
        None => "-".into(),
    }
}

fn summary(header: &str, events: &[Event], out: &mut impl Write) -> Result<()> {
    let parts: Vec<_> = header.split_whitespace().collect();
    let &["cycle", id, "dropped", dropped] = parts.as_slice() else {
        bail!("invalid cycle header");
    };
    let id = id.parse::<u64>()?;
    let dropped = dropped.parse::<u32>()?;
    let marker = |name: &str| events.iter().find(|e| e.name == name);
    let command = |cmd: &str| events.iter().find(|e| e.tx == Some(cmd) && e.value > 0);
    let offs = events.iter().filter(|e| e.tx == Some("28") && e.value > 0);
    let first_off = offs.clone().next();
    let last_off = offs.clone().next_back();
    let off = offs.count();
    // A cold init issues additional frequency updates after Sleep Out.
    let pre_off_update = first_off.and_then(|end| {
        events.iter().rev().find(|e| {
            e.ns < end.ns && e.value > 0 && e.tx.is_some_and(|tx| tx.eq_ignore_ascii_case("f70f"))
        })
    });
    let te_wait = marker("sleep_te_wait");
    let te_result = marker("sleep_te_edge");
    let te_edge = te_result.filter(|e| e.value == 0);
    let on = command("29");
    let sleep_in = command("10");
    let last_amp = events
        .iter()
        .rev()
        .find(|e| e.tx == Some("f450") && e.value > 0);
    let dbv = events
        .iter()
        .find(|e| e.value > 0 && e.tx.is_some_and(|s| s.starts_with("51") && s.len() == 6));
    let brightness = match dbv.and_then(|e| e.tx) {
        Some(data) => u16::from_str_radix(&data[2..], 16)?.to_string(),
        None => "-".into(),
    };
    let first = |name: &str, after: Option<&Event>| {
        after.and_then(|start| events.iter().find(|e| e.name == name && e.ns >= start.ns))
    };
    let black = marker("black");
    let wait = marker("black_wait");
    let black_done = first("frame_done", black).filter(|done| wait.is_none_or(|w| done.ns <= w.ns));
    let plane = marker("plane");
    let plane_done = first("frame_done", plane);
    let mut issues = Vec::new();
    if dropped > 0 {
        issues.push("truncated".into());
    }
    if te_wait.is_some() && te_result.is_none() {
        issues.push("missing=sleep_te_edge".into());
    }
    if off != 1 {
        issues.push(format!("display_off_count={off}"));
    }
    for event in events
        .iter()
        .filter(|e| e.value < 0 || e.name == "flip_timeout")
    {
        issues.push(format!(
            "{}={}",
            event.tx.unwrap_or(event.name),
            event.value
        ));
    }
    for (name, event) in [
        ("sleep_in", sleep_in),
        ("sleep_out", command("11")),
        ("black_request", marker("black_request")),
        ("black_done", black_done),
        ("black_wait", wait),
        ("display_on", on),
        ("dbv", dbv),
        ("enable_end", marker("enable_end")),
        ("plane_latch", first("latch", plane)),
        ("plane_done", plane_done),
    ] {
        if event.is_none() {
            issues.push(format!("missing={name}"));
        }
    }
    if let Some(latch) = first("latch", plane)
        && latch.value != 0
    {
        issues.push("late_plane_latch".into());
    }
    if let Some((a, b)) = on.zip(dbv)
        && b.ns < a.ns
    {
        issues.push("dbv_before_on".into());
    }
    let val = |key| {
        marker(key)
            .map(|e| e.value.to_string())
            .unwrap_or_else(|| "-".into())
    };
    writeln!(
        out,
        "cycle {id} dbv={brightness} plane_hz={} dropped={dropped} tx35_us={}",
        val("plane_hz"),
        command("35")
            .and_then(|e| e.duration_us)
            .map(|v| v.to_string())
            .unwrap_or_else(|| "-".into())
    )?;
    writeln!(
        out,
        "  off_count={off} ms: last_28_to_10={} amp_off_to_10={} te_wait={} edge_to_10={}",
        delta(last_off, sleep_in),
        delta(last_amp, sleep_in),
        delta(te_wait, te_result),
        delta(te_edge, sleep_in),
    )?;
    writeln!(
        out,
        "  ms: pre_off_f7_to_28={} 11_to_29={}",
        delta(pre_off_update, first_off),
        delta(command("11"), on),
    )?;
    writeln!(
        out,
        "  ms: sleep={} prepare_to_11={} 11_to_black={} black_to_start={} black_to_done={} done_to_29={} 29_to_51={} 51_to_plane_done={}",
        delta(marker("sleep_end"), marker("prepare_begin")),
        delta(marker("prepare_begin"), command("11")),
        delta(command("11"), marker("black_request")),
        delta(
            marker("black_request"),
            first("frame_start", black).filter(|start| wait.is_none_or(|w| start.ns <= w.ns))
        ),
        delta(marker("black_request"), black_done),
        delta(black_done, on),
        delta(on, dbv),
        delta(dbv, plane_done)
    )?;
    if !issues.is_empty() {
        writeln!(out, "  observations: {}", issues.join(" "))?;
    }
    Ok(())
}

pub fn report(text: &str, out: &mut impl Write) -> Result<()> {
    let mut header = None;
    let mut events = Vec::new();
    for (n, line) in text.lines().enumerate() {
        if line.starts_with('#') || line.is_empty() {
            continue;
        }
        if line.starts_with("cycle ") {
            if let Some(prev) = header.replace(line) {
                summary(prev, &events, out)?;
                events.clear();
            }
        } else {
            ensure!(header.is_some(), "event outside a cycle");
            events.push(Event::parse(line).with_context(|| format!("line {}", n + 1))?);
        }
    }
    match header {
        Some(last) => summary(last, &events, out),
        None => {
            writeln!(out, "no sleep cycles recorded")?;
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn render(raw: &str) -> String {
        let mut out = vec![];
        report(raw, &mut out).unwrap();
        String::from_utf8(out).unwrap()
    }

    #[test]
    fn distinguishes_black_from_plane_and_finds_duplicate_display_off() {
        let out = render(
            "# monotonic_ns event value duration_us dcs_prefix
cycle 7 dropped 0
1000000 sleep_begin 60
1001000 tx 4 2 28
21000000 tx 4 2 28
41010000 tx 4 2 f450
41020000 tx 4 2 10
152000000 sleep_end 0
2252000000 prepare_begin 0
2252010000 tx 132 70 pps
2252090000 tx 4 4 11
2383000000 tx 4 816 35
2384000000 black 60
2384010000 black_request 0x8010003f
2391000000 frame_start 42
2391000000 latch 0
2395010000 frame_done 42
2395020000 black_wait 0
2395050000 tx 4 3 29
2395056000 tx 7 3 510399
2395060000 enable_end 0
2396000000 plane_hz 120
2396200000 plane 0xd010003f
2401000000 latch 1
2408000000 frame_done 43",
        );
        for expected in [
            "cycle 7 dbv=921 plane_hz=120",
            "display_off_count=2",
            "sleep=2100.000",
            "amp_off_to_10=0.010",
            "29_to_51=0.006",
            "black_to_start=6.990",
            "tx35_us=816",
            "black_to_done=11.000",
            "51_to_plane_done=12.944",
            "late_plane_latch",
        ] {
            assert!(out.contains(expected), "{out}");
        }
        assert!(!out.contains("missing="));
    }

    #[test]
    fn pre_off_delay_excludes_init_retries_and_the_second_display_off() {
        let out = render(
            "cycle 1 dropped 0
1000000 tx 4 2 f70f
2000000 tx 4 2 F70F
3000000 tx -110 500 f70f
19000000 tx 4 3 28
43000000 tx 4 3 28
100000000 tx 4 4 11
234000000 tx 4 2 f70f
251000000 tx 4 3 29
cycle 2 dropped 0
300000000 tx 4 3 28
400000000 tx 4 2 f70f",
        );
        assert!(out.contains("pre_off_f7_to_28=17.000 11_to_29=151.000"));
        assert!(out.contains("pre_off_f7_to_28=- 11_to_29=-"));
    }

    #[test]
    fn failure_or_partial_cycle_cannot_borrow_data_from_another_wake() {
        let out = render(
            "cycle 8 dropped 2
100 tx -110 80000 510399
101 black_wait -110
102 plane 0xd010003f
103 frame_done 1
cycle 9 dropped 0
110 sleep_begin 60
120 tx 7 3 51036a",
        );
        assert!(out.contains("cycle 8 dbv=-"));
        assert!(out.contains("510399=-110"));
        assert!(out.contains("truncated"));
        assert!(out.contains("black_wait=-110"));
        assert!(out.contains("missing=black_done"));
        assert!(out.contains("cycle 9 dbv=874"));
        assert!(out.contains("missing=plane_done"));
    }

    #[test]
    fn te_wait_distinguishes_edge_timeout_and_legacy_cycles() {
        let out = render(
            "cycle 1 dropped 0
10 tx 4 2 28
20000000 sleep_te_wait 0
23000000 sleep_te_edge 0
31820000 tx 4 2 10
cycle 2 dropped 0
40000000 sleep_te_wait 0
60000000 sleep_te_edge -110
60001000 tx 4 2 10
cycle 3 dropped 0
70000000 tx 4 2 10
cycle 4 dropped 0
80000000 sleep_te_wait 0",
        );
        assert!(out.contains("off_count=1 ms:"));
        assert!(out.contains("te_wait=3.000 edge_to_10=8.820"));
        assert!(out.contains("te_wait=20.000 edge_to_10=-"));
        assert!(out.contains("sleep_te_edge=-110"));
        assert!(out.contains("te_wait=- edge_to_10=-"));
        assert!(out.contains("missing=sleep_te_edge"));
    }

    #[test]
    fn rejects_damaged_command_lines() {
        for raw in [
            "1 tx 4 1 11",
            "cycle 1 dropped 0\n1 tx 4",
            "cycle 1 dropped 0\n1 tx 7 4 51039x",
        ] {
            assert!(report(raw, &mut vec![]).is_err());
        }
    }
}
