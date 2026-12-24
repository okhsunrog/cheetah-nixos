//! cheetah-keys: opens the phone's encrypted directories (docs/encryption.md).
//!
//! Two keys, as on Android: `device` for what the system needs before anybody
//! has touched the phone, `user` for the user's files. For now both open by
//! themselves at boot; a PIN will be for the second one.

mod fscrypt;
mod serve;
mod titan;
mod vault;

use std::fs::{self, File};
use std::io::{IsTerminal, Read};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::thread::sleep;
use std::time::Duration;

use titan::Titan;
use vault::{Master, Phrase, Pin, Vault, forget, random};
use zeroize::Zeroizing;

const USAGE: &str = "\
cheetah-keys init KEY           a new key; the first one prints the recovery phrase, once,
                                the second one takes the same phrase from standard input
cheetah-keys unlock [KEY]       opens the directories with the Titan M2
cheetah-keys recover [KEY]      the same with the recovery phrase, from standard input
cheetah-keys lock KEY           closes them
cheetah-keys protect KEY DIR    encrypts whatever is put into the empty DIR
cheetah-keys renew [KEY]        another secret in another slot; the old one is destroyed
cheetah-keys renew-by-phrase [KEY]
                                the same when the Titan M2 has lost its secret
cheetah-keys pin set           six digits, from standard input, that open the user's key too
cheetah-keys pin remove        without asking for them
cheetah-keys serve             one request of the lock screen, on standard input
cheetah-keys status

KEY is device or user; both where it may be left out.

CHEETAH_KEYS_DIR    the files with the keys  (/var/lib/cheetah-keys)
CHEETAH_KEYS_MOUNT  the file system          (/)
CHEETAH_KEYS_SLOT   the first of six slots of the Titan M2 (40)";

/// The names, their files and the first of their two slots. The user's key was
/// there first, hence its file's name.
const KEYS: [(&str, &str, u32); 2] = [("device", "device.json", 2), ("user", "vault.json", 0)];

/// The user's PIN has two more.
const PIN_SLOTS: u32 = 4;

struct Key {
    name: &'static str,
    file: PathBuf,
    slots: [u32; 2],
}

struct Setup {
    mount: PathBuf,
    keys: [Key; 2],
    pin_slots: [u32; 2],
}

impl Setup {
    fn new() -> Result<Self, String> {
        let get = |name: &str, or: &str| std::env::var(name).unwrap_or_else(|_| or.into());
        let first = get("CHEETAH_KEYS_SLOT", "40")
            .parse::<u32>()
            .ok()
            // Android has the first ones: writing one destroys its secret.
            .filter(|s| (32..=58).contains(s))
            .ok_or("CHEETAH_KEYS_SLOT: from 32 to 58")?;
        let dir = PathBuf::from(get("CHEETAH_KEYS_DIR", "/var/lib/cheetah-keys"));
        Ok(Self {
            mount: get("CHEETAH_KEYS_MOUNT", "/").into(),
            pin_slots: [0, 1].map(|n| first + PIN_SLOTS + n),
            keys: KEYS.map(|(name, file, slot)| Key {
                name,
                file: dir.join(file),
                slots: [first + slot, first + slot + 1],
            }),
        })
    }

    fn user(&self) -> &Key {
        &self.keys[1]
    }

    fn key(&self, name: &str) -> Result<&Key, String> {
        let k = self.keys.iter().find(|k| k.name == name);
        k.ok_or_else(|| format!("{name}: the keys are device and user"))
    }

    /// Changes to the files, one after another. Until it is dropped.
    fn guard(&self) -> Result<File, String> {
        let dir = self.keys[0].file.parent().unwrap_or(Path::new("/"));
        let lock = || {
            let f = File::open(dir)?;
            f.lock()?;
            Ok(f)
        };
        lock().map_err(|e: std::io::Error| format!("{}: {e}", dir.display()))
    }

    /// Does it with the named key, or with every key there is: one that fails
    /// does not keep the others from it.
    fn each(
        &self,
        name: Option<&str>,
        f: impl Fn(&Key) -> Result<(), String>,
    ) -> Result<(), String> {
        let keys = match name {
            Some(n) => vec![self.key(n)?],
            None => self.keys.iter().filter(|k| k.exists()).collect(),
        };
        if keys.is_empty() {
            return Err("there are no keys: init".into());
        }
        let failed: Vec<String> = keys
            .into_iter()
            .filter_map(|k| f(k).err().map(|e| format!("{}: {e}", k.name)))
            .collect();
        match failed.is_empty() {
            true => Ok(()),
            false => Err(failed.join("\n")),
        }
    }
}

impl Key {
    fn exists(&self) -> bool {
        self.file.exists() || vault::second(&self.file).exists()
    }

    fn free_slot(&self, used: &[u32]) -> Result<u32, String> {
        free(self.slots, used)
    }
}

