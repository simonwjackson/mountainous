//! One session of the engine: opened for somebody who asks, closed after.

use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use async_executor::{LocalExecutor, Task};
use futures_lite::future;

use crate::location::{self, LOCK_ALL, LOCK_MOBILE, LOCK_NONE};
use crate::qmi::{Client, Message, service};
use crate::qrtr::{Addr, Event as Name, Lookup};
use crate::{log, xtra};

const ID: u8 = 1;
/// After a refresh of the predicted orbits failed.
const XTRA_RETRY: Duration = Duration::from_secs(600);

pub struct Session {
    addr: Addr,
    client: Client,
    lookup: Lookup,
    /// The lock the engine had, when it kept sessions like this one out.
    locked: Option<u32>,
    xtra: Option<PathBuf>,
    refresh: RefCell<Option<Task<()>>>,
    refreshed: Cell<Option<Instant>>,
    told: Cell<bool>,
}

pub enum Event {
    Message(Message),
    /// The location service is gone: the modem crashed or stops.
    Gone,
}

async fn find() -> Result<(Lookup, Addr), String> {
    let lookup = Lookup::new(service::LOC)
        .await
        .map_err(|e| format!("QRTR: {e}"))?;
    match lookup.listed().await {
        Ok(Some(s)) => Ok((lookup, s.addr)),
        Ok(None) => Err("the modem offers no location service".into()),
        Err(e) => Err(format!("QRTR: {e}")),
    }
}

fn client(addr: Addr) -> Result<Client, String> {
    Client::new(addr).map_err(|e| format!("QMI client: {e}"))
}

fn lock_name(lock: u32) -> &'static str {
    match lock {
        LOCK_NONE => "open",
        LOCK_MOBILE => "locked for the tablet's own requests",
        location::LOCK_NETWORK => "locked for the network's requests",
        LOCK_ALL => "locked",
        _ => "unknown",
    }
}

/// What the engine says about itself. Starts and changes nothing.
pub async fn look() -> Result<(), String> {
    let (_, addr) = find().await?;
    println!("location service: node {}, port {}", addr.node, addr.port);
    let ctl = client(addr)?;
    match location::engine_lock(&ctl).await {
        Ok(lock) => println!("engine: {}", lock_name(lock)),
        Err(e) => println!("engine lock: {e}"),
    }
    match location::operation_mode(&ctl).await {
        Ok(mode) => println!("positions: {}", location::mode_name(mode)),
        Err(e) => println!("how it finds positions: {e}"),
    }
    match location::xtra_validity(&ctl).await {
        Ok(Some((start, hours))) => {
            let age = now().saturating_sub(start) / 3600;
            println!("predicted orbits: for {hours} h, from {age} h ago");
        }
        Ok(None) => println!("predicted orbits: none"),
        Err(e) => println!("predicted orbits: {e}"),
    }
    Ok(())
}

impl Session {
    /// `xtra`: where predicted orbits are kept, when they may be fetched.
    pub async fn open(ex: &LocalExecutor<'_>, xtra: Option<PathBuf>) -> Result<Self, String> {
        let (lookup, addr) = find().await?;
        let ctl = client(addr)?;
        let locked = match location::engine_lock(&ctl).await {
            Ok(lock) => Some(lock).filter(|l| matches!(*l, LOCK_MOBILE | LOCK_ALL)),
            Err(e) => {
                log(format!("engine lock: {e}"));
                None
            }
        };
        if locked.is_some() {
            location::set_engine_lock(&ctl, LOCK_NONE)
                .await
                .map_err(|e| format!("unlocking the engine: {e}"))?;
        }
        let session = Self {
            addr,
            client: client(addr)?,
            lookup,
            locked,
            xtra,
            refresh: RefCell::default(),
            refreshed: Cell::default(),
            told: Cell::default(),
        };
        if let Err(e) = session.start().await {
            session.restore_lock().await;
            return Err(e);
        }
        session.refresh_orbits(ex);
        Ok(session)
    }

