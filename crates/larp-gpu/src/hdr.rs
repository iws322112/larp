//! HDR10 presentation (`LARP_HDR=1`; `LARP_HDR=sdr` is HDR built from the
//! title's SDR picture instead, `crate::planes`): queries the host display's HDR luminance
//! via `IDXGIOutput6::GetDesc1` for `XDisplayTryEnableHdrMode` and configures
//! the swap chain color space (`DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020`).
//!
//! Ported from Darner (`host/hdr.rs`, GPL-3.0-or-later).

use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};

use windows::Win32::Graphics::Dxgi::Common::{
    DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709,
    DXGI_FORMAT, DXGI_FORMAT_R10G10B10A2_UNORM,
};
use windows::Win32::Foundation::POINT;
use windows::Win32::Graphics::Gdi::{MONITOR_DEFAULTTOPRIMARY, MonitorFromPoint, MonitorFromWindow};
use windows::Win32::Graphics::Dxgi::{
    CreateDXGIFactory2, DXGI_CREATE_FACTORY_FLAGS,
    CreateDXGIFactory1, DXGI_OUTPUT_DESC1, IDXGIFactory1, IDXGIOutput6, IDXGISwapChain3,
};
use windows::core::Interface;

static HDR_ACTIVE: AtomicBool = AtomicBool::new(false);

/// Whether HDR10 output was opted in via `LARP_HDR=1`. Never with
/// `LARP_HDR=sdr` (`crate::planes`): the title then stays in SDR, which that
/// needs.
pub fn hdr_enabled() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| {
        let asked = std::env::var("LARP_HDR").is_ok_and(|v| asked_on(&v))
            || std::env::var("DARNER_HDR").is_ok_and(|v| asked_on(&v));
        asked && !crate::planes::hdr_wanted()
    })
}

/// Whether a `LARP_HDR` value asks for HDR10: `1`, the spaces around it
/// left out (a cmd line's `set LARP_HDR=1 && ...` leaves `1 `, which kept
/// HDR off with nothing said), as `LARP_HDR_PAPER_WHITE` is read.
fn asked_on(value: &str) -> bool {
    value.trim() == "1"
}

#[cfg(test)]
mod tests {
    use super::asked_on;

    #[test]
    fn hdr_is_asked_for_by_1_with_spaces_around_it() {
        // `set LARP_HDR=1 && larp.exe ...` in cmd leaves `1 `.
        for v in ["1", "1 ", " 1", "\t1\r\n"] {
            assert!(asked_on(v), "{v:?} asks for HDR");
        }
        for v in ["", "0", " 0 ", "10", "on"] {
            assert!(!asked_on(v), "{v:?} does not");
        }
    }
}

/// Whether the swap chain is currently presenting HDR (PQ or scRGB).
pub fn hdr_active() -> bool {
    HDR_ACTIVE.load(Ordering::Relaxed)
}

/// Records the color space applied by the Wine scRGB presenter.
pub(crate) fn set_scrgb_active(active: bool) {
    HDR_ACTIVE.store(active, Ordering::Relaxed);
}

fn paper_white_cell() -> &'static AtomicU32 {
    static NITS: OnceLock<AtomicU32> = OnceLock::new();
    NITS.get_or_init(|| {
        let val = std::env::var("LARP_HDR_PAPER_WHITE")
            .or_else(|_| std::env::var("LARP_RENODX_PAPER_WHITE"))
            .or_else(|_| std::env::var("DARNER_HDR_PAPER_WHITE"))
            .or_else(|_| std::env::var("DARNER_RENODX_PAPER_WHITE"))
            .ok()
            .and_then(|s| s.trim().parse::<f32>().ok())
            .filter(|v| v.is_finite())
            .unwrap_or(if crate::host::on_wine() { 203.0 } else { 150.0 })
            .clamp(80.0, 500.0);
        AtomicU32::new(val.to_bits())
    })
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Encoding {
    Sdr,
    Pq,
}

impl Encoding {
    /// DXGI full-range RGB color spaces. Never guess PQ from a 10-bit format.
    pub(crate) fn from_plane(color: u32) -> Option<Self> {
        match color {
            0 => Some(Self::Sdr), // RGB_FULL_G22_NONE_P709
            12 => Some(Self::Pq), // RGB_FULL_G2084_NONE_P2020
            _ => None,
        }
    }

    pub(crate) fn valid_base(self, format: i32) -> bool {
        self == Self::Sdr || format == 24 // R10G10B10A2_UNORM
    }
}

#[cfg(test)]
mod encoding_tests {
    use super::*;

    #[test]
    fn only_explicit_full_range_pq_in_a_ten_bit_target_is_hdr10() {
        assert_eq!(Encoding::from_plane(0), Some(Encoding::Sdr));
        assert_eq!(Encoding::from_plane(12), Some(Encoding::Pq));
        assert_eq!(Encoding::from_plane(2), None);
        assert_eq!(Encoding::from_plane(u32::MAX), None);
        assert!(Encoding::Pq.valid_base(24));
        assert!(!Encoding::Pq.valid_base(28));
        assert!(Encoding::Sdr.valid_base(24));
    }
}

