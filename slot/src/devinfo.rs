//! The bootloader's record of the two slots: eight bytes in the first 128 of the partition `devinfo`. The layout and the
//! rules are those of Google's boot control HAL (device/google/gs-common, bootctrl/aidl/DevInfo.h and BootControl.cpp).
//! The other bytes are the bootloader's own and stay as they are.

pub const SIZE: usize = 128;
const MAGIC: [u8; 4] = *b"DEVI";
/// Checked on this phone. Another bootloader may bring another layout.
const VERSION: (u16, u16) = (3, 19);
const SLOTS: usize = 0x30;
const RETRIES: u8 = 3;

const UNBOOTABLE: u8 = 1;
const SUCCESSFUL: u8 = 2;
const ACTIVE: u8 = 4;
const FASTBOOT_OK: u8 = 8;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Slot {
    A,
    B,
}

impl Slot {
    pub fn other(self) -> Self {
        match self {
            Self::A => Self::B,
            Self::B => Self::A,
        }
    }

    /// What `bBootLunEn` of the flash has for it. Zero, "no boot unit", would leave the phone without a bootloader and
    /// cannot be said here.
    pub fn boot_unit(self) -> u32 {
        match self {
            Self::A => 1,
            Self::B => 2,
        }
    }

    pub fn of_unit(unit: u32) -> Option<Self> {
        [Self::A, Self::B].into_iter().find(|s| s.boot_unit() == unit)
    }

    pub fn letter(self) -> char {
        match self {
            Self::A => 'a',
            Self::B => 'b',
        }
    }

    fn at(self) -> usize {
        SLOTS + 4 * (self as usize)
    }
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct DevInfo(pub [u8; SIZE]);

impl DevInfo {
    pub fn check(&self) -> Result<(), String> {
        let half = |at: usize| u16::from_le_bytes([self.0[at], self.0[at + 1]]);
        if self.0[..4] != MAGIC {
            return Err("this is not the bootloader's devinfo".into());
        }
        let version = (half(4), half(6));
        if version != VERSION {
            return Err(format!("devinfo has version {}.{}, known is {}.{}", version.0, version.1, VERSION.0, VERSION.1));
        }
        self.active().map(drop)
    }

    pub fn active(&self) -> Result<Slot, String> {
        match [Slot::A, Slot::B].map(|s| self.flag(s, ACTIVE)) {
            [true, false] => Ok(Slot::A),
            [false, true] => Ok(Slot::B),
            _ => Err("devinfo names no slot or both as active".into()),
        }
    }

    fn flag(&self, slot: Slot, flag: u8) -> bool {
        self.0[slot.at() + 1] & flag != 0
    }

    pub fn successful(&self, slot: Slot) -> bool {
        self.flag(slot, SUCCESSFUL)
    }

    pub fn unbootable(&self, slot: Slot) -> bool {
        self.flag(slot, UNBOOTABLE)
    }

    pub fn retries(&self, slot: Slot) -> u8 {
        self.0[slot.at()]
    }

    /// setActiveBootSlot(): the slot starts with a full count of tries and has to prove itself again.
    pub fn with_active(&self, slot: Slot) -> Self {
        let mut new = self.clone();
        new.0[slot.other().at() + 1] &= !ACTIVE;
        new.0[slot.at()] = RETRIES;
        let flags = &mut new.0[slot.at() + 1];
        *flags = *flags & !(UNBOOTABLE | SUCCESSFUL | FASTBOOT_OK) | ACTIVE;
        new
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The header of this phone with Linux running from slot B, 25 December 2026.
    fn sample() -> DevInfo {
        let mut bytes = [0; SIZE];
        bytes[..8].copy_from_slice(&[0x44, 0x45, 0x56, 0x49, 3, 0, 0x13, 0]);
        bytes[0x1c] = 1;
        bytes[0x24..0x2c].copy_from_slice(&[3, 0, 1, 0, 3, 3, 6, 1]);
        bytes[0x30..0x40].copy_from_slice(&[2, 2, 0, 0, 2, 6, 0, 0, 0, 0, 0xfe, 0xca, 0, 0, 0, 3]);
        DevInfo(bytes)
    }

    #[test]
    fn only_the_slots_change_and_the_way_back_is_the_same() {
        let linux = sample();
        assert_eq!(linux.check(), Ok(()));
        assert_eq!(linux.active(), Ok(Slot::B));
        let android = linux.with_active(Slot::A);
        assert_eq!(android.active(), Ok(Slot::A));
        assert_eq!(android.0[0x30..0x38], [3, 4, 0, 0, 2, 2, 0, 0]);
        assert_eq!(android.0[..0x30], linux.0[..0x30]);
        assert_eq!(android.0[0x38..], linux.0[0x38..]);
        assert!(!android.successful(Slot::A) && android.successful(Slot::B));
        let back = android.with_active(Slot::B);
        assert_eq!(back.0[0x30..0x38], [3, 0, 0, 0, 3, 4, 0, 0]);
    }

    #[test]
    fn a_strange_record_is_refused() {
        for (at, value) in [(0, 0), (4, 4), (6, 0x14), (0x31, 6), (0x35, 2)] {
            let mut bad = sample();
            bad.0[at] = value;
            assert!(bad.check().is_err(), "{at:#x} = {value}");
        }
    }

    #[test]
    fn no_slot_turns_the_boot_units_off() {
        assert_eq!([Slot::A, Slot::B].map(Slot::boot_unit), [1, 2]);
        assert_eq!([0, 1, 2, 3].map(Slot::of_unit), [None, Some(Slot::A), Some(Slot::B), None]);
    }
}