    async fn start(&self) -> Result<(), String> {
        let kind = location::register(&self.client)
            .await
            .map_err(|e| format!("registering for reports: {e}"))?;
        self.give_time().await;
        location::start(&self.client, ID)
            .await
            .map_err(|e| format!("starting the session: {e}"))?;
        log(format!("session open, as the {kind} client"));
        Ok(())
    }

    /// The tablet's own clock, when it is synchronized. Asks no server.
    async fn give_time(&self) {
        let given = match Client::new(self.addr) {
            Ok(ctl) => location::inject_time(&ctl).await,
            Err(e) => Err(e.into()),
        };
        match given {
            Ok(true) => log("gave the engine the time"),
            Ok(false) => log("the clock is not synchronized: no time for the engine"),
            Err(e) => log(format!("giving the time: {e}")),
        }
    }

    /// What comes next. Dropping the wait loses nothing.
    pub async fn event(&self) -> Result<Event, String> {
        let message = async {
            match self.client.indication().await {
                Ok(msg) => Ok(Event::Message(msg)),
                Err(e) => Err(format!("the session's socket: {e}")),
            }
        };
        let gone = async {
            loop {
                match self.lookup.next().await {
                    Ok(Name::Down(s)) if s.addr == self.addr => return Ok(Event::Gone),
                    Ok(_) => {}
                    Err(e) => return Err(format!("QRTR: {e}")),
                }
            }
        };
        future::or(gone, message).await
    }

    /// The engine's own requests; everything else is the caller's.
    pub async fn answer(&self, ex: &LocalExecutor<'_>, msg: &Message) {
        match msg.id {
            location::INJECT_TIME_WANTED => self.give_time().await,
            location::XTRA_WANTED if self.xtra.is_some() => self.refresh_orbits(ex),
            location::XTRA_WANTED if !self.told.replace(true) => {
                log("the engine asks for predicted orbits; not given, the option is off");
            }
            _ => {}
        }
    }

    fn refresh_orbits(&self, ex: &LocalExecutor<'_>) {
        let Some(dir) = self.xtra.clone() else { return };
        if self.refreshed.get().is_some_and(|at| at.elapsed() < XTRA_RETRY) {
            return;
        }
        self.refreshed.set(Some(Instant::now()));
        let addr = self.addr;
        *self.refresh.borrow_mut() = Some(ex.spawn(async move {
            match orbits(addr, dir).await {
                Ok(done) => log(format!("predicted orbits: {done}")),
                Err(e) => log(format!("predicted orbits: {e}")),
            }
        }));
    }

    /// Ends the session and leaves the engine as it was.
    pub async fn close(self) {
        drop(self.refresh.take());
        match location::stop(&self.client, ID).await {
            Ok(()) => log("session closed"),
            // The modem ends the session with the socket.
            Err(e) => log(format!("closing the session: {e}; closing its socket")),
        }
        self.restore_lock().await;
    }

    async fn restore_lock(&self) {
        let Some(lock) = self.locked else { return };
        let done = match Client::new(self.addr) {
            Ok(ctl) => location::set_engine_lock(&ctl, lock).await,
            Err(e) => Err(e.into()),
        };
        match done {
            Ok(()) => log(format!("engine: {} again", lock_name(lock))),
            Err(e) => log(format!("locking the engine again: {e}")),
        }
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// As dmail: a file younger than a day is given again, else a new one fetched.
async fn orbits(addr: Addr, dir: PathBuf) -> Result<String, String> {
    let ctl = client(addr)?;
    let has = location::xtra_validity(&ctl)
        .await
        .map_err(|e| format!("asking for their age: {e}"))?;
    if let Some((start, hours)) = has
        && now().saturating_sub(start) < xtra::MAX_AGE.as_secs()
        && start + u64::from(hours) * 3600 > now()
    {
        return Ok("the engine's are current".into());
    }
    let (data, from) = match xtra::fresh(&dir) {
        Some(data) => (data, "kept"),
        None => (
            blocking::unblock(move || xtra::download(&dir)).await?,
            "fetched from xtracloud.net",
        ),
    };
    location::inject_xtra(&ctl, &data)
        .await
        .map_err(|e| format!("giving them: {e}"))?;
    Ok(format!("{from}, {} KiB given", data.len() / 1024))
}
