//! cheetah-gnssd: runs the phone's GNSS receiver while someone wants to know
//! where they are, and gives its fixes to GeoClue (NMEA) and droidloom
//! (`org.dmail.Location1`). The engine is phonewave's (see `bcm`).

mod bcm;
mod bus;
mod location;
mod nmea;

use std::process::ExitCode;

use async_executor::LocalExecutor;
use async_signal::{Signal, Signals};
use futures_lite::{StreamExt, future};

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<(), String> {
    let mut signals =
        Signals::new([Signal::Term, Signal::Int]).map_err(|e| format!("signals: {e}"))?;
    let path = bcm::find().ok_or("no GNSS receiver of type BRCM")?;
    let ex = LocalExecutor::new();
    future::block_on(ex.run(async {
        let (commands_tx, commands) = async_channel::unbounded();
        let feed = nmea::serve(&ex, commands_tx.clone());
        let bus = bus::Bus::serve(&ex, commands_tx)
            .await
            .map_err(|e| format!("D-Bus: {e}"))?;
        // Leaving closes the device, which puts the receiver in standby.
        future::or(bcm::serve(&ex, path, &bus, &feed, commands), async {
            signals.next().await;
        })
        .await;
        Ok(())
    }))
}
