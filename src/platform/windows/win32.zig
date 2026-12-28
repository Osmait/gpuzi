//! What this layer asks of Windows, as its own headers say it. Only what is used is here.

const std = @import("std");

pub const Handle = ?*anyopaque;
pub const Window = *opaque {};
pub const Result = isize;
pub const Word = u16;
pub const Text = [*:0]const u16;

pub const Point = extern struct { x: i32 = 0, y: i32 = 0 };
pub const Rect = extern struct {
    left: i32 = 0,
    top: i32 = 0,
    right: i32 = 0,
    bottom: i32 = 0,

    /// Its first corner stays.
    pub fn resize(rect: *Rect, width: i32, height: i32) void {
        rect.right = rect.left + width;
        rect.bottom = rect.top + height;
    }
};

/// As wide as a pointer, because the system also puts pointers there.
pub const Wide = usize;

pub const Message = extern struct {
    window: ?Window,
    kind: u32,
    wide: Wide,
    long: isize,
    time: u32,
    at: Point,
    private: u32,
};

pub const Procedure = *const fn (Window, u32, usize, isize) callconv(.winapi) Result;

pub const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    procedure: Procedure,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    instance: Handle,
    icon: Handle = null,
    cursor: Handle = null,
    background: Handle = null,
    menu: ?Text = null,
    name: Text,
    small_icon: Handle = null,
};

pub const Create = extern struct {
    parameter: ?*anyopaque,
    instance: Handle,
    menu: Handle,
    parent: ?Window,
    height: i32,
    width: i32,
    y: i32,
    x: i32,
    style: i32,
    name: ?Text,
    class: ?Text,
    style_extra: u32,
};

pub const MinMax = extern struct {
    reserved: Point,
    size_max: Point,
    place_max: Point,
    track_min: Point,
    track_max: Point,
};

pub const TrackLeave = extern struct {
    size: u32 = @sizeOf(TrackLeave),
    flags: u32 = 2,
    window: Window,
    hover_ms: u32 = 0,
};

pub const Monitor = extern struct {
    size: u32 = @sizeOf(Monitor),
    whole: Rect = .{},
    work: Rect = .{},
    flags: u32 = 0,
    device: [32]u16 = @splat(0),

    /// `Placement` counts from where the bars of the desktop leave room, and the rest from the
    /// corner of the screen.
    pub fn on_desktop(about: *const Monitor, place: Rect) Rect {
        const x = about.work.left - about.whole.left;
        const y = about.work.top - about.whole.top;
        return .{
            .left = place.left - x,
            .top = place.top - y,
            .right = place.right - x,
            .bottom = place.bottom - y,
        };
    }
};

pub const PowerStatus = extern struct {
    line: u8 = 0,
    battery: u8 = 0,
    battery_percent: u8 = 0,
    /// Not zero while the computer saves energy.
    saves: u8 = 0,
    battery_seconds: u32 = 0,
    battery_seconds_full: u32 = 0,
};

/// Something of the energy that changed, in the message that says so.
pub const PowerSaid = extern struct { what: Guid, size: u32 = 4, value: u32 };

pub const Guid = extern struct { first: u32, second: u16, third: u16, rest: [8]u8 };

pub const Placement = extern struct {
    size: u32 = @sizeOf(Placement),
    flags: u32 = 0,
    show: u32 = 0,
    minimized: Point = .{},
    maximized: Point = .{},
    normal: Rect = .{},
};

