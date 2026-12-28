//! One window of the app on Windows: how it is made, what the system says of it, and what the app
//! asks for it. What happened is only noted in the queue.

const std = @import("std");
const stdx = @import("stdx");
const system_keys = @import("system_keys.zig");
const keys = @import("keys.zig");
const win32 = @import("win32.zig");
const FrameClock = @import("../frame_clock.zig").FrameClock;
const Button = @import("../input.zig").Button;
const Event = @import("../event.zig").Event;
const Geometry = @import("../event.zig").Geometry;
const Input = @import("../input.zig").Input;
const Key = @import("../input.zig").Key;
const KeyText = @import("../input.zig").KeyText;
const Point = @import("../input.zig").Point;
const Size = stdx.Size;
const WindowIndex = stdx.WindowIndex;
const WinWindow = @import("window.zig").WinWindow;
const now_ns = @import("../clock.zig").now_ns;
const message = win32.message;

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("gpuzi");
/// `CW_USEDEFAULT`: the system chooses.
const anywhere: i32 = @bitCast(@as(u32, 0x80000000));
/// `GWL_STYLE`, `GWL_EXSTYLE` and `GWLP_USERDATA`.
const long_style = -16;
const long_style_extra = -20;
const long_owner = -21;
/// Of `SetWindowPos`.
const keeps_size = 0x01;
const keeps_place = 0x02;
const keeps_order = 0x04;
const keeps_focus = 0x10;
const frame_changed = 0x20;
/// While the person pulls from an edge, the app has its turns with this one.
const timer_of_turns = 1;
/// Of the app to itself: the menu of the window, at the point that it brings.
const menu_asked = message.of_app;
const between_turns_ms = 8;
/// Of `ShowWindow`.
const show = struct {
    const hidden = 0;
    const normal = 1;
    const maximized = 3;
    const as_it_was = 5;
    const minimized = 6;
    /// As it is now, and whoever has the keyboard keeps it.
    const as_it_is = 8;
    const restored = 9;
};
/// Of `SetWindowPlacement`: one that is minimized comes back maximized.
const comes_maximized = 0x02;
/// `SC_RESTORE`
const restore_asked = 0xf120;
/// One step of most wheels, and how far it goes in units of the app.
const wheel_step = 120;
const units_per_step = 48;

pub const Options = struct {
    title: [*:0]const u8,
    size: Size,
    size_min: Size,
    title_bar: stdx.TitleBarBy,
    takes_input: bool,
    display: ?stdx.DisplayIndex,
    parent: ?win32.Window,
};

