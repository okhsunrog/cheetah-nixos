//! The master key and its protectors: each holds the key encrypted under a
//! secret of its own. Files belong to the master key, so protectors come and
//! go without touching them.
//!
//! - `titan`: opens by itself on this phone. Its secret is half in the file
//!   and half in a slot of the Titan M2, so a copy of the disk opens nothing,
//!   and overwriting the slot ends it for good.
//! - `recovery`: a phrase of 160 random bits on paper.
//! - `pin`: six digits, which are the key of another slot. The chip makes
//!   everybody wait longer and longer after wrong ones.
//!
//! The file is all there is of the master key: without it the phrase opens
//! nothing either. It is written twice, each time as a whole.

use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use hkdf::Hkdf;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use sha2::{Sha256, Sha512};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::titan::{No, SIZE, Weaver};

const VERSION: u32 = 1;

/// fscrypt's master key.
#[derive(Zeroize, ZeroizeOnDrop, PartialEq)]
pub struct Master(pub [u8; 64]);

/// The kernel's name for it, which says nothing about the key.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Id(pub [u8; 16]);

impl Master {
    /// As fs/crypto derives it: HKDF-SHA512, context 1.
    fn id(&self) -> Id {
        let mut id = [0; 16];
        Hkdf::<Sha512>::new(None, &self.0)
            .expand(b"fscrypt\0\x01", &mut id)
            .expect("16 bytes is a valid length");
        Id(id)
    }
}

#[derive(Serialize, Deserialize)]
pub struct Vault {
    version: u32,
    #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
    id: [u8; 16],
    protectors: Vec<Protector>,
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
enum Protector {
    Titan {
        slot: u32,
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        key: [u8; SIZE],
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        secret: [u8; 32],
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        wrapped: [u8; WRAPPED],
    },
    Recovery {
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        salt: [u8; 32],
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        wrapped: [u8; WRAPPED],
    },
    Pin {
        slot: u32,
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        salt: [u8; 32],
        #[serde(serialize_with = "to_hex", deserialize_with = "from_hex")]
        wrapped: [u8; WRAPPED],
    },
}

const NONCE: usize = 24;
const WRAPPED: usize = NONCE + 64 + 16;

pub fn random<const N: usize>() -> [u8; N] {
    let mut b = [0; N];
    getrandom::fill(&mut b).expect("the kernel has random numbers");
    b
}

fn cipher(secret: &[u8], salt: &[u8], what: &str) -> XChaCha20Poly1305 {
    let mut k = Zeroizing::new([0u8; 32]);
    Hkdf::<Sha256>::new(Some(salt), secret)
        .expand_multi_info(&[b"cheetah-keys 1 ", what.as_bytes()], &mut *k)
        .expect("32 bytes is a valid length");
    XChaCha20Poly1305::new((&*k).into())
}

fn wrap(master: &Master, secret: &[u8], salt: &[u8], what: &str) -> [u8; WRAPPED] {
    let (nonce, id) = (random::<NONCE>(), master.id());
    let sealed = cipher(secret, salt, what)
        .encrypt(
            XNonce::from_slice(&nonce),
            Payload {
                msg: &master.0,
                aad: &id.0,
            },
        )
        .expect("64 bytes can be encrypted");
    let mut out = [0; WRAPPED];
    out[..NONCE].copy_from_slice(&nonce);
    out[NONCE..].copy_from_slice(&sealed);
    out
}

fn unwrap(w: &[u8; WRAPPED], id: &Id, secret: &[u8], salt: &[u8], what: &str) -> Option<Master> {
    let (nonce, sealed) = w.split_at(NONCE);
    let plain = cipher(secret, salt, what)
        .decrypt(
            XNonce::from_slice(nonce),
            Payload {
                msg: sealed,
                aad: &id.0,
            },
        )
        .map(Zeroizing::new)
        .ok()?;
    let m = Master(plain.as_slice().try_into().ok()?);
    (m.id() == *id).then_some(m)
}

/// A PIN has this many digits.
pub const DIGITS: usize = 6;

#[derive(Zeroize, ZeroizeOnDrop, PartialEq)]
pub struct Pin([u8; DIGITS]);

impl Pin {
    pub fn parse(s: &str) -> Option<Self> {
        let digits: [u8; DIGITS] = s.as_bytes().try_into().ok()?;
        digits
            .iter()
            .all(u8::is_ascii_digit)
            .then_some(Self(digits))
    }

