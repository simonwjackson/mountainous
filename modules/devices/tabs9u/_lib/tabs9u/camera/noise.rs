//! A stand-in for braun in the virtual machine, which has no camera: the four cameras of
//! the tablet on the system bus, each with noise around a level of its own, 20 more in red
//! and 20 less in blue, so that a wrong colour matrix or range shows.

use std::collections::HashMap;
use std::os::fd::AsFd;
use std::time::Duration;

use braun::proto::{self, Reply, Request, Shared};
use braun::{NAME, PATH};
use zbus::zvariant::{OwnedFd, OwnedValue, Str};

const SLOTS: u32 = 3;
/// Id, facing, role, preview size and level.
const CAMERAS: [(&str, &str, &str, u32, u32, u8); 4] = [
    ("hi1337-0020", "front", "main", 852, 639, 50),
    ("hi1337-0021-back", "back", "main", 688, 516, 90),
    ("hi1337-0021-front", "front", "ultrawide", 1000, 750, 130),
    ("hi847", "back", "ultrawide", 816, 612, 170),
];

struct Service;

#[zbus::interface(name = "org.braun.Camera1")]
impl Service {
    fn connect(&self) -> zbus::fdo::Result<OwnedFd> {
        let (ours, theirs) = proto::pair().map_err(|error| zbus::fdo::Error::Failed(error.to_string()))?;
        std::thread::spawn(move || serve(ours));
        Ok(theirs.into())
    }

    #[zbus(property)]
    fn cameras(&self) -> Vec<HashMap<String, OwnedValue>> {
        CAMERAS
            .iter()
            .map(|&(id, facing, role, width, height, _)| {
                let text = |value: &str| OwnedValue::from(Str::from(value.to_string()));
                HashMap::from([
                    ("id".to_string(), text(id)),
                    ("name".to_string(), text(&id.to_uppercase())),
                    ("facing".to_string(), text(facing)),
                    ("role".to_string(), text(role)),
                    ("width".to_string(), OwnedValue::from(width)),
                    ("height".to_string(), OwnedValue::from(height)),
                    ("lens".to_string(), OwnedValue::from(false)),
                    ("tuned".to_string(), OwnedValue::from(false)),
                ])
            })
            .collect()
    }
}

/// One client: the camera it opens, until it closes it or leaves.
fn serve(socket: std::os::fd::OwnedFd) {
    let mut open: Option<(Shared, u32, u32, u8)> = None;
    let mut held = [false; SLOTS as usize];
    let mut noise = 1u32;
    let mut sequence = 0;
    loop {
        loop {
            match proto::recv(socket.as_fd(), open.is_none()) {
                Ok(Some((bytes, _))) => match Request::decode(&bytes) {
                    Some(Request::Open(id)) => {
                        let Some(&(_, _, _, width, height, level)) = CAMERAS.iter().find(|camera| camera.0 == id) else {
                            let _ = proto::send(socket.as_fd(), &Reply::Failed(0, format!("no camera {id}")).encode(), &[]);
                            continue;
                        };
                        let slot_bytes = width * height * 4;
                        let shared = Shared::create((SLOTS * slot_bytes) as usize).expect("memory");
                        let opened = Reply::Opened { width, height, lens: false, slots: SLOTS, slot_bytes };
                        if proto::send(socket.as_fd(), &opened.encode(), &[shared.fd()]).is_err() {
                            return;
                        }
                        held = [false; SLOTS as usize];
                        open = Some((shared, width, height, level));
                    }
                    Some(Request::Close) => open = None,
                    Some(Request::Release(slot)) => held[slot as usize] = false,
                    _ => {}
                },
                Ok(None) => break,
                Err(_) => return,
            }
        }
        std::thread::sleep(Duration::from_millis(33));
        let Some((shared, width, height, level)) = &mut open else { continue };
        let Some(slot) = held.iter().position(|held| !held) else { continue };
        let mut pixels = Vec::with_capacity((*width * *height * 4) as usize);
        for _ in 0..*width * *height {
            // xorshift
            noise ^= noise << 13;
            noise ^= noise >> 17;
            noise ^= noise << 5;
            let grey = *level - 16 + (noise >> 27) as u8;
            pixels.extend_from_slice(&[grey - 20, grey, grey + 20, 255]);
        }
        shared.write(slot * pixels.len(), &pixels);
        held[slot] = true;
        sequence += 1;
        let frame = Reply::Frame { slot: slot as u32, width: *width, height: *height, sequence };
        if proto::send(socket.as_fd(), &frame.encode(), &[]).is_err() {
            return;
        }
    }
}

fn main() -> zbus::Result<()> {
    let _connection = zbus::blocking::connection::Builder::system()?.serve_at(PATH, Service)?.name(NAME)?.build()?;
    loop {
        std::thread::park();
    }
}