pub const message = struct {
    pub const destroy = 0x0002;
    pub const size = 0x0005;
    pub const set_focus = 0x0007;
    pub const kill_focus = 0x0008;
    pub const paint = 0x000f;
    pub const close = 0x0010;
    pub const query_end = 0x0011;
    pub const end_session = 0x0016;
    pub const erase = 0x0014;
    pub const show = 0x0018;
    pub const set_cursor = 0x0020;
    pub const min_max = 0x0024;
    pub const position_changed = 0x0047;
    pub const display_change = 0x007e;
    pub const nc_create = 0x0081;
    pub const nc_calculate = 0x0083;
    pub const key_down = 0x0100;
    pub const key_up = 0x0101;
    pub const character = 0x0102;
    pub const dead_character = 0x0103;
    pub const system_key_down = 0x0104;
    pub const system_key_up = 0x0105;
    pub const system_character = 0x0106;
    pub const system_command = 0x0112;
    pub const timer = 0x0113;
    pub const mouse_move = 0x0200;
    pub const left_down = 0x0201;
    pub const left_up = 0x0202;
    pub const right_down = 0x0204;
    pub const right_up = 0x0205;
    pub const middle_down = 0x0207;
    pub const middle_up = 0x0208;
    pub const wheel = 0x020a;
    pub const extra_down = 0x020b;
    pub const extra_up = 0x020c;
    pub const wheel_sideways = 0x020e;
    pub const capture_changed = 0x0215;
    pub const enter_menu = 0x0211;
    pub const exit_menu = 0x0212;
    pub const power = 0x0218;
    pub const enter_size_move = 0x0231;
    pub const exit_size_move = 0x0232;
    pub const mouse_leave = 0x02a3;
    pub const dpi_changed = 0x02e0;
    pub const input_language = 0x0051;
    /// The first one that is of each program.
    pub const of_app = 0x8000;
};

pub const style = struct {
    pub const overlapped: u32 = 0x00cf0000;
    /// The same without an edge to pull from, nor the buttons that change its size.
    pub const fixed: u32 = 0x00c80000;
    pub const popup: u32 = 0x80000000;
    pub const visible: u32 = 0x10000000;
    pub const no_input_extra: u32 = 0x00000020 | 0x00080000;
};

pub const virtual = struct {
    pub const shift = 0x10;
    pub const ctrl = 0x11;
    pub const alt = 0x12;
    pub const caps_lock = 0x14;
    pub const super_left = 0x5b;
    pub const super_right = 0x5c;
    pub const alt_right = 0xa5;
};