    /// Among the first ones anybody would try: 111111, 123456, 121212, 123123.
    pub fn weak(&self) -> bool {
        let d = self.0;
        let steps = |by: i8| d.windows(2).all(|w| w[1] as i8 - w[0] as i8 == by);
        let repeats = |n: usize| (n..DIGITS).all(|i| d[i] == d[i - n]);
        steps(1) || steps(-1) || (1..=3).any(repeats)
    }

    /// Slow on purpose, for whoever has got past the chip. The first half is
    /// the slot's key.
    fn stretch(&self, salt: &[u8; 32]) -> Zeroizing<[u8; 2 * SIZE]> {
        let params = Params::new(64 * 1024, 2, 1, None).expect("valid parameters");
        let mut out = Zeroizing::new([0; 2 * SIZE]);
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into(&self.0, salt, &mut *out)
            .expect("valid lengths");
        out
    }
}

/// The slot's key, and with the slot's value the secret that wraps.
fn halves(stretched: &[u8; 2 * SIZE]) -> [&[u8; SIZE]; 2] {
    let (a, b) = stretched.split_at(SIZE);
    [a, b].map(|h| h.try_into().expect("half of it"))
}

fn pin_secret(half: &[u8; SIZE], value: &[u8; SIZE]) -> Zeroizing<[u8; 2 * SIZE]> {
    let mut s = Zeroizing::new([0; 2 * SIZE]);
    s[..SIZE].copy_from_slice(half);
    s[SIZE..].copy_from_slice(value);
    s
}

/// The recovery phrase: 32 characters of Crockford's base 32, which has no
/// letters that look like digits.
#[derive(Zeroize, ZeroizeOnDrop)]
pub struct Phrase([u8; 20]);

const LETTERS: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

impl Phrase {
    pub fn new(bits: [u8; 20]) -> Self {
        Self(bits)
    }

    /// Reads it as people write it: any case, spaces and dashes, O for 0.
    pub fn parse(s: &str) -> Option<Self> {
        let mut out = Self([0; 20]);
        let mut n = 0;
        for c in s.chars().filter(|c| !c.is_whitespace() && *c != '-') {
            let c = match c.to_ascii_uppercase() {
                'O' => '0',
                'I' | 'L' => '1',
                c => c,
            };
            let v = LETTERS.iter().position(|l| char::from(*l) == c)?;
            for bit in 0..5 {
                if v & (16 >> bit) != 0 {
                    *out.0.get_mut(n / 8)? |= 128 >> (n % 8);
                }
                n += 1;
            }
        }
        (n == 160).then_some(out)
    }

    pub fn show(&self) -> Zeroizing<String> {
        let mut s = Zeroizing::new(String::with_capacity(40));
        for i in 0..32 {
            if i > 0 && i % 4 == 0 {
                s.push('-');
            }
            let v = (0..5).fold(0, |v, b| {
                let n = i * 5 + b;
                v << 1 | usize::from(self.0[n / 8] >> (7 - n % 8) & 1)
            });
            s.push(LETTERS[v].into());
        }
        s
    }
}

impl Vault {
    /// A new master key that the Titan and the phrase open. The slot is lost to
    /// whatever was in it.
    pub fn create(chip: &dyn Weaver, slot: u32, phrase: &Phrase) -> Result<(Self, Master), String> {
        let master = Master(random());
        let salt = random();
        let recovery = Protector::Recovery {
            wrapped: wrap(&master, &phrase.0, &salt, "recovery"),
            salt,
        };
        let titan = titan(chip, slot, &master)?;
        let v = Self {
            version: VERSION,
            id: master.id().0,
            protectors: vec![titan, recovery],
        };
        Ok((v, master))
    }

    pub fn id(&self) -> Id {
        Id(self.id)
    }

    pub fn open(&self, chip: &dyn Weaver) -> Result<Master, String> {
        let mut why = "nothing opens it by itself".to_string();
        for p in &self.protectors {
            if let Protector::Titan {
                slot,
                key,
                secret,
                wrapped,
            } = p
            {
                match chip.read(*slot, key).map(Zeroizing::new) {
                    Ok(value) => match unwrap(wrapped, &self.id(), &*value, secret, "titan") {
                        Some(m) => return Ok(m),
                        None => why = format!("slot {slot} has another secret"),
                    },
                    Err(e) => why = e.to_string(),
                }
            }
        }
        Err(why)
    }

    pub fn recover(&self, phrase: &Phrase) -> Result<Master, String> {
        self.protectors
            .iter()
            .find_map(|p| match p {
                Protector::Recovery { salt, wrapped } => {
                    unwrap(wrapped, &self.id(), &phrase.0, salt, "recovery")
                }
                _ => None,
            })
            .ok_or_else(|| "the phrase does not open it".into())
    }

