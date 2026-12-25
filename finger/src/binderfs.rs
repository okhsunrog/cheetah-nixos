//! Binder devices in a new binderfs. Our kernel makes none by itself (CONFIG_ANDROID_BINDER_DEVICES is empty).
use std::fs::File;
use std::io::{Error, Result};
use std::os::fd::AsRawFd;
use std::path::Path;

/// struct binderfs_device (linux/android/binderfs.h)
#[repr(C)]
struct Device {
    name: [u8; 256],
    major: u32,
    minor: u32,
}

/// _IOWR('b', 1, struct binderfs_device)
const BINDER_CTL_ADD: libc::Ioctl = (3 << 30 | (size_of::<Device>() as u32) << 16 | (b'b' as u32) << 8 | 1) as libc::Ioctl;

pub fn add(directory: &Path, name: &str) -> Result<()> {
    if name.is_empty() || name.len() > 255 {
        return Err(Error::other("a binder device has no such name"));
    }
    let mut device = Device { name: [0; 256], major: 0, minor: 0 };
    device.name[..name.len()].copy_from_slice(name.as_bytes());
    let control = File::open(directory.join("binder-control"))?;
    // SAFETY: the kernel reads and writes one struct of this size.
    match unsafe { libc::ioctl(control.as_raw_fd(), BINDER_CTL_ADD, &mut device) } {
        0 => Ok(()),
        _ => Err(Error::last_os_error()),
    }
}

#[test]
fn the_request_is_the_kernels() {
    assert_eq!(BINDER_CTL_ADD as u32, 0xc108_6201);
}