pub const Surface = struct {
    owner: *WinWindow,
    index: WindowIndex,
    handle: win32.Window,
    size_min: Size,
    /// A dialog has the size that it opened with.
    is_fixed: bool,
    title_bar: stdx.TitleBarBy,
    told: ?Geometry = null,
    is_full_screen: bool = false,
    /// Where it was before it took the whole screen.
    before: win32.Placement = .{},
    style_before: isize = 0,
    /// The buttons of the pointer that are held, which keep it for the window.
    held: u8 = 0,
    /// The system will say when the pointer goes out, once.
    is_tracked: bool = false,
    is_away: bool = false,
    /// The first window, which the app may want hidden from the start, before it is on the screen.
    is_new: bool,
    /// How it comes to the screen, which may be asked while it is not there.
    comes_back: i32 = show.as_it_was,
    /// The app wants it to be so when somebody brings it back from being minimized, although it was
    /// maximized before. Wine forgets it when it is told in its placement.
    comes_normal: bool = false,
    /// Of what an input method wrote, whose letters may come in halves.
    written: keys.Letters = .{},
    /// Whether the input method writes in it. Without it the letters are only keys.
    can_write: bool = true,
    /// When the screen may take another frame.
    frames: FrameClock = .{},
    /// Whether its first frame was asked for again.
    has_repeated: bool = false,
    icon: win32.Handle = null,
    /// It asked for the screen to stay on.
    is_awake: bool = false,
    name: [24]u8 = undefined,
    name_size: u8 = 0,

    /// In place, because the system keeps a pointer to it.
    pub fn init(
        surface: *Surface,
        owner: *WinWindow,
        index: WindowIndex,
        options: *const Options,
    ) error{WindowOpen}!void {
        const instance = win32.GetModuleHandleW(null);
        // The second time it is there already, which is no failure.
        _ = win32.RegisterClassExW(&.{
            .procedure = &hear,
            .instance = instance,
            .name = class_name,
        });
        surface.* = .{
            .owner = owner,
            .index = index,
            .handle = undefined,
            .size_min = options.size_min,
            .is_fixed = options.parent != null,
            .title_bar = options.title_bar,
            .is_new = index == .main,
        };
        var title: [256]u16 = undefined;
        const scale_120 = scale_of(win32.GetDpiForSystem());
        const extra: u32 = if (options.takes_input) 0 else win32.style.no_input_extra;
        const style = if (surface.is_fixed) win32.style.fixed else win32.style.overlapped;
        const outer = surface.outer_of(options.size, scale_120, style, extra);
        surface.handle = win32.CreateWindowExW(
            extra,
            class_name,
            win32.wide(std.mem.span(options.title), &title),
            style,
            anywhere,
            anywhere,
            outer.right - outer.left,
            outer.bottom - outer.top,
            options.parent,
            null,
            instance,
            surface,
        ) orelse return error.WindowOpen;
        const name = std.fmt.bufPrint(&surface.name, "{x}", .{@intFromPtr(surface.handle)}) catch
            unreachable;
        surface.name_size = @intCast(name.len);
        surface.let_write(false);
        if (!options.takes_input) surface.show_whole();
        // While it was made the system put its own frame around it, and asks again only for this.
        if (options.title_bar == .app) {
            surface.place(.{ 0, 0, 0, 0 }, keeps_place | keeps_size | frame_changed);
        }
        // The screen that it opened in may have another scale.
        if (surface.scale() != scale_120) surface.resize(options.size);
        if (options.display) |display| surface.move_to(display);
        if (!surface.is_new) _ = win32.ShowWindow(surface.handle, show.as_it_was);
        surface.tell_geometry();
    }

    /// When the app starts to wait. Until then it may say that it wants it hidden.
    pub fn show_new(surface: *Surface) void {
        if (!surface.is_new) return;
        surface.is_new = false;
        if (surface.is_away) return;
        _ = win32.ShowWindow(surface.handle, surface.how_it_comes());
        surface.tell_geometry();
    }

    /// Once for what was asked while it was away.
    fn how_it_comes(surface: *Surface) i32 {
        defer surface.comes_back = show.as_it_was;
        if (surface.comes_back != show.as_it_was) return surface.comes_back;
        return if (win32.IsIconic(surface.handle) != 0) show.restored else show.as_it_was;
    }

    /// Not one that the app hid, or that is minimized, nor a dialog whose first window is: the
    /// system hides both.
    pub fn is_seen(surface: *const Surface) bool {
        if (surface.is_away or win32.IsIconic(surface.handle) != 0) return false;
        return surface.is_new or win32.IsWindowVisible(surface.handle) != 0;
    }

    /// A window that no press reaches is not seen until somebody says how solid it is.
    fn show_whole(surface: *const Surface) void {
        const by_alpha = 0x02;
        _ = win32.SetLayeredWindowAttributes(surface.handle, 0, 255, by_alpha);
    }

    /// A window opens with the input method on, as the system makes all of them.
    pub fn let_write(surface: *Surface, can_write: bool) void {
        if (surface.can_write == can_write) return;
        surface.can_write = can_write;
        const as_usual = 0x10;
        _ = win32.ImmAssociateContextEx(surface.handle, null, if (can_write) as_usual else 0);
    }

    pub fn deinit(surface: *Surface) void {
        surface.stay_awake(false);
        _ = win32.SetWindowLongPtrW(surface.handle, long_owner, 0);
        _ = win32.DestroyWindow(surface.handle);
        if (surface.icon != null) _ = win32.DestroyIcon(surface.icon);
        surface.* = undefined;
    }

    pub fn name_of(surface: *const Surface) []const u8 {
        return surface.name[0..surface.name_size];
    }

    /// What the whole window measures around this much of the app, in pixels.
    fn outer_of(
        surface: *const Surface,
        size: Size,
        scale_120: u32,
        style: u32,
        extra: u32,
    ) win32.Rect {
        var rect: win32.Rect = .{
            .right = @intCast(Geometry.pixels_of(size.width, scale_120)),
            .bottom = @intCast(Geometry.pixels_of(size.height, scale_120)),
        };
        // Neither with the title bar of the app nor in full screen.
        if (surface.title_bar == .app or style & win32.style.overlapped == 0) return rect;
        _ = win32.AdjustWindowRectExForDpi(&rect, style, 0, extra, dpi_of(scale_120));
        return rect;
    }

    fn scale(surface: *const Surface) u32 {
        return scale_of(win32.GetDpiForWindow(surface.handle));
    }

    pub fn geometry(surface: *const Surface) Geometry {
        var rect: win32.Rect = .{};
        _ = win32.GetClientRect(surface.handle, &rect);
        const is_own = surface.title_bar == .app;
        const is_maximized = win32.IsZoomed(surface.handle) != 0;
        // Nobody can pull from them.
        const is_held = is_maximized or surface.is_full_screen or surface.is_fixed;
        return .{
            .size = .{
                .width = @intCast(@max(0, rect.right)),
                .height = @intCast(@max(0, rect.bottom)),
            },
            .scale_120 = surface.scale(),
            .state = .{
                .is_maximized = is_maximized,
                .is_full_screen = surface.is_full_screen,
                .has_title_bar = !is_own,
                .has_own_edges = is_own and !is_held,
                .is_hidden = !surface.is_seen(),
                .display = surface.owner.display_of(surface.handle),
            },
        };
    }

    /// Wine paints the window white after its first frame and tells nobody, so that one is drawn
    /// twice. Windows does not need it, and it is one frame in the life of the window.
    pub fn repeat_first(surface: *Surface) void {
        if (surface.has_repeated) return;
        surface.has_repeated = true;
        surface.push(.{ .geometry = surface.told orelse return });
    }

    /// Only when something of it changed. A window that is minimized keeps its last size, because
    /// the system says that it has none.
    pub fn tell_geometry(surface: *Surface) void {
        var now = surface.geometry();
        if (now.size.width == 0 or now.size.height == 0) {
            const told = surface.told orelse return;
            now.size = told.size;
        }
        if (surface.told) |told| if (std.meta.eql(told, now)) return;
        surface.told = now;
        surface.push(.{ .geometry = now });
    }

    fn push(surface: *Surface, event: Event) void {
        surface.owner.queue.push_in(now_ns(), surface.index, event);
    }

    fn tell(surface: *Surface, input: Input) void {
        surface.push(.{ .input = input });
    }

    /// One that is minimized, maximized or in full screen has it when it goes back.
    fn resize(surface: *Surface, size: Size) void {
        const whole = surface.is_full_screen;
        const styles = if (whole) surface.style_before else surface.long(long_style);
        const style: u32 = @truncate(@as(usize, @bitCast(styles)));
        const extra: u32 = @truncate(@as(usize, @bitCast(surface.long(long_style_extra))));
        const rect = surface.outer_of(size, surface.scale(), style, extra);
        const width = rect.right - rect.left;
        const height = rect.bottom - rect.top;
        if (whole) {
            surface.before.normal.resize(width, height);
        } else if (surface.is_minimized() or win32.IsZoomed(surface.handle) != 0) {
            var placed = surface.placement();
            placed.normal.resize(width, height);
            surface.place_later(placed);
        } else surface.place(.{ 0, 0, width, height }, keeps_place);
    }

    fn is_minimized(surface: *const Surface) bool {
        return win32.IsIconic(surface.handle) != 0;
    }

    /// How it is, and where it goes when it is neither minimized nor maximized.
    fn placement(surface: *const Surface) win32.Placement {
        var placed: win32.Placement = .{};
        _ = win32.GetWindowPlacement(surface.handle, &placed);
        return placed;
    }

    /// For when it goes back. Now it stays as it is.
    fn place_later(surface: *Surface, wanted: win32.Placement) void {
        var own: win32.Rect = .{};
        _ = win32.GetWindowRect(surface.handle, &own);
        var placed = wanted;
        const is_visible = surface.long(long_style) & win32.style.visible != 0;
        placed.show = if (is_visible) show.as_it_is else show.hidden;
        _ = win32.SetWindowPlacement(surface.handle, &placed);
        // Wine takes one that is maximized to the corner of its screen, with its edges in sight.
        if (win32.IsZoomed(surface.handle) == 0) return;
        surface.place(.{ own.left, own.top, 0, 0 }, keeps_size);
    }

    fn long(surface: *const Surface, which: i32) isize {
        return win32.GetWindowLongPtrW(surface.handle, which);
    }

    fn place(surface: *Surface, box: [4]i32, flags: u32) void {
        const always = keeps_order | keeps_focus;
        _ = win32.SetWindowPos(
            surface.handle,
            null,
            box[0],
            box[1],
            box[2],
            box[3],
            flags | always,
        );
    }

    /// In the middle of that screen.
    fn move_to(surface: *Surface, display: stdx.DisplayIndex) void {
        const about = surface.owner.screen_of(display) orelse return;
        const screen = about.whole;
        var placed = surface.placement();
        var own = placed.normal;
        const is_later = surface.is_minimized();
        if (!is_later) _ = win32.GetWindowRect(surface.handle, &own);
        const width = own.right - own.left;
        const height = own.bottom - own.top;
        const x = screen.left + @divTrunc((screen.right - screen.left) - width, 2);
        const y = @max(screen.top, screen.top +
            @divTrunc((screen.bottom - screen.top) - height, 2));
        if (!is_later) return surface.place(.{ x, y, 0, 0 }, keeps_size);
        placed.normal = about.on_desktop(.{
            .left = x,
            .top = y,
            .right = x + width,
            .bottom = y + height,
        });
        surface.place_later(placed);
    }

    pub fn come_back(surface: *Surface) void {
        surface.is_away = false;
        surface.is_new = false;
        _ = win32.ShowWindow(surface.handle, surface.how_it_comes());
        _ = win32.SetForegroundWindow(surface.handle);
        surface.tell_geometry();
    }

    pub fn hide(surface: *Surface) void {
        surface.is_away = true;
        _ = win32.ShowWindow(surface.handle, show.hidden);
        surface.tell_geometry();
    }

    pub fn control(surface: *Surface, command: stdx.WindowCommand) void {
        const window = surface.handle;
        switch (command) {
            .title => |title| {
                var room: [256]u16 = undefined;
                _ = win32.SetWindowTextW(window, win32.wide(title, &room));
            },
            .size => |size| surface.resize(size),
            .size_min => |size| surface.size_min = size,
            .takes_input => |takes| {
                const none: isize = win32.style.no_input_extra;
                const before = surface.long(long_style_extra);
                const now = if (takes) before & ~none else before | none;
                _ = win32.SetWindowLongPtrW(window, long_style_extra, now);
                if (!takes) surface.show_whole();
            },
            .icon => |icon| surface.show_icon(icon),
            .display => |display| surface.move_to(display),
            .minimize => surface.show_as(show.minimized),
            .maximize => |yes| if (!surface.is_fixed) {
                surface.show_as(if (yes) show.maximized else show.restored);
            },
            .full_screen => |yes| surface.take_screen(yes),
            .close => surface.push(.close_requested),
            .move => surface.pull(2),
            .pull => |edge| if (!surface.is_fixed) surface.pull(place_of(edge)),
            .show_menu => |at| {
                // As `pull`: it does not return while the menu is open.
                const place_said = surface.pixels_of(at);
                _ = win32.PostMessageW(window, menu_asked, 0, both_of(place_said));
            },
            .ask_attention => _ = win32.FlashWindowEx(&.{
                .window = window,
                // All of it, until the person comes.
                .flags = 0x03 | 0x0c,
                .count = 3,
            }),
            .ring_bell => _ = win32.MessageBeep(0),
            .stay_awake => |yes| surface.stay_awake(yes),
            .system_scheme => |scheme| {
                const is_dark: i32 = @intFromBool(scheme == .dark);
                const dark_title_bar = 20;
                _ = win32.DwmSetWindowAttribute(window, dark_title_bar, &is_dark, 4);
            },
            // Not here yet, or never (ADR 0141).
            .layer, .backdrop, .take_drop, .edited, .system_buttons => {},
            .show_symbols, .tab, .hide => {},
        }
    }

    /// Any of these would put one that is hidden back on the screen, so it waits until it is asked
    /// to come back.
    fn show_as(surface: *Surface, how: i32) void {
        if (surface.is_new or surface.is_away) {
            // Who raises it wants to see it.
            if (surface.is_away and how == show.minimized) return;
            surface.comes_back = how;
        } else if (surface.is_minimized()) {
            var placed = surface.placement();
            if (how == show.maximized) placed.flags |= comes_maximized;
            if (how == show.restored) placed.flags &= ~@as(u32, comes_maximized);
            surface.comes_normal = how == show.restored;
            surface.place_later(placed);
        } else _ = win32.ShowWindow(surface.handle, how);
    }

    /// The system goes on by itself, as if the person pressed there.
    fn pull(surface: *Surface, where: usize) void {
        const press_in_frame = 0x00a1;
        surface.held = 0;
        // Nobody will tell that the button went up.
        surface.tell(.pointer_left);
        _ = win32.ReleaseCapture();
        // Not now: it does not return until the person lets it go, and the app is in its turn.
        _ = win32.PostMessageW(surface.handle, press_in_frame, where, 0);
    }

    /// At this point of what the app draws, in pixels.
    fn show_menu(surface: *Surface, at: win32.Point) void {
        // The app goes on meanwhile, and may close the window.
        const window = surface.handle;
        const menu = win32.GetSystemMenu(window, 0) orelse return;
        var place_now = at;
        _ = win32.ClientToScreen(window, &place_now);
        const says_what = 0x0100;
        const chosen = win32.TrackPopupMenu(
            menu,
            says_what,
            place_now.x,
            place_now.y,
            0,
            window,
            null,
        );
        if (chosen > 0) _ = win32.PostMessageW(window, message.system_command, @intCast(chosen), 0);
    }

    fn pixels_of(surface: *const Surface, at: [2]i32) win32.Point {
        const scale_120: i32 = @intCast(surface.scale());
        return .{ .x = @divTrunc(at[0] * scale_120, 120), .y = @divTrunc(at[1] * scale_120, 120) };
    }

    fn take_screen(surface: *Surface, yes: bool) void {
        if (yes == surface.is_full_screen) return;
        // The rest of the style is of now, such as whether it is seen, minimized or maximized.
        const framed: isize = win32.style.overlapped;
        const style = surface.long(long_style);
        if (!yes) return surface.leave_screen((style & ~framed) | (surface.style_before & framed));
        var about: win32.Monitor = .{};
        const nearest = 2;
        const monitor = win32.MonitorFromWindow(surface.handle, nearest);
        if (win32.GetMonitorInfoW(monitor, &about) == 0) return;
        const is_later = surface.is_minimized();
        const before = surface.placement();
        const is_large = win32.IsZoomed(surface.handle) != 0 or
            is_later and before.flags & comes_maximized != 0;
        surface.before = before;
        surface.before.show = if (is_large) show.maximized else show.normal;
        surface.style_before = style;
        surface.is_full_screen = true;
        _ = win32.SetWindowLongPtrW(surface.handle, long_style, style & ~framed);
        const whole = about.whole;
        if (!is_later) return surface.place(.{
            whole.left, whole.top, whole.right - whole.left, whole.bottom - whole.top,
        }, frame_changed);
        var placed = before;
        placed.normal = about.on_desktop(whole);
        surface.place_later(placed);
        surface.place(.{ 0, 0, 0, 0 }, keeps_place | keeps_size | frame_changed);
    }

    fn leave_screen(surface: *Surface, style: isize) void {
        surface.is_full_screen = false;
        _ = win32.SetWindowLongPtrW(surface.handle, long_style, style);
        const before = &surface.before;
        const is_large = before.show == show.maximized;
        // Not on the screen now, and this does not bring it back.
        if (style & win32.style.visible == 0) {
            if (is_large) surface.comes_back = show.maximized;
            before.show = show.hidden;
        } else if (surface.is_minimized()) {
            before.flags = if (is_large) comes_maximized else 0;
            before.show = show.as_it_is;
        }
        _ = win32.SetWindowPlacement(surface.handle, before);
        surface.place(.{ 0, 0, 0, 0 }, keeps_place | keeps_size | frame_changed);
    }

    /// The system knows of apps and not of windows, so it hears whether any of them wants it.
    fn stay_awake(surface: *Surface, yes: bool) void {
        if (surface.is_awake == yes) return;
        surface.is_awake = yes;
        var is_any = yes;
        for (&surface.owner.surfaces) |*slot| if (slot.*) |*other| {
            is_any = is_any or other.is_awake;
        };
        const goes_on: u32 = 0x80000000;
        const screen_on: u32 = 0x02;
        _ = win32.SetThreadExecutionState(if (is_any) goes_on | screen_on else goes_on);
    }

    fn show_icon(surface: *Surface, icon: stdx.WindowIcon) void {
        if (!icon.is_right()) return stdx.log.warn("an icon of a wrong size", .{});
        const made = switch (icon) {
            .pixels => |picture| make_icon(picture),
            .app, .name => null,
        };
        const set_icon = 0x0080;
        const number: isize = @bitCast(@intFromPtr(made));
        for ([_]usize{ 0, 1 }) |kind| {
            _ = win32.SendMessageW(surface.handle, set_icon, kind, number);
        }
        if (surface.icon != null) _ = win32.DestroyIcon(surface.icon);
        surface.icon = made;
    }

    // What the system says.

    fn hear(window: win32.Window, kind: u32, wide: usize, long_: isize) callconv(.winapi) isize {
        if (kind == message.nc_create) {
            const about: *const win32.Create = @ptrFromInt(@as(usize, @bitCast(long_)));
            const owner: isize = @bitCast(@intFromPtr(about.parameter));
            _ = win32.SetWindowLongPtrW(window, long_owner, owner);
            const surface: *Surface = @ptrCast(@alignCast(about.parameter.?));
            // The next messages come before the function that makes it returns.
            surface.handle = window;
        }
        const owner: usize = @bitCast(win32.GetWindowLongPtrW(window, long_owner));
        const surface: ?*Surface = @ptrFromInt(owner);
        if (surface) |some| if (some.hear_one(kind, wide, long_)) |answer| return answer;
        return win32.DefWindowProcW(window, kind, wide, long_);
    }

    fn hear_size(surface: *Surface, how: usize) void {
        const is_minimized_now = 1;
        const is_maximized_now = 2;
        if (how == is_minimized_now) return;
        // Not here, where the system is still doing the other.
        if (surface.comes_normal and how == is_maximized_now) {
            _ = win32.PostMessageW(surface.handle, message.system_command, restore_asked, 0);
        }
        surface.comes_normal = false;
    }

    /// Null for what the system does by itself.
    fn hear_one(surface: *Surface, kind: u32, wide: usize, long_: isize) ?isize {
        switch (kind) {
            message.close => surface.push(.close_requested),
            message.query_end => return @intFromBool(surface.owner.lets_end()),
            message.end_session => surface.owner.end_session(wide != 0),
            message.erase => return 1,
            message.paint => {
                _ = win32.ValidateRect(surface.handle, null);
                if (surface.told) |told| surface.push(.{ .geometry = told });
            },
            message.size, message.show, message.position_changed => {
                surface.tell_geometry();
                if (kind == message.size) {
                    surface.hear_size(wide);
                    surface.owner.turn_now();
                }
                return null;
            },
            message.min_max => return surface.limit(long_),
            message.nc_calculate => return surface.leave_frame(wide, long_),
            message.dpi_changed => {
                const wanted: *const win32.Rect = @ptrFromInt(@as(usize, @bitCast(long_)));
                const box = .{
                    wanted.left,                wanted.top,
                    wanted.right - wanted.left, wanted.bottom - wanted.top,
                };
                // With another size the app has its turn here, and may close the window in it.
                const slot = &surface.owner.surfaces[surface.index.index()];
                surface.place(box, 0);
                if (slot.*) |*still| still.tell_geometry();
            },
            menu_asked => surface.show_menu(point_in(long_)),
            message.enter_size_move, message.enter_menu => {
                _ = win32.SetTimer(surface.handle, timer_of_turns, between_turns_ms, null);
            },
            message.exit_size_move, message.exit_menu => {
                _ = win32.KillTimer(surface.handle, timer_of_turns);
            },
            message.timer => surface.owner.turn_now(),
            message.power => {
                // Each window hears it, and the first one is always there.
                if (surface.index == .main) surface.owner.hear_power(wide, long_);
                return 1;
            },
            message.display_change => {
                surface.owner.learn_screens();
                return null;
            },
            message.set_cursor => {
                const inside = 1;
                if (@as(usize, @bitCast(long_)) & 0xffff != inside) return null;
                surface.owner.show_pointer();
                return 1;
            },
            message.input_language => {
                surface.owner.learn_layout();
                return null;
            },
            else => return surface.hear_person(kind, wide, long_),
        }
        return 0;
    }

    fn hear_person(surface: *Surface, kind: u32, wide: usize, long_: isize) ?isize {
        const owner = surface.owner;
        switch (kind) {
            message.set_focus => {
                surface.tell(.focus_gained);
                owner.tell_held(true);
            },
            message.kill_focus => {
                if (owner.queue.state.focus_window == surface.index) surface.tell(.focus_lost);
            },
            message.key_down, message.system_key_down => {
                surface.press(kind, wide, @bitCast(@as(i32, @truncate(long_))));
                const is_of_system = system_keys.is_of_system(.down, wide);
                if (kind == message.system_key_down and is_of_system) return null;
            },
            message.key_up, message.system_key_up => {
                const place_said: keys.Place = @bitCast(@as(i32, @truncate(long_)));
                if (keys.key_of(place_said)) |key| surface.tell(.{ .key_released = key });
                owner.tell_held(false);
                const is_of_system = system_keys.is_of_system(.up, wide);
                if (kind == message.system_key_up and is_of_system) return null;
            },
            // Those of a key were taken with it. These are of an input method.
            message.character => {
                surface.written.add(@truncate(wide));
                if (surface.written.first_half != null) return 0;
                surface.write(surface.written.slice());
                surface.written = .{};
            },
            message.mouse_move => surface.hear_move(long_),
            message.mouse_leave => {
                surface.is_tracked = false;
                // While a button is held it may be outside, and that is known.
                if (surface.held != 0 or !surface.is_inside()) return 0;
                surface.tell(.pointer_left);
            },
            message.left_down => surface.hold(.left, long_),
            message.right_down => surface.hold(.right, long_),
            message.middle_down => surface.hold(.middle, long_),
            message.extra_down => {
                surface.hold(extra_of(wide), long_);
                return 1;
            },
            message.left_up => surface.let_go(.left, long_),
            message.right_up => surface.let_go(.right, long_),
            message.middle_up => surface.let_go(.middle, long_),
            message.extra_up => {
                surface.let_go(extra_of(wide), long_);
                return 1;
            },
            message.capture_changed => surface.lose_capture(),
            message.wheel => surface.tell(.{ .scrolled = .{ .x = 0, .y = -steps_of(wide) } }),
            message.wheel_sideways => {
                surface.tell(.{ .scrolled = .{ .x = steps_of(wide), .y = 0 } });
            },
            else => return null,
        }
        return 0;
    }

    pub fn press(surface: *Surface, kind: u32, virtual: usize, said: keys.Place) void {
        const owner = surface.owner;
        owner.tell_held(false);
        const of_input_method = 0xe5;
        if (virtual == of_input_method) return;
        const text = surface.take_text(kind, virtual);
        const key = keys.key_of(said) orelse return surface.write(text.slice());
        const held = owner.held();
        const alone = letter_of(virtual, said.scan, false);
        const shifted = if (held.shift) letter_of(virtual, said.scan, true) else alone;
        // With the key at the right of the space many layouts write, and Windows says that it is
        // ctrl and alt.
        const writes_with_alt = held.ctrl and held.alt and text.size > 0;
        const is_shortcut = !writes_with_alt and (held.ctrl or held.alt or held.super);
        var rest: []const u8 = if (is_shortcut) "" else text.slice();
        const meant: stdx.Modifiers = if (writes_with_alt) .{ .shift = held.shift } else held;
        const pressed: @import("../input.zig").KeyPress = .{
            .key = key,
            .stroke = keys.stroke_of(virtual, alone, shifted, meant, owner.layout_has_latin),
            .text = KeyText.take(&rest),
        };
        const is_first = !said.was_down;
        surface.tell(if (is_first) .{ .key_pressed = pressed } else .{ .key_repeated = pressed });
        surface.write(rest);
    }

    /// What `TranslateMessage` made of the key that is being heard, which waits right behind it.
    fn take_text(surface: *Surface, kind: u32, virtual: usize) keys.Letters {
        const first: u32 = if (kind == message.system_key_down)
            message.system_character
        else
            message.character;
        const space = 0x20;
        // The system opens the menu of the window with what it writes.
        if (kind == message.system_key_down and virtual == space) return .{};
        // A program that writes for the person gives a far letter as two keys, with half in each.
        var letters: keys.Letters = .{ .first_half = surface.written.first_half };
        defer surface.written.first_half = letters.first_half;
        // It also hears what other programs do to the window. The turn of that is the one after the
        // wait: in one here the app could close the window, whose key is still being heard.
        const owner = surface.owner;
        const is_waiting = owner.is_waiting;
        owner.is_waiting = false;
        defer owner.is_waiting = is_waiting;
        var said: win32.Message = undefined;
        const take = 1;
        while (win32.PeekMessageW(&said, surface.handle, first, first + 1, take) != 0) {
            // A dead key says itself too, and writes nothing until the next one.
            if (said.kind == first) letters.add(@truncate(said.wide));
        }
        return letters;
    }

    fn write(surface: *Surface, text: []const u8) void {
        var pieces: KeyText.Pieces = .{ .rest = text };
        while (pieces.next()) |piece| surface.tell(.{ .text_written = piece });
    }

    /// The pointer, as the app was told. Nobody is in a window that was put away meanwhile. While a
    /// button is held it stays in.
    fn is_inside(surface: *const Surface) bool {
        const state = &surface.owner.queue.state;
        return state.pointer != null and state.pointer_window == surface.index;
    }

    fn hear_move(surface: *Surface, long_: isize) void {
        const at = surface.point_of(long_);
        // Of one that is out the system says at once that it left, and it would say so after
        // each move while a button is held.
        if (surface.held == 0) surface.track_leave();
        if (surface.is_inside()) return surface.tell(.{ .pointer_moved = at });
        surface.tell(.{ .pointer_entered = at });
    }

    fn track_leave(surface: *Surface) void {
        if (surface.is_tracked) return;
        var wanted: win32.TrackLeave = .{ .window = surface.handle };
        surface.is_tracked = win32.TrackMouseEvent(&wanted) != 0;
    }

    fn hold(surface: *Surface, button: Button, long_: isize) void {
        surface.hear_move(long_);
        if (surface.held == 0) _ = win32.SetCapture(surface.handle);
        surface.held |= bit_of(button);
        surface.tell(.{ .button_pressed = button });
    }

    fn let_go(surface: *Surface, button: Button, long_: isize) void {
        surface.hear_move(long_);
        surface.tell(.{ .button_released = button });
        surface.held &= ~bit_of(button);
        if (surface.held != 0) return;
        _ = win32.ReleaseCapture();
        // It may have been let go outside.
        surface.track_leave();
    }

    /// Another window took the pointer, and it does not come back to say that the button went up.
    fn lose_capture(surface: *Surface) void {
        if (surface.held == 0) return;
        surface.held = 0;
        surface.tell(.pointer_left);
    }

    fn point_of(surface: *const Surface, long_: isize) Point {
        const at = point_in(long_);
        const unit = @as(f32, @floatFromInt(surface.scale())) / 120;
        return .{
            .x = @as(f32, @floatFromInt(at.x)) / unit,
            .y = @as(f32, @floatFromInt(at.y)) / unit,
        };
    }

    fn limit(surface: *Surface, long_: isize) ?isize {
        const wanted = surface.size_min;
        if (surface.is_fixed) return null;
        if (wanted.width == 0 and wanted.height == 0) return null;
        const limits: *win32.MinMax = @ptrFromInt(@as(usize, @bitCast(long_)));
        const style: u32 = @truncate(@as(usize, @bitCast(surface.long(long_style))));
        const rect = surface.outer_of(.{
            .width = @max(1, wanted.width),
            .height = @max(1, wanted.height),
        }, surface.scale(), style, 0);
        if (wanted.width > 0) limits.track_min.x = rect.right - rect.left;
        if (wanted.height > 0) limits.track_min.y = rect.bottom - rect.top;
        return 0;
    }

    /// With a title bar of the app all of the window is of it. A maximized one is larger than its
    /// screen by what its frame would take, and that is left out.
    fn leave_frame(surface: *Surface, wide: usize, long_: isize) ?isize {
        if (surface.title_bar != .app or wide == 0) return null;
        if (win32.IsZoomed(surface.handle) == 0 or surface.is_full_screen) return 0;
        const rect: *win32.Rect = @ptrFromInt(@as(usize, @bitCast(long_)));
        var about: win32.Monitor = .{};
        const nearest = 2;
        const monitor = win32.MonitorFromWindow(surface.handle, nearest);
        if (win32.GetMonitorInfoW(monitor, &about) != 0) rect.* = about.work;
        return 0;
    }
};

