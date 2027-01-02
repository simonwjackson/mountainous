//! The GNSS engine in the Tab S6's modem, over QMI LOC (QRTR service 16).
//!
//! qmi.rs, qrtr.rs, location.rs, nmea.rs and xtra.rs are dmail's, the modem
//! service of asama; package.nix copies them in. dmail itself also wants a SIM,
//! a network and mobile data, which this tablet has not. This program opens
//! no other service of the modem and sets no operating mode: Wi-Fi runs in the
//! same firmware.

mod bus;
#[allow(dead_code)]
mod location;
#[allow(dead_code)]
mod nmea;
#[allow(dead_code)]
mod qmi;
#[allow(dead_code)]
mod qrtr;
mod serve;
mod session;
mod watch;
#[allow(dead_code)]
mod xtra;

use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use async_executor::LocalExecutor;
use async_signal::{Signal, Signals};
use futures_lite::future;

const USAGE: &str = "usage: tabs6-gnss look
       tabs6-gnss watch MINUTES [--exact] [--xtra DIR]
       tabs6-gnss serve [--xtra DIR]
--exact prints the whole position, else about 1 km. --xtra asks
path1.xtracloud.net (Qualcomm) for predicted orbits and keeps them in DIR.";

fn log(what: impl std::fmt::Display) {
    eprintln!("tabs6-gnss: {what}");
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            log(e);
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    let command = args.next().ok_or(USAGE)?;
    let mut minutes = None;
    let mut exact = false;
    let mut xtra: Option<PathBuf> = None;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--exact" => exact = true,
            "--xtra" => xtra = Some(args.next().ok_or(USAGE)?.into()),
            n if minutes.is_none() => minutes = Some(n.parse::<u64>().map_err(|_| USAGE)?),
            _ => return Err(USAGE.into()),
        }
    }
    let signals = Signals::new([Signal::Term, Signal::Int]).map_err(|e| format!("signals: {e}"))?;
    let ex = LocalExecutor::new();
    async_io::block_on(ex.run(async {
        match (command.as_str(), minutes) {
            ("look", None) => session::look().await,
            ("watch", Some(n @ 1..=60)) => {
                watch::watch(&ex, signals, Duration::from_secs(n * 60), exact, xtra).await
            }
            ("serve", None) => serve::serve(&ex, signals, xtra).await,
            _ => Err(USAGE.into()),
        }
    }))
}

/// Ends with the first signal.
async fn stopped(signals: &mut Signals) {
    use futures_lite::StreamExt;
    if signals.next().await.is_none() {
        future::pending::<()>().await;
    }
}
