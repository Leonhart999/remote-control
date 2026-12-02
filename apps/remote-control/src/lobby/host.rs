//! Lobby window host: `winit` + `egui-winit` + a minimal D3D11 egui renderer.
//!
//! Why not `eframe` / `wgpu` (DX12 flip model)?
//! Flip-model swap chains (`DXGI_SWAP_EFFECT_FLIP_*`) present asynchronously
//! relative to DWM window frame geometry changes, so rapidly dragging the top
//! edge exposes white/black gaps behind the window, and `wgpu-hal` hardcodes
//! `DXGI_SCALING_STRETCH` on HWND swap chains, stretching the stale backbuffer
//! horizontally while dragging left/right.
//!
//! A classic D3D11 swap chain with `DXGI_SWAP_EFFECT_SEQUENTIAL` copies to the
//! window's DWM redirection surface, which DWM synchronizes atomically with
//! window border updates when resized and presented synchronously inside
//! `WM_SIZE` (`WindowEvent::Resized`).

use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicIsize, AtomicU8, AtomicU32, Ordering},
    },
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail};
use egui::{Color32, TextureFilter, TextureId, TextureOptions, TextureWrapMode, ViewportId, epaint};
use egui_winit::winit::{
    application::ApplicationHandler,
    dpi::LogicalSize,
    event::{DeviceEvent, DeviceId, WindowEvent},
    event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy},
    window::{Theme, Window, WindowId},
};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
        Graphics::{
            Direct3D::{
                D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL, D3D_FEATURE_LEVEL_10_0,
                D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_11_0, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST,
            },
            Direct3D11::{
                D3D11_BIND_CONSTANT_BUFFER, D3D11_BIND_INDEX_BUFFER, D3D11_BIND_SHADER_RESOURCE,
                D3D11_BIND_VERTEX_BUFFER, D3D11_BLEND_DESC, D3D11_BLEND_INV_DEST_ALPHA, D3D11_BLEND_INV_SRC_ALPHA,
                D3D11_BLEND_ONE, D3D11_BLEND_OP_ADD, D3D11_BOX, D3D11_BUFFER_DESC, D3D11_COLOR_WRITE_ENABLE_ALL,
                D3D11_CPU_ACCESS_WRITE, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_CULL_NONE, D3D11_FILL_SOLID,
                D3D11_FILTER_MIN_LINEAR_MAG_POINT_MIP_LINEAR, D3D11_FILTER_MIN_MAG_MIP_LINEAR,
                D3D11_FILTER_MIN_MAG_MIP_POINT, D3D11_FILTER_MIN_POINT_MAG_LINEAR_MIP_POINT,
                D3D11_INPUT_ELEMENT_DESC, D3D11_INPUT_PER_VERTEX_DATA, D3D11_MAP_WRITE_DISCARD,
                D3D11_MAPPED_SUBRESOURCE, D3D11_RASTERIZER_DESC, D3D11_RENDER_TARGET_BLEND_DESC, D3D11_SAMPLER_DESC,
                D3D11_SDK_VERSION, D3D11_SUBRESOURCE_DATA, D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_MIRROR,
                D3D11_TEXTURE_ADDRESS_WRAP, D3D11_TEXTURE2D_DESC, D3D11_USAGE_DEFAULT, D3D11_USAGE_DYNAMIC,
                D3D11_VIEWPORT, D3D11CreateDevice, ID3D11BlendState, ID3D11Buffer, ID3D11Device, ID3D11DeviceContext,
                ID3D11InputLayout, ID3D11PixelShader, ID3D11RasterizerState, ID3D11RenderTargetView,
                ID3D11SamplerState, ID3D11ShaderResourceView, ID3D11Texture2D, ID3D11VertexShader,
            },
            Dxgi::{
                Common::{
                    DXGI_ALPHA_MODE_UNSPECIFIED, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_FORMAT_R8G8B8A8_UNORM,
                    DXGI_FORMAT_R32_UINT, DXGI_FORMAT_R32G32_FLOAT, DXGI_FORMAT_UNKNOWN, DXGI_SAMPLE_DESC,
                },
                DXGI_ERROR_DEVICE_REMOVED, DXGI_ERROR_DEVICE_RESET, DXGI_MWA_NO_ALT_ENTER, DXGI_PRESENT,
                DXGI_SCALING_STRETCH, DXGI_SWAP_CHAIN_DESC1, DXGI_SWAP_CHAIN_FLAG, DXGI_SWAP_EFFECT_SEQUENTIAL,
                DXGI_USAGE_RENDER_TARGET_OUTPUT, IDXGIDevice, IDXGIFactory2, IDXGISwapChain1,
            },
            Gdi::{CreateSolidBrush, DeleteObject, HBRUSH, InvalidateRect, ScreenToClient},
        },
        UI::{
            HiDpi::{AdjustWindowRectExForDpi, GetDpiForWindow},
            Input::KeyboardAndMouse::{TME_LEAVE, TME_NONCLIENT, TRACKMOUSEEVENT, TrackMouseEvent},
            WindowsAndMessaging::{
                CallWindowProcW, EnableMenuItem, GCLP_HBRBACKGROUND, GWL_EXSTYLE, GWL_STYLE, GWLP_WNDPROC,
                GetClientRect, GetSystemMenu, GetWindowLongPtrW, GetWindowLongW, GetWindowRect, HTCAPTION, HTCLIENT,
                HTCLOSE, HTMAXBUTTON, HTMINBUTTON, HTTOP, IsIconic, IsWindowVisible, IsZoomed, MF_BYCOMMAND,
                MF_ENABLED, MF_GRAYED, MINMAXINFO, NCCALCSIZE_PARAMS, PostMessageW, SC_CLOSE, SC_KEYMENU,
                SC_MAXIMIZE, SC_MINIMIZE, SC_MOVE, SC_RESTORE, SC_SIZE, STYLESTRUCT, SWP_FRAMECHANGED,
                SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, SetClassLongPtrW, SetMenuDefaultItem,
                SetWindowLongPtrW, SetWindowLongW, SetWindowPos, TPM_NONOTIFY, TPM_RETURNCMD, TrackPopupMenu,
                WINDOW_EX_STYLE, WINDOW_STYLE, WM_CLOSE, WM_DPICHANGED, WM_DWMCOLORIZATIONCOLORCHANGED, WM_ERASEBKGND,
                WM_GETMINMAXINFO, WM_NCACTIVATE, WM_NCCALCSIZE, WM_NCHITTEST, WM_NCLBUTTONDBLCLK, WM_NCLBUTTONDOWN,
                WM_NCLBUTTONUP, WM_NCMOUSELEAVE, WM_NCMOUSEMOVE, WM_NCRBUTTONUP, WM_SETTINGCHANGE, WM_STYLECHANGING,
                WM_SYSCOMMAND, WNDPROC, WS_SYSMENU,
            },
        },
    },
    core::{Interface, s},
};

use crate::{gpu::compile_hlsl, theme};

const _: () = assert!(size_of::<epaint::Vertex>() == 20);
const _: () = assert!(size_of::<Color32>() == 4);

pub trait LobbyApp {
    fn clear_color(&self) -> [f32; 4];
    fn ui(&mut self, ui: &mut egui::Ui);
    fn on_close(&mut self, ctx: &egui::Context);
    fn on_exit(&mut self);
}

pub struct Config {
    pub title: &'static str,
    pub inner_size: [f64; 2],
    pub min_inner_size: [f64; 2],
    pub hidden: bool,
}

enum UserEvent {
    RequestRepaint { when: Instant },
}