    /// Slots of the secrets that open by themselves.
    pub fn slots(&self) -> Vec<u32> {
        self.protectors
            .iter()
            .filter_map(|p| match p {
                Protector::Titan { slot, .. } => Some(*slot),
                _ => None,
            })
            .collect()
    }

    /// Puts a new Titan protector in place of the old ones. Their slots are to
    /// be overwritten (`forget`) once the vault is saved, not before.
    pub fn renew(&mut self, chip: &dyn Weaver, slot: u32, master: &Master) -> Result<(), String> {
        if self.slots().contains(&slot) {
            return Err(format!("slot {slot} is in use"));
        }
        let new = titan(chip, slot, master)?;
        self.protectors
            .retain(|p| !matches!(p, Protector::Titan { .. }));
        self.protectors.insert(0, new);
        Ok(())
    }

    pub fn pin_slot(&self) -> Option<u32> {
        self.protectors.iter().find_map(|p| match p {
            Protector::Pin { slot, .. } => Some(*slot),
            _ => None,
        })
    }

    /// The chip counts a wrong one.
    pub fn open_with_pin(&self, chip: &dyn Weaver, pin: &Pin) -> Result<Master, No> {
        let found = self.protectors.iter().find_map(|p| match p {
            Protector::Pin {
                slot,
                salt,
                wrapped,
            } => Some((*slot, salt, wrapped)),
            _ => None,
        });
        let (slot, salt, wrapped) = found.ok_or(No::Failed("there is no PIN".into()))?;
        let stretched = pin.stretch(salt);
        let [key, half] = halves(&stretched);
        let value = Zeroizing::new(chip.read(slot, key)?);
        let secret = pin_secret(half, &value);
        unwrap(wrapped, &self.id(), &*secret, salt, "pin")
            .ok_or_else(|| No::Failed(format!("slot {slot} has another secret")))
    }

    /// Puts a PIN in place of the old one, whose slot is to be overwritten
    /// (`forget`) once the vault is saved, not before.
    pub fn set_pin(
        &mut self,
        chip: &dyn Weaver,
        slot: u32,
        master: &Master,
        pin: &Pin,
    ) -> Result<(), String> {
        if self.pin_slot() == Some(slot) || self.slots().contains(&slot) {
            return Err(format!("slot {slot} is in use"));
        }
        let salt = random();
        let stretched = pin.stretch(&salt);
        let [key, half] = halves(&stretched);
        let value = Zeroizing::new(random());
        chip.write(slot, key, &value)?;
        if chip.read(slot, key)? != *value {
            return Err(format!("slot {slot} did not keep its value"));
        }
        let wrapped = wrap(master, &*pin_secret(half, &value), &salt, "pin");
        self.remove_pin();
        self.protectors.push(Protector::Pin {
            slot,
            salt,
            wrapped,
        });
        Ok(())
    }

    pub fn remove_pin(&mut self) {
        self.protectors
            .retain(|p| !matches!(p, Protector::Pin { .. }));
    }

    /// The vault at `path`, or its second copy when the first is damaged.
    pub fn load(path: &Path) -> Result<Self, String> {
        let read = |p: &Path| -> Result<Self, String> {
            let text = fs::read(p).map_err(|e| format!("{}: {e}", p.display()))?;
            let v: Self =
                serde_json::from_slice(&text).map_err(|e| format!("{}: {e}", p.display()))?;
            match v.version {
                VERSION => Ok(v),
                n => Err(format!("{}: version {n} is not known", p.display())),
            }
        };
        read(path).or_else(|first| {
            read(&second(path))
                .inspect(|_| eprintln!("{first}; using the second copy"))
                .map_err(|_| first)
        })
    }

    /// Writes both copies, one after the other: one is whole at any time.
    pub fn save(&self, path: &Path) -> Result<(), String> {
        let mut text = serde_json::to_vec_pretty(self).map_err(|e| e.to_string())?;
        text.push(b'\n');
        for p in [second(path), path.to_owned()] {
            replace(&p, &text).map_err(|e| format!("{}: {e}", p.display()))?;
        }
        Ok(())
    }
}

/// Overwrites a slot with what nobody knows.
pub fn forget(chip: &dyn Weaver, slot: u32) -> Result<(), String> {
    chip.write(slot, &random(), &random())
}

fn titan(chip: &dyn Weaver, slot: u32, master: &Master) -> Result<Protector, String> {
    let (key, secret) = (random(), random::<32>());
    let value = Zeroizing::new(random());
    chip.write(slot, &key, &value)?;
    if chip.read(slot, &key)? != *value {
        return Err(format!("slot {slot} did not keep its value"));
    }
    let wrapped = wrap(master, &*value, &secret, "titan");
    Ok(Protector::Titan {
        slot,
        key,
        secret,
        wrapped,
    })
}

/// Where the second copy is.
pub fn second(path: &Path) -> PathBuf {
    path.with_extension("copy.json")
}

fn replace(path: &Path, text: &[u8]) -> std::io::Result<()> {
    let new = path.with_extension("new");
    let _ = fs::remove_file(&new);
    let mut f = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&new)?;
    f.write_all(text)?;
    f.sync_all()?;
    fs::rename(&new, path)?;
    File::open(path.parent().unwrap_or(Path::new("/")))?.sync_all()
}

