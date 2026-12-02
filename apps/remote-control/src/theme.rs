//! The look all windows share: one palette (0xRRGGBB) for the egui lobby and
//! the GDI windows, and the native frame coloured to match it, so the title
//! bar and the content read as one surface. The frame keeps everything
//! Windows does (snap layouts, resizing, the caption buttons). Caption and
//! border colours need Windows 11; on Windows 10 those calls fail and the
//! frame stays the system's.

use std::{
    path::Path,
    sync::{
        Once,
        atomic::{AtomicBool, AtomicU8, Ordering},
    },
};

use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, WPARAM},
        Graphics::Dwm::{
            DWM_SYSTEMBACKDROP_TYPE, DWMSBT_TRANSIENTWINDOW, DWMWA_BORDER_COLOR, DWMWA_CAPTION_COLOR,
            DWMWA_COLOR_DEFAULT, DWMWA_COLOR_NONE, DWMWA_SYSTEMBACKDROP_TYPE, DWMWA_USE_IMMERSIVE_DARK_MODE,
            DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_DEFAULT, DWMWCP_ROUND, DWMWINDOWATTRIBUTE,
            DwmExtendFrameIntoClientArea, DwmSetWindowAttribute,
        },
        System::LibraryLoader::GetModuleHandleW,
        UI::{
            Controls::MARGINS,
            HiDpi::{GetDpiForWindow, GetSystemMetricsForDpi},
            WindowsAndMessaging::{
                HICON, ICON_BIG, ICON_SMALL, IMAGE_ICON, LR_DEFAULTCOLOR, LoadIconW, LoadImageW, SM_CXICON,
                SM_CXSMICON, SM_CYICON, SM_CYSMICON, SendMessageW, WM_SETICON,
            },
        },
    },
    core::PCWSTR,
};

use crate::gdi::rgb;

/// Fallback dark surface for the lobby host window before first frame.
pub const CHROME: u32 = 0x1b1c20;
/// The window border.
pub const BORDER: u32 = 0x313338;

/// Colours the native frame of a top-level window: dark caption buttons,
/// the caption in `caption` (the surface right below it), a quiet border,
/// round corners. Call it before the window is first shown, or the light
/// frame flashes.
pub fn frame(hwnd: HWND, caption: u32) {
    set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &1i32); // TRUE
    set(hwnd, DWMWA_CAPTION_COLOR, &rgb(caption));
    set(hwnd, DWMWA_BORDER_COLOR, &rgb(BORDER));
    set(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &DWMWCP_ROUND);
}

/// Corners as the system decides for the session window: round, except
/// while the picture goes to the screen directly. A forced round corner makes
/// the desktop compositor draw every frame instead (measured 2026-11-20 on a
/// 120 Hz laptop: 15-20 ms from Present to the screen and 10% of frames never
/// shown, against 5-11 ms and none).
pub fn system_corners(hwnd: HWND) {
    set(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &DWMWCP_DEFAULT);
}

/// The exe's icon resource (see build.rs).
const ICON_ID: PCWSTR = PCWSTR(1 as _);

/// The app's icon for a window class; Windows takes the small one from the
/// same resource. A null icon if it is missing, so the window still opens.
pub fn icon() -> HICON {
    unsafe { LoadIconW(GetModuleHandleW(None).ok().map(Into::into), ICON_ID).unwrap_or_default() }
}

/// Gives a window whose class is not ours (the lobby's) the app's icon, each
/// size drawn for its place instead of scaled from one picture.
pub fn set_icon(hwnd: HWND) {
    unsafe {
        let inst = GetModuleHandleW(None).ok().map(Into::into);
        let dpi = GetDpiForWindow(hwnd);
        for (which, cx, cy) in [(ICON_BIG, SM_CXICON, SM_CYICON), (ICON_SMALL, SM_CXSMICON, SM_CYSMICON)] {
            let size = (GetSystemMetricsForDpi(cx, dpi), GetSystemMetricsForDpi(cy, dpi));
            if let Ok(h) = LoadImageW(inst, ICON_ID, IMAGE_ICON, size.0, size.1, LR_DEFAULTCOLOR) {
                SendMessageW(hwnd, WM_SETICON, Some(WPARAM(which as usize)), Some(LPARAM(h.0 as isize)));
            }
        }
    }
}