static ORIG_WNDPROC: AtomicIsize = AtomicIsize::new(0);
static CHROME_BRUSH: AtomicIsize = AtomicIsize::new(0);

fn chrome_brush() -> HBRUSH {
    let cur = CHROME_BRUSH.load(Ordering::Relaxed);
    if cur != 0 {
        return HBRUSH(cur as *mut _);
    }
    let created = unsafe { CreateSolidBrush(crate::gdi::rgb(theme::CHROME)) };
    let val = created.0 as isize;
    match CHROME_BRUSH.compare_exchange(0, val, Ordering::AcqRel, Ordering::Acquire) {
        Ok(_) => created,
        Err(existing) => {
            unsafe {
                let _ = DeleteObject(created.into());
            }
            HBRUSH(existing as *mut _)
        }
    }
}

// ---------------------------------------------------------------------------
// The lobby's own title bar
// ---------------------------------------------------------------------------
//
// The system's caption is folded into the client area (`WM_NCCALCSIZE`), so
// the glass and the lobby's tint run up to the window's top edge; the left,
// right and bottom frame stay the system's (resize edges, shadow, round
// corners). The lobby draws the title bar (`ui.rs`); hit testing here makes
// it move the window, and its buttons the caption buttons, so Windows 11
// shows the snap layouts over the maximize button. `WS_SYSMENU` stays off:
// with it, DWM draws its own caption buttons under the translucent tint.

/// The title bar's height, and each caption button's width, in points.
pub const CAPTION_H: f32 = 36.0;
pub const CAPTION_BTN_W: f32 = 46.0;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum CaptionBtn {
    Min,
    Max,
    Close,
}

impl CaptionBtn {
    fn from_hit(hit: u32) -> Option<Self> {
        match hit {
            HTMINBUTTON => Some(Self::Min),
            HTMAXBUTTON => Some(Self::Max),
            HTCLOSE => Some(Self::Close),
            _ => None,
        }
    }

    fn code(b: Option<Self>) -> u8 {
        match b {
            None => 0,
            Some(Self::Min) => 1,
            Some(Self::Max) => 2,
            Some(Self::Close) => 3,
        }
    }

    fn of_code(c: u8) -> Option<Self> {
        match c {
            1 => Some(Self::Min),
            2 => Some(Self::Max),
            3 => Some(Self::Close),
            _ => None,
        }
    }
}

/// The caption button under the pointer, and the one pressed: the pointer
/// over them is non-client, so egui never sees it.
static CAPTION_HOT: AtomicU8 = AtomicU8::new(0);
static CAPTION_DOWN: AtomicU8 = AtomicU8::new(0);
static LOBBY_HWND: AtomicIsize = AtomicIsize::new(0);
/// The lobby's smallest client size in points (`WM_GETMINMAXINFO`).
static MIN_W: AtomicU32 = AtomicU32::new(0);
static MIN_H: AtomicU32 = AtomicU32::new(0);

pub fn caption_hot() -> Option<CaptionBtn> {
    CaptionBtn::of_code(CAPTION_HOT.load(Ordering::Relaxed))
}

pub fn maximized() -> bool {
    let h = LOBBY_HWND.load(Ordering::Relaxed);
    h != 0 && unsafe { IsZoomed(HWND(h as *mut _)) }.as_bool()
}

/// Re-applies the DWM dark/light frame & border to the lobby window and schedules a repaint.
pub fn refresh_frame() {
    let h = LOBBY_HWND.load(Ordering::Relaxed);
    if h != 0 {
        let hwnd = HWND(h as *mut _);
        theme::lobby_frame(hwnd);
        unsafe {
            let _ = InvalidateRect(Some(hwnd), None, false);
        }
    }
}

/// The frame's thickness at the left, right and bottom: what the system
/// keeps around the client area of a resizable window.
fn frame_insets(hwnd: HWND) -> (i32, i32, i32) {
    let mut r = RECT::default();
    unsafe {
        let style = WINDOW_STYLE(GetWindowLongW(hwnd, GWL_STYLE) as u32);
        let ex = WINDOW_EX_STYLE(GetWindowLongW(hwnd, GWL_EXSTYLE) as u32);
        let _ = AdjustWindowRectExForDpi(&mut r, style, false, ex, GetDpiForWindow(hwnd));
    }
    (-r.left, r.right, r.bottom)
}

fn client_size(hwnd: HWND) -> (i32, i32) {
    let mut r = RECT::default();
    unsafe {
        let _ = GetClientRect(hwnd, &mut r);
    }
    (r.right - r.left, r.bottom - r.top)
}

/// Gives the window the client size `w` × `h` (physical), keeping its place.
fn set_client_size(hwnd: HWND, w: i32, h: i32) {
    let (cw, ch) = client_size(hwnd);
    if (cw, ch) == (w, h) {
        return;
    }
    let mut wr = RECT::default();
    unsafe {
        let _ = GetWindowRect(hwnd, &mut wr);
        let _ = SetWindowPos(
            hwnd,
            None,
            0,
            0,
            wr.right - wr.left + w - cw,
            wr.bottom - wr.top + h - ch,
            SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
        );
    }
}

/// What the pointer at `screen` is over, for a point in the client area.
fn caption_hit(hwnd: HWND, screen: POINT) -> u32 {
    let mut pt = screen;
    unsafe {
        let _ = ScreenToClient(hwnd, &mut pt);
    }
    let s = unsafe { GetDpiForWindow(hwnd) } as f32 / 96.0;
    if pt.y < 0 || pt.y as f32 >= CAPTION_H * s {
        return HTCLIENT;
    }
    // The top edge still resizes, as thick as the frame on the other sides.
    if !unsafe { IsZoomed(hwnd) }.as_bool() && pt.y < frame_insets(hwnd).2 {
        return HTTOP;
    }
    let from_right = (client_size(hwnd).0 - 1 - pt.x) as f32 / s;
    match (from_right / CAPTION_BTN_W).floor() as i32 {
        0 => HTCLOSE,
        1 => HTMAXBUTTON,
        2 => HTMINBUTTON,
        _ => HTCAPTION,
    }
}

fn set_caption_hot(hwnd: HWND, b: Option<CaptionBtn>) {
    if CAPTION_HOT.swap(CaptionBtn::code(b), Ordering::Relaxed) != CaptionBtn::code(b) {
        unsafe {
            let _ = InvalidateRect(Some(hwnd), None, false);
        }
    }
}

fn caption_click(hwnd: HWND, b: CaptionBtn) {
    let (msg, cmd) = match b {
        CaptionBtn::Min => (WM_SYSCOMMAND, SC_MINIMIZE),
        CaptionBtn::Max if unsafe { IsZoomed(hwnd) }.as_bool() => (WM_SYSCOMMAND, SC_RESTORE),
        CaptionBtn::Max => (WM_SYSCOMMAND, SC_MAXIMIZE),
        CaptionBtn::Close => (WM_CLOSE, 0),
    };
    unsafe {
        let _ = PostMessageW(Some(hwnd), msg, WPARAM(cmd as usize), LPARAM(0));
    }
}

