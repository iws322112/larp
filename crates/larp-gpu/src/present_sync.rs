//! The host presentation policy, independent of the title's frame-rate target.

use std::sync::atomic::{AtomicU8, Ordering};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Mode {
    Vsync,
    Vrr,
    Off,
}

pub(crate) struct Control(AtomicU8);

impl Control {
    const fn new() -> Self {
        Self(AtomicU8::new(Mode::Vsync as u8))
    }

    fn set(&self, mode: Mode) -> bool {
        self.0.swap(mode as u8, Ordering::Relaxed) != mode as u8
    }

    pub(crate) fn get(&self) -> Mode {
        match self.0.load(Ordering::Relaxed) {
            n if n == Mode::Vrr as u8 => Mode::Vrr,
            n if n == Mode::Off as u8 => Mode::Off,
            _ => Mode::Vsync,
        }
    }

    /// DXGI sync interval and whether to pass DXGI_PRESENT_ALLOW_TEARING.
    /// For VRR, the swap chain must have been created with ALLOW_TEARING.
    pub(crate) fn parameters(&self, tearing_available: bool) -> (u32, bool) {
        match self.get() {
            Mode::Vrr if tearing_available => (0, true),
            Mode::Off => (0, false),
            Mode::Vsync | Mode::Vrr => (1, false),
        }
    }
}

pub(crate) static CONTROL: Control = Control::new();

/// Set the mode for the next presentation, including generated frames.
pub fn set(mode: Mode) -> bool {
    CONTROL.set(mode)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_live_modes_and_vrr_falls_back_when_the_chain_does_not_allow_it() {
        let control = Control::new();
        assert_eq!(control.parameters(true), (1, false));
        control.set(Mode::Vrr);
        assert_eq!(control.parameters(true), (0, true));
        assert_eq!(control.parameters(false), (1, false));
        control.set(Mode::Off);
        assert_eq!(control.parameters(true), (0, false));
        assert_eq!(control.parameters(false), (0, false));
        control.set(Mode::Vsync);
        assert_eq!(control.parameters(true), (1, false));
    }
}
