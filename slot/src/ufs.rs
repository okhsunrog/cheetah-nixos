//! `bBootLunEn`, the attribute of the flash that says from which of its two boot units the processor loads the bootloader.
//! The kernel shows it in sysfs and lets root ask the flash directly through the block SCSI generic device.
use std::fs::File;
use std::io::{Error, Result};
use std::mem::size_of;
use std::os::fd::AsRawFd;

use crate::devinfo::Slot;

const DEVICE: &str = "/dev/bsg/ufs-bsg0";
const SG_IO: libc::Ioctl = 0x2285;
const QUERY_REQUEST: u8 = 0x16;
const QUERY_RESPONSE: u8 = 0x36;
const BOOT_LU_EN: u8 = 0;
/// Query function and opcode.
const READ: (u8, u8) = (0x01, 0x03);
const WRITE: (u8, u8) = (0x81, 0x04);

/// struct sg_io_v4 (linux/bsg.h)
#[repr(C)]
#[derive(Default)]
struct SgIo {
    guard: i32,
    protocol: u32,
    subprotocol: u32,
    request_len: u32,
    request: u64,
    request_tag: u64,
    request_attr: u32,
    request_priority: u32,
    request_extra: u32,
    max_response_len: u32,
    response: u64,
    dout_iovec_count: u32,
    dout_xfer_len: u32,
    din_iovec_count: u32,
    din_xfer_len: u32,
    dout_xferp: u64,
    din_xferp: u64,
    timeout: u32,
    flags: u32,
    usr_ptr: u64,
    spare_in: u32,
    driver_status: u32,
    transport_status: u32,
    device_status: u32,
    retry_delay: u32,
    info: u32,
    duration: u32,
    response_len: u32,
    din_resid: i32,
    dout_resid: i32,
    generated_tag: u64,
    spare_out: u32,
    padding: u32,
}

/// struct ufs_bsg_request and ufs_bsg_reply (scsi/scsi_bsg_ufs.h) with a utp_upiu_query in them: 12 bytes of header, then the query.
const UPIU: usize = 32;
const REQUEST: usize = 4 + UPIU;
const REPLY: usize = 8 + UPIU;

fn request((function, opcode): (u8, u8), value: u32) -> [u8; REQUEST] {
    let mut all = [0; REQUEST];
    all[..4].copy_from_slice(&u32::from(QUERY_REQUEST).to_ne_bytes());
    let upiu = &mut all[4..];
    upiu[0] = QUERY_REQUEST;
    upiu[5] = function;
    upiu[12] = opcode;
    upiu[13] = BOOT_LU_EN;
    upiu[20..24].copy_from_slice(&value.to_be_bytes());
    all
}

/// The value in the answer of the flash.
fn answer(reply: &[u8; REPLY], (_, opcode): (u8, u8)) -> std::result::Result<u32, String> {
    let result = i32::from_ne_bytes(reply[..4].try_into().unwrap());
    let upiu = &reply[8..];
    if result != 0 || upiu[0] & 0x3f != QUERY_RESPONSE || upiu[6] != 0 || upiu[12] != opcode || upiu[13] != BOOT_LU_EN {
        return Err(format!("the flash refused: result {result}, answer {upiu:02x?}"));
    }
    Ok(u32::from_be_bytes(upiu[20..24].try_into().unwrap()))
}

fn ask(kind: (u8, u8), value: u32) -> Result<u32> {
    let device = File::options().read(true).write(true).open(DEVICE)?;
    let request = request(kind, value);
    let mut reply = [0u8; REPLY];
    let mut io = SgIo {
        guard: i32::from(b'Q'),
        subprotocol: 2,
        request_len: REQUEST as u32,
        request: request.as_ptr() as u64,
        max_response_len: REPLY as u32,
        response: reply.as_mut_ptr() as u64,
        timeout: 5000,
        ..Default::default()
    };
    // SAFETY: both buffers outlive the call and have the lengths that are given.
    if unsafe { libc::ioctl(device.as_raw_fd(), SG_IO, &mut io) } != 0 {
        return Err(Error::last_os_error());
    }
    if io.driver_status != 0 || io.transport_status != 0 || io.device_status != 0 {
        let status = (io.driver_status, io.transport_status, io.device_status);
        return Err(Error::other(format!("the query failed: {status:?}")));
    }
    answer(&reply, kind).map_err(Error::other)
}

pub fn boot_unit() -> Result<u32> {
    ask(READ, 0)
}

pub fn set_boot_unit(slot: Slot) -> Result<()> {
    ask(WRITE, slot.boot_unit()).map(drop)
}

const _: () = assert!(size_of::<SgIo>() == 160);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_query_has_the_layout_of_the_standard() {
        let write = request(WRITE, Slot::A.boot_unit());
        assert_eq!(write[..4], 0x16u32.to_ne_bytes());
        assert_eq!(write[4..16], [0x16, 0, 0, 0, 0, 0x81, 0, 0, 0, 0, 0, 0]);
        assert_eq!(write[16..28], [4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]);
        assert_eq!(write[28..], [0; 8]);
        let read = request(READ, 0);
        assert_eq!((read[9], read[16], read[17], read[27]), (1, 3, 0, 0));
    }

    #[test]
    fn an_answer_counts_only_if_the_flash_agreed() {
        let mut reply = [0; REPLY];
        reply[8] = 0x36;
        reply[20] = 3;
        reply[31] = 2;
        assert_eq!(answer(&reply, READ), Ok(2));
        for (at, value) in [(0, 1), (8, 0x3f), (14, 0xfe), (20, 4), (21, 1)] {
            let mut bad = reply;
            bad[at] = value;
            assert!(answer(&bad, READ).is_err(), "{at}");
        }
    }
}
