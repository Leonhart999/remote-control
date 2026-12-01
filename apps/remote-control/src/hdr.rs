//! Display HDR state detection (Windows DisplayConfig) and scRGB -> SDR sRGB
//! tone mapping shared between the Rust reference path and D3D11 HLSL shaders.

use std::mem::size_of;

use windows::{
    Win32::{
        Devices::Display::{
            DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO,
            DISPLAYCONFIG_DEVICE_INFO_GET_SDR_WHITE_LEVEL, DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME,
            DISPLAYCONFIG_DEVICE_INFO_HEADER, DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO,
            DISPLAYCONFIG_MODE_INFO, DISPLAYCONFIG_PATH_INFO, DISPLAYCONFIG_SDR_WHITE_LEVEL,
            DISPLAYCONFIG_SOURCE_DEVICE_NAME, DisplayConfigGetDeviceInfo, GetDisplayConfigBufferSizes,
            QDC_ONLY_ACTIVE_PATHS, QueryDisplayConfig,
        },
        Foundation::{ERROR_INSUFFICIENT_BUFFER, ERROR_SUCCESS},
        Graphics::Dxgi::{Common::DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020, IDXGIOutput1, IDXGIOutput6},
    },
    core::Interface,
};

/// Per-display HDR state and SDR white-level scale in scRGB units (`1.0 = 80 nits`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DisplayHdrInfo {
    /// Whether Windows Advanced Color / HDR is enabled on the display.
    pub hdr_enabled: bool,
    /// Windows "SDR content brightness" slider in scRGB units (`1.0 = 80 nits`,
    /// e.g. `2.5` for 200 nits). Defaults to `1.0` when SDR or unavailable.
    pub sdr_white_scale: f32,
}

impl DisplayHdrInfo {
    /// Default SDR display description (`hdr_enabled = false`, `sdr_white_scale = 1.0`).
    pub fn sdr() -> Self {
        Self {
            hdr_enabled: false,
            sdr_white_scale: 1.0,
        }
    }

    /// Reciprocal of `sdr_white_scale`, clamped safely to `[40 nits, 1000 nits]`
    /// (`[0.5, 12.5]` in scRGB units) so corrupt driver values cannot divide by
    /// zero or blow up.
    pub fn inv_sdr_white(&self) -> f32 {
        let clamped = if self.sdr_white_scale.is_finite() {
            self.sdr_white_scale.clamp(0.5, 12.5)
        } else {
            1.0
        };
        1.0 / clamped
    }
}

