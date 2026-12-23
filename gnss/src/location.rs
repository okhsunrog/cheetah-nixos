//! A position report, as the engine gives it to the bus and to NMEA readers.

/// One position report.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Report {
    /// 0 a fix, 1 still searching, others an error: see `status_name`.
    pub status: u32,
    pub latitude: Option<f64>,
    pub longitude: Option<f64>,
    /// Horizontal uncertainty, metres, at `confidence`.
    pub accuracy: Option<f32>,
    /// Percent of fixes that fall within `accuracy`; the 12R says 39.
    pub confidence: Option<u8>,
    /// Vertical uncertainty, metres, one standard deviation.
    pub vertical_accuracy: Option<f32>,
    /// Speed uncertainty, metres a second, one standard deviation.
    pub speed_accuracy: Option<f32>,
    /// Heading uncertainty, degrees, one standard deviation.
    pub heading_accuracy: Option<f32>,
    /// Above the WGS 84 ellipsoid, metres.
    pub altitude: Option<f32>,
    /// Above mean sea level, metres.
    pub altitude_msl: Option<f32>,
    /// Horizontal dilution of precision.
    pub hdop: Option<f32>,
    /// Metres a second.
    pub speed: Option<f32>,
    /// Degrees from true north.
    pub heading: Option<f32>,
    /// Unix milliseconds of the fix.
    pub time_ms: Option<u64>,
    /// Satellites the fix used.
    pub used: u32,
    /// The satellites the fix used, by LOC id, each with the signals it
    /// used (0 when the report does not say).
    pub used_signals: Vec<(u16, u64)>,
}

impl Report {
    /// A position the engine stands behind: final, with coordinates.
    pub fn is_fix(&self) -> bool {
        self.status == 0 && self.latitude.is_some() && self.longitude.is_some()
    }
}

/// The time in Unix milliseconds and its uncertainty in milliseconds, if the
/// kernel says the clock is synchronized.
pub(crate) fn synced_time() -> Option<(u64, u32)> {
    // SAFETY: an all-zero timex with modes 0 only reads.
    let mut tx: libc::timex = unsafe { std::mem::zeroed() };
    // SAFETY: tx is a valid, writable timex.
    let state = unsafe { libc::adjtimex(&mut tx) };
    if state < 0 || state == libc::TIME_ERROR {
        return None;
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?;
    // maxerror is in microseconds; never claim better than 10 ms.
    let uncertainty = (tx.maxerror.max(0) as u64 / 1000).clamp(10, u32::MAX.into()) as u32;
    Some((now.as_millis() as u64, uncertainty))
}