fn free(slots: [u32; 2], used: &[u32]) -> Result<u32, String> {
    let free = slots.into_iter().find(|s| !used.contains(s));
    free.ok_or("no free slot".into())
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
    let (command, name) = match args {
        ["init", name] => return init(s, s.key(name)?),
        ["protect", name, dir] => return protect(s, s.key(name)?, Path::new(dir)),
        ["lock", name] => return lock(s, s.key(name)?),
        ["status"] => return s.each(None, |k| status(s, k)),
        ["pin", "set"] => return Ok(serve::change(s, None, Some(&pin()?))?),
        ["pin", "remove"] => return Ok(serve::change(s, None, None)?),
        ["serve"] => return serve::serve(s),
        [command] => (*command, None),
        [command, name] => (*command, Some(*name)),
        _ => return Err(USAGE.into()),
    };
    match command {
        "unlock" => s.each(name, |k| {
            let v = Vault::load(&k.file)?;
            fscrypt::add(&s.mount, &patiently(|| v.open(&Titan))?, &v.id())
        }),
        "recover" => {
            let phrase = phrase()?;
            s.each(name, |k| {
                let v = Vault::load(&k.file)?;
                fscrypt::add(&s.mount, &v.recover(&phrase)?, &v.id())
            })
        }
        "renew" => {
            let _guard = s.guard()?;
            s.each(name, |k| renew(k, |v| v.open(&Titan)))
        }
        "renew-by-phrase" => {
            let (phrase, _guard) = (phrase()?, s.guard()?);
            s.each(name, |k| renew(k, |v| v.recover(&phrase)))
        }
        _ => Err(USAGE.into()),
    }
}

fn init(s: &Setup, key: &Key) -> Result<(), String> {
    if key.exists() {
        return Err(format!("{} is there already", key.file.display()));
    }
    // One phrase for both keys: the one that is there says which.
    let other = s.keys.iter().find(|k| k.exists());
    let phrase = match other {
        Some(k) => {
            let phrase = phrase()?;
            Vault::load(&k.file)?.recover(&phrase)?;
            phrase
        }
        None => Phrase::new(random()),
    };
    if let Some(dir) = key.file.parent() {
        fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    let (v, master) = Vault::create(&Titan, key.free_slot(&[])?, &phrase)?;
    v.save(&key.file)?;
    // Read back what a restart will have, and let the kernel confirm the key.
    let saved = Vault::load(&key.file)?;
    if saved.open(&Titan)? != master || saved.recover(&phrase)? != master {
        return Err("the saved key does not open".into());
    }
    fscrypt::add(&s.mount, &master, &v.id())?;
    if other.is_none() {
        println!("{}", *phrase.show());
    }
    Ok(())
}

fn lock(s: &Setup, key: &Key) -> Result<(), String> {
    match fscrypt::remove(&s.mount, &Vault::load(&key.file)?.id())? {
        true => Ok(()),
        false => Err("closed, but files are still in use: they stay readable".into()),
    }
}

fn status(s: &Setup, key: &Key) -> Result<(), String> {
    let v = Vault::load(&key.file)?;
    let open = fscrypt::present(&s.mount, &v.id())?;
    let state = if open { "open" } else { "closed" };
    let pin = v.pin_slot().map(|s| format!(", PIN in slot {s}"));
    println!(
        "{}: {state}, Titan M2 slot {:?}{}",
        key.name,
        v.slots(),
        pin.unwrap_or_default()
    );
    Ok(())
}

fn renew(key: &Key, open: impl Fn(&Vault) -> Result<Master, String>) -> Result<(), String> {
    let mut v = Vault::load(&key.file)?;
    let old = v.slots();
    let slot = key.free_slot(&old)?;
    let master = open(&v)?;
    v.renew(&Titan, slot, &master)?;
    v.save(&key.file)?;
    old.into_iter().try_for_each(|slot| forget(&Titan, slot))
}

fn protect(s: &Setup, key: &Key, dir: &Path) -> Result<(), String> {
    let v = Vault::load(&key.file)?;
    if !fscrypt::present(&s.mount, &v.id())? {
        return Err("closed: unlock first".into());
    }
    fscrypt::protect(dir, &v.id())
}

fn typed(what: &str) -> Result<Zeroizing<String>, String> {
    if std::io::stdin().is_terminal() {
        eprintln!("{what}, then Enter and Ctrl-D:");
    }
    let mut text = Zeroizing::new(String::new());
    std::io::stdin()
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    Ok(text)
}

fn phrase() -> Result<Phrase, String> {
    Phrase::parse(&typed("The recovery phrase")?).ok_or("a phrase has 32 letters and digits".into())
}

fn pin() -> Result<Pin, String> {
    Pin::parse(typed("The PIN")?.trim()).ok_or("a PIN has six digits".into())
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
