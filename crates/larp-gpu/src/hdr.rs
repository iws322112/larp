//! HDR display negotiation and interpretation of the title's PresentX planes.

#[cfg(any(windows, test))]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Encoding {
    Sdr,
    Pq,
}

#[cfg(any(windows, test))]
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

/// The Xbox HDR compositor can put the SDR UI first and the HDR scene
/// second. Identify that case by the declared encodings, not plane order.
#[cfg(any(windows, test))]
pub(crate) fn hdr_scene_is_second(colors: [Option<Encoding>; 2]) -> bool {
    colors == [Some(Encoding::Sdr), Some(Encoding::Pq)]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognizes_both_orders_without_reordering_sdr_or_unknown_planes() {
        use Encoding::{Pq, Sdr};
        assert!(hdr_scene_is_second([Some(Sdr), Some(Pq)]));
        assert!(!hdr_scene_is_second([Some(Pq), Some(Sdr)]));
        assert!(!hdr_scene_is_second([Some(Sdr), Some(Sdr)]));
        assert!(!hdr_scene_is_second([None, Some(Pq)]));
    }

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

#[cfg(windows)]
mod display {
    use std::sync::OnceLock;
    use windows::Win32::Foundation::POINT;
    use windows::Win32::Graphics::Dxgi::Common::DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
    use windows::Win32::Graphics::Dxgi::{
        CreateDXGIFactory2, DXGI_CREATE_FACTORY_FLAGS, IDXGIFactory1, IDXGIOutput6,
    };
    use windows::Win32::Graphics::Gdi::{
        MONITOR_DEFAULTTOPRIMARY, MonitorFromPoint, MonitorFromWindow,
    };
    use windows::core::Interface;

    static HDR: OnceLock<Option<[f32; 3]>> = OnceLock::new();

    pub(crate) fn active() -> bool {
        HDR.get().is_some_and(Option::is_some)
    }

    /// The display must actually advertise HDR. The presenter additionally
    /// checks that PQ is supported on the real D3D12 swap chain.
    pub fn enable() -> Option<[f32; 3]> {
        if !std::env::var_os("LARP_HDR").is_some_and(|value| value == "1") {
            return None;
        }
        *HDR.get_or_init(|| {
            let result = output_luminance();
            if let Some([min, peak, full]) = result {
                tracing::info!(min, peak, full, "HDR mode: enabled for the title");
            } else {
                tracing::warn!(
                    "HDR mode requested, but the selected DXGI output does not advertise HDR"
                );
            }
            result
        })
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
}

#[cfg(windows)]
pub(crate) use display::active;
#[cfg(windows)]
pub use display::enable;