/// The two halves of what a message brings.
fn point_in(long: isize) win32.Point {
    const both: u32 = @truncate(@as(usize, @bitCast(long)));
    const x: i16 = @bitCast(@as(u16, @truncate(both)));
    const y: i16 = @bitCast(@as(u16, @truncate(both >> 16)));
    return .{ .x = x, .y = y };
}

fn both_of(at: win32.Point) isize {
    const x: u16 = @bitCast(std.math.lossyCast(i16, at.x));
    const y: u16 = @bitCast(std.math.lossyCast(i16, at.y));
    return @as(isize, y) << 16 | x;
}

/// In 120ths, from the points that an inch has.
pub fn scale_of(dpi: u32) u32 {
    return @max(1, dpi * 120 / 96);
}

fn dpi_of(scale_120: u32) u32 {
    return scale_120 * 96 / 120;
}

fn bit_of(button: Button) u8 {
    return switch (button) {
        .left => 1,
        .right => 2,
        .middle => 4,
        .side => 8,
        .extra => 16,
        else => 0,
    };
}

fn extra_of(wide: usize) Button {
    return if (wide >> 16 & 0xffff == 1) .side else .extra;
}

fn steps_of(wide: usize) f32 {
    const turned: i16 = @bitCast(@as(u16, @truncate(wide >> 16)));
    return @as(f32, @floatFromInt(turned)) / wheel_step * units_per_step;
}