/// Whether the lobby's window has the system's acrylic backdrop attached.
static BACKDROP: AtomicBool = AtomicBool::new(false);
/// Whether Windows' system-wide "Transparency effects" toggle is on
/// (`Personalize\EnableTransparency`). Read once and again on `WM_SETTINGCHANGE`.
static SYS_TRANSPARENCY: AtomicBool = AtomicBool::new(true);
static SYS_TRANSPARENCY_READ: Once = Once::new();

/// Whether the lobby window has `DWMSBT_TRANSIENTWINDOW` attached (regardless
/// of whether Windows' transparency effects toggle is currently enabled).
pub fn has_backdrop() -> bool {
    BACKDROP.load(Ordering::Relaxed)
}

/// Whether Windows' "Transparency effects" setting is enabled.
pub fn transparency_enabled() -> bool {
    SYS_TRANSPARENCY_READ.call_once(|| SYS_TRANSPARENCY.store(read_system_transparency(), Ordering::Relaxed));
    SYS_TRANSPARENCY.load(Ordering::Relaxed)
}

/// Reads Windows' "Transparency effects" setting again; true if it changed.
pub fn refresh_transparency() -> bool {
    let before = transparency_enabled();
    let now = read_system_transparency();
    SYS_TRANSPARENCY_READ.call_once(|| {});
    SYS_TRANSPARENCY.store(now, Ordering::Relaxed);
    now != before
}

fn read_system_transparency() -> bool {
    winreg::RegKey::predef(winreg::enums::HKEY_CURRENT_USER)
        .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
        .and_then(|k| k.get_value::<u32, _>("EnableTransparency"))
        .map_or(true, |v| v != 0)
}

/// Whether the lobby's window currently shows the system's translucent acrylic
/// backdrop; when false (older Windows, failed DWM call, or Windows'
/// "Transparency effects" disabled), the lobby paints its opaque `solid` surface.
pub fn glass() -> bool {
    has_backdrop() && transparency_enabled()
}

fn win_build() -> u32 {
    winreg::RegKey::predef(winreg::enums::HKEY_LOCAL_MACHINE)
        .open_subkey(r"SOFTWARE\Microsoft\Windows NT\CurrentVersion")
        .and_then(|k| k.get_value::<String, _>("CurrentBuildNumber"))
        .ok()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0)
}

/// Suppresses DWM's default caption background so Windows' "Show accent color
/// on title bars and window borders" (`DWM\ColorPrevalence = 1`) never paints
/// a solid accent stripe across the top of a custom-drawn translucent frame.
fn suppress_caption_color(hwnd: HWND) {
    if !set_ok(hwnd, DWMWA_CAPTION_COLOR, &DWMWA_COLOR_NONE) {
        set(hwnd, DWMWA_CAPTION_COLOR, &DWMWA_COLOR_DEFAULT);
    }
}

/// Puts the system's acrylic backdrop behind the whole window (the frame
/// extended into the client area) and says whether it took. Needs Windows 11
/// 22H2 (build 22621); older systems and failed calls keep the window opaque.
/// While Windows' transparency effects are off, [`glass`] returns false so the
/// lobby paints its clean opaque palette, and switches back to acrylic live
/// when transparency is re-enabled.
pub fn backdrop(hwnd: HWND) -> bool {
    let build = win_build();
    if build < 22621 {
        crate::log!("lobby: backdrop: build {build} < 22621, staying opaque");
        return false;
    }
    let all = MARGINS { cxLeftWidth: -1, cxRightWidth: -1, cyTopHeight: -1, cyBottomHeight: -1 };
    let ok = unsafe {
        DwmSetWindowAttribute(
            hwnd,
            DWMWA_SYSTEMBACKDROP_TYPE,
            &DWMSBT_TRANSIENTWINDOW as *const _ as *const _,
            size_of::<DWM_SYSTEMBACKDROP_TYPE>() as u32,
        )
        .is_ok()
            && DwmExtendFrameIntoClientArea(hwnd, &all).is_ok()
    };
    let trans = transparency_enabled();
    crate::log!(
        "lobby: backdrop: {}",
        if ok {
            if trans { "acrylic" } else { "acrylic attached (system transparency off, painting solid)" }
        } else {
            "failed, staying opaque"
        }
    );
    if ok {
        // Suppress DWM's caption fill (`DWMWA_COLOR_NONE`) instead of
        // `DWMWA_COLOR_DEFAULT`, which paints the user's accent color across
        // the caption zone when `DWM\ColorPrevalence = 1`.
        suppress_caption_color(hwnd);
        BACKDROP.store(true, Ordering::Relaxed);
    }
    ok
}

