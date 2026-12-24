//! Weaver, the Titan M2's application that keeps a value behind a key in each
//! of its slots, through /dev/gsc0 (see docs/encryption.md).

use std::fs::OpenOptions;
use std::os::fd::AsRawFd;

pub const SIZE: usize = 16;

/// Somewhere to keep a value behind a key.
pub trait Weaver {
    /// The value, for the right key.
    fn read(&self, slot: u32, key: &[u8; SIZE]) -> Result<[u8; SIZE], String>;
    /// Replaces whatever the slot had.
    fn write(&self, slot: u32, key: &[u8; SIZE], value: &[u8; SIZE]) -> Result<(), String>;
}

pub struct Titan;

const DEVICE: &str = "/dev/gsc0";
const APP: u8 = 0x03;
const WRITE: u16 = 1;
const READ: u16 = 2;

/// struct gsc_ioc_nos_call_req, include/uapi/linux/gsc.h
#[repr(C)]
struct Call {
    app: u8,
    reserved: u8,
    method: u16,
    arg_len: u32,
    buf: u64,
    reply_len: u32,
    status: u32,
}

/// _IOW('c', 3, struct gsc_ioc_nos_call_req)
const NOS_CALL: u64 = 1 << 30 | (size_of::<Call>() as u64) << 16 | (b'c' as u64) << 8 | 3;

fn call(method: u16, args: &[u8]) -> Result<Vec<u8>, String> {
    let chip = OpenOptions::new()
        .read(true)
        .write(true)
        .open(DEVICE)
        .map_err(|e| format!("{DEVICE}: {e}"))?;
    let mut buf = [0u8; 64];
    buf[..args.len()].copy_from_slice(args);
    let mut c = Call {
        app: APP,
        reserved: 0,
        method,
        arg_len: args.len() as u32,
        buf: buf.as_mut_ptr() as u64,
        reply_len: buf.len() as u32,
        status: 0,
    };
    // SAFETY: the kernel reads arg_len and writes at most reply_len bytes of
    // buf, which lives here and is longer than both.
    if unsafe { libc::ioctl(chip.as_raw_fd(), NOS_CALL as _, &mut c) } != 0 {
        return Err(format!("Titan M2: {}", std::io::Error::last_os_error()));
    }
    if c.status != 0 {
        return Err(format!("Titan M2: status {:#x}", c.status));
    }
    Ok(buf[..(c.reply_len as usize).min(buf.len())].to_vec())
}

/// Protobuf: the slot as field 1, byte strings as fields 2 and 3. All lengths
/// here fit one byte.
fn message(slot: u32, parts: &[&[u8; SIZE]]) -> Vec<u8> {
    let mut m = Vec::new();
    if slot != 0 {
        m.push(1 << 3);
        varint(slot.into(), &mut m);
    }
    for (i, p) in parts.iter().enumerate() {
        m.extend([(i as u8 + 2) << 3 | 2, SIZE as u8]);
        m.extend_from_slice(*p);
    }
    m
}

fn varint(mut n: u64, out: &mut Vec<u8>) {
    while n > 0x7f {
        out.push(n as u8 | 0x80);
        n >>= 7;
    }
    out.push(n as u8);
}

/// ReadResponse: error 1 (0 none, 1 wrong key, 2 throttled), throttle in ms 2
/// or, as 64 bits, 4; value 3.
fn read_response(mut m: &[u8]) -> Result<[u8; SIZE], String> {
    let bad = || "Titan M2: an answer that makes no sense".to_string();
    let (mut error, mut wait, mut value) = (0, 0, None);
    fn number(m: &mut &[u8]) -> Option<u64> {
        let mut n = 0u64;
        for shift in (0..64).step_by(7) {
            let (&b, rest) = m.split_first()?;
            *m = rest;
            n |= u64::from(b & 0x7f) << shift;
            if b & 0x80 == 0 {
                return Some(n);
            }
        }
        None
    }
    while !m.is_empty() {
        let tag = number(&mut m).ok_or_else(bad)?;
        let n = number(&mut m).ok_or_else(bad)?;
        match (tag >> 3, tag & 7) {
            (1, 0) => error = n,
            (2 | 4, 0) => wait = n.max(wait),
            (_, 0) => {}
            (field, 2) => {
                let (v, rest) = m.split_at_checked(n as usize).ok_or_else(bad)?;
                m = rest;
                if field == 3 {
                    value = Some(v.try_into().map_err(|_| bad())?);
                }
            }
            _ => return Err(bad()),
        }
    }
    match error {
        0 => value.ok_or_else(bad),
        1 => Err(format!(
            "Titan M2: wrong key, wait {} s",
            wait.div_ceil(1000)
        )),
        2 => Err(format!("Titan M2: wait {} s", wait.div_ceil(1000))),
        e => Err(format!("Titan M2: error {e}")),
    }
}

impl Weaver for Titan {
    fn read(&self, slot: u32, key: &[u8; SIZE]) -> Result<[u8; SIZE], String> {
        read_response(&call(READ, &message(slot, &[key]))?)
    }

    fn write(&self, slot: u32, key: &[u8; SIZE], value: &[u8; SIZE]) -> Result<(), String> {
        call(WRITE, &message(slot, &[key, value])).map(|_| ())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asks_as_the_tool_does() {
        // tools/titan.py, tried on the chip, makes the same bytes.
        let m = message(63, &[&[7; 16], &[9; 16]]);
        assert_eq!(m[..4], [0x08, 63, 0x12, 16]);
        assert_eq!(m[20..22], [0x1a, 16]);
        assert_eq!(m.len(), 38);
        assert_eq!(message(0, &[&[7; 16]])[..2], [0x12, 16]);
        assert_eq!(NOS_CALL, 0x4018_6303);
    }

    #[test]
    fn reads_the_answers() {
        let mut ok = vec![0x1a, 16];
        ok.extend([5; 16]);
        assert_eq!(read_response(&ok), Ok([5; 16]));
        assert!(read_response(&[8, 1]).unwrap_err().contains("wrong key"));
        // 60000 ms
        let e = read_response(&[8, 2, 0x10, 0xe0, 0xd4, 3]).unwrap_err();
        assert!(e.contains("wait 60 s"), "{e}");
        assert!(read_response(&[0x1a, 16, 1]).is_err());
        assert!(read_response(&[]).is_err());
    }
}