fn to_hex<S: Serializer, const N: usize>(b: &[u8; N], s: S) -> Result<S::Ok, S::Error> {
    s.serialize_str(&b.iter().map(|b| format!("{b:02x}")).collect::<String>())
}

fn from_hex<'de, D: Deserializer<'de>, const N: usize>(d: D) -> Result<[u8; N], D::Error> {
    let s = String::deserialize(d)?;
    let bytes: Option<Vec<u8>> = (s.len() == N * 2 && s.is_ascii())
        .then(|| {
            (0..N)
                .map(|i| u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok())
                .collect()
        })
        .flatten();
    bytes
        .and_then(|b| b.try_into().ok())
        .ok_or_else(|| serde::de::Error::custom(format!("expected {N} bytes in hex")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::time::Duration;

    type Slot = ([u8; SIZE], [u8; SIZE]);

    #[derive(Default)]
    struct Fake(RefCell<HashMap<u32, Slot>>);

    impl Weaver for Fake {
        fn read(&self, slot: u32, key: &[u8; SIZE]) -> Result<[u8; SIZE], No> {
            match self.0.borrow().get(&slot) {
                Some((k, v)) if k == key => Ok(*v),
                _ => Err(No::Wrong(Duration::ZERO)),
            }
        }
        fn pause(&self, _: u32) -> Result<Duration, String> {
            Ok(Duration::ZERO)
        }
        fn write(&self, slot: u32, key: &[u8; SIZE], value: &[u8; SIZE]) -> Result<(), String> {
            self.0.borrow_mut().insert(slot, (*key, *value));
            Ok(())
        }
    }

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("cheetah-keys-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d.join("vault.json")
    }

    #[test]
    fn both_protectors_open_a_saved_vault() {
        let (chip, path) = (Fake::default(), dir("open"));
        let phrase = Phrase(random());
        let (v, master) = Vault::create(&chip, 40, &phrase).unwrap();
        v.save(&path).unwrap();
        let v = Vault::load(&path).unwrap();
        assert!(v.open(&chip).unwrap() == master);
        let written = phrase.show().to_lowercase().replace('0', "o");
        assert!(v.recover(&Phrase::parse(&written).unwrap()).unwrap() == master);
        assert!(v.recover(&Phrase([1; 20])).is_err());
    }

    #[test]
    fn a_copy_of_the_disk_opens_nothing() {
        let (v, _) = Vault::create(&Fake::default(), 40, &Phrase([2; 20])).unwrap();
        let other = Fake::default();
        assert!(v.open(&other).is_err());
        // Another chip that has the slot's key, but not its value.
        let Protector::Titan { slot, key, .. } = &v.protectors[0] else {
            panic!()
        };
        other.write(*slot, key, &[3; SIZE]).unwrap();
        assert!(v.open(&other).err().unwrap().contains("another secret"));
    }

    #[test]
    fn an_old_vault_is_dead_once_its_slot_is_forgotten() {
        let (chip, path) = (Fake::default(), dir("renew"));
        let phrase = Phrase(random());
        let (mut v, master) = Vault::create(&chip, 40, &phrase).unwrap();
        v.save(&path).unwrap();
        let old = Vault::load(&path).unwrap();
        assert!(v.renew(&chip, 40, &master).is_err());
        v.renew(&chip, 41, &master).unwrap();
        // Power lost here: the old file still opens.
        assert!(old.open(&chip).unwrap() == master);
        v.save(&path).unwrap();
        forget(&chip, 40).unwrap();
        assert!(old.open(&chip).is_err());
        let v = Vault::load(&path).unwrap();
        assert!(v.open(&chip).unwrap() == master && v.slots() == [41]);
        assert!(v.recover(&phrase).unwrap() == master);
    }

    #[test]
    fn the_second_copy_replaces_a_damaged_first() {
        let (chip, path) = (Fake::default(), dir("copy"));
        let (v, master) = Vault::create(&chip, 40, &Phrase([2; 20])).unwrap();
        v.save(&path).unwrap();
        for damage in ["", "{\"version\":1"] {
            fs::write(&path, damage).unwrap();
            assert!(Vault::load(&path).unwrap().open(&chip).unwrap() == master);
        }
        fs::remove_file(&path).unwrap();
        assert!(Vault::load(&path).is_ok());
        fs::remove_file(second(&path)).unwrap();
        assert!(Vault::load(&path).is_err());
    }

    #[test]
    fn one_phrase_opens_two_keys() {
        let (chip, phrase) = (Fake::default(), Phrase(random()));
        let (a, first) = Vault::create(&chip, 40, &phrase).unwrap();
        let (b, second) = Vault::create(&chip, 42, &phrase).unwrap();
        assert!(first != second && a.id() != b.id());
        assert!(a.recover(&phrase).unwrap() == first);
        assert!(b.recover(&phrase).unwrap() == second);
        assert!(a.open(&chip).unwrap() == first && b.open(&chip).unwrap() == second);
    }

    #[test]
    fn a_pin_opens_only_with_its_slot() {
        let (chip, path) = (Fake::default(), dir("pin"));
        let phrase = Phrase(random());
        let (mut v, master) = Vault::create(&chip, 40, &phrase).unwrap();
        let [first, second] = ["271828", "314159"].map(|p| Pin::parse(p).unwrap());
        assert!(matches!(v.open_with_pin(&chip, &first), Err(No::Failed(_))));
        assert!(v.set_pin(&chip, 40, &master, &first).is_err());
        v.set_pin(&chip, 44, &master, &first).unwrap();
        v.save(&path).unwrap();
        let old = Vault::load(&path).unwrap();
        assert!(old.open_with_pin(&chip, &first).unwrap() == master);
        assert_eq!(
            old.open_with_pin(&chip, &second).err(),
            Some(No::Wrong(Duration::ZERO))
        );
        // Another PIN takes another slot, the other protectors stay.
        assert!(v.set_pin(&chip, 44, &master, &second).is_err());
        v.set_pin(&chip, 45, &master, &second).unwrap();
        forget(&chip, 44).unwrap();
        assert!(old.open_with_pin(&chip, &first).is_err());
        assert!(v.open_with_pin(&chip, &first).is_err());
        assert!(v.open_with_pin(&chip, &second).unwrap() == master);
        assert!(v.open(&chip).unwrap() == master && v.recover(&phrase).unwrap() == master);
        v.renew(&chip, 41, &master).unwrap();
        assert!(v.open_with_pin(&chip, &second).unwrap() == master);
        v.remove_pin();
        assert!(v.pin_slot().is_none() && v.open(&chip).unwrap() == master);
    }

    #[test]
    fn pins_are_six_digits_and_the_obvious_ones_are_weak() {
        for bad in ["", "12345", "1234567", "12345a", "١٢٣"] {
            assert!(Pin::parse(bad).is_none(), "{bad}");
        }
        let weak = |p: &str| Pin::parse(p).unwrap().weak();
        for p in ["000000", "123456", "987654", "121212", "123123"] {
            assert!(weak(p), "{p}");
        }
        for p in ["271828", "112233", "123457", "102030"] {
            assert!(!weak(p), "{p}");
        }
    }

    #[test]
    fn a_changed_byte_is_noticed() {
        let chip = Fake::default();
        let phrase = Phrase(random());
        let (mut v, _) = Vault::create(&chip, 40, &phrase).unwrap();
        v.id[0] ^= 1;
        assert!(v.open(&chip).is_err() && v.recover(&phrase).is_err());
    }

    #[test]
    fn phrases_read_as_written() {
        let p = Phrase(std::array::from_fn(|i| (i * 37) as u8));
        let s = p.show();
        assert_eq!((s.len(), s.matches('-').count()), (39, 7));
        assert_eq!(Phrase::parse(&s).unwrap().0, p.0);
        assert!(Phrase::parse(&s[..38]).is_none());
        assert!(Phrase::parse(&format!("{}0", *s)).is_none());
        assert!(Phrase::parse(&s.replace(&s[..1], "U")).is_none());
    }

    #[test]
    fn the_id_is_the_kernels() {
        // Computed apart from this code; the kernel compares its own in fscrypt::add.
        let id = 0x69d7f347a3ca7bfa3e0c1d84e476d050u128;
        assert_eq!(Master([0; 64]).id().0, id.to_be_bytes());
    }
}
