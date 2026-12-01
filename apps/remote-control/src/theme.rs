//! The look all windows share: one palette (0xRRGGBB) for the egui lobby and
//! the GDI windows, and the native frame coloured to match it, so the title
//! bar and the content read as one surface. The frame keeps everything
//! Windows does (snap layouts, resizing, the caption buttons). Caption and
//! border colours need Windows 11; on Windows 10 those calls fail and the
//! frame stays the system's.

use std::sync::atomic::{AtomicBool, Ordering};

use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, WPARAM},
        Graphics::Dwm::{
            DWM_SYSTEMBACKDROP_TYPE, DWMSBT_TRANSIENTWINDOW, DWMWA_BORDER_COLOR, DWMWA_CAPTION_COLOR,
            DWMWA_COLOR_DEFAULT, DWMWA_SYSTEMBACKDROP_TYPE, DWMWA_USE_IMMERSIVE_DARK_MODE,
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

/// Title bars, the lobby's side pane, the confirmation popup.
pub const CHROME: u32 = 0x1b1c20;
/// Menus and dialogs above everything else.
pub const RAISED: u32 = 0x2d2f34;
/// The window border.
pub const BORDER: u32 = 0x313338;
pub const TEXT: u32 = 0xe6e7ea;
pub const DIM: u32 = 0x8f939b;
pub const ACCENT: u32 = 0x3b7fe0;
pub const ACCENT_HOVER: u32 = 0x4b8be6;
pub const ACCENT_PRESSED: u32 = 0x3471c9;
/// Secondary buttons on the chrome, with their edge: what the lobby's
/// buttons (light veils) come out as there.
pub const BUTTON: u32 = 0x292a2e;
pub const BUTTON_HOVER: u32 = 0x343539;
pub const BUTTON_EDGE: u32 = 0x36373b;
pub const DANGER_BTN: u32 = 0xc93b36;
pub const DANGER_BTN_HOVER: u32 = 0xdc4a45;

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

/// Whether the lobby's window shows the system's acrylic backdrop; the lobby
/// then paints its layers translucent over it.
static GLASS: AtomicBool = AtomicBool::new(false);

pub fn glass() -> bool {
    GLASS.load(Ordering::Relaxed)
}

/// Puts the system's acrylic backdrop behind the whole window (the frame
/// extended into the client area) and says whether it took. Needs Windows 11
/// 22H2 (build 22621); older systems and failed calls keep the window opaque.
/// Windows itself draws a plain colour instead while transparency effects are
/// off, on battery saver and over Remote Desktop.
pub fn backdrop(hwnd: HWND) -> bool {
    let build: u32 = winreg::RegKey::predef(winreg::enums::HKEY_LOCAL_MACHINE)
        .open_subkey(r"SOFTWARE\Microsoft\Windows NT\CurrentVersion")
        .and_then(|k| k.get_value::<String, _>("CurrentBuildNumber"))
        .ok()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0);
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
    crate::log!("lobby: backdrop: {}", if ok { "acrylic" } else { "failed, staying opaque" });
    if ok {
        // A caption colour would paint over the backdrop in the title bar.
        set(hwnd, DWMWA_CAPTION_COLOR, &DWMWA_COLOR_DEFAULT);
        GLASS.store(true, Ordering::Relaxed);
    }
    ok
}

/// Whether Windows' apps use the light theme (Settings > Personalization >
/// Colors); the lobby follows it. Read once and again when the system says
/// it changed ([`refresh_light`]).
static LIGHT: AtomicBool = AtomicBool::new(false);
static LIGHT_READ: std::sync::Once = std::sync::Once::new();

pub fn light() -> bool {
    LIGHT_READ.call_once(|| LIGHT.store(read_light(), Ordering::Relaxed));
    LIGHT.load(Ordering::Relaxed)
}

/// Reads the app theme again; true if it changed.
pub fn refresh_light() -> bool {
    let now = read_light();
    LIGHT_READ.call_once(|| {});
    LIGHT.swap(now, Ordering::Relaxed) != now
}

fn read_light() -> bool {
    // The preview can be shown in either theme without touching Windows' setting.
    if cfg!(feature = "preview")
        && let Ok(t) = std::env::var("RC_PREVIEW_THEME")
    {
        return t.trim().eq_ignore_ascii_case("light");
    }
    winreg::RegKey::predef(winreg::enums::HKEY_CURRENT_USER)
        .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
        .and_then(|k| k.get_value::<u32, _>("AppsUseLightTheme"))
        .is_ok_and(|v| v != 0)
}

/// The lobby's frame in the app theme: caption buttons, the backdrop's
/// own tone, the border.
pub fn lobby_frame(hwnd: HWND) {
    set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &i32::from(!light()));
    if light() {
        set(hwnd, DWMWA_BORDER_COLOR, &DWMWA_COLOR_DEFAULT);
    } else {
        set(hwnd, DWMWA_BORDER_COLOR, &rgb(BORDER));
    }
}

fn set<T>(hwnd: HWND, attr: DWMWINDOWATTRIBUTE, value: &T) {
    // Unknown attributes fail on older Windows; the frame then stays as it was.
    let _ = unsafe { DwmSetWindowAttribute(hwnd, attr, value as *const T as *const _, size_of::<T>() as u32) };
}
