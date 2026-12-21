//! `/dev/bigocean` (bring-up driver) and dma-buf buffers.
use crate::regs::{Regs, SIZE};
use crate::pdec;
use anyhow::{Context, Result, anyhow, bail};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::fs::File;
use std::io::Error;
use std::path::{Path, PathBuf};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

const fn iowr(ty: u8, nr: u8, size: usize) -> u32 {
    3 << 30 | (size as u32) << 16 | (ty as u32) << 8 | nr as u32
}

#[repr(C)]
struct HeapAlloc {
    len: u64,
    fd: u32,
    fd_flags: u32,
    heap_flags: u64,
}
#[repr(C)]
struct IocRegs {
    regs: u64,
    size: u32,
    pad: u32,
}
#[repr(C)]
struct IocMap {
    fd: i32,
    iova: u32,
    offset: u32,
    size: u32,
}

fn ioctl<T>(fd: i32, cmd: u32, arg: &mut T) -> Result<(), Error> {
    if unsafe { libc::ioctl(fd, cmd as _, arg as *mut T) } < 0 {
        return Err(Error::last_os_error());
    }
    Ok(())
}

enum Kind {
    Real { dev: File, heap: File },
    Mock(Box<RefCell<Mock>>),
}

pub struct Device(Kind);

/// A buffer mapped both here and for the decoder.
pub struct Buffer {
    fd: Option<OwnedFd>,
    ptr: *mut u8,
    pub len: usize,
    pub iova: u32,
}

impl Device {
    pub fn open() -> Result<Self> {
        let open = |p: &str| File::options().read(true).write(true).open(p).context(p.to_owned());
        Ok(Device(Kind::Real { dev: open("/dev/bigocean")?, heap: open("/dev/dma_heap/system")? }))
    }

    /// Instead of running frames, compare them with a stock capture.
    pub fn mock(dir: &Path) -> Result<Self> {
        Ok(Device(Kind::Mock(Box::new(RefCell::new(Mock::new(dir)?)))))
    }

    /// Compare with the jobs the kernel driver's debug build dumped: registers, then its tables.
    pub fn mock_dump(jobs: Vec<u8>) -> Self {
        let m = Mock { dir: PathBuf::new(), log: vec![], pos: 0, frame: 0, stock: BTreeMap::new(), ours: BTreeMap::new(), next: 0x1000_0000, problems: vec![], jobs: Some(jobs) };
        Device(Kind::Mock(Box::new(RefCell::new(m))))
    }

    /// Jobs taken from the dump or capture so far.
    pub fn jobs(&self) -> usize {
        match &self.0 { Kind::Mock(m) => m.borrow().frame, _ => 0 }
    }

    /// Differences found by the mock.
    pub fn problems(&self) -> Vec<String> {
        match &self.0 { Kind::Mock(m) => m.borrow().problems.clone(), _ => vec![] }
    }

    pub fn alloc(&self, len: usize) -> Result<Buffer> {
        let len = len.next_multiple_of(4096);
        let (dev, heap) = match &self.0 {
            Kind::Real { dev, heap } => (dev, heap),
            Kind::Mock(m) => return m.borrow_mut().alloc(len),
        };
        let mut a = HeapAlloc { len: len as u64, fd: 0, fd_flags: (libc::O_RDWR | libc::O_CLOEXEC) as u32, heap_flags: 0 };
        ioctl(heap.as_raw_fd(), iowr(b'H', 0, 24), &mut a).context("dma heap")?;
        let fd = unsafe { OwnedFd::from_raw_fd(a.fd as i32) };
        let mut m = IocMap { fd: a.fd as i32, iova: 0, offset: 0, size: len as u32 };
        ioctl(dev.as_raw_fd(), iowr(b'B', 2, 16), &mut m).context("map")?;
        let ptr = unsafe { libc::mmap(std::ptr::null_mut(), len, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_SHARED, fd.as_raw_fd(), 0) };
        if ptr == libc::MAP_FAILED {
            bail!("mmap: {}", Error::last_os_error());
        }
        Ok(Buffer { fd: Some(fd), ptr: ptr.cast(), len, iova: m.iova })
    }

    pub fn free(&self, b: Buffer) -> Result<()> {
        let Kind::Real { dev, .. } = &self.0 else { return Ok(()) };
        let mut m = IocMap { fd: -1, iova: b.iova, offset: 0, size: 0 };
        const UNMAP: u32 = 1 << 30 | 16 << 16 | (b'B' as u32) << 8 | 3;
        ioctl(dev.as_raw_fd(), UNMAP, &mut m).context("unmap")
    }

