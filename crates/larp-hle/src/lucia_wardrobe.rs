#[cfg(test)]
mod tests {
    use super::*;
    const LUCIA: Ped = [5, 6];
    const NEW_LUCIA: Ped = [5, 9];

    #[test]
    fn waits_without_a_ped_and_does_not_restore_another_instance() {
        let c = Control::default();
        assert_eq!(c.action(true, None), Action::Wait);
        assert_eq!(c.action(true, Some(LUCIA)), Action::Remove);
        assert_eq!(c.action(false, Some(LUCIA)), Action::Idle);
        let c = Control {
            changed: Some(LUCIA),
        };
        assert_eq!(c.action(false, Some(NEW_LUCIA)), Action::Wait);
        assert_eq!(c.action(false, Some(LUCIA)), Action::Restore);
    }

    #[test]
    fn accepted_change_does_not_repeat_when_the_same_ped_is_still_loaded() {
        let c = Control {
            changed: Some(LUCIA),
        };
        for _ in 0..10 {
            assert_eq!(c.action(true, Some(LUCIA)), Action::Observe);
        }
        assert_eq!(c.action(true, None), Action::Wait);
        assert_eq!(c.action(true, Some(NEW_LUCIA)), Action::Wait);
    }
}
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering::Relaxed};

pub type Ped = [u64; 2];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    Idle,
    Wait,
    Remove,
    Observe,
    Restore,
}

#[derive(Default)]
pub struct Control {
    pub changed: Option<Ped>,
}

impl Control {
    pub fn action(&self, on: bool, ped: Option<Ped>) -> Action {
        match (on, self.changed, ped) {
            (false, None, _) => Action::Idle,
            (false, Some(previous), Some(ped)) if previous == ped => Action::Restore,
            (true, None, Some(_)) => Action::Remove,
            (true, Some(previous), Some(ped)) if previous == ped => Action::Observe,
            _ => Action::Wait,
        }
    }
}

#[derive(Clone, Copy)]
#[repr(u8)]
pub enum Status {
    Ready,
    Waiting,
    Applied,
    RestoreRequested,
    Fault,
    RemovalRequested,
    NoMatchingClothes,
    ClothesListed,
}

static AVAILABLE: AtomicBool = AtomicBool::new(false);
static WANTED: AtomicBool = AtomicBool::new(false);
static STATUS: AtomicU8 = AtomicU8::new(Status::Ready as u8);

pub fn enable() {
    AVAILABLE.store(true, Relaxed);
}

pub fn available() -> bool {
    AVAILABLE.load(Relaxed)
}

pub fn wanted() -> bool {
    WANTED.load(Relaxed)
}

pub fn ask(on: bool) {
    if available() && STATUS.load(Relaxed) != Status::Fault as u8 {
        WANTED.store(on, Relaxed);
        status(if on { Status::Waiting } else { Status::Ready });
    }
}

pub fn status(status: Status) {
    STATUS.store(status as u8, Relaxed);
    if matches!(status, Status::Fault) {
        WANTED.store(false, Relaxed);
    }
}

pub fn status_text() -> &'static str {
    match STATUS.load(Relaxed) {
        n if n == Status::Waiting as u8 => "Waiting for Lucia to load",
        n if n == Status::Applied as u8 => "Wardrobe change applied this session",
        n if n == Status::RestoreRequested as u8 => "Outfit restore requested",
        n if n == Status::Fault as u8 => "Disabled for this session after a wardrobe call failed",
        n if n == Status::RemovalRequested as u8 => "Wardrobe change requested for loaded Lucia",
        n if n == Status::NoMatchingClothes as u8 => "Loaded Lucia has no matching clothing layers",
        n if n == Status::ClothesListed as u8 => {
            "Clothing is still listed. Toggle off and on to retry."
        }
        _ => "Off. Does not change the saved wardrobe.",
    }
}