fn output_luminance() -> Option<[f32; 3]> {
    // SAFETY: monitor and DXGI enumeration only. No display mode is changed.
    unsafe {
        let monitor = match crate::host::title_window() {
            Some(hwnd) => MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY),
            None => MonitorFromPoint(POINT::default(), MONITOR_DEFAULTTOPRIMARY),
        };
        let factory: IDXGIFactory1 = CreateDXGIFactory2(DXGI_CREATE_FACTORY_FLAGS(0)).ok()?;
        for i in 0.. {
            let Ok(adapter) = factory.EnumAdapters1(i) else {
                break;
            };
            for j in 0.. {
                let Ok(output) = adapter.EnumOutputs(j) else {
                    break;
                };
                let Ok(output) = output.cast::<IDXGIOutput6>() else {
                    continue;
                };
                let Ok(desc) = output.GetDesc1() else {
                    continue;
                };
                if desc.Monitor != monitor || !desc.AttachedToDesktop.as_bool() {
                    continue;
                }
                if desc.ColorSpace != DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020
                    || desc.BitsPerColor < 10
                {
                    return None;
                }
                let (min, peak, full) = (
                    desc.MinLuminance,
                    desc.MaxLuminance,
                    desc.MaxFullFrameLuminance,
                );
                let peak = if peak.is_finite() && peak > 0.0 {
                    peak
                } else {
                    1000.0
                };
                let min = if min.is_finite() && min > 0.0 && min < peak {
                    min
                } else {
                    0.01
                };
                let full = if full.is_finite() && full > min && full <= peak {
                    full
                } else {
                    peak
                };
                return Some([min, peak, full]);
            }
        }
    }
    None
}

/// SDR UI paper white brightness in nits on an HDR10 output (`LARP_HDR_PAPER_WHITE`, 80..=500, default 150).
pub fn paper_white() -> f32 {
    f32::from_bits(paper_white_cell().load(Ordering::Relaxed))
}

/// Updates SDR/UI paper white brightness in nits live from settings.
pub fn set_paper_white(nits: f32) {
    let clamped = if nits.is_finite() { nits.clamp(80.0, 500.0) } else { 150.0 };
    paper_white_cell().store(clamped.to_bits(), Ordering::Relaxed);
}

/// Peak luminance reported for the active HDR display, or `1000.0` nits.
pub fn max_nits() -> f32 {
    display_info().map_or(1000.0, |i| i[1]).clamp(200.0, 10_000.0)
}

fn output_desc() -> Option<DXGI_OUTPUT_DESC1> {
    unsafe {
        let factory: IDXGIFactory1 = CreateDXGIFactory1().ok()?;
        let adapter = factory.EnumAdapters1(0).ok()?;
        let output = adapter.EnumOutputs(0).ok()?;
        let output6: IDXGIOutput6 = output.cast().ok()?;
        output6.GetDesc1().ok()
    }
}

/// Host display HDR luminance `[min, max, max_full_frame]` in nits when
/// `LARP_HDR=1` and the Windows display is in HDR mode.
pub fn display_info() -> Option<[f32; 3]> {
    static INFO: OnceLock<Option<[f32; 3]>> = OnceLock::new();
    *INFO.get_or_init(|| {
        if !hdr_enabled() {
            return None;
        }
        if crate::host::on_wine() {
            return output_luminance();
        }
        let Some(d) = output_desc() else {
            tracing::warn!("HDR: could not query DXGI output; falling back to SDR");
            return None;
        };
        tracing::info!(
            color_space = d.ColorSpace.0,
            min_nits = d.MinLuminance,
            max_nits = d.MaxLuminance,
            max_full_nits = d.MaxFullFrameLuminance,
            "HDR display output queried via DXGI"
        );
        if d.ColorSpace != DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 {
            tracing::warn!(
                color_space = d.ColorSpace.0,
                "HDR: Windows display is not in HDR mode; falling back to SDR"
            );
            return None;
        }
        let override_max = std::env::var("LARP_HDR_MAX_NITS")
            .or_else(|_| std::env::var("DARNER_HDR_MAX_NITS"))
            .ok()
            .and_then(|v| v.trim().parse::<f32>().ok())
            .map(|n| n.clamp(200.0, 10_000.0));
        let min = if d.MinLuminance > 0.0 && d.MinLuminance.is_finite() {
            d.MinLuminance
        } else {
            0.001
        };
        let mut max = if d.MaxLuminance > 100.0 && d.MaxLuminance.is_finite() {
            d.MaxLuminance
        } else {
            1000.0
        };
        let mut max_full = if d.MaxFullFrameLuminance > 100.0 && d.MaxFullFrameLuminance.is_finite() {
            d.MaxFullFrameLuminance
        } else {
            max
        };
        if let Some(m) = override_max {
            max = m;
            max_full = max_full.min(m);
        }
        Some([min, max, max_full])
    })
}

/// Configures the swap chain color space for HDR10 when `LARP_HDR=1` is active
/// and the back buffer is 10-bit (`DXGI_FORMAT_R10G10B10A2_UNORM`).
pub(crate) fn apply_swap_chain(swap_chain: &IDXGISwapChain3, format: DXGI_FORMAT) {
    // HDR10 of ours (`crate::planes`) keeps its colour space.
    if crate::planes::hdr() {
        if format == DXGI_FORMAT_R10G10B10A2_UNORM {
            // SAFETY: our swap chain.
            let _ = unsafe { swap_chain.SetColorSpace1(DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020) };
        }
        return;
    }
    let want_hdr = !crate::host::on_wine() && display_info().is_some() && format == DXGI_FORMAT_R10G10B10A2_UNORM;
    let cs = if want_hdr {
        DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020
    } else {
        DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709
    };
    let ok = unsafe { swap_chain.SetColorSpace1(cs) }.is_ok();
    HDR_ACTIVE.store(want_hdr && ok, Ordering::Relaxed);
    if want_hdr {
        if ok {
            tracing::info!("swap chain: HDR10 (DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020) active");
        } else {
            tracing::warn!("swap chain: SetColorSpace1(HDR10) failed; presenting SDR");
        }
    }
}
