//! The part of dmail's `bus` that its `nmea.rs` names: a reader of the NMEA
//! socket came or went.

use async_channel::Sender;

pub type Reply = Sender<Result<(), String>>;

pub enum Command {
    LocationStart(String, Reply),
    NameLost(String),
}
