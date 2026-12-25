//! The line protocol of the bridge in the chroot, which speaks to Google's programs. One line each way, one operation at a time.
use std::io::{Error, ErrorKind, Read, Result, Write};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::Duration;

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Said {
    Ready,
    /// A finger rests on the sensor, or has left it.
    Down,
    Up,
    /// A picture. Good ones are followed by a result, the others were partial, dirty or too short.
    Picture { good: bool },
    /// Enrolling: touches that are left.
    Left(u32),
    Enrolled(i32),
    Match,
    NoMatch,
    /// The sensor's application counts misses too.
    Locked,
    List(Vec<i32>),
    Deleted,
    Done,
    /// 5 is the answer to a cancel.
    Failed(i32),
    Other,
}

pub fn parse(line: &str) -> Said {
    let mut words = line.split_whitespace();
    let word = words.next().unwrap_or_default();
    let numbers: Vec<i32> = words.map_while(|w| w.parse().ok()).collect();
    match (word, &numbers[..]) {
        ("READY", _) => Said::Ready,
        ("FINGER", _) if line.ends_with("DOWN") => Said::Down,
        ("FINGER", _) if line.ends_with("UP") => Said::Up,
        ("ACQUIRED", [code, ..]) => Said::Picture { good: *code == 1 },
        ("PROGRESS", [_, left]) => Said::Left((*left).max(0) as u32),
        ("ENROLLED", [id]) => Said::Enrolled(*id),
        ("MATCH", _) => Said::Match,
        ("NOMATCH", _) => Said::NoMatch,
        ("LOCKOUT", _) => Said::Locked,
        ("LIST", ids) => Said::List(ids.to_vec()),
        ("DELETED", _) => Said::Deleted,
        ("OK", _) => Said::Done,
        ("ERROR", code) => Said::Failed(code.first().copied().unwrap_or(-1)),
        _ => Said::Other,
    }
}

pub struct Bridge {
    socket: UnixStream,
    buffer: Vec<u8>,
}

impl Bridge {
    pub fn connect(path: &Path) -> Result<Self> {
        let socket = UnixStream::connect(path)?;
        socket.set_write_timeout(Some(Duration::from_secs(2)))?;
        let mut bridge = Self { socket, buffer: Vec::new() };
        match bridge.wait(Duration::from_secs(5))? {
            Said::Ready => Ok(bridge),
            other => Err(Error::other(format!("the bridge greets with {other:?}"))),
        }
    }

    pub fn fd(&self) -> RawFd {
        self.socket.as_raw_fd()
    }

    pub fn ask(&mut self, command: &str) -> Result<()> {
        writeln!(self.socket, "{command}")
    }

    /// A line that has arrived already.
    pub fn next(&mut self) -> Option<Said> {
        let end = self.buffer.iter().position(|b| *b == b'\n')?;
        let line: Vec<u8> = self.buffer.drain(..=end).collect();
        Some(parse(String::from_utf8_lossy(&line).trim()))
    }

    /// Reads what there is; waits if there is nothing.
    pub fn fill(&mut self) -> Result<()> {
        let mut chunk = [0; 512];
        match self.socket.read(&mut chunk)? {
            0 => Err(ErrorKind::UnexpectedEof.into()),
            n => {
                self.buffer.extend_from_slice(&chunk[..n]);
                Ok(())
            }
        }
    }

    pub fn wait(&mut self, patience: Duration) -> Result<Said> {
        self.socket.set_read_timeout(Some(patience))?;
        loop {
            if let Some(said) = self.next() {
                return Ok(said);
            }
            self.fill()?;
        }
    }

    /// A command that ends with one of `ends`.
    pub fn finish(&mut self, command: &str, ends: fn(&Said) -> bool) -> Result<Said> {
        self.ask(command)?;
        loop {
            match self.wait(Duration::from_secs(5))? {
                said if ends(&said) => return Ok(said),
                Said::Failed(code) => return Err(Error::other(format!("{command}: error {code}"))),
                _ => {}
            }
        }
    }
}

#[test]
fn the_lines_of_the_bridge() {
    for (line, said) in [
        ("READY 717 2360 121", Said::Ready),
        ("FINGER DOWN", Said::Down),
        ("FINGER UP", Said::Up),
        ("FINGER NEEDED", Said::Other),
        ("ACQUIRED 1 0", Said::Picture { good: true }),
        ("ACQUIRED 2 0", Said::Picture { good: false }),
        ("PROGRESS 803651138 34", Said::Left(34)),
        ("ENROLLED -7", Said::Enrolled(-7)),
        ("MATCH 803651138", Said::Match),
        ("NOMATCH", Said::NoMatch),
        ("LOCKOUT -1", Said::Locked),
        ("LIST", Said::List(vec![])),
        ("LIST 1 -2", Said::List(vec![1, -2])),
        ("DELETED 1", Said::Deleted),
        ("OK", Said::Done),
        ("ERROR 5", Said::Failed(5)),
        ("ERROR", Said::Failed(-1)),
        ("", Said::Other),
    ] {
        assert_eq!(parse(line), said, "{line}");
    }
}