/// The window menu (move, size, maximize…), which `WS_SYSMENU` being off
/// takes away from the title bar's right click and from Alt+Space.
fn system_menu(hwnd: HWND, x: i32, y: i32) {
    unsafe {
        let menu = GetSystemMenu(hwnd, false);
        if menu.is_invalid() {
            return;
        }
        let zoomed = IsZoomed(hwnd).as_bool();
        let on = |b: bool| if b { MF_ENABLED } else { MF_GRAYED };
        let _ = EnableMenuItem(menu, SC_RESTORE, MF_BYCOMMAND | on(zoomed));
        let _ = EnableMenuItem(menu, SC_MOVE, MF_BYCOMMAND | on(!zoomed));
        let _ = EnableMenuItem(menu, SC_SIZE, MF_BYCOMMAND | on(!zoomed));
        let _ = EnableMenuItem(menu, SC_MINIMIZE, MF_BYCOMMAND | MF_ENABLED);
        let _ = EnableMenuItem(menu, SC_MAXIMIZE, MF_BYCOMMAND | on(!zoomed));
        let _ = EnableMenuItem(menu, SC_CLOSE, MF_BYCOMMAND | MF_ENABLED);
        let _ = SetMenuDefaultItem(menu, SC_CLOSE, 0);
        let cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, x, y, None, hwnd, None).0;
        if cmd == SC_CLOSE as i32 {
            let _ = PostMessageW(Some(hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
        } else if cmd != 0 {
            let _ = PostMessageW(Some(hwnd), WM_SYSCOMMAND, WPARAM(cmd as usize), LPARAM(0));
        }
    }
}

unsafe extern "system" fn no_erase_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if msg == WM_ERASEBKGND {
        return LRESULT(1);
    }
    let orig = ORIG_WNDPROC.load(Ordering::Acquire);
    let proc_fn: WNDPROC = unsafe { std::mem::transmute(orig) };
    let call = |w: WPARAM| unsafe { CallWindowProcW(proc_fn, hwnd, msg, w, lparam) };
    let screen = || POINT { x: (lparam.0 & 0xffff) as i16 as i32, y: ((lparam.0 >> 16) & 0xffff) as i16 as i32 };
    match msg {
        WM_STYLECHANGING if wparam.0 as i32 == GWL_STYLE.0 => {
            // winit puts the style back whenever it changes a flag.
            let ss = lparam.0 as *mut STYLESTRUCT;
            unsafe { (*ss).styleNew &= !WS_SYSMENU.0 };
        }
        WM_NCCALCSIZE if wparam.0 != 0 => {
            // The system's frame without its caption. Maximized, the window
            // hangs past the screen by the frame's thickness on every side:
            // the top keeps that much out of view too.
            let params = lparam.0 as *mut NCCALCSIZE_PARAMS;
            let top = unsafe { (*params).rgrc[0].top };
            let r = call(wparam);
            let inset = if unsafe { IsZoomed(hwnd) }.as_bool() { frame_insets(hwnd).2 } else { 0 };
            unsafe { (*params).rgrc[0].top = top + inset };
            return r;
        }
        WM_NCHITTEST => {
            let r = call(wparam);
            if r.0 as u32 == HTCLIENT {
                return LRESULT(caption_hit(hwnd, screen()) as isize);
            }
            return r;
        }
        WM_NCMOUSEMOVE => {
            let mut tme = TRACKMOUSEEVENT {
                cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                dwFlags: TME_LEAVE | TME_NONCLIENT,
                hwndTrack: hwnd,
                dwHoverTime: 0,
            };
            unsafe {
                let _ = TrackMouseEvent(&mut tme);
            }
            set_caption_hot(hwnd, CaptionBtn::from_hit(wparam.0 as u32));
        }
        WM_NCMOUSELEAVE => {
            CAPTION_DOWN.store(0, Ordering::Relaxed);
            set_caption_hot(hwnd, None);
        }
        // The system would draw its old caption buttons while one is held.
        WM_NCLBUTTONDOWN | WM_NCLBUTTONDBLCLK => {
            if let Some(b) = CaptionBtn::from_hit(wparam.0 as u32) {
                CAPTION_DOWN.store(CaptionBtn::code(Some(b)), Ordering::Relaxed);
                unsafe {
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
                return LRESULT(0);
            }
        }
        WM_NCLBUTTONUP => {
            if let Some(b) = CaptionBtn::from_hit(wparam.0 as u32) {
                let down = CAPTION_DOWN.swap(0, Ordering::Relaxed);
                unsafe {
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
                if down == CaptionBtn::code(Some(b)) {
                    caption_click(hwnd, b);
                }
                return LRESULT(0);
            }
        }
        WM_NCRBUTTONUP if wparam.0 as u32 == HTCAPTION => {
            let p = screen();
            system_menu(hwnd, p.x, p.y);
            return LRESULT(0);
        }
        WM_SYSCOMMAND if (wparam.0 as u32 & 0xfff0) == SC_KEYMENU && lparam.0 == ' ' as isize => {
            let mut wr = RECT::default();
            unsafe {
                let _ = GetWindowRect(hwnd, &mut wr);
            }
            let s = unsafe { GetDpiForWindow(hwnd) } as f32 / 96.0;
            system_menu(hwnd, wr.left + frame_insets(hwnd).0, wr.top + (CAPTION_H * s) as i32);
            return LRESULT(0);
        }
        WM_GETMINMAXINFO => {
            // winit counts the caption that is no longer there.
            let r = call(wparam);
            let (mw, mh) = (MIN_W.load(Ordering::Relaxed), MIN_H.load(Ordering::Relaxed));
            if mw > 0 {
                let s = unsafe { GetDpiForWindow(hwnd) } as f32 / 96.0;
                let (l, rr, b) = frame_insets(hwnd);
                let mmi = lparam.0 as *mut MINMAXINFO;
                unsafe {
                    (*mmi).ptMinTrackSize = POINT {
                        x: (mw as f32 * s).round() as i32 + l + rr,
                        y: (mh as f32 * s).round() as i32 + b,
                    };
                }
            }
            return r;
        }
        WM_DPICHANGED => {
            // winit keeps the client size in points but sizes the window for
            // a caption; take that off again.
            let old = client_size(hwnd);
            let old_dpi = unsafe { GetDpiForWindow(hwnd) };
            let r = call(wparam);
            let new_dpi = (wparam.0 & 0xffff) as u32;
            if old_dpi != 0 && new_dpi != old_dpi && !unsafe { IsZoomed(hwnd) }.as_bool() {
                let k = new_dpi as f32 / old_dpi as f32;
                set_client_size(hwnd, (old.0 as f32 * k).round() as i32, (old.1 as f32 * k).round() as i32);
            }
            return r;
        }
        _ => {}
    }
    // Windows swaps the backdrop for a plain colour while the window is
    // inactive. Telling the frame it is always active keeps the backdrop; the
    // title bar then always looks active too.
    if msg == WM_NCACTIVATE && theme::has_backdrop() {
        return call(WPARAM(1));
    }
    // System appearance or transparency changed (light/dark, "Transparency
    // effects", or "Show accent color on title bars"): re-apply frame
    // attributes and repaint so the lobby switches live.
    if msg == WM_DWMCOLORIZATIONCOLORCHANGED
        || (msg == WM_SETTINGCHANGE
            && (lparam.0 == 0
                || unsafe { windows::core::PCWSTR(lparam.0 as *const u16).to_string() }
                    .is_ok_and(|what| what == "ImmersiveColorSet")))
    {
        let light_changed = theme::refresh_light();
        let trans_changed = theme::refresh_transparency();
        if light_changed || trans_changed || msg == WM_DWMCOLORIZATIONCOLORCHANGED {
            theme::lobby_frame(hwnd);
            unsafe {
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
        }
    }
    call(wparam)
}

fn install_no_erase(hwnd: HWND) {
    let brush = chrome_brush();
    if !brush.is_invalid() {
        unsafe {
            SetClassLongPtrW(hwnd, GCLP_HBRBACKGROUND, brush.0 as isize);
        }
    }
    let ours = no_erase_wndproc as *const () as isize;
    let current = unsafe { GetWindowLongPtrW(hwnd, GWLP_WNDPROC) };
    if current != 0 && current != ours {
        ORIG_WNDPROC.store(current, Ordering::Release);
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_WNDPROC, ours);
        }
    }
}

// ---------------------------------------------------------------------------
// D3D11 egui renderer (gamma-space B8G8R8A8_UNORM + DXGI_SWAP_EFFECT_SEQUENTIAL)
// ---------------------------------------------------------------------------

const HLSL: &str = r#"
cbuffer Locals : register(b0) {
    float2 screen_size_in_points;
    float2 _pad;
};

struct VsIn {
    float2 pos : POSITION;
    float2 uv  : TEXCOORD0;
    float4 col : COLOR0;
};

struct VsOut {
    float4 pos : SV_Position;
    float2 uv  : TEXCOORD0;
    float4 col : COLOR0;
};

Texture2D t_tex : register(t0);
SamplerState s_smp : register(s0);

VsOut vs_main(VsIn i) {
    VsOut o;
    o.pos = float4(
        2.0 * i.pos.x / screen_size_in_points.x - 1.0,
        1.0 - 2.0 * i.pos.y / screen_size_in_points.y,
        0.0,
        1.0
    );
    o.uv = i.uv;
    o.col = i.col;
    return o;
}

float4 ps_main(VsOut i) : SV_Target {
    float4 tex = t_tex.Sample(s_smp, i.uv);
    float4 col = i.col * tex;
    // Interleaved gradient noise dithering matching egui-wgpu to prevent
    // 8-bit banding on subtle gradients and shadows.
    float noise = frac(52.9829189 * frac(0.06711056 * i.pos.x + 0.00583715 * i.pos.y));
    float dither = (noise - 0.5) * (0.95 / 255.0);
    col.rgb = clamp(col.rgb + dither * col.a, 0.0, col.a);
    return col;
}
"#;

#[repr(C)]
#[derive(Clone, Copy)]
struct Locals {
    screen_size_in_points: [f32; 2],
    _pad: [f32; 2],
}

struct GpuTexture {
    tex: ID3D11Texture2D,
    srv: ID3D11ShaderResourceView,
    width: u32,
    height: u32,
    options: TextureOptions,
    /// CPU-side RGBA8 backup so GPU driver reset / device-lost can recreate
    /// the font atlas and any UI textures without losing state.
    pixels: Vec<u8>,
}

struct GpuCore {
    device: ID3D11Device,
    ctx: ID3D11DeviceContext,
    swap: IDXGISwapChain1,
    rtv: Option<ID3D11RenderTargetView>,
    vs: ID3D11VertexShader,
    ps: ID3D11PixelShader,
    input_layout: ID3D11InputLayout,
    blend: ID3D11BlendState,
    rast: ID3D11RasterizerState,
    cbuf: ID3D11Buffer,
    vb: Option<(ID3D11Buffer, usize)>,
    ib: Option<(ID3D11Buffer, usize)>,
    samplers: HashMap<(u8, u8, u8), ID3D11SamplerState>,
    max_texture_side: usize,
}

struct Renderer {
    hwnd: HWND,
    size: (u32, u32),
    gpu: GpuCore,
    textures: HashMap<TextureId, GpuTexture>,
    scratch_verts: Vec<epaint::Vertex>,
    scratch_indices: Vec<u32>,
}

fn create_device() -> Result<(ID3D11Device, ID3D11DeviceContext, D3D_FEATURE_LEVEL)> {
    let levels = [D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0];
    let mut last_err = None;
    for driver in [D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP] {
        let mut dev = None;
        let mut ctx = None;
        let mut level = D3D_FEATURE_LEVEL(0);
        let res = unsafe {
            D3D11CreateDevice(
                None,
                driver,
                Default::default(),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                Some(&levels),
                D3D11_SDK_VERSION,
                Some(&mut dev),
                Some(&mut level),
                Some(&mut ctx),
            )
        };
        match res {
            Ok(()) => {
                if let (Some(d), Some(c)) = (dev, ctx) {
                    return Ok((d, c, level));
                }
            }
            Err(e) => last_err = Some(e),
        }
    }
    Err(anyhow::anyhow!("D3D11CreateDevice failed: {:?}", last_err))
}

fn create_rtv(device: &ID3D11Device, swap: &IDXGISwapChain1) -> Result<ID3D11RenderTargetView> {
    unsafe {
        let back: ID3D11Texture2D = swap.GetBuffer(0).context("GetBuffer(0)")?;
        let mut rtv = None;
        device.CreateRenderTargetView(&back, None, Some(&mut rtv)).context("CreateRenderTargetView")?;
        rtv.context("null RTV")
    }
}

fn create_gpu_core(hwnd: HWND, size: (u32, u32)) -> Result<GpuCore> {
    let (device, ctx, level) = create_device()?;
    let max_texture_side = if level.0 >= D3D_FEATURE_LEVEL_11_0.0 { 16384 } else { 8192 };

    let swap = unsafe {
        let dxgi_dev: IDXGIDevice = device.cast().context("IDXGIDevice")?;
        let adapter = dxgi_dev.GetAdapter().context("GetAdapter")?;
        let factory: IDXGIFactory2 = adapter.GetParent().context("IDXGIFactory2")?;
        let desc = DXGI_SWAP_CHAIN_DESC1 {
            Width: size.0.max(1),
            Height: size.1.max(1),
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
            BufferCount: 2,
            Scaling: DXGI_SCALING_STRETCH,
            SwapEffect: DXGI_SWAP_EFFECT_SEQUENTIAL,
            AlphaMode: DXGI_ALPHA_MODE_UNSPECIFIED,
            Flags: 0,
            ..Default::default()
        };
        let swap = factory
            .CreateSwapChainForHwnd(&device, hwnd, &desc, None, None)
            .context("CreateSwapChainForHwnd")?;
        let _ = factory.MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER);
        swap
    };

    let rtv = create_rtv(&device, &swap)?;

    let vs_blob = compile_hlsl(HLSL, s!("vs_main"), s!("vs_4_0"))?;
    let ps_blob = compile_hlsl(HLSL, s!("ps_main"), s!("ps_4_0"))?;

    let (vs, ps, input_layout, blend, rast, cbuf) = unsafe {
        let mut vs = None;
        device.CreateVertexShader(&vs_blob, None, Some(&mut vs)).context("CreateVertexShader")?;
        let mut ps = None;
        device.CreatePixelShader(&ps_blob, None, Some(&mut ps)).context("CreatePixelShader")?;

        let elements = [
            D3D11_INPUT_ELEMENT_DESC {
                SemanticName: s!("POSITION"),
                SemanticIndex: 0,
                Format: DXGI_FORMAT_R32G32_FLOAT,
                InputSlot: 0,
                AlignedByteOffset: 0,
                InputSlotClass: D3D11_INPUT_PER_VERTEX_DATA,
                InstanceDataStepRate: 0,
            },
            D3D11_INPUT_ELEMENT_DESC {
                SemanticName: s!("TEXCOORD"),
                SemanticIndex: 0,
                Format: DXGI_FORMAT_R32G32_FLOAT,
                InputSlot: 0,
                AlignedByteOffset: 8,
                InputSlotClass: D3D11_INPUT_PER_VERTEX_DATA,
                InstanceDataStepRate: 0,
            },
            D3D11_INPUT_ELEMENT_DESC {
                SemanticName: s!("COLOR"),
                SemanticIndex: 0,
                Format: DXGI_FORMAT_R8G8B8A8_UNORM,
                InputSlot: 0,
                AlignedByteOffset: 16,
                InputSlotClass: D3D11_INPUT_PER_VERTEX_DATA,
                InstanceDataStepRate: 0,
            },
        ];
        let mut input_layout = None;
        device
            .CreateInputLayout(&elements, &vs_blob, Some(&mut input_layout))
            .context("CreateInputLayout")?;

        let mut blend_desc = D3D11_BLEND_DESC::default();
        blend_desc.RenderTarget[0] = D3D11_RENDER_TARGET_BLEND_DESC {
            BlendEnable: true.into(),
            SrcBlend: D3D11_BLEND_ONE,
            DestBlend: D3D11_BLEND_INV_SRC_ALPHA,
            BlendOp: D3D11_BLEND_OP_ADD,
            SrcBlendAlpha: D3D11_BLEND_INV_DEST_ALPHA,
            DestBlendAlpha: D3D11_BLEND_ONE,
            BlendOpAlpha: D3D11_BLEND_OP_ADD,
            RenderTargetWriteMask: D3D11_COLOR_WRITE_ENABLE_ALL.0 as u8,
        };
        let mut blend = None;
        device.CreateBlendState(&blend_desc, Some(&mut blend)).context("CreateBlendState")?;

        let rast_desc = D3D11_RASTERIZER_DESC {
            FillMode: D3D11_FILL_SOLID,
            CullMode: D3D11_CULL_NONE,
            ScissorEnable: true.into(),
            DepthClipEnable: false.into(),
            ..Default::default()
        };
        let mut rast = None;
        device.CreateRasterizerState(&rast_desc, Some(&mut rast)).context("CreateRasterizerState")?;

        let cbuf_desc = D3D11_BUFFER_DESC {
            ByteWidth: size_of::<Locals>() as u32,
            Usage: D3D11_USAGE_DYNAMIC,
            BindFlags: D3D11_BIND_CONSTANT_BUFFER.0 as u32,
            CPUAccessFlags: D3D11_CPU_ACCESS_WRITE.0 as u32,
            ..Default::default()
        };
        let mut cbuf = None;
        device.CreateBuffer(&cbuf_desc, None, Some(&mut cbuf)).context("CreateBuffer(cbuf)")?;

        (
            vs.context("null VS")?,
            ps.context("null PS")?,
            input_layout.context("null input layout")?,
            blend.context("null blend")?,
            rast.context("null rast")?,
            cbuf.context("null cbuf")?,
        )
    };

    Ok(GpuCore {
        device,
        ctx,
        swap,
        rtv: Some(rtv),
        vs,
        ps,
        input_layout,
        blend,
        rast,
        cbuf,
        vb: None,
        ib: None,
        samplers: HashMap::new(),
        max_texture_side,
    })
}