    /// Run one frame. The registers are read back in any case; the error is the driver's.
    /// `unused` are the bits without effect, for the mock.
    pub fn run(&self, r: &mut Regs, unused: &Regs) -> Result<(), Error> {
        let dev = match &self.0 {
            Kind::Real { dev, .. } => dev,
            Kind::Mock(m) => return m.borrow_mut().run(r, unused).map_err(Error::other),
        };
        let mut a = IocRegs { regs: r.0.as_mut_ptr() as u64, size: SIZE as u32, pad: 0 };
        ioctl(dev.as_raw_fd(), iowr(b'B', 0, 16), &mut a)
    }
}

impl Buffer {
    fn sync(&self, flags: u64) {
        let Some(fd) = &self.fd else { return };
        let mut f = flags;
        // DMA_BUF_IOCTL_SYNC
        ioctl(fd.as_raw_fd(), 1 << 30 | 8 << 16 | (b'b' as u32) << 8, &mut f).expect("dma-buf sync");
    }

    pub fn write(&mut self, f: impl FnOnce(&mut [u8])) {
        self.sync(3); // START | RW
        f(unsafe { std::slice::from_raw_parts_mut(self.ptr, self.len) });
        self.sync(4 | 3);
    }

    pub fn read<T>(&self, f: impl FnOnce(&[u8]) -> T) -> T {
        self.sync(1);
        let r = f(unsafe { std::slice::from_raw_parts(self.ptr, self.len) });
        self.sync(4 | 1);
        r
    }
}

impl Drop for Buffer {
    fn drop(&mut self) {
        unsafe { libc::munmap(self.ptr.cast(), self.len) };
    }
}

/// A stock capture (`log.jsonl` and the dumps it names) in place of the hardware.
struct Mock {
    dir: PathBuf,
    log: Vec<serde_json::Value>,
    pos: usize,
    frame: usize,
    /// Captured memory by bus address, and ours
    stock: BTreeMap<u32, Vec<u8>>,
    ours: BTreeMap<u32, (usize, usize)>,
    next: u32,
    problems: Vec<String>,
    jobs: Option<Vec<u8>>,
}

/// Size of the kernel driver's tables in a dump
const JOB_TABLES: usize = 0xa000;

impl Mock {
    fn new(dir: &Path) -> Result<Self> {
        let log = std::fs::read_to_string(dir.join("log.jsonl"))?.lines().map(serde_json::from_str).collect::<Result<_, _>>()?;
        Ok(Mock { dir: dir.into(), log, pos: 0, frame: 0, stock: BTreeMap::new(), ours: BTreeMap::new(), next: 0x1000_0000, problems: vec![], jobs: None })
    }

    fn alloc(&mut self, len: usize) -> Result<Buffer> {
        let ptr = unsafe { libc::mmap(std::ptr::null_mut(), len, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANONYMOUS, -1, 0) };
        if ptr == libc::MAP_FAILED { bail!("mmap"); }
        let iova = self.next;
        self.next += len as u32 + 0x10000;
        self.ours.insert(iova, (ptr as usize, len));
        Ok(Buffer { fd: None, ptr: ptr.cast(), len, iova })
    }

    fn stock_at(&self, a: u32, len: usize) -> Option<&[u8]> {
        let (b, d) = self.stock.range(..=a).next_back()?;
        d.get((a - b) as usize..)?.get(..len)
    }

    fn ours_at(&mut self, a: u32, len: usize) -> Option<&mut [u8]> {
        let (b, &(p, n)) = self.ours.range(..=a).next_back()?;
        let o = (a - b) as usize;
        if o + len > n { return None; }
        Some(unsafe { std::slice::from_raw_parts_mut((p + o) as *mut u8, len) })
    }

    /// The next register dump; buffer dumps on the way are loaded.
    fn next(&mut self, when: &str) -> Result<Regs> {
        // Dumps taken before the job follow the register dump.
        let mut regs = None;
        while let Some(j) = self.log.get(self.pos) {
            let is = |t: &str, w: &str| j["t"] == t && j["when"] == w;
            // Events of other threads can come in between.
            if regs.is_some() && j["t"] == "regs" { break; }
            self.pos += 1;
            let file = || std::fs::read(self.dir.join(j["file"].as_str().unwrap_or("")));
            if is("regs", when) { regs = Some(Regs::from_bytes(&file()?)); }
            if j["t"] == "buf" { let d = file()?; self.stock.insert(j["iova"].as_u64().unwrap_or(0) as u32, d); }
        }
        regs.ok_or_else(|| anyhow!("the capture has fewer frames"))
    }

