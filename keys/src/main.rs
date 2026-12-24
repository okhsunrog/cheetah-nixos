//! cheetah-keys: opens the phone's encrypted directories. For now they open
//! by themselves when the phone starts (docs/encryption.md).

mod fscrypt;
mod titan;
mod vault;

use std::fs;
use std::io::{IsTerminal, Read};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::thread::sleep;
use std::time::Duration;

use titan::Titan;
use vault::{Master, Phrase, Vault, forget};
use zeroize::Zeroizing;

const USAGE: &str = "\
cheetah-keys init             a new key; prints the recovery phrase, once
cheetah-keys unlock           opens the directories with the Titan M2
cheetah-keys recover          the same with the recovery phrase, from standard input
cheetah-keys lock             closes them
cheetah-keys protect DIR      encrypts whatever is put into the empty DIR
cheetah-keys renew            another secret in another slot; the old one is destroyed
cheetah-keys renew phrase     the same when the Titan M2 has lost its secret: with the phrase
cheetah-keys status

CHEETAH_KEYS_VAULT  the file with the key    (/var/lib/cheetah-keys/vault.json)
CHEETAH_KEYS_MOUNT  the file system          (/)
CHEETAH_KEYS_SLOTS  slots of the Titan M2, two or more, separated by commas (40,41)";

struct Setup {
    vault: PathBuf,
    mount: PathBuf,
    slots: Vec<u32>,
}

impl Setup {
    fn new() -> Result<Self, String> {
        let get = |name: &str, or: &str| std::env::var(name).unwrap_or_else(|_| or.into());
        let slots = get("CHEETAH_KEYS_SLOTS", "40,41")
            .split(',')
            // Android has the first ones: writing one destroys its secret.
            .map(|s| s.parse().ok().filter(|s| (32..64).contains(s)))
            .collect::<Option<Vec<u32>>>()
            .ok_or("CHEETAH_KEYS_SLOTS: numbers from 32 to 63")?;
        Ok(Self {
            vault: get("CHEETAH_KEYS_VAULT", "/var/lib/cheetah-keys/vault.json").into(),
            mount: get("CHEETAH_KEYS_MOUNT", "/").into(),
            slots,
        })
    }

    fn free_slot(&self, v: Option<&Vault>) -> Result<u32, String> {
        let used = v.map(Vault::slots).unwrap_or_default();
        self.slots
            .iter()
            .copied()
            .find(|s| !used.contains(s))
            .ok_or("no free slot".into())
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match Setup::new().and_then(|s| run(&s, &args)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

fn run(s: &Setup, args: &[&str]) -> Result<(), String> {
    match args {
        ["init"] => init(s),
        ["unlock"] => {
            let v = Vault::load(&s.vault)?;
            fscrypt::add(&s.mount, &patiently(|| v.open(&Titan))?, &v.id())
        }
        ["recover"] => {
            let v = Vault::load(&s.vault)?;
            fscrypt::add(&s.mount, &v.recover(&phrase()?)?, &v.id())
        }
        ["lock"] => match fscrypt::remove(&s.mount, &Vault::load(&s.vault)?.id())? {
            true => Ok(()),
            false => Err("closed, but files are still in use: they stay readable".into()),
        },
        ["protect", dir] => protect(s, Path::new(dir)),
        ["renew"] => renew(s, |v| v.open(&Titan)),
        ["renew", "phrase"] => renew(s, |v| v.recover(&phrase()?)),
        ["status"] => {
            let v = Vault::load(&s.vault)?;
            let open = fscrypt::present(&s.mount, &v.id())?;
            println!(
                "{}, Titan M2 slot {:?}",
                if open { "open" } else { "closed" },
                v.slots()
            );
            Ok(())
        }
        _ => Err(USAGE.into()),
    }
}

fn init(s: &Setup) -> Result<(), String> {
    if Vault::load(&s.vault).is_ok() || s.vault.exists() {
        return Err(format!("{} is there already", s.vault.display()));
    }
    if let Some(dir) = s.vault.parent() {
        fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    let (v, master, phrase) = Vault::create(&Titan, s.free_slot(None)?)?;
    v.save(&s.vault)?;
    // Read back what a restart will have, and let the kernel confirm the key.
    let saved = Vault::load(&s.vault)?;
    if saved.open(&Titan)? != master || saved.recover(&phrase)? != master {
        return Err("the saved key does not open".into());
    }
    fscrypt::add(&s.mount, &master, &v.id())?;
    println!("{}", *phrase.show());
    Ok(())
}

fn renew(s: &Setup, open: impl Fn(&Vault) -> Result<Master, String>) -> Result<(), String> {
    let mut v = Vault::load(&s.vault)?;
    let (old, slot) = (v.slots(), s.free_slot(Some(&v))?);
    let master = open(&v)?;
    v.renew(&Titan, slot, &master)?;
    v.save(&s.vault)?;
    old.into_iter().try_for_each(|slot| forget(&Titan, slot))
}

fn phrase() -> Result<Phrase, String> {
    if std::io::stdin().is_terminal() {
        eprintln!("The recovery phrase, then Enter and Ctrl-D:");
    }
    let mut text = Zeroizing::new(String::new());
    std::io::stdin()
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    Phrase::parse(&text).ok_or("a phrase has 32 letters and digits".into())
}

fn protect(s: &Setup, dir: &Path) -> Result<(), String> {
    let v = Vault::load(&s.vault)?;
    if !fscrypt::present(&s.mount, &v.id())? {
        return Err("closed: unlock first".into());
    }
    fscrypt::protect(dir, &v.id())
}

/// The chip's driver may come a little later than this program.
fn patiently<T>(mut f: impl FnMut() -> Result<T, String>) -> Result<T, String> {
    for _ in 0..40 {
        if Path::new("/dev/gsc0").exists() {
            break;
        }
        sleep(Duration::from_millis(250));
    }
    let mut last = f();
    for _ in 0..4 {
        match &last {
            Err(e) if !e.contains("another secret") => {
                eprintln!("{e}; again");
                sleep(Duration::from_millis(500));
                last = f();
            }
            _ => break,
        }
    }
    last
}
