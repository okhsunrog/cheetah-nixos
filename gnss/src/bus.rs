//! `org.dmail.Location1` on the system bus: the location part of dmail's bus
//! interface (phonewave, MIT), under its name, because droidloom takes the
//! phone's positions from it.

use std::cell::RefCell;
use std::rc::Rc;

use async_channel::{Receiver, Sender};
use async_executor::LocalExecutor;
use futures_lite::StreamExt;
use zbus::message::Header;
use zbus::{Connection, interface};

const NAME: &str = "org.dmail";
const PATH: &str = "/org/dmail";

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.dmail.Error")]
pub enum Error {
    #[zbus(error)]
    ZBus(zbus::Error),
    NotSupported(String),
    InvalidArgs(String),
    Failed(String),
}

pub type Reply = Sender<Result<(), Error>>;

pub enum Command {
    /// This client wants location, until it stops or leaves.
    LocationStart(String, Reply),
    LocationStop(String, Reply),
    /// A client left.
    NameLost(String),
}

/// Sends a command to the core and waits for its answer. zbus keeps the
/// interface locked until then: see `Bus`.
async fn ask<T>(
    commands: &Sender<Command>,
    make: impl FnOnce(Sender<Result<T, Error>>) -> Command,
) -> Result<T, Error> {
    let (tx, rx) = async_channel::bounded(1);
    let gone = || Error::Failed("the service is stopping".into());
    commands.send(make(tx)).await.map_err(|_| gone())?;
    rx.recv().await.map_err(|_| gone())?
}

/// A fix as Location1 publishes it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Fix {
    pub latitude: f64,
    pub longitude: f64,
    /// Metres, radius of 68% confidence.
    pub accuracy: f64,
    /// Metres, one standard deviation (68%), as all three below.
    pub vertical_accuracy: Option<f64>,
    /// Metres a second.
    pub speed_accuracy: Option<f64>,
    /// Degrees.
    pub heading_accuracy: Option<f64>,
    /// Metres above the WGS 84 ellipsoid.
    pub altitude: Option<f64>,
    /// Metres a second.
    pub speed: Option<f64>,
    /// Degrees from true north.
    pub heading: Option<f64>,
    /// Unix milliseconds.
    pub time: i64,
}

/// One signal of a satellite, as `Satellites` lists it.
#[derive(Clone, Debug, PartialEq)]
pub struct Satellite {
    /// gps, glonass, galileo, beidou, qzss, sbas, navic.
    pub system: &'static str,
    /// Its number within the constellation.
    pub number: u16,
    /// The band, such as L1 C/A or E5a; empty when unknown.
    pub band: &'static str,
    /// Carrier frequency, Hz.
    pub frequency: Option<f64>,
    /// dB-Hz, while heard.
    pub cn0: Option<f64>,
    /// Degrees.
    pub elevation: Option<f64>,
    pub azimuth: Option<f64>,
    pub tracked: bool,
    pub used: bool,
    pub ephemeris: bool,
    pub almanac: bool,
}

pub type SatelliteEntry = (
    String,
    u16,
    String,
    f64,
    f64,
    f64,
    f64,
    bool,
    bool,
    bool,
    bool,
);

#[derive(Clone, Debug, PartialEq)]
pub struct LocationProps {
    /// off, searching, fixed, unavailable.
    pub state: String,
    pub fix: Option<Fix>,
    pub satellites_used: u32,
    pub satellites_tracked: u32,
    pub satellites: Vec<Satellite>,
}

impl LocationProps {
    pub fn with_state(state: &str) -> Self {
        Self {
            state: state.into(),
            fix: None,
            satellites_used: 0,
            satellites_tracked: 0,
            satellites: Vec::new(),
        }
    }
}

pub type Position = (f64, f64, f64, f64, f64, f64, i64);

pub struct Location {
    props: LocationProps,
    commands: Sender<Command>,
}

fn sender(header: &Header<'_>) -> Result<String, Error> {
    header
        .sender()
        .map(|s| s.to_string())
        .ok_or_else(|| Error::InvalidArgs("no sender".into()))
}

#[interface(name = "org.dmail.Location1")]
impl Location {
    /// off: nobody asks; searching: no fix yet; fixed: Position is current;
    /// unavailable: the modem has no GNSS engine or failed, or the GNSS
    /// receiver's firmware is missing.
    #[zbus(property)]
    fn state(&self) -> String {
        self.props.state.clone()
    }

    /// Latitude and longitude in degrees, accuracy in metres, altitude above
    /// the WGS 84 ellipsoid in metres, speed in metres a second, heading in
    /// degrees from true north, and the fix's Unix time in milliseconds.
    /// NaN for what the fix lacks; all NaN and 0 before the first fix.
    #[zbus(property)]
    fn position(&self) -> Position {
        let Some(f) = &self.props.fix else {
            return (
                f64::NAN,
                f64::NAN,
                f64::NAN,
                f64::NAN,
                f64::NAN,
                f64::NAN,
                0,
            );
        };
        let or_nan = |v: Option<f64>| v.unwrap_or(f64::NAN);
        (
            f.latitude,
            f.longitude,
            f.accuracy,
            or_nan(f.altitude),
            or_nan(f.speed),
            or_nan(f.heading),
            f.time,
        )
    }