fn create_texture_and_srv(
    device: &ID3D11Device,
    width: u32,
    height: u32,
    pixels: &[u8],
) -> Result<(ID3D11Texture2D, ID3D11ShaderResourceView)> {
    let desc = D3D11_TEXTURE2D_DESC {
        Width: width,
        Height: height,
        MipLevels: 1,
        ArraySize: 1,
        Format: DXGI_FORMAT_R8G8B8A8_UNORM,
        SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
        Usage: D3D11_USAGE_DEFAULT,
        BindFlags: D3D11_BIND_SHADER_RESOURCE.0 as u32,
        ..Default::default()
    };
    let init = D3D11_SUBRESOURCE_DATA {
        pSysMem: pixels.as_ptr() as *const _,
        SysMemPitch: width * 4,
        SysMemSlicePitch: 0,
    };
    unsafe {
        let mut tex = None;
        device.CreateTexture2D(&desc, Some(&init), Some(&mut tex)).context("CreateTexture2D")?;
        let tex = tex.context("null texture")?;
        let mut srv = None;
        device.CreateShaderResourceView(&tex, None, Some(&mut srv)).context("CreateShaderResourceView")?;
        let srv = srv.context("null SRV")?;
        Ok((tex, srv))
    }
}

fn sampler_key(opts: TextureOptions) -> (u8, u8, u8) {
    let f = |t: TextureFilter| match t {
        TextureFilter::Nearest => 0,
        TextureFilter::Linear => 1,
    };
    let w = match opts.wrap_mode {
        TextureWrapMode::ClampToEdge => 0,
        TextureWrapMode::Repeat => 1,
        TextureWrapMode::MirroredRepeat => 2,
    };
    (f(opts.magnification), f(opts.minification), w)
}

