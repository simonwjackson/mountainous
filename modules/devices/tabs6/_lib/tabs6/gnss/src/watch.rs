//! By hand: one session for some minutes, and what the engine hears and finds.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use async_executor::LocalExecutor;
use async_io::Timer;
use async_signal::Signals;
use futures_lite::future;

use crate::location::{self, Report, Satellite};
use crate::session::{Event, Session};
use crate::stopped;

const EVERY: Duration = Duration::from_secs(10);

enum Next {
    Stop(&'static str),
    Line,
    Session(Result<Event, String>),
}

#[derive(Default)]
struct Seen {
    satellites: Vec<Satellite>,
    report: Option<Report>,
    lists: u32,
    reports: u32,
    fixes: u32,
    first: Option<u64>,
    best: Option<f32>,
}

pub async fn watch(
    ex: &LocalExecutor<'_>,
    mut signals: Signals,
    time: Duration,
    exact: bool,
    xtra: Option<PathBuf>,
) -> Result<(), String> {
    let session = Session::open(ex, xtra).await?;
    let began = Instant::now();
    let mut line = began + EVERY;
    let mut seen = Seen::default();
    let end = loop {
        let stop = async {
            stopped(&mut signals).await;
            Next::Stop("stopped")
        };
        let over = async {
            Timer::at(began + time).await;
            Next::Stop("time is up")
        };
        let tick = async {
            Timer::at(line).await;
            Next::Line
        };
        let event = async { Next::Session(session.event().await) };
        match future::or(future::or(stop, over), future::or(tick, event)).await {
            Next::Stop(why) => break Ok(why),
            Next::Line => {
                line += EVERY;
                println!("{:>4} s  {}", began.elapsed().as_secs(), seen.line(exact));
            }
            Next::Session(Ok(Event::Message(msg))) => {
                session.answer(ex, &msg).await;
                match msg.id {
                    location::SATELLITES => {
                        seen.lists += 1;
                        seen.satellites = location::parse_satellites(&msg).unwrap_or_default();
                    }
                    location::POSITION_REPORT => {
                        if let Some(r) = location::parse_report(&msg) {
                            seen.take(r, began.elapsed().as_secs());
                        }
                    }
                    _ => {}
                }
            }
            Next::Session(Ok(Event::Gone)) => break Err("the modem went away".to_string()),
            Next::Session(Err(e)) => break Err(e),
        }
    };
    // The service is gone: there is nothing to close.
    let why = end?;
    println!("{why} after {} s", began.elapsed().as_secs());
    session.close().await;
    println!("{}", seen.summary());
    Ok(())
}

impl Seen {
    fn take(&mut self, r: Report, at: u64) {
        self.reports += 1;
        if r.is_fix() {
            self.fixes += 1;
            if self.first.is_none() {
                self.first = Some(at);
                println!("{at:>4} s  FIRST FIX");
            }
            if let Some(a) = r.accuracy {
                self.best = Some(self.best.map_or(a, |b| b.min(a)));
            }
        }
        self.report = Some(r);
    }

    fn line(&self, exact: bool) -> String {
        let state = match &self.report {
            None => "no report yet".into(),
            Some(r) if r.is_fix() => fix(r, exact),
            Some(r) => location::status_name(r.status).into(),
        };
        format!("{}; {state}", satellites(&self.satellites))
    }

    fn summary(&self) -> String {
        let first = self
            .first
            .map_or("no fix".into(), |s| format!("first fix after {s} s"));
        let best = self
            .best
            .map_or(String::new(), |b| format!(", best ±{b:.0} m"));
        format!(
            "{first}{best}; {} satellite lists, {} reports, {} fixes",
            self.lists, self.reports, self.fixes
        )
    }
}

/// How many satellites the engine hears, of which systems, and how strong the
/// best four are: a fix needs four, and about 30 dB-Hz or more for their orbits.
fn satellites(list: &[Satellite]) -> String {
    let mut heard: BTreeMap<(u32, u16), f32> = BTreeMap::new();
    for s in list.iter().filter(|s| s.tracked) {
        let best = heard.entry((s.system, s.id)).or_default();
        *best = best.max(s.cn0.unwrap_or(0.0));
    }
    let mut systems: BTreeMap<&str, u32> = BTreeMap::new();
    for (system, _) in heard.keys() {
        *systems
            .entry(location::system_name(*system).unwrap_or("other"))
            .or_default() += 1;
    }
    let systems: Vec<_> = systems.iter().map(|(s, n)| format!("{s} {n}")).collect();
    let mut strength: Vec<f32> = heard.into_values().collect();
    strength.sort_by(|a, b| b.total_cmp(a));
    let best: Vec<_> = strength.iter().take(4).map(|v| format!("{v:.0}")).collect();
    let (heard, listed) = (strength.len(), list.len());
    if heard == 0 {
        return format!("hears 0 satellites, looks for {listed}");
    }
    format!(
        "hears {heard} ({}), best {} dB-Hz",
        systems.join(", "),
        best.join(" ")
    )
}

fn fix(r: &Report, exact: bool) -> String {
    let (lat, lon) = (r.latitude.unwrap_or(0.0), r.longitude.unwrap_or(0.0));
    let position = if exact {
        format!("{lat:.6} {lon:.6}")
    } else {
        format!("about {lat:.2} {lon:.2}")
    };
    let accuracy = r.accuracy.map_or("?".into(), |a| format!("{a:.0}"));
    let percent = r.confidence.map_or(String::new(), |c| format!(" ({c} %)"));
    format!(
        "fix {position}, ±{accuracy} m{percent}, {} satellites used",
        r.used
    )
}