/// Query Windows DisplayConfig for the HDR status and SDR white level of the
/// active display matching `device_name` (e.g. `\\.\DISPLAY1`), which `output` drives.
///
/// Never panics; returns [`DisplayHdrInfo::sdr()`] if any Win32 call fails or
/// no active path matches `device_name`.
pub fn query_display_hdr(device_name: &str, output: &IDXGIOutput1) -> DisplayHdrInfo {
    // HDR only when the desktop goes out as HDR10: Windows 11 Auto Color
    // Management sets `advancedColorEnabled` (below) on SDR displays too.
    let hdr10 = unsafe { output.cast::<IDXGIOutput6>().and_then(|o| o.GetDesc1()) }
        .is_ok_and(|d| d.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020);
    if !hdr10 {
        return DisplayHdrInfo::sdr();
    }
    let mut paths = Vec::<DISPLAYCONFIG_PATH_INFO>::new();
    let mut modes = Vec::<DISPLAYCONFIG_MODE_INFO>::new();

    // Retry briefly if topology changes between GetDisplayConfigBufferSizes and QueryDisplayConfig.
    let mut queried = false;
    for _ in 0..4 {
        let mut path_count = 0u32;
        let mut mode_count = 0u32;
        let err = unsafe {
            GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &mut path_count, &mut mode_count)
        };
        if err != ERROR_SUCCESS || path_count == 0 {
            return DisplayHdrInfo::sdr();
        }
        paths.resize(path_count as usize, DISPLAYCONFIG_PATH_INFO::default());
        modes.resize(mode_count as usize, DISPLAYCONFIG_MODE_INFO::default());
        let err = unsafe {
            QueryDisplayConfig(
                QDC_ONLY_ACTIVE_PATHS,
                &mut path_count,
                paths.as_mut_ptr(),
                &mut mode_count,
                modes.as_mut_ptr(),
                None,
            )
        };
        if err == ERROR_SUCCESS {
            paths.truncate(path_count as usize);
            queried = true;
            break;
        }
        if err != ERROR_INSUFFICIENT_BUFFER {
            return DisplayHdrInfo::sdr();
        }
    }
    if !queried {
        return DisplayHdrInfo::sdr();
    }

    for path in &paths {
        let mut src_name = DISPLAYCONFIG_SOURCE_DEVICE_NAME::default();
        src_name.header = DISPLAYCONFIG_DEVICE_INFO_HEADER {
            r#type: DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME,
            size: size_of::<DISPLAYCONFIG_SOURCE_DEVICE_NAME>() as u32,
            adapterId: path.sourceInfo.adapterId,
            id: path.sourceInfo.id,
        };
        if unsafe { DisplayConfigGetDeviceInfo(&mut src_name.header) } != ERROR_SUCCESS.0 as i32 {
            continue;
        }
        let len = src_name
            .viewGdiDeviceName
            .iter()
            .position(|&c| c == 0)
            .unwrap_or(src_name.viewGdiDeviceName.len());
        let gdi_name = String::from_utf16_lossy(&src_name.viewGdiDeviceName[..len]);
        if !gdi_name.eq_ignore_ascii_case(device_name) {
            continue;
        }

        let mut adv = DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO::default();
        adv.header = DISPLAYCONFIG_DEVICE_INFO_HEADER {
            r#type: DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO,
            size: size_of::<DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO>() as u32,
            adapterId: path.targetInfo.adapterId,
            id: path.targetInfo.id,
        };
        if unsafe { DisplayConfigGetDeviceInfo(&mut adv.header) } != ERROR_SUCCESS.0 as i32 {
            return DisplayHdrInfo::sdr();
        }
        // Bit 1 of DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO_0_0 is `advancedColorEnabled`.
        let hdr_enabled = unsafe { (adv.Anonymous.value & 0x2) != 0 };

        let mut sdr_white = DISPLAYCONFIG_SDR_WHITE_LEVEL::default();
        sdr_white.header = DISPLAYCONFIG_DEVICE_INFO_HEADER {
            r#type: DISPLAYCONFIG_DEVICE_INFO_GET_SDR_WHITE_LEVEL,
            size: size_of::<DISPLAYCONFIG_SDR_WHITE_LEVEL>() as u32,
            adapterId: path.targetInfo.adapterId,
            id: path.targetInfo.id,
        };
        let sdr_white_scale = if unsafe { DisplayConfigGetDeviceInfo(&mut sdr_white.header) }
            != ERROR_SUCCESS.0 as i32
            || sdr_white.SDRWhiteLevel == 0
        {
            1.0
        } else {
            (sdr_white.SDRWhiteLevel as f32 / 1000.0).clamp(0.5, 12.5)
        };

        return DisplayHdrInfo {
            hdr_enabled,
            sdr_white_scale,
        };
    }

    DisplayHdrInfo::sdr()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inv_sdr_white_clamps_to_safe_bounds() {
        let cases = [
            (0.0f32, 2.0f32),
            (0.1, 2.0),
            (2.5, 0.4),
            (999.0, 1.0 / 12.5),
            (f32::NAN, 1.0),
        ];
        for (scale, expected) in cases {
            let info = DisplayHdrInfo {
                hdr_enabled: true,
                sdr_white_scale: scale,
            };
            assert!(
                (info.inv_sdr_white() - expected).abs() < 1e-6,
                "scale={scale}: got {}, expected {expected}",
                info.inv_sdr_white()
            );
        }
    }
}