fn get_or_create_sampler<'a>(
    device: &ID3D11Device,
    cache: &'a mut HashMap<(u8, u8, u8), ID3D11SamplerState>,
    opts: TextureOptions,
) -> Result<&'a ID3D11SamplerState> {
    let key = sampler_key(opts);
    if !cache.contains_key(&key) {
        let filter = match (opts.magnification, opts.minification) {
            (TextureFilter::Nearest, TextureFilter::Nearest) => D3D11_FILTER_MIN_MAG_MIP_POINT,
            (TextureFilter::Linear, TextureFilter::Linear) => D3D11_FILTER_MIN_MAG_MIP_LINEAR,
            (TextureFilter::Linear, TextureFilter::Nearest) => D3D11_FILTER_MIN_POINT_MAG_LINEAR_MIP_POINT,
            (TextureFilter::Nearest, TextureFilter::Linear) => D3D11_FILTER_MIN_LINEAR_MAG_POINT_MIP_LINEAR,
        };
        let addr = match opts.wrap_mode {
            TextureWrapMode::ClampToEdge => D3D11_TEXTURE_ADDRESS_CLAMP,
            TextureWrapMode::Repeat => D3D11_TEXTURE_ADDRESS_WRAP,
            TextureWrapMode::MirroredRepeat => D3D11_TEXTURE_ADDRESS_MIRROR,
        };
        let desc = D3D11_SAMPLER_DESC {
            Filter: filter,
            AddressU: addr,
            AddressV: addr,
            AddressW: addr,
            MaxLOD: f32::MAX,
            ..Default::default()
        };
        let mut smp = None;
        unsafe { device.CreateSamplerState(&desc, Some(&mut smp)) }.context("CreateSamplerState")?;
        cache.insert(key, smp.context("null sampler")?);
    }
    Ok(cache.get(&key).expect("inserted above"))
}

fn is_device_lost(err: windows::core::HRESULT) -> bool {
    err == DXGI_ERROR_DEVICE_REMOVED || err == DXGI_ERROR_DEVICE_RESET
}

impl Renderer {
    fn new(hwnd: HWND, size: (u32, u32)) -> Result<Self> {
        let size = (size.0.max(1), size.1.max(1));
        let gpu = create_gpu_core(hwnd, size)?;
        Ok(Self {
            hwnd,
            size,
            gpu,
            textures: HashMap::new(),
            scratch_verts: Vec::new(),
            scratch_indices: Vec::new(),
        })
    }

    fn max_texture_side(&self) -> usize {
        self.gpu.max_texture_side
    }

    fn recreate_after_device_lost(&mut self) -> Result<()> {
        let new_gpu = create_gpu_core(self.hwnd, self.size)?;
        let mut rebuilt = HashMap::with_capacity(self.textures.len());
        for (id, old) in &self.textures {
            let (tex, srv) = create_texture_and_srv(&new_gpu.device, old.width, old.height, &old.pixels)?;
            rebuilt.insert(
                *id,
                GpuTexture {
                    tex,
                    srv,
                    width: old.width,
                    height: old.height,
                    options: old.options,
                    pixels: old.pixels.clone(),
                },
            );
        }
        self.gpu = new_gpu;
        self.textures = rebuilt;
        Ok(())
    }

