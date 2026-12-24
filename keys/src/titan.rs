//! Weaver, the Titan M2's application that keeps a value behind a key in each
//! of its slots, through /dev/gsc0 (see docs/encryption.md).

use std::fmt;
use std::fs::OpenOptions;
use std::os::fd::AsRawFd;
use std::time::Duration;

pub const SIZE: usize = 16;

/// Why there is no value.
#[derive(Debug, PartialEq)]
pub enum No {
    /// Another key is in the slot. Before the next one the chip wants a pause.
    Wrong(Duration),
    /// The chip has not looked at the key: the pause is not over.
    Wait(Duration),
    Failed(String),
}

impl fmt::Display for No {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::Wrong(t) => write!(f, "Titan M2: wrong key, wait {} s", seconds(*t)),
            Self::Wait(t) => write!(f, "Titan M2: wait {} s", seconds(*t)),
            Self::Failed(e) => f.write_str(e),
        }
    }
}

impl From<No> for String {
    fn from(no: No) -> Self {
        no.to_string()
    }
}

/// Whole ones, never too few.
pub fn seconds(t: Duration) -> u64 {
    t.as_millis().div_ceil(1000) as u64
}

/// Somewhere to keep a value behind a key.
pub trait Weaver {
    /// The value, for the right key.
    fn read(&self, slot: u32, key: &[u8; SIZE]) -> Result<[u8; SIZE], No>;
    /// What is left of the pause after wrong keys.
    fn pause(&self, slot: u32) -> Result<Duration, String>;
    /// Replaces whatever the slot had.
    fn write(&self, slot: u32, key: &[u8; SIZE], value: &[u8; SIZE]) -> Result<(), String>;
}

pub struct Titan;

const DEVICE: &str = "/dev/gsc0";
const APP: u8 = 0x03;
const WRITE: u16 = 1;
const READ: u16 = 2;
const GET_TIMEOUT: u16 = 5;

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

/// The numbers and byte strings of a message, by field.
fn fields(mut m: &[u8]) -> Option<Vec<(u64, Field<'_>)>> {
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
    let mut all = Vec::new();
    while !m.is_empty() {
        let tag = number(&mut m)?;
        let n = number(&mut m)?;
        let field = match tag & 7 {
            0 => Field::Number(n),
            2 => {
                let (v, rest) = m.split_at_checked(n as usize)?;
                m = rest;
                Field::Bytes(v)
            }
            _ => return None,
        };
        all.push((tag >> 3, field));
    }
    Some(all)
}

enum Field<'a> {
    Number(u64),
    Bytes(&'a [u8]),
}

const NONSENSE: &str = "Titan M2: an answer that makes no sense";

/// ReadResponse: error 1 (0 none, 1 wrong key, 2 throttled), throttle in ms 2
/// or, as 64 bits, 4; value 3.
fn read_response(m: &[u8]) -> Result<[u8; SIZE], No> {
    let bad = || No::Failed(NONSENSE.into());
    let (mut error, mut wait, mut value) = (0, 0, None);
    for (field, v) in fields(m).ok_or_else(bad)? {
        match (field, v) {
            (1, Field::Number(n)) => error = n,
            (2 | 4, Field::Number(n)) => wait = n.max(wait),
            (3, Field::Bytes(v)) => value = Some(v.try_into().map_err(|_| bad())?),
            _ => {}
        }
    }
    let wait = Duration::from_millis(wait);
    match error {
        0 => value.ok_or_else(bad),
        1 => Err(No::Wrong(wait)),
        2 => Err(No::Wait(wait)),
        e => Err(No::Failed(format!("Titan M2: error {e}"))),
    }
}

/// GetTimeoutResponse: error 1, ms 2.
fn timeout_response(m: &[u8]) -> Result<Duration, String> {
    let mut wait = 0;
    for f in fields(m).ok_or(NONSENSE)? {
        match f {
            (1, Field::Number(n)) if n != 0 => return Err(format!("Titan M2: error {n}")),
            (2, Field::Number(n)) => wait = n,
            _ => {}
        }
    }
    Ok(Duration::from_millis(wait))
}

impl Weaver for Titan {
    fn read(&self, slot: u32, key: &[u8; SIZE]) -> Result<[u8; SIZE], No> {
        read_response(&call(READ, &message(slot, &[key])).map_err(No::Failed)?)
    }

    fn pause(&self, slot: u32) -> Result<Duration, String> {
        timeout_response(&call(GET_TIMEOUT, &message(slot, &[]))?)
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
        assert_eq!(read_response(&[8, 1]), Err(No::Wrong(Duration::ZERO)));
        let minute = Duration::from_secs(60);
        assert_eq!(
            read_response(&[8, 2, 0x10, 0xe0, 0xd4, 3]),
            Err(No::Wait(minute))
        );
        assert!(read_response(&[0x1a, 16, 1]).is_err());
        assert!(read_response(&[]).is_err());
        assert_eq!(timeout_response(&[]), Ok(Duration::ZERO));
        assert_eq!(timeout_response(&[0x10, 0xe0, 0xd4, 3]), Ok(minute));
        assert!(timeout_response(&[8, 1]).is_err());
        assert_eq!(seconds(Duration::from_millis(59_001)), 60);
    }
}
