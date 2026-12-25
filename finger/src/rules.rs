//! When a finger may open the lock screen and when only the PIN does. No clock, files or sockets here.
use serde::Serialize;

/// Seconds since the phone started, sleep included.
pub type Uptime = u64;

/// As Android: the PIN is not to be forgotten.
pub const LONGEST: Uptime = 72 * 3600;
/// The sensor's own application locks itself for good at the fifth miss in a row. Stop before that.
pub const MISSES: u32 = 4;

#[derive(Clone, Copy, PartialEq, Eq, Debug, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Why {
    /// The PIN has not been typed since the phone started. Nor is there one, then.
    Restart,
    /// It was too long ago.
    Old,
    /// Too many other fingers.
    Tired,
    /// The sensor does not work now.
    Broken,
    /// No finger is known.
    Nobody,
}

/// What is remembered until the next start of the phone.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Tries {
    /// The right PIN that these misses came after.
    pub since: Uptime,
    pub misses: u32,
}

impl Tries {
    /// A right PIN forgives. True if the sensor has to hear of it.
    pub fn pin(&mut self, at: Uptime) -> bool {
        let new = at != self.since;
        if new {
            *self = Self { since: at, misses: 0 };
        }
        new
    }

    pub fn miss(&mut self) {
        self.misses += 1;
    }

    /// A finger that was right: other people's are not added up over days.
    pub fn right(&mut self) {
        self.misses = 0;
    }
}

/// `pin` is when the PIN was right the last time.
pub fn refuse(now: Uptime, pin: Option<Uptime>, tries: Tries) -> Option<Why> {
    match pin {
        None => Some(Why::Restart),
        Some(at) if now.saturating_sub(at) >= LONGEST => Some(Why::Old),
        Some(_) if tries.misses >= MISSES => Some(Why::Tired),
        Some(_) => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_finger_needs_a_pin_first_and_again_after_three_days() {
        let tries = Tries::default();
        assert_eq!(refuse(50, None, tries), Some(Why::Restart));
        assert_eq!(refuse(100, Some(60), tries), None);
        assert_eq!(refuse(60 + LONGEST - 1, Some(60), tries), None);
        assert_eq!(refuse(60 + LONGEST, Some(60), tries), Some(Why::Old));
    }

    #[test]
    fn the_sensor_never_sees_a_fifth_miss() {
        let mut tries = Tries::default();
        assert!(tries.pin(60));
        for _ in 0..MISSES {
            assert_eq!(refuse(100, Some(60), tries), None);
            tries.miss();
        }
        assert_eq!(refuse(100, Some(60), tries), Some(Why::Tired));
        // The same PIN does not forgive twice, a new one does.
        assert!(!tries.pin(60));
        assert_eq!(refuse(100, Some(60), tries), Some(Why::Tired));
        assert!(tries.pin(120));
        assert_eq!(refuse(130, Some(120), tries), None);
        const { assert!(MISSES < 5) };
    }

    #[test]
    fn the_right_finger_starts_the_count_again() {
        let mut tries = Tries { since: 60, misses: 3 };
        tries.right();
        assert_eq!(tries, Tries { since: 60, misses: 0 });
    }
}
