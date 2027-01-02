//! For GeoClue: fixes as NMEA on a socket. GeoClue connects while an app asks
//! for an exact position, and only then a session is open.

use std::collections::BTreeSet;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use async_executor::LocalExecutor;
use async_io::Timer;
use async_signal::Signals;
use futures_lite::future;

use crate::bus::Command;
use crate::session::{Event, Session};
use crate::{location, log, nmea, stopped};

/// After a session that did not start, the modem is left alone for this long.
const PAUSE: Duration = Duration::from_secs(60);

enum Next {
    Stop,
    Retry,
    Command(Command),
    Session(Result<Event, String>),
}

/// Ends with a signal only. GeoClue reads a closed socket in a loop that takes a
/// whole processor, so a reader without a session stays connected and hears
/// nothing.
///
/// When the modem goes away during a session, no other session starts until this
/// program does: if the engine is what crashed the modem, and Wi-Fi with it, that
/// must not happen in a loop.
pub async fn serve(
    ex: &LocalExecutor<'static>,
    mut signals: Signals,
    xtra: Option<PathBuf>,
) -> Result<(), String> {
    let (tx, commands) = async_channel::unbounded();
    let feed = nmea::serve(ex, tx);
    if !std::path::Path::new(nmea::SOCKET).exists() {
        return Err(format!("no {}: is GeoClue installed?", nmea::SOCKET));
    }
    let mut readers = BTreeSet::new();
    let mut session: Option<Session> = None;
    let mut failed: Option<Instant> = None;
    let mut over = false;
    let mut fixed = false;
    loop {
        if session.is_none()
            && !over
            && !readers.is_empty()
            && failed.is_none_or(|at| at.elapsed() >= PAUSE)
        {
            match Session::open(ex, xtra.clone()).await {
                Ok(s) => {
                    session = Some(s);
                    failed = None;
                    fixed = false;
                }
                Err(e) => {
                    log(e);
                    failed = Some(Instant::now());
                }
            }
        }
        let stop = async {
            stopped(&mut signals).await;
            Next::Stop
        };
        let command = async {
            match commands.recv().await {
                Ok(command) => Next::Command(command),
                Err(_) => future::pending().await,
            }
        };
        let event = async {
            match (&session, failed) {
                (Some(s), _) => Next::Session(s.event().await),
                (None, Some(at)) if !over && !readers.is_empty() => {
                    Timer::at(at + PAUSE).await;
                    Next::Retry
                }
                _ => future::pending().await,
            }
        };
        match future::or(stop, future::or(command, event)).await {
            Next::Stop => {
                if let Some(s) = session.take() {
                    s.close().await;
                }
                return Ok(());
            }
            Next::Retry => {}
            Next::Command(Command::LocationStart(name, reply)) => {
                readers.insert(name);
                let _ = reply.send(Ok(())).await;
            }
            Next::Command(Command::NameLost(name)) => {
                readers.remove(&name);
                if readers.is_empty()
                    && let Some(s) = session.take()
                {
                    s.close().await;
                }
            }
            Next::Session(Ok(Event::Message(msg))) => {
                if let Some(s) = &session {
                    s.answer(ex, &msg).await;
                }
                if msg.id == location::POSITION_REPORT
                    && let Some(r) = location::parse_report(&msg)
                {
                    if r.is_fix() && !fixed {
                        fixed = true;
                        log("first fix"); // Never the position: the journal stays.
                    }
                    feed.send(&r);
                }
            }
            Next::Session(end) => {
                let why = end.err().unwrap_or("the modem went away".into());
                log(format!("{why} during a session: no GPS until the next start"));
                session = None;
                over = true;
            }
        }
    }
}