    /// After a failed paint: a device that is gone (a driver reset or
    /// update) is made again, with the textures. Any call can be the first to
    /// fail then (`Map`, `CreateTexture2D`), not only `Present`.
    fn recover(&mut self) -> Result<bool> {
        if unsafe { self.gpu.device.GetDeviceRemovedReason() }.is_ok() {
            return Ok(false);
        }
        self.recreate_after_device_lost()?;
        Ok(true)
    }

    fn resize(&mut self, width: u32, height: u32) -> Result<()> {
        if width == 0 || height == 0 || (width, height) == self.size {
            return Ok(());
        }
        unsafe {
            self.gpu.ctx.OMSetRenderTargets(Some(&[None]), None);
        }
        self.gpu.rtv = None;
        let res = unsafe {
            self.gpu
                .swap
                .ResizeBuffers(0, width, height, DXGI_FORMAT_UNKNOWN, DXGI_SWAP_CHAIN_FLAG(0))
        };
        if let Err(e) = res {
            if is_device_lost(e.code()) {
                self.size = (width, height);
                return self.recreate_after_device_lost();
            }
            return Err(e).context("ResizeBuffers");
        }
        self.size = (width, height);
        self.gpu.rtv = Some(create_rtv(&self.gpu.device, &self.gpu.swap)?);
        Ok(())
    }

    fn update_texture(&mut self, id: TextureId, delta: &epaint::ImageDelta) -> Result<()> {
        let epaint::ImageData::Color(image) = &delta.image;
        let w = image.size[0] as u32;
        let h = image.size[1] as u32;
        if w == 0 || h == 0 {
            return Ok(());
        }
        let src_bytes = unsafe { std::slice::from_raw_parts(image.pixels.as_ptr() as *const u8, image.pixels.len() * 4) };

        if let Some([x, y]) = delta.pos
            && let Some(entry) = self.textures.get_mut(&id)
        {
            let x = x as u32;
            let y = y as u32;
            if x + w <= entry.width && y + h <= entry.height {
                let dst_stride = (entry.width * 4) as usize;
                let src_stride = (w * 4) as usize;
                for row in 0..h as usize {
                    let dst_off = (y as usize + row) * dst_stride + (x as usize) * 4;
                    let src_off = row * src_stride;
                    entry.pixels[dst_off..dst_off + src_stride]
                        .copy_from_slice(&src_bytes[src_off..src_off + src_stride]);
                }
                let bx = D3D11_BOX { left: x, top: y, front: 0, right: x + w, bottom: y + h, back: 1 };
                unsafe {
                    self.gpu
                        .ctx
                        .UpdateSubresource(&entry.tex, 0, Some(&bx), src_bytes.as_ptr() as *const _, w * 4, 0);
                }
                entry.options = delta.options;
                return Ok(());
            }
        }

        let (tex, srv) = create_texture_and_srv(&self.gpu.device, w, h, src_bytes)?;
        self.textures.insert(
            id,
            GpuTexture { tex, srv, width: w, height: h, options: delta.options, pixels: src_bytes.to_vec() },
        );
        Ok(())
    }

    fn ensure_dynamic_buffer(
        device: &ID3D11Device,
        slot: &mut Option<(ID3D11Buffer, usize)>,
        needed_bytes: usize,
        bind_flag: u32,
    ) -> Result<ID3D11Buffer> {
        let cur_cap = slot.as_ref().map_or(0, |(_, cap)| *cap);
        if cur_cap < needed_bytes {
            let cap = needed_bytes.next_power_of_two().max(4096);
            let desc = D3D11_BUFFER_DESC {
                ByteWidth: cap as u32,
                Usage: D3D11_USAGE_DYNAMIC,
                BindFlags: bind_flag,
                CPUAccessFlags: D3D11_CPU_ACCESS_WRITE.0 as u32,
                ..Default::default()
            };
            let mut buf = None;
            unsafe { device.CreateBuffer(&desc, None, Some(&mut buf)) }.context("CreateBuffer(dynamic)")?;
            *slot = Some((buf.context("null dynamic buffer")?, cap));
        }
        Ok(slot.as_ref().expect("created above").0.clone())
    }

