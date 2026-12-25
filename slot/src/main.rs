//! cheetah-slot: which of the phone's two systems starts next (docs/two-systems.md).
//!
//! The choice is in two places. The bootloader reads `devinfo`, but which copy of the bootloader the processor loads is an
//! attribute of the flash. With only the first of them changed the present bootloader starts again and changes it back.

mod devinfo;
mod ufs;

use std::fs::{self, File};
use std::io::{Error, Read, Seek, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use devinfo::{DevInfo, SIZE, Slot};

const USAGE: &str = "\
cheetah-slot status           what the bootloader's record and the flash say
cheetah-slot next a|b|other   start that slot from the next restart on; `other` is the one that does not run now";

type Result<T> = std::result::Result<T, String>;

fn context(what: &str) -> impl Fn(Error) -> String + '_ {
    move |e| format!("{what}: {e}")
}

/// Direct reads and writes of the flash need it. Its blocks have this size.
#[repr(align(4096))]
struct Block([u8; 4096]);

fn partition(name: &str) -> Result<PathBuf> {
    let blocks = fs::read_dir("/sys/class/block").map_err(context("/sys/class/block"))?;
    let label = format!("PARTNAME={name}");
    blocks
        .flatten()
        .map(|b| b.path())
        .find(|b| fs::read_to_string(b.join("uevent")).is_ok_and(|u| u.lines().any(|l| l == label)))
        .ok_or_else(|| format!("no partition {name}"))
}

fn node(sysfs: &Path) -> Result<PathBuf> {
    Ok(Path::new("/dev").join(sysfs.file_name().ok_or("a block device without a name")?))
}

/// A block device that takes writes for a moment. The initramfs has made all of its disk read-only.
struct Unlocked(File);

impl Unlocked {
    fn set(file: &File, locked: i32) -> std::io::Result<()> {
        const BLKROSET: libc::Ioctl = 0x125d;
        // SAFETY: the ioctl reads one int.
        match unsafe { libc::ioctl(file.as_raw_fd(), BLKROSET, &locked) } {
            0 => Ok(()),
            _ => Err(Error::last_os_error()),
        }
    }

    fn new(path: &Path) -> Result<Self> {
        let file = File::open(path).map_err(context("open"))?;
        Self::set(&file, 0).map_err(context("allow writing"))?;
        Ok(Self(file))
    }
}

impl Drop for Unlocked {
    fn drop(&mut self) {
        if let Err(e) = Self::set(&self.0, 1) {
            eprintln!("cannot make the partition read-only again: {e}");
        }
    }
}

struct Record {
    disk: PathBuf,
    part: PathBuf,
}

impl Record {
    fn find() -> Result<Self> {
        let sysfs = fs::canonicalize(partition("devinfo")?).map_err(context("devinfo"))?;
        let disk = sysfs.parent().ok_or("devinfo is on no disk")?;
        Ok(Self { disk: node(disk)?, part: node(&sysfs)? })
    }

    fn block(&self) -> Result<Block> {
        let mut block = Block([0; 4096]);
        let mut file = File::options().read(true).custom_flags(libc::O_DIRECT).open(&self.part).map_err(context("devinfo"))?;
        file.read_exact(&mut block.0).map_err(context("read devinfo"))?;
        Ok(block)
    }

    fn read(&self) -> Result<DevInfo> {
        Ok(DevInfo(self.block()?.0[..SIZE].try_into().unwrap()))
    }

    /// Replaces `old`, which must still be there, and reads the result from the flash.
    fn write(&self, old: &DevInfo, new: &DevInfo) -> Result<()> {
        let mut block = self.block()?;
        if block.0[..SIZE] != old.0 {
            return Err("devinfo has changed in the meantime".into());
        }
        block.0[..SIZE].copy_from_slice(&new.0);
        let _disk = Unlocked::new(&self.disk)?;
        let _part = Unlocked::new(&self.part)?;
        let mut options = File::options();
        let mut file = options.write(true).custom_flags(libc::O_DIRECT | libc::O_DSYNC).open(&self.part).map_err(context("devinfo"))?;
        file.rewind().and_then(|()| file.write_all(&block.0)).map_err(context("write devinfo"))?;
        match self.block()?.0 == block.0 {
            true => Ok(()),
            false => Err("devinfo reads back different".into()),
        }
    }
}