/// Applies Windows 11 native Acrylic (`DWMSBT_TRANSIENTWINDOW`), borderless frame
/// (`DWMWA_COLOR_NONE`), native rounded corners (`DWMWCP_ROUND`), and active
/// dark/light mode to a floating bar or popup window (`WS_POPUP`, not `WS_EX_LAYERED`).
pub fn floating_backdrop(hwnd: HWND) -> bool {
    set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &i32::from(!light()));
    set(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &DWMWCP_ROUND);
    set(hwnd, DWMWA_BORDER_COLOR, &DWMWA_COLOR_NONE);
    suppress_caption_color(hwnd);
    if win_build() < 22621 {
        return false;
    }
    let all = MARGINS { cxLeftWidth: -1, cxRightWidth: -1, cyTopHeight: -1, cyBottomHeight: -1 };
    unsafe {
        DwmSetWindowAttribute(
            hwnd,
            DWMWA_SYSTEMBACKDROP_TYPE,
            &DWMSBT_TRANSIENTWINDOW as *const _ as *const _,
            size_of::<DWM_SYSTEMBACKDROP_TYPE>() as u32,
        )
        .is_ok()
            && DwmExtendFrameIntoClientArea(hwnd, &all).is_ok()
    }
}

/// Re-applies dark/light DWM tone and borderless attribute to an existing
/// floating glass window when the theme changes.
pub fn refresh_floating_backdrop(hwnd: HWND) {
    set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &i32::from(!light()));
    set(hwnd, DWMWA_BORDER_COLOR, &DWMWA_COLOR_NONE);
    suppress_caption_color(hwnd);
}

/// UI appearance preference (auto follows Windows' app theme).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ThemePref {
    #[default]
    Auto,
    Light,
    Dark,
}

impl ThemePref {
    pub fn as_str(self) -> &'static str {
        match self {
            ThemePref::Auto => "auto",
            ThemePref::Light => "light",
            ThemePref::Dark => "dark",
        }
    }

    pub fn parse(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "light" => ThemePref::Light,
            "dark" => ThemePref::Dark,
            _ => ThemePref::Auto,
        }
    }

    fn to_u8(self) -> u8 {
        match self {
            ThemePref::Auto => 0,
            ThemePref::Light => 1,
            ThemePref::Dark => 2,
        }
    }

    fn from_u8(v: u8) -> Self {
        match v {
            1 => ThemePref::Light,
            2 => ThemePref::Dark,
            _ => ThemePref::Auto,
        }
    }
}

/// User preference (`ThemePref`) and whether Windows' apps use the light theme
/// (Settings > Personalization > Colors). System value is read once and again
/// when Windows says it changed ([`refresh_light`]).
static PREF: AtomicU8 = AtomicU8::new(0);
static PREF_INIT: Once = Once::new();
static SYS_LIGHT: AtomicBool = AtomicBool::new(false);
static SYS_LIGHT_READ: Once = Once::new();