/// Where the system thinks that the person pressed: `HTLEFT` and those after it.
fn place_of(edge: stdx.WindowEdge) usize {
    return switch (edge) {
        .left => 10,
        .right => 11,
        .top => 12,
        .top_left => 13,
        .top_right => 14,
        .bottom => 15,
        .bottom_left => 16,
        .bottom_right => 17,
    };
}

/// What the key writes alone or with shift, without a word to the dead key that may wait.
pub fn letter_of(virtual: usize, scan: u8, with_shift: bool) ?u21 {
    var held: [256]u8 = @splat(0);
    if (with_shift) held[win32.virtual.shift] = 0x80;
    var units: [8]u16 = undefined;
    const changes_nothing = 4;
    const count = win32.ToUnicodeEx(
        @intCast(virtual),
        scan,
        &held,
        &units,
        units.len,
        changes_nothing,
        win32.GetKeyboardLayout(0),
    );
    if (count == 1) return units[0];
    if (count != 2) return null;
    return std.unicode.utf16DecodeSurrogatePair(units[0..2]) catch null;
}

/// Null when the system does not make it.
fn make_icon(picture: stdx.WindowIcon.Pixels) win32.Handle {
    const side: i32 = @intCast(picture.side);
    var bits: ?[*]u8 = null;
    // A height below zero says that the first row is the one at the top.
    const header: win32.BitmapHeader = .{ .width = side, .height = -side };
    const color = win32.CreateDIBSection(null, &header, 0, &bits, null, 0) orelse return null;
    defer _ = win32.DeleteObject(color);
    const colors = (bits orelse return null)[0..picture.bytes.len];
    var at: usize = 0;
    while (at < picture.bytes.len) : (at += 4) {
        // Windows has the blue first.
        const red, const green, const blue, const alpha = picture.bytes[at..][0..4].*;
        colors[at..][0..4].* = .{ blue, green, red, alpha };
    }
    // How much of each pixel is seen comes with its color. One bit for each, in rows of whole pairs
    // of bytes: without them the system leaves there whatever its memory had.
    const side_max = stdx.WindowIcon.side_max;
    const all_seen: [side_max / 8 * side_max]u8 = @splat(0);
    const mask = win32.CreateBitmap(side, side, 1, 1, &all_seen) orelse return null;
    defer _ = win32.DeleteObject(mask);
    return win32.CreateIconIndirect(&.{ .mask = mask, .color = color });
}

test "windows surface: a point goes in a message and comes back" {
    for ([_][2]i32{ .{ 0, 0 }, .{ -3, 700 }, .{ 900, -1 } }) |place| {
        const at: win32.Point = .{ .x = place[0], .y = place[1] };
        try std.testing.expectEqual(at, point_in(both_of(at)));
    }
    const far = point_in(both_of(.{ .x = 100_000, .y = -100_000 }));
    try std.testing.expectEqual(win32.Point{ .x = 32_767, .y = -32_768 }, far);
}

test "windows surface: scales, wheels and extra buttons" {
    try std.testing.expectEqual(120, scale_of(96));
    try std.testing.expectEqual(180, scale_of(144));
    try std.testing.expectEqual(144, dpi_of(180));
    const back: usize = @as(u16, @bitCast(@as(i16, -120)));
    try std.testing.expectEqual(-units_per_step, steps_of(back << 16));
    try std.testing.expectEqual(.side, extra_of(1 << 16));
    try std.testing.expectEqual(.extra, extra_of(2 << 16));
}