    fn paint(
        &mut self,
        clear_color: [f32; 4],
        pixels_per_point: f32,
        textures_delta: &egui::TexturesDelta,
        primitives: &[egui::ClippedPrimitive],
        sync_interval: u32,
    ) -> Result<()> {
        for (id, delta) in &textures_delta.set {
            self.update_texture(*id, delta)?;
        }

        if self.gpu.rtv.is_none() {
            self.gpu.rtv = Some(create_rtv(&self.gpu.device, &self.gpu.swap)?);
        }

        let (w, h) = self.size;
        let ppp = pixels_per_point.max(0.1);

        // Flatten all meshes into a single VB + IB upload per frame.
        self.scratch_verts.clear();
        self.scratch_indices.clear();
        struct DrawCall {
            scissor: RECT,
            tex: TextureId,
            index_offset: u32,
            index_count: u32,
            vertex_offset: i32,
        }
        let mut draws = Vec::with_capacity(primitives.len());
        for prim in primitives {
            let epaint::Primitive::Mesh(mesh) = &prim.primitive else {
                continue;
            };
            if mesh.vertices.is_empty() || mesh.indices.is_empty() {
                continue;
            }
            let r = prim.clip_rect;
            let left = (r.min.x * ppp).round() as i32;
            let top = (r.min.y * ppp).round() as i32;
            let right = (r.max.x * ppp).round() as i32;
            let bottom = (r.max.y * ppp).round() as i32;
            let left = left.clamp(0, w as i32);
            let top = top.clamp(0, h as i32);
            let right = right.clamp(left, w as i32);
            let bottom = bottom.clamp(top, h as i32);
            if right <= left || bottom <= top {
                continue;
            }
            let vertex_offset = self.scratch_verts.len() as i32;
            let index_offset = self.scratch_indices.len() as u32;
            self.scratch_verts.extend_from_slice(&mesh.vertices);
            self.scratch_indices.extend_from_slice(&mesh.indices);
            draws.push(DrawCall {
                scissor: RECT { left, top, right, bottom },
                tex: mesh.texture_id,
                index_offset,
                index_count: mesh.indices.len() as u32,
                vertex_offset,
            });
        }

        unsafe {
            let ctx = &self.gpu.ctx;
            let rtv = self.gpu.rtv.as_ref().expect("rtv ensured above");
            ctx.ClearRenderTargetView(rtv, &clear_color);

            if !draws.is_empty() {
                let locals = Locals {
                    screen_size_in_points: [w as f32 / ppp, h as f32 / ppp],
                    _pad: [0.0, 0.0],
                };
                let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
                ctx.Map(&self.gpu.cbuf, 0, D3D11_MAP_WRITE_DISCARD, 0, Some(&mut mapped))
                    .context("Map(cbuf)")?;
                std::ptr::copy_nonoverlapping(&locals, mapped.pData as *mut Locals, 1);
                ctx.Unmap(&self.gpu.cbuf, 0);

                let vb_bytes = std::mem::size_of_val(self.scratch_verts.as_slice());
                let ib_bytes = std::mem::size_of_val(self.scratch_indices.as_slice());
                let vb = Self::ensure_dynamic_buffer(
                    &self.gpu.device,
                    &mut self.gpu.vb,
                    vb_bytes,
                    D3D11_BIND_VERTEX_BUFFER.0 as u32,
                )?;
                let ib = Self::ensure_dynamic_buffer(
                    &self.gpu.device,
                    &mut self.gpu.ib,
                    ib_bytes,
                    D3D11_BIND_INDEX_BUFFER.0 as u32,
                )?;

                let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
                ctx.Map(&vb, 0, D3D11_MAP_WRITE_DISCARD, 0, Some(&mut mapped)).context("Map(vb)")?;
                std::ptr::copy_nonoverlapping(
                    self.scratch_verts.as_ptr() as *const u8,
                    mapped.pData as *mut u8,
                    vb_bytes,
                );
                ctx.Unmap(&vb, 0);

                let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
                ctx.Map(&ib, 0, D3D11_MAP_WRITE_DISCARD, 0, Some(&mut mapped)).context("Map(ib)")?;
                std::ptr::copy_nonoverlapping(
                    self.scratch_indices.as_ptr() as *const u8,
                    mapped.pData as *mut u8,
                    ib_bytes,
                );
                ctx.Unmap(&ib, 0);

                let stride = size_of::<epaint::Vertex>() as u32;
                let offset = 0u32;
                ctx.IASetInputLayout(&self.gpu.input_layout);
                ctx.IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
                ctx.IASetVertexBuffers(0, 1, Some(&Some(vb)), Some(&stride), Some(&offset));
                ctx.IASetIndexBuffer(&ib, DXGI_FORMAT_R32_UINT, 0);
                ctx.VSSetShader(&self.gpu.vs, None);
                ctx.VSSetConstantBuffers(0, Some(&[Some(self.gpu.cbuf.clone())]));
                ctx.PSSetShader(&self.gpu.ps, None);
                ctx.RSSetState(&self.gpu.rast);
                ctx.RSSetViewports(Some(&[D3D11_VIEWPORT {
                    TopLeftX: 0.0,
                    TopLeftY: 0.0,
                    Width: w as f32,
                    Height: h as f32,
                    MinDepth: 0.0,
                    MaxDepth: 1.0,
                }]));
                ctx.OMSetBlendState(&self.gpu.blend, None, u32::MAX);
                ctx.OMSetDepthStencilState(None, 0);
                ctx.OMSetRenderTargets(Some(&[Some(rtv.clone())]), None);

                let mut bound_tex: Option<TextureId> = None;
                for call in &draws {
                    let Some(tex) = self.textures.get(&call.tex) else {
                        continue;
                    };
                    if bound_tex != Some(call.tex) {
                        let smp = get_or_create_sampler(&self.gpu.device, &mut self.gpu.samplers, tex.options)?;
                        ctx.PSSetShaderResources(0, Some(&[Some(tex.srv.clone())]));
                        ctx.PSSetSamplers(0, Some(&[Some(smp.clone())]));
                        bound_tex = Some(call.tex);
                    }
                    ctx.RSSetScissorRects(Some(&[call.scissor]));
                    ctx.DrawIndexed(call.index_count, call.index_offset, call.vertex_offset);
                }
                ctx.PSSetShaderResources(0, Some(&[None]));
                ctx.OMSetRenderTargets(Some(&[None]), None);
            }

            let hr = self.gpu.swap.Present(sync_interval, DXGI_PRESENT(0));
            if hr.is_err() {
                if is_device_lost(hr) {
                    self.recreate_after_device_lost()?;
                } else {
                    hr.ok().context("Present")?;
                }
            }
        }

        for id in &textures_delta.free {
            self.textures.remove(id);
        }
        Ok(())
    }
}

// ---------------------------------------------------------------------------
// winit + egui-winit runner
// ---------------------------------------------------------------------------

struct ActiveHost<A: LobbyApp> {
    window: Arc<Window>,
    hwnd: HWND,
    egui_ctx: egui::Context,
    egui_state: egui_winit::State,
    viewport_info: egui::ViewportInfo,
    renderer: Renderer,
    app: A,
    next_repaint: Option<Instant>,
    /// Set right after `WindowEvent::Resized` synchronously repaints the new
    /// size so an immediately following `WM_PAINT` does not paint a duplicate
    /// frame unless egui or input actually asked for another one.
    skip_next_redraw: bool,
}

impl<A: LobbyApp> ActiveHost<A> {
    fn schedule_repaint(&mut self, when: Instant) {
        self.skip_next_redraw = false;
        self.next_repaint = Some(match self.next_repaint {
            Some(prev) => prev.min(when),
            None => when,
        });
    }

    fn is_window_drawable(&self) -> bool {
        unsafe { IsWindowVisible(self.hwnd).as_bool() && !IsIconic(self.hwnd).as_bool() }
    }

    fn paint(&mut self, event_loop: &ActiveEventLoop, in_resize: bool) {
        let size = self.window.inner_size();
        if size.width == 0 || size.height == 0 {
            return;
        }
        if let Err(e) = self.renderer.resize(size.width, size.height) {
            crate::log!("lobby resize failed: {e:#}");
            return;
        }

        egui_winit::update_viewport_info(&mut self.viewport_info, &self.egui_ctx, &self.window, false);
        let mut raw_input = self.egui_state.take_egui_input(&self.window);
        raw_input.viewports.insert(ViewportId::ROOT, self.viewport_info.clone());

        let app = &mut self.app;
        let full_output = self.egui_ctx.run_ui(raw_input, |ui| {
            app.ui(ui);
        });

        self.egui_state
            .handle_platform_output_with_event_loop(&self.window, event_loop, full_output.platform_output);

        let mut actions = Vec::new();
        let mut repaint_delay = Duration::MAX;
        if let Some(root) = full_output.viewport_output.get(&ViewportId::ROOT) {
            repaint_delay = root.repaint_delay;
            egui_winit::process_viewport_commands(
                &self.egui_ctx,
                &mut self.viewport_info,
                root.commands.iter().cloned(),
                &self.window,
                &mut actions,
            );
        }
        for action in actions {
            match action {
                egui_winit::ActionRequested::Cut => {
                    self.egui_state.egui_input_mut().events.push(egui::Event::Cut);
                }
                egui_winit::ActionRequested::Copy => {
                    self.egui_state.egui_input_mut().events.push(egui::Event::Copy);
                }
                egui_winit::ActionRequested::Paste => {
                    if let Some(contents) = self.egui_state.clipboard_text() {
                        let contents = contents.replace("\r\n", "\n");
                        if !contents.is_empty() {
                            self.egui_state.egui_input_mut().events.push(egui::Event::Paste(contents));
                        }
                    }
                }
                egui_winit::ActionRequested::Screenshot(_) => {}
            }
        }

        let ppp = full_output.pixels_per_point;
        let primitives = self.egui_ctx.tessellate(full_output.shapes, ppp);
        let clear = self.app.clear_color();
        // During live resize, Present(0, 0) copies synchronously to the DWM
        // redirection surface without stalling the modal drag loop; normal
        // frames VSync with Present(1, 0).
        let sync_interval = if in_resize { 0 } else { 1 };
        if let Err(e) = self.renderer.paint(clear, ppp, &full_output.textures_delta, &primitives, sync_interval) {
            crate::log!("lobby paint failed: {e:#}");
            match self.renderer.recover() {
                Ok(true) => {
                    crate::log!("lobby: graphics device lost; made again");
                    self.schedule_repaint(Instant::now());
                }
                Ok(false) => {}
                Err(e) => crate::log!("lobby: graphics device lost, not made again: {e:#}"),
            }
        }

        if repaint_delay == Duration::ZERO {
            self.schedule_repaint(Instant::now());
        } else if repaint_delay < Duration::from_secs(3600) {
            self.schedule_repaint(Instant::now() + repaint_delay);
        }
    }
}