pub extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) Word;
pub extern "user32" fn CreateWindowExW(
    extra: u32,
    class: Text,
    name: Text,
    how: u32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    parent: ?Window,
    menu: Handle,
    instance: Handle,
    parameter: ?*anyopaque,
) callconv(.winapi) ?Window;
pub extern "user32" fn DestroyWindow(Window) callconv(.winapi) i32;
pub extern "user32" fn DefWindowProcW(Window, u32, usize, isize) callconv(.winapi) Result;
pub extern "user32" fn ShowWindow(Window, i32) callconv(.winapi) i32;
pub extern "user32" fn SetLayeredWindowAttributes(Window, u32, u8, u32) callconv(.winapi) i32;
pub extern "user32" fn ShutdownBlockReasonCreate(Window, Text) callconv(.winapi) i32;
pub extern "user32" fn ShutdownBlockReasonDestroy(Window) callconv(.winapi) i32;
pub extern "user32" fn IsIconic(Window) callconv(.winapi) i32;
pub extern "user32" fn IsWindowVisible(Window) callconv(.winapi) i32;
pub extern "user32" fn IsZoomed(Window) callconv(.winapi) i32;
pub extern "user32" fn SetForegroundWindow(Window) callconv(.winapi) i32;
pub extern "user32" fn SetWindowTextW(Window, Text) callconv(.winapi) i32;
pub extern "user32" fn SetWindowPos(
    Window,
    after: Handle,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    flags: u32,
) callconv(.winapi) i32;
pub extern "user32" fn SystemParametersInfoW(u32, u32, *anyopaque, u32) callconv(.winapi) i32;
pub extern "user32" fn RegisterPowerSettingNotification(
    Window,
    *const Guid,
    flags: u32,
) callconv(.winapi) Handle;
pub extern "user32" fn UnregisterPowerSettingNotification(Handle) callconv(.winapi) i32;
pub extern "kernel32" fn GetSystemPowerStatus(*PowerStatus) callconv(.winapi) i32;
pub extern "user32" fn GetWindowPlacement(Window, *Placement) callconv(.winapi) i32;
pub extern "user32" fn SetWindowPlacement(Window, *const Placement) callconv(.winapi) i32;
pub extern "user32" fn GetWindowLongPtrW(Window, i32) callconv(.winapi) isize;
pub extern "user32" fn SetWindowLongPtrW(Window, i32, isize) callconv(.winapi) isize;
pub extern "user32" fn GetClientRect(Window, *Rect) callconv(.winapi) i32;
pub extern "user32" fn ClientToScreen(Window, *Point) callconv(.winapi) i32;
pub extern "user32" fn GetWindowRect(Window, *Rect) callconv(.winapi) i32;
pub extern "user32" fn AdjustWindowRectExForDpi(*Rect, u32, i32, u32, u32) callconv(.winapi) i32;
pub extern "user32" fn GetDpiForWindow(Window) callconv(.winapi) u32;
pub extern "user32" fn GetDpiForSystem() callconv(.winapi) u32;
pub extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) i32;
pub extern "user32" fn ValidateRect(Window, ?*const Rect) callconv(.winapi) i32;
pub extern "user32" fn SetCapture(Window) callconv(.winapi) ?Window;
pub extern "user32" fn ReleaseCapture() callconv(.winapi) i32;
pub extern "user32" fn TrackMouseEvent(*TrackLeave) callconv(.winapi) i32;
pub extern "user32" fn LoadCursorW(Handle, usize) callconv(.winapi) Handle;
pub extern "user32" fn SetCursor(Handle) callconv(.winapi) Handle;
pub extern "user32" fn SetTimer(Window, usize, u32, ?*const anyopaque) callconv(.winapi) usize;
pub extern "user32" fn KillTimer(Window, usize) callconv(.winapi) i32;
pub extern "user32" fn PeekMessageW(*Message, ?Window, u32, u32, u32) callconv(.winapi) i32;
pub extern "user32" fn TranslateMessage(*const Message) callconv(.winapi) i32;
pub extern "user32" fn DispatchMessageW(*const Message) callconv(.winapi) Result;
pub extern "user32" fn SendMessageW(Window, u32, usize, isize) callconv(.winapi) Result;
pub extern "user32" fn MsgWaitForMultipleObjectsEx(
    count: u32,
    handles: [*]const Handle,
    limit_ms: u32,
    wake: u32,
    flags: u32,
) callconv(.winapi) u32;
pub extern "user32" fn GetKeyState(i32) callconv(.winapi) i16;
pub extern "user32" fn GetKeyboardLayout(u32) callconv(.winapi) Handle;
pub extern "user32" fn ToUnicodeEx(
    key: u32,
    scan: u32,
    held: *const [256]u8,
    room: [*]u16,
    size: i32,
    flags: u32,
    layout: Handle,
) callconv(.winapi) i32;
pub extern "user32" fn MonitorFromWindow(Window, u32) callconv(.winapi) Handle;
pub extern "user32" fn GetMonitorInfoW(Handle, *Monitor) callconv(.winapi) i32;
pub extern "user32" fn EnumDisplayMonitors(
    Handle,
    ?*const Rect,
    *const fn (Handle, Handle, *Rect, isize) callconv(.winapi) i32,
    isize,
) callconv(.winapi) i32;
pub extern "user32" fn OpenClipboard(?Window) callconv(.winapi) i32;
pub extern "user32" fn CloseClipboard() callconv(.winapi) i32;
pub extern "user32" fn EmptyClipboard() callconv(.winapi) i32;
pub extern "user32" fn GetClipboardData(u32) callconv(.winapi) Handle;
pub extern "user32" fn SetClipboardData(u32, Handle) callconv(.winapi) Handle;
pub extern "user32" fn RegisterClipboardFormatW(Text) callconv(.winapi) u32;

