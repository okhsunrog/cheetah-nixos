//! The kernel's side: fscrypt's v2 policies and master keys
//! (include/uapi/linux/fscrypt.h).

use std::fs::File;
use std::io::{Error, ErrorKind};
use std::os::fd::AsRawFd;
use std::path::Path;

use crate::vault::{Id, Master};

const fn ioc(dir: u64, nr: u64, size: usize) -> u64 {
    dir << 30 | (size as u64) << 16 | (b'f' as u64) << 8 | nr
}

const BY_IDENTIFIER: u32 = 2;

#[repr(C)]
struct Specifier {
    kind: u32,
    reserved: u32,
    identifier: [u8; 16],
    rest: [u8; 16],
}

impl Specifier {
    fn new(id: &Id) -> Self {
        Self {
            kind: BY_IDENTIFIER,
            reserved: 0,
            identifier: id.0,
            rest: [0; 16],
        }
    }
}

/// struct fscrypt_add_key_arg with the key behind it
#[repr(C)]
struct AddKey {
    spec: Specifier,
    raw_size: u32,
    key_id: u32,
    reserved: [u32; 8],
    raw: [u8; 64],
}

#[repr(C)]
struct RemoveKey {
    spec: Specifier,
    status: u32,
    reserved: [u32; 5],
}

#[repr(C)]
struct KeyStatus {
    spec: Specifier,
    reserved: [u32; 6],
    status: u32,
    flags: u32,
    users: u32,
    out: [u32; 13],
}

/// struct fscrypt_policy_v2
#[repr(C)]
struct Policy {
    version: u8,
    contents: u8,
    names: u8,
    flags: u8,
    data_unit: u8,
    reserved: [u8; 3],
    identifier: [u8; 16],
}

const ADD_KEY: u64 = ioc(3, 23, 80);
const REMOVE_KEY: u64 = ioc(3, 24, size_of::<RemoveKey>());
const KEY_STATUS: u64 = ioc(3, 26, size_of::<KeyStatus>());
/// Defined with the 12-byte v1 policy; the kernel looks at the version.
const SET_POLICY: u64 = ioc(2, 19, 12);

fn call<T>(path: &Path, request: u64, arg: &mut T) -> Result<(), Error> {
    let f = File::open(path)?;
    // SAFETY: arg is the structure the request takes, checked by size below.
    match unsafe { libc::ioctl(f.as_raw_fd(), request as _, arg as *mut T) } {
        0 => Ok(()),
        _ => Err(Error::last_os_error()),
    }
}

/// Opens every directory of the file system at `mount` that has this key.
pub fn add(mount: &Path, master: &Master, id: &Id) -> Result<(), String> {
    let mut arg = AddKey {
        spec: Specifier {
            identifier: [0; 16],
            ..Specifier::new(id)
        },
        raw_size: 64,
        key_id: 0,
        reserved: [0; 8],
        raw: master.0,
    };
    let r = call(mount, ADD_KEY, &mut arg);
    zeroize::Zeroize::zeroize(&mut arg.raw);
    r.map_err(|e| format!("{}: adding the key: {e}", mount.display()))?;
    if arg.spec.identifier != id.0 {
        return Err("the kernel names this key differently".into());
    }
    Ok(())
}

/// Takes the key away again. Files still open keep it: false then.
pub fn remove(mount: &Path, id: &Id) -> Result<bool, String> {
    let mut arg = RemoveKey {
        spec: Specifier::new(id),
        status: 0,
        reserved: [0; 5],
    };
    call(mount, REMOVE_KEY, &mut arg)
        .map_err(|e| format!("{}: removing the key: {e}", mount.display()))?;
    Ok(arg.status & 1 == 0) // FSCRYPT_KEY_REMOVAL_STATUS_FLAG_FILES_BUSY
}

pub fn present(mount: &Path, id: &Id) -> Result<bool, String> {
    let mut arg = KeyStatus {
        spec: Specifier::new(id),
        reserved: [0; 6],
        status: 0,
        flags: 0,
        users: 0,
        out: [0; 13],
    };
    call(mount, KEY_STATUS, &mut arg).map_err(|e| format!("{}: {e}", mount.display()))?;
    Ok(arg.status == 2) // FSCRYPT_KEY_STATUS_PRESENT
}

/// Everything put into `dir`, which must be empty, is encrypted from now on:
/// contents with AES-256-XTS, names with AES-256-CTS padded to 32 bytes.
pub fn protect(dir: &Path, id: &Id) -> Result<(), String> {
    let mut p = Policy {
        version: 2,
        contents: 1,
        names: 4,
        flags: 3,
        data_unit: 0,
        reserved: [0; 3],
        identifier: id.0,
    };
    call(dir, SET_POLICY, &mut p).map_err(|e| {
        let why = match e.kind() {
            ErrorKind::DirectoryNotEmpty => "the directory is not empty".into(),
            ErrorKind::AlreadyExists => "it is encrypted with another key".into(),
            _ => e.to_string(),
        };
        format!("{}: {why}", dir.display())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn structures_have_the_kernels_sizes() {
        assert_eq!(size_of::<Specifier>(), 40);
        assert_eq!(size_of::<AddKey>(), 80 + 64);
        assert_eq!(size_of::<RemoveKey>(), 64);
        assert_eq!(size_of::<KeyStatus>(), 128);
        assert_eq!(size_of::<Policy>(), 24);
        assert_eq!(ADD_KEY, 0xc050_6617);
        assert_eq!(SET_POLICY, 0x800c_6613);
    }
}