struct Runner<A: LobbyApp, F: FnOnce(&egui::Context, HWND) -> A> {
    cfg: Config,
    proxy: EventLoopProxy<UserEvent>,
    init: Option<F>,
    host: Option<ActiveHost<A>>,
    init_err: Option<anyhow::Error>,
}

impl<A: LobbyApp, F: FnOnce(&egui::Context, HWND) -> A> Runner<A, F> {
    fn create_host(&mut self, event_loop: &ActiveEventLoop) -> Result<ActiveHost<A>> {
        let attrs = Window::default_attributes()
            .with_title(self.cfg.title)
            .with_inner_size(LogicalSize::new(self.cfg.inner_size[0], self.cfg.inner_size[1]))
            .with_min_inner_size(LogicalSize::new(self.cfg.min_inner_size[0], self.cfg.min_inner_size[1]))
            .with_theme(Some(if theme::light() { Theme::Light } else { Theme::Dark }))
            .with_visible(false);
        let window = Arc::new(event_loop.create_window(attrs).context("create lobby window")?);

        let hwnd = match window.window_handle().context("window_handle")?.as_raw() {
            RawWindowHandle::Win32(h) => HWND(h.hwnd.get() as *mut _),
            _ => bail!("expected Win32 window handle"),
        };

        install_no_erase(hwnd);
        LOBBY_HWND.store(hwnd.0 as isize, Ordering::Relaxed);
        MIN_W.store(self.cfg.min_inner_size[0] as u32, Ordering::Relaxed);
        MIN_H.store(self.cfg.min_inner_size[1] as u32, Ordering::Relaxed);
        // The frame again, now without its caption (and `WS_SYSMENU`), and
        // the client size asked for: winit sized the window for a caption.
        unsafe {
            let style = GetWindowLongW(hwnd, GWL_STYLE);
            SetWindowLongW(hwnd, GWL_STYLE, style & !(WS_SYSMENU.0 as i32));
            let _ = SetWindowPos(
                hwnd,
                None,
                0,
                0,
                0,
                0,
                SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
            );
        }
        let s = window.scale_factor();
        set_client_size(hwnd, (self.cfg.inner_size[0] * s).round() as i32, (self.cfg.inner_size[1] * s).round() as i32);
        theme::frame(hwnd, theme::CHROME);
        theme::lobby_frame(hwnd);
        // Acrylic behind the window where the system has it; opaque otherwise.
        theme::backdrop(hwnd);
        theme::set_icon(hwnd);
        super::tray::set_window(hwnd);

        let phys = window.inner_size();
        let renderer = Renderer::new(hwnd, (phys.width.max(1), phys.height.max(1)))?;

        let egui_ctx = egui::Context::default();
        let proxy = self.proxy.clone();
        egui_ctx.set_request_repaint_callback(move |info| {
            let when = Instant::now().checked_add(info.delay).unwrap_or_else(Instant::now);
            let _ = proxy.send_event(UserEvent::RequestRepaint { when });
        });

        let egui_state = egui_winit::State::new(
            egui_ctx.clone(),
            ViewportId::ROOT,
            event_loop,
            Some(window.scale_factor() as f32),
            Some(if theme::light() { Theme::Light } else { Theme::Dark }),
            Some(renderer.max_texture_side()),
        );

        let mut viewport_info = egui::ViewportInfo::default();
        egui_winit::update_viewport_info(&mut viewport_info, &egui_ctx, &window, true);

        let init = self.init.take().expect("init called once");
        let app = init(&egui_ctx, hwnd);

        let mut host = ActiveHost {
            window,
            hwnd,
            egui_ctx,
            egui_state,
            viewport_info,
            renderer,
            app,
            next_repaint: None,
            skip_next_redraw: false,
        };

        // Paint the first frame while hidden so the window appears already
        // coloured with zero white flash.
        host.paint(event_loop, false);
        if !self.cfg.hidden || super::tray::want_visible() {
            host.window.set_visible(true);
            host.window.request_redraw();
        }
        Ok(host)
    }
}

impl<A: LobbyApp, F: FnOnce(&egui::Context, HWND) -> A> ApplicationHandler<UserEvent> for Runner<A, F> {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.host.is_some() {
            return;
        }
        match self.create_host(event_loop) {
            Ok(host) => self.host = Some(host),
            Err(e) => {
                self.init_err = Some(e);
                event_loop.exit();
            }
        }
    }

    fn user_event(&mut self, _event_loop: &ActiveEventLoop, event: UserEvent) {
        let Some(host) = self.host.as_mut() else {
            return;
        };
        match event {
            UserEvent::RequestRepaint { when } => host.schedule_repaint(when),
        }
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        let Some(host) = self.host.as_mut() else {
            return;
        };
        match event {
            WindowEvent::CloseRequested => {
                host.app.on_close(&host.egui_ctx);
            }
            WindowEvent::Resized(size) => {
                let _ = host.egui_state.on_window_event(&host.window, &event);
                if size.width > 0 && size.height > 0 {
                    host.paint(event_loop, true);
                    // Avoid an immediately redundant WM_PAINT for the same
                    // frame unless egui already scheduled an immediate repaint.
                    host.skip_next_redraw = host.next_repaint.is_none_or(|t| t > Instant::now());
                }
            }
            WindowEvent::RedrawRequested => {
                if host.skip_next_redraw {
                    host.skip_next_redraw = false;
                    return;
                }
                host.next_repaint = None;
                host.paint(event_loop, false);
            }
            other => {
                let resp = host.egui_state.on_window_event(&host.window, &other);
                if resp.repaint {
                    host.schedule_repaint(Instant::now());
                }
            }
        }
    }

    fn device_event(&mut self, _event_loop: &ActiveEventLoop, _id: DeviceId, event: DeviceEvent) {
        let Some(host) = self.host.as_mut() else {
            return;
        };
        if let DeviceEvent::MouseMotion { delta } = event
            && host.egui_state.on_mouse_motion(delta)
        {
            host.schedule_repaint(Instant::now());
        }
    }

    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        let Some(host) = self.host.as_mut() else {
            return;
        };
        host.skip_next_redraw = false;
        if let Some(when) = host.next_repaint {
            let now = Instant::now();
            if when <= now {
                host.next_repaint = None;
                // Hidden in the tray or minimized: no frame until shown again
                // (showing paints it).
                if host.is_window_drawable() {
                    host.window.request_redraw();
                }
            }
        }
        event_loop.set_control_flow(match host.next_repaint {
            Some(when) => ControlFlow::WaitUntil(when),
            None => ControlFlow::Wait,
        });
    }

    fn exiting(&mut self, _event_loop: &ActiveEventLoop) {
        if let Some(host) = self.host.as_mut() {
            host.app.on_exit();
        }
    }
}

pub fn run<A, F>(cfg: Config, init: F) -> Result<()>
where
    A: LobbyApp,
    F: FnOnce(&egui::Context, HWND) -> A,
{
    let event_loop = EventLoop::<UserEvent>::with_user_event().build().context("EventLoop::build")?;
    let proxy = event_loop.create_proxy();
    let mut runner = Runner { cfg, proxy, init: Some(init), host: None, init_err: None };
    event_loop.run_app(&mut runner).context("EventLoop::run_app")?;
    if let Some(err) = runner.init_err {
        return Err(err);
    }
    Ok(())
}