fn ensure_pref() {
    PREF_INIT.call_once(|| {
        // Preview builds can start in light or dark without touching Windows' setting,
        // while still letting the Settings theme switch override it live.
        #[cfg(feature = "preview")]
        if let Ok(t) = std::env::var("RC_PREVIEW_THEME") {
            let p = ThemePref::parse(&t);
            if p != ThemePref::Auto {
                PREF.store(p.to_u8(), Ordering::Relaxed);
            }
        }
    });
}

pub fn pref() -> ThemePref {
    ensure_pref();
    ThemePref::from_u8(PREF.load(Ordering::Relaxed))
}

/// Updates the appearance preference; returns true if the active light/dark state changed.
pub fn set_pref(pref: ThemePref) -> bool {
    let before = light();
    PREF_INIT.call_once(|| {});
    PREF.store(pref.to_u8(), Ordering::Relaxed);
    light() != before
}

/// Loads `theme=` from the settings file next to `key` and applies it.
pub fn init_from_key(key: &Path) {
    #[cfg(feature = "preview")]
    if std::env::var_os("RC_PREVIEW_THEME").is_some() {
        ensure_pref();
        return;
    }
    let settings = crate::store::Settings::load(&crate::store::settings_path(key));
    set_pref(settings.theme);
}

fn system_light() -> bool {
    SYS_LIGHT_READ.call_once(|| SYS_LIGHT.store(read_system_light(), Ordering::Relaxed));
    SYS_LIGHT.load(Ordering::Relaxed)
}

pub fn light() -> bool {
    match pref() {
        ThemePref::Auto => system_light(),
        ThemePref::Light => true,
        ThemePref::Dark => false,
    }
}

/// Reads Windows' app theme again; true if the active light/dark state changed.
pub fn refresh_light() -> bool {
    let before = light();
    let now = read_system_light();
    SYS_LIGHT_READ.call_once(|| {});
    SYS_LIGHT.store(now, Ordering::Relaxed);
    light() != before
}

fn read_system_light() -> bool {
    winreg::RegKey::predef(winreg::enums::HKEY_CURRENT_USER)
        .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
        .and_then(|k| k.get_value::<u32, _>("AppsUseLightTheme"))
        .is_ok_and(|v| v != 0)
}

/// The lobby's frame in the app theme: caption buttons, the backdrop's
/// own tone, the border.
pub fn lobby_frame(hwnd: HWND) {
    set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &i32::from(!light()));
    set(hwnd, DWMWA_BORDER_COLOR, &DWMWA_COLOR_NONE);
    suppress_caption_color(hwnd);
}

/// Colours the native frame of the remote-session window in the active theme,
/// leaving corners to the system (`system_corners`) so fullscreen flip stays direct.
pub fn viewer_frame(hwnd: HWND, caption: u32) {
    set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &i32::from(!light()));
    set(hwnd, DWMWA_CAPTION_COLOR, &rgb(caption));
    set(hwnd, DWMWA_BORDER_COLOR, &DWMWA_COLOR_DEFAULT);
}

fn set_ok<T>(hwnd: HWND, attr: DWMWINDOWATTRIBUTE, value: &T) -> bool {
    unsafe { DwmSetWindowAttribute(hwnd, attr, value as *const T as *const _, size_of::<T>() as u32) }.is_ok()
}

fn set<T>(hwnd: HWND, attr: DWMWINDOWATTRIBUTE, value: &T) {
    // Unknown attributes fail on older Windows; the frame then stays as it was.
    let _ = set_ok(hwnd, attr, value);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pref_round_trip() {
        assert_eq!(ThemePref::parse("auto"), ThemePref::Auto);
        assert_eq!(ThemePref::parse("light"), ThemePref::Light);
        assert_eq!(ThemePref::parse("LIGHT"), ThemePref::Light);
        assert_eq!(ThemePref::parse("dark"), ThemePref::Dark);
        assert_eq!(ThemePref::parse("Dark"), ThemePref::Dark);
        assert_eq!(ThemePref::parse("unknown"), ThemePref::Auto);
        for p in [ThemePref::Auto, ThemePref::Light, ThemePref::Dark] {
            assert_eq!(ThemePref::parse(p.as_str()), p);
        }
    }
}