pub extern "kernel32" fn GetModuleHandleW(?Text) callconv(.winapi) Handle;
pub extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) i32;
pub extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) i32;
pub extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
pub extern "kernel32" fn GlobalAlloc(u32, usize) callconv(.winapi) Handle;
pub extern "kernel32" fn GlobalFree(Handle) callconv(.winapi) Handle;
pub extern "kernel32" fn GlobalLock(Handle) callconv(.winapi) ?[*]u8;
pub extern "kernel32" fn GlobalUnlock(Handle) callconv(.winapi) i32;
pub extern "kernel32" fn GlobalSize(Handle) callconv(.winapi) usize;
pub extern "kernel32" fn GetSystemTimeAsFileTime(*u64) callconv(.winapi) void;
pub extern "kernel32" fn FileTimeToLocalFileTime(*const u64, *u64) callconv(.winapi) i32;
pub extern "kernel32" fn CreateFileW(
    Text,
    access: u32,
    share: u32,
    security: ?*anyopaque,
    how: u32,
    flags: u32,
    template: Handle,
) callconv(.winapi) Handle;
pub extern "kernel32" fn GetFileSizeEx(Handle, *i64) callconv(.winapi) i32;
pub extern "kernel32" fn CreateFileMappingW(
    Handle,
    ?*anyopaque,
    u32,
    u32,
    u32,
    ?Text,
) callconv(.winapi) Handle;
pub extern "kernel32" fn MapViewOfFile(Handle, u32, u32, u32, usize) callconv(.winapi) ?[*]u8;
pub extern "kernel32" fn UnmapViewOfFile(*const anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn CloseHandle(Handle) callconv(.winapi) i32;
pub extern "kernel32" fn GetFileTime(Handle, ?*u64, ?*u64, ?*u64) callconv(.winapi) i32;
pub extern "kernel32" fn VirtualAlloc(?*anyopaque, usize, u32, u32) callconv(.winapi) ?*anyopaque;

pub extern "kernel32" fn SetEvent(Handle) callconv(.winapi) i32;
pub extern "kernel32" fn WaitForSingleObject(Handle, ms: u32) callconv(.winapi) u32;
pub extern "kernel32" fn CreateEventW(?*anyopaque, i32, i32, ?Text) callconv(.winapi) Handle;
pub extern "kernel32" fn CreateWaitableTimerExW(
    ?*anyopaque,
    ?Text,
    flags: u32,
    access: u32,
) callconv(.winapi) Handle;
pub extern "kernel32" fn SetWaitableTimer(
    Handle,
    due: *const i64,
    period: i32,
    ?*const anyopaque,
    ?*anyopaque,
    i32,
) callconv(.winapi) i32;
pub extern "kernel32" fn CancelWaitableTimer(Handle) callconv(.winapi) i32;
pub extern "kernel32" fn SetThreadExecutionState(u32) callconv(.winapi) u32;

pub extern "user32" fn MessageBeep(u32) callconv(.winapi) i32;
pub extern "user32" fn FlashWindowEx(*const Flash) callconv(.winapi) i32;
pub extern "user32" fn CreateIconIndirect(*const IconParts) callconv(.winapi) Handle;
pub extern "user32" fn DestroyIcon(Handle) callconv(.winapi) i32;
pub extern "user32" fn GetSystemMenu(Window, i32) callconv(.winapi) Handle;
pub extern "user32" fn TrackPopupMenu(
    Handle,
    flags: u32,
    x: i32,
    y: i32,
    reserved: i32,
    Window,
    ?*const Rect,
) callconv(.winapi) i32;
pub extern "user32" fn PostMessageW(?Window, u32, usize, isize) callconv(.winapi) i32;
pub extern "user32" fn EnumDisplaySettingsW(Text, u32, *Mode) callconv(.winapi) i32;
pub extern "gdi32" fn CreateBitmap(i32, i32, u32, u32, ?*const anyopaque) callconv(.winapi) Handle;
pub extern "gdi32" fn CreateDIBSection(
    Handle,
    *const BitmapHeader,
    colors_from: u32,
    bits: *?[*]u8,
    ?*anyopaque,
    offset: u32,
) callconv(.winapi) Handle;
pub extern "gdi32" fn DeleteObject(Handle) callconv(.winapi) i32;
pub extern "dwmapi" fn DwmSetWindowAttribute(
    Window,
    u32,
    *const anyopaque,
    u32,
) callconv(.winapi) i32;
pub extern "imm32" fn ImmGetContext(Window) callconv(.winapi) Handle;
pub extern "imm32" fn ImmReleaseContext(Window, Handle) callconv(.winapi) i32;
pub extern "imm32" fn ImmSetCompositionWindow(Handle, *const Composing) callconv(.winapi) i32;
pub extern "imm32" fn ImmAssociateContextEx(Window, Handle, u32) callconv(.winapi) i32;

/// Of an image with four bytes for each pixel, and no list of colors after it.
pub const BitmapHeader = extern struct {
    size: u32 = @sizeOf(BitmapHeader),
    width: i32,
    height: i32,
    planes: u16 = 1,
    bits: u16 = 32,
    compression: u32 = 0,
    image_size: u32 = 0,
    across_per_meter: i32 = 0,
    down_per_meter: i32 = 0,
    colors_used: u32 = 0,
    colors_important: u32 = 0,
};

pub const Flash = extern struct {
    size: u32 = @sizeOf(Flash),
    window: Window,
    flags: u32,
    count: u32,
    every_ms: u32 = 0,
};
pub const IconParts = extern struct {
    is_icon: i32 = 1,
    x: u32 = 0,
    y: u32 = 0,
    mask: Handle,
    color: Handle,
};
pub const Composing = extern struct { style: u32, at: Point, area: Rect = .{} };
/// `DEVMODEW`, of which only the size and the rate are read.
pub const Mode = extern struct {
    device: [32]u16 = @splat(0),
    version: u16 = 0,
    driver_version: u16 = 0,
    size: u16 = @sizeOf(Mode),
    driver_extra: u16 = 0,
    fields: u32 = 0,
    place: Point = .{},
    orientation: u32 = 0,
    fixed_output: u32 = 0,
    printer: [5]i16 = @splat(0),
    form: [32]u16 = @splat(0),
    log_pixels: u16 = 0,
    bits_per_pixel: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    flags: u32 = 0,
    frequency: u32 = 0,
    rest: [8]u32 = @splat(0),
};

/// `INVALID_HANDLE_VALUE`.
pub fn is_file(handle: Handle) bool {
    return @intFromPtr(handle) != std.math.maxInt(usize) and handle != null;
}

/// In the letters of Windows, cut where it does not fit, and never in half of a letter.
pub fn wide(text: []const u8, room: []u16) [:0]const u16 {
    var size: usize = 0;
    var letters = (std.unicode.Utf8View.init(text) catch std.unicode.Utf8View.initUnchecked(""))
        .iterator();
    while (letters.nextCodepoint()) |letter| {
        const needed: usize = if (letter >= 0x10000) 2 else 1;
        if (size + needed >= room.len) break;
        if (needed == 1) {
            room[size] = @intCast(letter);
        } else {
            const rest = letter - 0x10000;
            room[size] = @intCast(0xd800 + (rest >> 10));
            room[size + 1] = @intCast(0xdc00 + (rest & 0x3ff));
        }
        size += needed;
    }
    room[size] = 0;
    return room[0..size :0];
}

test "win32: a text is cut between letters" {
    var room: [4]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 'a', 'ñ' }, wide("añ😀", &room));
    try std.testing.expectEqualSlices(u16, &.{ 'a', 0xd83d, 0xde00 }, wide("a😀b", &room));
    try std.testing.expectEqual(0, wide("\xff", &room).len);
}

test "win32: what is handed to Windows has the size that it expects" {
    try std.testing.expectEqual(80, @sizeOf(Class));
    try std.testing.expectEqual(48, @sizeOf(Message));
    try std.testing.expectEqual(104, @sizeOf(Monitor));
    try std.testing.expectEqual(44, @sizeOf(Placement));
    try std.testing.expectEqual(12, @sizeOf(PowerStatus));
    try std.testing.expectEqual(24, @sizeOf(PowerSaid));
    try std.testing.expectEqual(24, @sizeOf(TrackLeave));
    try std.testing.expectEqual(220, @sizeOf(Mode));
    try std.testing.expectEqual(32, @sizeOf(Flash));
    try std.testing.expectEqual(32, @sizeOf(IconParts));
}