    /// Vertical, speed and heading accuracy of the fix in Position: metres,
    /// metres a second and degrees, one standard deviation. NaN for what
    /// the fix lacks.
    #[zbus(property)]
    fn accuracies(&self) -> (f64, f64, f64) {
        let fix = self.props.fix.as_ref();
        let or_nan = |v: Option<f64>| v.unwrap_or(f64::NAN);
        (
            or_nan(fix.and_then(|f| f.vertical_accuracy)),
            or_nan(fix.and_then(|f| f.speed_accuracy)),
            or_nan(fix.and_then(|f| f.heading_accuracy)),
        )
    }

    /// Every signal the engine lists, one entry for each satellite and
    /// band: constellation, number within it, band, carrier frequency (Hz),
    /// C/N0 (dB-Hz), elevation, azimuth (degrees), tracked, used in the last
    /// fix, has ephemeris, has almanac. NaN for what is unknown; C/N0 NaN
    /// while not heard.
    #[zbus(property)]
    fn satellites(&self) -> Vec<SatelliteEntry> {
        let or_nan = |v: Option<f64>| v.unwrap_or(f64::NAN);
        self.props
            .satellites
            .iter()
            .map(|s| {
                (
                    s.system.to_owned(),
                    s.number,
                    s.band.to_owned(),
                    or_nan(s.frequency),
                    or_nan(s.cn0),
                    or_nan(s.elevation),
                    or_nan(s.azimuth),
                    s.tracked,
                    s.used,
                    s.ephemeris,
                    s.almanac,
                )
            })
            .collect()
    }

    /// Satellites the last fix used.
    #[zbus(property)]
    fn satellites_used(&self) -> u32 {
        self.props.satellites_used
    }

    /// Satellites the engine hears now; it searches for more while 0.
    #[zbus(property)]
    fn satellites_tracked(&self) -> u32 {
        self.props.satellites_tracked
    }

    /// The caller wants location until Stop or until it leaves the bus. The
    /// engine runs while anyone wants it.
    async fn start(&self, #[zbus(header)] header: Header<'_>) -> Result<(), Error> {
        let name = sender(&header)?;
        ask(&self.commands, |reply| Command::LocationStart(name, reply)).await
    }

    async fn stop(&self, #[zbus(header)] header: Header<'_>) -> Result<(), Error> {
        let name = sender(&header)?;
        ask(&self.commands, |reply| Command::LocationStop(name, reply)).await
    }
}

/// The engine's handle on the interface: serves it and publishes changes.
///
/// zbus keeps an interface locked while one of its methods waits for the
/// engine's answer, so the engine never takes that lock itself: it hands
/// every change to one publisher task, which applies them in order.
#[derive(Clone)]
pub struct Bus {
    out: Sender<LocationProps>,
    location: Rc<RefCell<LocationProps>>,
}

impl Bus {
    pub async fn serve(
        ex: &LocalExecutor<'static>,
        commands: Sender<Command>,
    ) -> zbus::Result<Self> {
        let props = LocationProps::with_state("off");
        let conn = zbus::connection::Builder::system()?
            .serve_at(
                PATH,
                Location {
                    props: props.clone(),
                    commands: commands.clone(),
                },
            )?
            .name(NAME)?
            .build()
            .await?;
        let (out, changes) = async_channel::unbounded();
        ex.spawn(publish(conn.clone(), changes)).detach();
        ex.spawn(follow_names(conn, commands)).detach();
        Ok(Self {
            out,
            location: Rc::new(RefCell::new(props)),
        })
    }

    /// Changes the properties, announcing the ones that changed.
    pub fn update_location(&self, change: impl FnOnce(&mut LocationProps)) {
        let mut location = self.location.borrow_mut();
        let old = location.clone();
        change(&mut location);
        if *location != old {
            // Closed only once the service stops.
            let _ = self.out.try_send(location.clone());
        }
    }
}

/// Tells the core about every client that leaves the bus, so it can let go of
/// what the client asked for.
async fn follow_names(conn: Connection, commands: Sender<Command>) {
    let stream = async {
        let proxy = zbus::fdo::DBusProxy::new(&conn).await?;
        proxy.receive_name_owner_changed().await
    };
    let mut changes = match stream.await {
        Ok(changes) => changes,
        Err(e) => {
            eprintln!("following bus names: {e}");
            return;
        }
    };
    while let Some(change) = changes.next().await {
        let Ok(args) = change.args() else {
            continue;
        };
        if args.new_owner().is_none() && args.name().starts_with(':') {
            let name = args.name().to_string();
            if commands.send(Command::NameLost(name)).await.is_err() {
                return;
            }
        }
    }
}

async fn publish(conn: Connection, changes: Receiver<LocationProps>) {
    while let Ok(p) = changes.recv().await {
        if let Err(e) = apply(&conn, p).await {
            eprintln!("publishing: {e}");
        }
    }
}

async fn apply(conn: &Connection, p: LocationProps) -> zbus::Result<()> {
    let server = conn.object_server();
    let iface = server.interface::<_, Location>(PATH).await?;
    let mut l = iface.get_mut().await;
    let old = std::mem::replace(&mut l.props, p.clone());
    let e = iface.signal_emitter();
    if old.state != p.state {
        l.state_changed(e).await?;
    }
    // Accuracies first: a client that keeps them has the fix's own
    // when Position changes.
    if old.fix != p.fix {
        l.accuracies_changed(e).await?;
        l.position_changed(e).await?;
    }
    if old.satellites != p.satellites {
        l.satellites_changed(e).await?;
    }
    if old.satellites_used != p.satellites_used {
        l.satellites_used_changed(e).await?;
    }
    if old.satellites_tracked != p.satellites_tracked {
        l.satellites_tracked_changed(e).await?;
    }
    Ok(())
}