/// The slot of the running system, from the bootloader's message to the kernel.
fn running() -> Result<Slot> {
    let config = fs::read_to_string("/proc/bootconfig").map_err(context("/proc/bootconfig"))?;
    let mut lines = config.lines().filter_map(|l| l.split_once(" = "));
    match lines.find(|(key, _)| *key == "androidboot.slot_suffix") {
        Some((_, "\"_a\"")) => Ok(Slot::A),
        Some((_, "\"_b\"")) => Ok(Slot::B),
        _ => Err("the bootloader has not said which slot runs".into()),
    }
}

fn unit() -> Result<Slot> {
    let unit = ufs::boot_unit().map_err(context("the flash"))?;
    Slot::of_unit(unit).ok_or_else(|| format!("the flash has boot unit {unit}"))
}

fn set_unit(slot: Slot) -> Result<()> {
    ufs::set_boot_unit(slot).map_err(context("the flash"))?;
    match unit()? {
        now if now == slot => Ok(()),
        _ => Err("the flash kept the old boot unit".into()),
    }
}

/// Nothing is written unless both places are known and agree, and a kernel lies in the other slot.
fn next(slot: Slot) -> Result<()> {
    let record = Record::find()?;
    let old = record.read()?;
    old.check()?;
    let (active, loaded) = (old.active()?, unit()?);
    if active != loaded {
        return Err(format!("devinfo says slot {}, the flash {}", active.letter(), loaded.letter()));
    }
    if active == slot {
        println!("slot {} starts next already", slot.letter());
        return Ok(());
    }
    for name in ["boot", "vendor_boot"] {
        let mut magic = [0; 8];
        let name = format!("{name}_{}", slot.letter());
        let mut file = File::open(node(&partition(&name)?)?).map_err(context(&name))?;
        file.read_exact(&mut magic).map_err(context(&name))?;
        if &magic != b"ANDROID!" && &magic != b"VNDRBOOT" {
            return Err(format!("{name} has no boot image"));
        }
    }
    let new = old.with_active(slot);
    let done = record.write(&old, &new).and_then(|()| set_unit(slot));
    if let Err(e) = done {
        // Whatever of it was written goes back.
        let unit = set_unit(active);
        let back = record.read().and_then(|now| if now == old { Ok(()) } else { record.write(&now, &old) });
        return Err(format!("{e}. Slot {} stays: flash {unit:?}, devinfo {back:?}", active.letter()));
    }
    println!("slot {} starts next", slot.letter());
    Ok(())
}

fn status() -> Result<()> {
    let info = Record::find()?.read()?;
    let checked = info.check();
    for slot in [Slot::A, Slot::B] {
        let flags = [
            (info.active() == Ok(slot), "active"),
            (info.successful(slot), "has started"),
            (info.unbootable(slot), "unbootable"),
        ];
        let flags: String = flags.into_iter().filter(|f| f.0).map(|f| format!("{}, ", f.1)).collect();
        println!("slot {}: {flags}{} tries left", slot.letter(), info.retries(slot));
    }
    println!("the flash loads the bootloader of slot {}", unit()?.letter());
    checked
}

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let args: Vec<_> = args.iter().map(String::as_str).collect();
    let done = match args[..] {
        ["status"] => status(),
        ["next", "a"] => next(Slot::A),
        ["next", "b"] => next(Slot::B),
        ["next", "other"] => running().and_then(|slot| next(slot.other())),
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    match done {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("cheetah-slot: {e}");
            ExitCode::FAILURE
        }
    }
}
