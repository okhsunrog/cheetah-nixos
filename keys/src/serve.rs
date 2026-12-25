//! The lock screen's side: one request on standard input, one answer on
//! standard output, a line of JSON each. systemd starts one of these for
//! every connection to its socket (nix/nixos/keys.nix).
//!
//!     {"do":"status"}
//!     {"do":"check","pin":"271828"}
//!     {"do":"set","old":"271828","new":"314159"}    old only if there is one
//!     {"do":"remove","old":"314159"}
//!
//!     {"ok":true,"pin":true,"wait":0}
//!
//! `pin`: there is one. `wait`: seconds until the chip looks at another one.
//! Not `ok`: `weak` is a new one that is too easy, `error` a failure, neither a
//! wrong PIN or one too early.

use std::io::{BufRead, Read, Write};

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::titan::{No, Titan, Weaver, seconds};
use crate::vault::{Pin, Vault, forget};
use crate::{Setup, free, fscrypt};

#[derive(Deserialize)]
#[serde(tag = "do", rename_all = "lowercase", deny_unknown_fields)]
enum Request {
    Status,
    Check {
        pin: Zeroizing<String>,
    },
    Set {
        old: Option<Zeroizing<String>>,
        new: Zeroizing<String>,
    },
    Remove {
        old: Zeroizing<String>,
    },
}

#[derive(Serialize)]
struct Answer {
    ok: bool,
    pin: bool,
    wait: u64,
    weak: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

const LONGEST: u64 = 256;

/// When a PIN was right the last time, in seconds of the phone's uptime. A
/// finger may open the lock screen for some time after that (finger/src). Gone
/// with a restart, which is as it should be.
const RIGHT: &str = "/run/cheetah-keys/right-pin";

fn right(there_is_one: bool) {
    let done = if there_is_one {
        let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
        // SAFETY: the call writes one timespec.
        unsafe { libc::clock_gettime(libc::CLOCK_BOOTTIME, &mut t) };
        let new = format!("{RIGHT}.new");
        std::fs::write(&new, format!("{}\n", t.tv_sec)).and_then(|()| std::fs::rename(&new, RIGHT))
    } else {
        std::fs::remove_file(RIGHT)
    };
    match done {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => eprintln!("{RIGHT}: {e}"),
        _ => {}
    }
}

pub fn serve(s: &Setup) -> Result<(), String> {
    let mut line = Zeroizing::new(String::new());
    std::io::stdin()
        .lock()
        .take(LONGEST)
        .read_line(&mut line)
        .map_err(|e| e.to_string())?;
    let result = match serde_json::from_str(&line) {
        Ok(request) => answer(s, request),
        // Not serde's own words: they may have the PIN in them.
        Err(_) => Err(failed("not a request")),
    };
    let mut a = Answer {
        ok: result.is_ok(),
        pin: true,
        wait: 0,
        weak: false,
        error: None,
    };
    match result {
        Ok(()) => {}
        Err(Refused::Weak) => a.weak = true,
        Err(Refused::No(No::Wrong(t) | No::Wait(t))) => a.wait = seconds(t),
        Err(Refused::No(No::Failed(e))) => a.error = Some(e),
    }
    if s.user().exists() {
        match Vault::load(&s.user().file) {
            Ok(v) => {
                a.pin = v.pin_slot().is_some();
                if let Some(slot) = v.pin_slot().filter(|_| a.wait == 0) {
                    a.wait = Titan.pause(slot).map_or(0, seconds);
                }
            }
            // Then nobody can say that there is none.
            Err(e) => (a.ok, a.error) = (false, Some(e)),
        }
    } else {
        a.pin = false;
    }
    if let Some(e) = &a.error {
        eprintln!("{e}");
    }
    let text = serde_json::to_string(&a).map_err(|e| e.to_string())?;
    writeln!(std::io::stdout(), "{text}").map_err(|e| e.to_string())
}

pub enum Refused {
    /// A new PIN that is too easy.
    Weak,
    No(No),
}

impl From<No> for Refused {
    fn from(no: No) -> Self {
        Self::No(no)
    }
}

impl From<String> for Refused {
    fn from(e: String) -> Self {
        Self::No(No::Failed(e))
    }
}

impl From<Refused> for String {
    fn from(refused: Refused) -> Self {
        match refused {
            Refused::Weak => "this PIN is too easy to guess".into(),
            Refused::No(no) => no.into(),
        }
    }
}

fn failed(e: &str) -> Refused {
    e.to_string().into()
}

fn answer(s: &Setup, request: Request) -> Result<(), Refused> {
    let parse = |text: &str| Pin::parse(text).ok_or(failed("a PIN has six digits"));
    match request {
        Request::Status => Ok(()),
        Request::Check { pin } => check(s, &parse(&pin)?).inspect(|()| right(true)),
        Request::Set { old, new } => {
            let old = old.map(|old| parse(&old)).transpose()?;
            change(s, Some(old.as_ref()), Some(&parse(&new)?)).inspect(|()| right(true))
        }
        Request::Remove { old } => {
            change(s, Some(Some(&parse(&old)?)), None).inspect(|()| right(false))
        }
    }
}

/// A right PIN also opens the user's directories, if they are not open.
fn check(s: &Setup, pin: &Pin) -> Result<(), Refused> {
    let v = Vault::load(&s.user().file)?;
    let master = v.open_with_pin(&Titan, pin)?;
    if !fscrypt::present(&s.mount, &v.id())? {
        fscrypt::add(&s.mount, &master, &v.id())?;
    }
    Ok(())
}

/// Another PIN in place of the old one, or none. `asked` is what somebody at
/// the screen has given for the old one; root is not asked.
pub fn change(s: &Setup, asked: Option<Option<&Pin>>, new: Option<&Pin>) -> Result<(), Refused> {
    let _guard = s.guard()?;
    let key = s.user();
    let mut v = Vault::load(&key.file)?;
    let used = v.pin_slot();
    if new.is_some_and(Pin::weak) {
        return Err(Refused::Weak);
    }
    let master = match (asked, used) {
        (Some(Some(old)), Some(_)) => v.open_with_pin(&Titan, old)?,
        (Some(None), Some(_)) => return Err(failed("there is a PIN already")),
        // Without the PIN the key has to open by itself.
        _ => v.open(&Titan)?,
    };
    // Removing the PIN must not leave only the phrase.
    if new.is_none() && v.slots().is_empty() {
        return Err(failed("only the PIN opens this key"));
    }
    match new {
        Some(pin) => {
            let slot = free(s.pin_slots, used.as_slice())?;
            v.set_pin(&Titan, slot, &master, pin)?;
        }
        None => v.remove_pin(),
    }
    v.save(&key.file)?;
    if let Some(slot) = used {
        forget(&Titan, slot)?;
    }
    Ok(())
}