    fn run(&mut self, r: &mut Regs, unused: &Regs) -> Result<()> {
        let n = self.frame;
        let want = match &self.jobs {
            Some(j) => {
                let e = j.get(n * (SIZE + JOB_TABLES)..(n + 1) * (SIZE + JOB_TABLES)).ok_or_else(|| anyhow!("the dump has fewer jobs"))?;
                let w = Regs::from_bytes(&e[..SIZE]);
                self.stock = BTreeMap::from([(w.0[0xf4 / 4], e[SIZE..].to_vec())]);
                w
            }
            None => self.next("pre")?,
        };
        self.frame += 1;
        let mut bad = vec![];
        for a in (0x28..0x26c).step_by(4) {
            // The vendor's software leaves old addresses there when they are not used.
            let old = [0x220, 0x224, 0x228, 0x22c, 0x230, 0x234].contains(&a);
            let (x, y) = (want.0[a / 4] != 0, r.0[a / 4] != 0);
            if x != y && !(x && old) { bad.push(format!("address {a:03x} stock {x} ours {y}")); }
            if y && a % 8 == 4 && self.ours_at(r.0[a / 4], 32).is_none() { bad.push(format!("address {a:03x} outside")); }
        }
        for a in [0x330, 0x334] { if want.0[a / 4] != r.0[a / 4] { bad.push(format!("modes {a:03x} {:x} {:x}", want.0[a / 4], r.0[a / 4])); } }
        if self.jobs.is_some() {
            for a in (0..SIZE).step_by(4).filter(|a| !(0x28..0x26c).contains(a) && *a != 0x384) {
                let d = (want.0[a / 4] ^ r.0[a / 4]) & !unused.0[a / 4];
                if d != 0 { bad.push(format!("register {a:03x} kernel {:08x} ours {:08x}", want.0[a / 4], r.0[a / 4])); }
            }
        }
        let dump = self.jobs.is_some();
        let mut cmp = |s: &mut Self, name: &str, reg: usize, off: u32, off2: u32, len: usize| {
            let (x, y) = (want.0[reg / 4], r.0[reg / 4]);
            if x == 0 || y == 0 { return; }
            let a = s.stock_at(x + off, len).map(<[u8]>::to_vec);
            let b = s.ours_at(y + off2, len).map(|b| b.to_vec());
            match (a, b) {
                (Some(mut a), Some(mut b)) => {
                    if name == "descriptor" {
                        for d in [&mut a, &mut b] {
                            for i in 0..pdec::ADDRS { pdec::set(d, pdec::addr_bit(i), 32, 0); }
                            // References of other sizes keep stale data in the vendor's image.
                        }
                    }
                    let k: Vec<_> = (0..len).filter(|&i| a[i] != b[i]).collect();
                    if !k.is_empty() { bad.push(format!("{name}: {} of {len} bytes differ, first {:#x}: {:02x} {:02x}", k.len(), k[0], a[k[0]], b[k[0]])); }
                }
                (a, b) => bad.push(format!("{name}: stock {} ours {}", a.is_some(), b.is_some())),
            }
        };
        cmp(self, "probabilities", 0xf4, 0, 0, crate::probs::SIZE);
        cmp(self, "motion", 0x164, 0, 0, if want.0[0x74 / 4] != 0 { 224 } else { 0 });
        cmp(self, "grain", 0x21c, 0, 0, crate::grain::SIZE);
        cmp(self, "descriptor", 0x1b4, 0, 0, pdec::SIZE);
        let (p, q) = (want.0[0x384 / 4], r.0[0x384 / 4]);
        let first = |s: &mut Self, r: &Regs, ours: bool| -> u32 {
            let t = r.0[0x134 / 4] + 0x100;
            let b = if ours { s.ours_at(t, 4).map(|b| b.to_vec()) } else { s.stock_at(t, 4).map(<[u8]>::to_vec) };
            b.map_or(0, |b| u32::from_le_bytes(b.try_into().unwrap()))
        };
        let (f, g) = (first(self, &want, false), first(self, r, true));
        let size = |v: u32, t: u32| (v >> 7).wrapping_sub(v >> 2 & 31).wrapping_sub(t) as usize;
        if !dump { cmp(self, "stream", 0x3c, (p >> 2 & 31) + f, (q >> 2 & 31) + g, size(p, f).min(size(q, g))); }
        cmp(self, "tiles", 0x134, 0x100, 0x100, if dump { 8 } else { 0 });
        // Columns and rows of each tile, in superblocks
        let tiles = r.get(0x3c8, 24, 7) * r.get(0x3c8, 31, 7);
        cmp(self, "tile sizes", 0x134, 0, 0, 2 * tiles as usize);
        if size(p, f) != size(q, g) { bad.push(format!("stream size {} {}", size(p, f), size(q, g))); }
        self.problems.extend(bad.into_iter().map(|b| format!("frame {n}: {b}")));

        if dump {
            // No hardware on either side: the counters and probabilities read back are zero.
            *r = Regs::default();
            return Ok(());
        }
        let post = self.next("post")?;
        if let Some(d) = self.stock_at(post.0[0xfc / 4], crate::probs::SIZE).map(<[u8]>::to_vec) {
            if let Some(o) = self.ours_at(r.0[0xfc / 4], d.len()) { o.copy_from_slice(&d); }
        }
        for a in (0..SIZE).step_by(4) { if !(0x28..0x26c).contains(&a) { r.0[a / 4] = post.0[a / 4]; } }
        Ok(())
    }
}
