//! The lock screen's side: a connection is one request, a line of JSON on standard input, and its answers, a line each. systemd
//! starts one of these for every connection (nix/nixos/finger.nix). The end of the connection ends the search for a finger.
//!
//!     {"do":"status"}                  {"ready":true,"fingers":[12],"pin":null}
//!     {"do":"look"}                    {"finger":"wait","at":[717,2360,121]}, then any of "seen", "again" and "no", and at last
//!                                      "open" or "pin". `at` is the sensor's middle and radius on the upright panel.
//!     {"do":"add","pin":"271828"}      the same "wait", then {"left":38} for each touch and {"added":12}
//!     {"do":"forget","id":12,"pin":"271828"}        {"ok":true}
//!
//! `pin` says why only the PIN opens now: restart, old, tired, broken or nobody. A wrong PIN is {"refused":true}, a failure
//! {"error":"..."}.
use std::io::{BufRead, BufReader, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::bridge::{Bridge, Said};
use crate::rules::{Tries, Uptime, Why, refuse};

#[derive(Deserialize)]
#[serde(tag = "do", rename_all = "lowercase", deny_unknown_fields)]
enum Request {
    Status,
    Look,
    Add { pin: Zeroizing<String> },
    Forget { id: i32, pin: Zeroizing<String> },
}

#[derive(Serialize, PartialEq, Debug)]
#[serde(untagged)]
enum Answer {
    Status { ready: bool, fingers: Vec<i32>, pin: Option<Why> },
    Place { finger: Finger, at: [i32; 3] },
    Look { finger: Finger, #[serde(skip_serializing_if = "Option::is_none")] why: Option<Why> },
    Left { left: u32 },
    Added { added: i32 },
    Ok { ok: bool },
    Refused { refused: bool },
    Error { error: String },
}

#[derive(Serialize, Clone, Copy, PartialEq, Debug)]
#[serde(rename_all = "lowercase")]
enum Finger {
    Wait,
    Seen,
    /// Not enough of it to say anything.
    Again,
    No,
    Open,
    Pin,
}

pub struct Places {
    pub bridge: PathBuf,
    pub pin: PathBuf,
    pub right: PathBuf,
    pub tries: PathBuf,
}

impl Default for Places {
    fn default() -> Self {
        Self {
            bridge: "/run/cheetah-finger-hal/sock/bridge.sock".into(),
            pin: "/run/cheetah-keys/pin.sock".into(),
            // cheetah-keys writes the uptime of the last right PIN there.
            right: "/run/cheetah-keys/right-pin".into(),
            tries: "/run/cheetah-finger/tries".into(),
        }
    }
}

fn uptime() -> Uptime {
    let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: the call writes one timespec.
    unsafe { libc::clock_gettime(libc::CLOCK_BOOTTIME, &mut t) };
    t.tv_sec as Uptime
}

struct Memory<'a> {
    places: &'a Places,
    tries: Tries,
}

impl<'a> Memory<'a> {
    /// Without a readable record nothing has been missed: it is gone with the phone's restart, and then the PIN comes first.
    fn load(places: &'a Places) -> Self {
        let text = std::fs::read_to_string(&places.tries).unwrap_or_default();
        let mut numbers = text.split_whitespace().map_while(|n| n.parse::<u64>().ok());
        let tries = match (numbers.next(), numbers.next()) {
            (Some(since), Some(misses)) => Tries { since, misses: misses as u32 },
            _ => Tries::default(),
        };
        Self { places, tries }
    }

    fn save(&self) -> Result<(), String> {
        let new = self.places.tries.with_extension("new");
        let text = format!("{} {}\n", self.tries.since, self.tries.misses);
        std::fs::write(&new, text)
            .and_then(|()| std::fs::rename(&new, &self.places.tries))
            .map_err(|e| format!("cannot remember the tries: {e}"))
    }

    fn pin(&self) -> Option<Uptime> {
        std::fs::read_to_string(&self.places.right).ok()?.trim().parse().ok()
    }

    fn refuse(&self) -> Option<Why> {
        refuse(uptime(), self.pin(), self.tries)
    }
}

fn bridge(places: &Places) -> Result<Bridge, String> {
    Bridge::connect(&places.bridge).map_err(|e| format!("the sensor's programs: {e}"))
}

fn fingers(bridge: &mut Bridge) -> Result<Vec<i32>, String> {
    match bridge.finish("LIST", |s| matches!(s, Said::List(_))) {
        Ok(Said::List(ids)) => Ok(ids),
        Ok(_) => Ok(vec![]),
        Err(e) => Err(e.to_string()),
    }
}

/// Asks the PIN service. `None`: there is no PIN.
fn right_pin(places: &Places, pin: Option<&str>) -> Result<Option<bool>, String> {
    #[derive(Deserialize)]
    struct Reply {
        ok: bool,
        pin: bool,
        #[serde(default)]
        error: Option<String>,
    }
    let ask = || -> std::io::Result<Reply> {
        let mut socket = UnixStream::connect(&places.pin)?;
        socket.set_read_timeout(Some(Duration::from_secs(10)))?;
        let mut request = Zeroizing::new(String::with_capacity(64));
        match pin {
            // Digits only, so nothing in it can end the string.
            Some(pin) if (1..=12).contains(&pin.len()) && pin.bytes().all(|b| b.is_ascii_digit()) => {
                request.push_str("{\"do\":\"check\",\"pin\":\"");
                request.push_str(pin);
                request.push_str("\"}\n");
            }
            Some(_) => return Err(std::io::Error::other("a PIN has digits only")),
            None => request.push_str("{\"do\":\"status\"}\n"),
        }
        socket.write_all(request.as_bytes())?;
        let mut line = String::new();
        BufReader::new(socket).read_line(&mut line)?;
        Ok(serde_json::from_str(&line)?)
    };
    let reply = ask().map_err(|e| format!("the PIN service: {e}"))?;
    match reply {
        Reply { error: Some(e), .. } => Err(e),
        Reply { pin: false, .. } => Ok(None),
        Reply { ok, .. } => Ok(Some(ok)),
    }
}

fn status(places: &Places) -> Answer {
    let memory = Memory::load(places);
    let known = bridge(places).and_then(|mut b| {
        let ids = fingers(&mut b)?;
        // Fingers are a shortcut for the PIN. They go with it.
        if !ids.is_empty() && right_pin(places, None)?.is_none() {
            forget(&mut b, &ids)?;
            return Ok(vec![]);
        }
        Ok(ids)
    });
    match known {
        Ok(fingers) => {
            let pin = if fingers.is_empty() { Some(Why::Nobody) } else { memory.refuse() };
            Answer::Status { ready: true, fingers, pin }
        }
        Err(e) => {
            eprintln!("{e}");
            Answer::Status { ready: false, fingers: vec![], pin: Some(Why::Broken) }
        }
    }
}

fn forget(bridge: &mut Bridge, ids: &[i32]) -> Result<(), String> {
    for id in ids {
        bridge.finish(&format!("DELETE {id}"), |s| *s == Said::Deleted).map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// Whether anything is there to read on either side. The client says nothing more, so on its side that is the end.
fn wait(bridge: &Bridge, client: i32) -> (bool, bool) {
    let mut fds = [bridge.fd(), client].map(|fd| libc::pollfd { fd, events: libc::POLLIN, revents: 0 });
    // SAFETY: the array has two entries.
    unsafe { libc::poll(fds.as_mut_ptr(), 2, -1) };
    (fds[0].revents != 0, fds[1].revents != 0)
}

/// Runs an operation of the sensor until `heard` ends it, the bridge fails or the client is gone. True if `heard` did.
fn operate(
    bridge: &mut Bridge,
    client: i32,
    command: &str,
    heard: &mut dyn FnMut(Said) -> Result<Next, String>,
) -> Result<bool, String> {
    let broken = |e: std::io::Error| format!("the sensor's programs: {e}");
    bridge.ask(command).map_err(broken)?;
    loop {
        while let Some(said) = bridge.next() {
            match heard(said)? {
                Next::Listen => {}
                Next::Repeat => bridge.ask(command).map_err(broken)?,
                Next::End => return Ok(true),
            }
        }
        let (answer, gone) = wait(bridge, client);
        if gone {
            // The bridge ends the operation when we hang up, too.
            let _ = bridge.ask("CANCEL");
            return Ok(false);
        }
        if answer {
            bridge.fill().map_err(broken)?;
        }
    }
}

enum Next {
    Listen,
    Repeat,
    End,
}

fn look(places: &Places, client: i32, say: &mut dyn FnMut(Answer) -> Result<(), String>) -> Result<(), String> {
    let mut memory = Memory::load(places);
    let finger = |finger| Answer::Look { finger, why: None };
    let only_pin = |why| Answer::Look { finger: Finger::Pin, why: Some(why) };
    let forgiven = memory.pin().is_some_and(|at| memory.tries.pin(at));
    if let Some(why) = memory.refuse() {
        return say(only_pin(why));
    }
    let mut bridge = match bridge(places) {
        Ok(bridge) => bridge,
        Err(e) => {
            eprintln!("{e}");
            return say(only_pin(Why::Broken));
        }
    };
    if fingers(&mut bridge)?.is_empty() {
        return say(only_pin(Why::Nobody));
    }
    if forgiven {
        bridge.finish("RESETLOCKOUT", |s| *s == Said::Done).map_err(|e| e.to_string())?;
        memory.save()?;
    }
    say(Answer::Place { finger: Finger::Wait, at: bridge.place })?;
    operate(&mut bridge, client, "AUTH", &mut |said| {
        match said {
            Said::Down => say(finger(Finger::Seen))?,
            Said::Poor => say(finger(Finger::Again))?,
            Said::Match => {
                memory.tries.right();
                memory.save()?;
                // The PIN may have become too old while we looked.
                say(memory.refuse().map_or(finger(Finger::Open), only_pin))?;
                return Ok(Next::End);
            }
            Said::NoMatch => {
                memory.tries.miss();
                memory.save()?;
                say(finger(Finger::No))?;
                return match memory.refuse() {
                    Some(why) => say(only_pin(why)).map(|()| Next::End),
                    None => Ok(Next::Repeat),
                };
            }
            Said::Locked => return say(only_pin(Why::Tired)).map(|()| Next::End),
            Said::Failed(code) => {
                eprintln!("the sensor gave up: error {code}");
                return say(only_pin(Why::Broken)).map(|()| Next::End);
            }
            _ => {}
        }
        Ok(Next::Listen)
    })
    .map(drop)
}

fn add(places: &Places, client: i32, pin: &str, say: &mut dyn FnMut(Answer) -> Result<(), String>) -> Result<(), String> {
    if right_pin(places, Some(pin))? != Some(true) {
        return say(Answer::Refused { refused: true });
    }
    let mut bridge = bridge(places)?;
    say(Answer::Place { finger: Finger::Wait, at: bridge.place })?;
    operate(&mut bridge, client, "ENROLL", &mut |said| {
        match said {
            Said::Left(left) => say(Answer::Left { left })?,
            Said::Down => say(Answer::Look { finger: Finger::Seen, why: None })?,
            Said::Poor => say(Answer::Look { finger: Finger::Again, why: None })?,
            Said::Enrolled(added) => return say(Answer::Added { added }).map(|()| Next::End),
            Said::Failed(code) => return Err(format!("the finger was not added: error {code}")),
            Said::Locked => return Err("the sensor has locked itself".into()),
            _ => {}
        }
        Ok(Next::Listen)
    })
    .map(drop)
}

fn answer(places: &Places, request: Request, client: i32, say: &mut dyn FnMut(Answer) -> Result<(), String>) -> Result<(), String> {
    match request {
        Request::Status => say(status(places)),
        Request::Look => look(places, client, say),
        Request::Add { pin } => add(places, client, &pin, say),
        Request::Forget { id, pin } => {
            if right_pin(places, Some(&pin))? != Some(true) {
                return say(Answer::Refused { refused: true });
            }
            forget(&mut bridge(places)?, &[id])?;
            say(Answer::Ok { ok: true })
        }
    }
}

/// `say` gets each line without its end.
pub fn answer_line(places: &Places, line: &str, client: i32, say: &mut dyn FnMut(String) -> Result<(), String>) {
    let mut tell = |answer: Answer| say(serde_json::to_string(&answer).map_err(|e| e.to_string())?);
    let done = match serde_json::from_str(line) {
        Ok(request) => answer(places, request, client, &mut tell),
        // Not serde's own words: they may have the PIN in them.
        Err(_) => Err("not a request".into()),
    };
    if let Err(error) = done {
        eprintln!("{error}");
        // The client may be the one that is gone.
        let _ = tell(Answer::Error { error });
    }
}

pub fn serve(places: &Places) -> Result<(), String> {
    let stdin = std::io::stdin();
    let mut line = Zeroizing::new(String::new());
    stdin.lock().take(256).read_line(&mut line).map_err(|e| e.to_string())?;
    answer_line(places, &line, stdin.as_raw_fd(), &mut |text| {
        // One write: a line is never seen half.
        let mut out = std::io::stdout();
        out.write_all(format!("{text}\n").as_bytes()).and_then(|()| out.flush()).map_err(|e| e.to_string())
    });
    Ok(())
}
