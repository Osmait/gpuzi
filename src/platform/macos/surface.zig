//! One window of a Mac: the object of AppKit, the layer that is drawn to, and what the person does
//! in it. A class of ours hears AppKit and pushes what happened, with the number of the window.

const std = @import("std");
const stdx = @import("stdx");
const Box = @import("../popups.zig").Box;
const Button = @import("../input.zig").Button;
const Event = @import("../event.zig").Event;
const Flags = keys.Flags;
const Geometry = @import("../event.zig").Geometry;
const require_size = @import("../event.zig").require_size;
const Id = objc.Id;
const Input = @import("../input.zig").Input;
const InputMethod = @import("input_method.zig").InputMethod;
const KeyPress = @import("../input.zig").KeyPress;
const KeyText = @import("../input.zig").KeyText;
const MacDrag = @import("drag.zig").MacDrag;
const MacNativeViews = @import("native_views.zig").MacNativeViews;
const MacPopups = @import("popups.zig").MacPopups;
const MacSurroundings = @import("surroundings.zig").MacSurroundings;
const MacWindow = @import("window.zig").MacWindow;
const Parent = @import("popups.zig").Parent;
const Point = @import("../input.zig").Point;
const Selector = objc.Selector;
const Start = @import("drag.zig").Start;
const cf = @import("core_foundation.zig");
const image_of = @import("picture.zig").image_of;
const input_method = @import("input_method.zig");
const keys = @import("keys.zig");
const now_ns = @import("../clock.zig").now_ns;
const written_stroke = @import("global_shortcuts.zig").written_stroke;
const WindowIndex = stdx.WindowIndex;
const objc = stdx.objc;
const send = objc.send;
const text_of = objc.text_of;
const assert = stdx.assert;

/// Plays the sound that the person chose for warnings.
extern fn NSBeep() callconv(.c) void;

const scale_unit = 120;
/// Of what the system says of a window: some of it is seen.
const state_seen: usize = 1 << 1;
/// Of the edges of a frame. A corner is two of them.
const position_top: usize = 1 << 0;
const position_left: usize = 1 << 1;
const position_right: usize = 1 << 3;
/// A step of a wheel that says lines and not lengths, in units of the app.
const wheel_line = 16;

extern const NSAppearanceNameAqua: Id;
extern const NSAppearanceNameDarkAqua: Id;

const style_titled = 1 << 0;
const style_closable = 1 << 1;
const style_minimizable = 1 << 2;
const style_resizable = 1 << 3;
const style_full_screen = 1 << 14;
const style_full_content = 1 << 15;
const title_hidden: isize = 1;
const material_under_window: c_long = 21;
const blending_behind_window: c_long = 0;
const effect_active: c_long = 1;
/// The width and the height of what it is in.
const follows_both_sizes: c_ulong = 2 | 16;
/// Of the three buttons, from the left.
const button_close: usize = 0;
const button_minimize: usize = 1;
const button_zoom: usize = 2;
const backing_buffered: usize = 2;
const no_animation: isize = 2;
const no_tabs: isize = 2;
const in_front: isize = 1;

/// Entering, moving and the shape of the pointer, while the app is the one in use, in all of the
/// view, also with a button held.
const tracking: usize = 0x01 | 0x02 | 0x04 | 0x40 | 0x200 | 0x400;

pub const Surface = struct {
    owner: *MacWindow,
    index: WindowIndex,
    object: Id = null,
    view: Id = null,
    layer: Id = null,
    link: Id = null,
    /// It asks something of the first window, and stays over it.
    is_dialog: bool = false,
    /// Who draws the title bar. The three buttons are always of the system.
    title_bar: stdx.TitleBarBy = .desktop,
    /// What the app knows about its size.
    told: ?Geometry = null,
    /// The first frame is ready, so the window is on the screen.
    is_shown: bool = false,
    /// The app took it off the screen, and has not brought it back.
    is_away: bool = false,
    /// The app asked for it meanwhile, so it takes all of the screen when it comes back.
    comes_whole: bool = false,
    /// The one that the app asked for in full screen, for when the window leaves it.
    size_later: ?stdx.Size = null,
    /// A frame was sent and the screen has not asked for the next one.
    expects_frame: bool = false,
    /// How many buttons of the mouse are down.
    buttons_count: u8 = 0,
    /// A click with control is one of the right button, until it goes up.
    left_is_right: bool = false,
    popups: MacPopups = .{},
    native_views: MacNativeViews = .{},
    name_bytes: [20]u8 = undefined,
    /// Where the first of the buttons that are down was pressed, until all of them are up: the
    /// popup, or null for the window itself.
    pressed_in: ?u8 = null,
    /// Of the left button while it is down, which a drag out of the window starts with.
    press_event: Id = null,
    /// While the screen may not go dark: what the system gave for it.
    awake: Id = null,
    press_view: Id = null,
    /// Where the app wants the first of the three buttons, from the corner of the window.
    buttons_at: ?[2]f64 = null,

    /// In place, because the view keeps a pointer to it.
    pub fn init(
        surface: *Surface,
        owner: *MacWindow,
        index: WindowIndex,
        options: MacWindow.WindowOptions,
    ) error{WindowRefused}!void {
        require_size(options.size, null);
        surface.* = .{
            .owner = owner,
            .index = index,
            .is_dialog = options.dialog and index != .main,
            .title_bar = options.title_bar,
        };
        errdefer surface.deinit();
        const area: objc.Rect = .{ .origin = .{ .x = 0, .y = 0 }, .size = size_of(options.size) };
        var style: usize = style_titled | style_closable;
        // A dialog has the size that it opened with.
        if (!options.dialog) style |= style_minimizable | style_resizable;
        if (options.title_bar == .app) style |= style_full_content;
        const object = send(Id, objc.class("NSWindow"), "alloc", .{});
        surface.object = send(Id, object, "initWithContentRect:styleMask:backing:defer:", .{
            area, style, backing_buffered, objc.bool_of(false),
        }) orelse return error.WindowRefused;
        send(void, surface.object, "setReleasedWhenClosed:", .{objc.bool_of(false)});
        send(void, surface.object, "setAnimationBehavior:", .{no_animation});
        if (owner.options.tabs and !surface.is_dialog) {
            // Windows with the same name may be together.
            const group = text_of(std.mem.span(options.app_id));
            send(void, surface.object, "setTabbingIdentifier:", .{group});
        } else send(void, surface.object, "setTabbingMode:", .{no_tabs});
        send(void, surface.object, "setTitle:", .{text_of(std.mem.span(options.title))});
        if (options.title_bar == .app) {
            send(void, surface.object, "setTitlebarAppearsTransparent:", .{objc.bool_of(true)});
            // The system still knows it, for the list of windows.
            send(void, surface.object, "setTitleVisibility:", .{title_hidden});
        }
        if (options.size_min.width > 0 or options.size_min.height > 0) {
            send(void, surface.object, "setContentMinSize:", .{size_of(options.size_min)});
        }
        if (!options.takes_input) surface.take_input(false);
        surface.init_view(area, options.backdrop);
        send(void, surface.object, "setDelegate:", .{surface.view});
        send(void, surface.object, "center", .{});
        if (options.display) |display| surface.move_to(display);
        _ = surface.tell_geometry();
    }

    /// The view of AppKit that blurs goes under the one of the app.
    fn show_behind(surface: *Surface, area: objc.Rect, backdrop: stdx.Backdrop) void {
        const no = objc.bool_of(false);
        send(void, surface.layer, "setOpaque:", .{no});
        send(void, surface.object, "setOpaque:", .{no});
        const clear = send(Id, objc.class("NSColor"), "clearColor", .{});
        send(void, surface.object, "setBackgroundColor:", .{clear});
        if (backdrop != .blurred) return;
        const effect = send(Id, objc.class("NSVisualEffectView"), "alloc", .{});
        const under = send(Id, effect, "initWithFrame:", .{area});
        defer objc.release(under);
        send(void, under, "setMaterial:", .{material_under_window});
        send(void, under, "setBlendingMode:", .{blending_behind_window});
        // Also while another app is in use.
        send(void, under, "setState:", .{effect_active});
        send(void, surface.object, "setContentView:", .{under});
        send(void, surface.view, "setAutoresizingMask:", .{follows_both_sizes});
        send(void, under, "addSubview:", .{surface.view});
    }

    fn init_view(surface: *Surface, area: objc.Rect, backdrop: stdx.Backdrop) void {
        const view = send(Id, view_class(), "alloc", .{});
        surface.view = send(Id, view, "initWithFrame:", .{area});
        objc.set_owner(surface.view, surface);
        surface.layer = objc.new("CALayer");
        // While somebody pulls from an edge the last image stays as it is, instead of stretching.
        // It is the corner at the top: the view counts from there, so its layer is turned over.
        send(void, surface.layer, "setContentsGravity:", .{objc.string("bottomLeft")});
        send(void, surface.layer, "setOpaque:", .{objc.bool_of(true)});
        send(void, surface.view, "setLayer:", .{surface.layer});
        send(void, surface.view, "setWantsLayer:", .{objc.bool_of(true)});
        track_pointer(surface.view, area);
        if (surface.owner.drag != null) MacDrag.register(surface.view);
        if (backdrop != .solid) surface.show_behind(area, backdrop);
        if (backdrop != .blurred) send(void, surface.object, "setContentView:", .{surface.view});
        _ = send(objc.Bool, surface.object, "makeFirstResponder:", .{surface.view});
        surface.link = objc.retain(send(Id, surface.view, "displayLinkWithTarget:selector:", .{
            surface.view, objc.selector("gpuziTick:"),
        }));
        send(void, surface.link, "setPaused:", .{objc.bool_of(true)});
        // The common modes are also the ones of pulling from an edge and of a menu.
        const loop = send(Id, objc.class("NSRunLoop"), "mainRunLoop", .{});
        // This very constant: another string with the same letters is a mode that never runs.
        const modes: Id = @ptrCast(@constCast(cf.kCFRunLoopCommonModes));
        send(void, surface.link, "addToRunLoop:forMode:", .{ loop, modes });
    }

    /// Also after an `init` that stopped half way.
    pub fn deinit(surface: *Surface) void {
        // It keeps the view, which would never go.
        send(void, surface.link, "invalidate", .{});
        objc.release(surface.link);
        surface.owner.input_method.leave(surface.view);
        surface.stay_awake(false);
        surface.forget_press();
        surface.leave_first();
        surface.popups.deinit(surface.object);
        surface.native_views.deinit();
        if (send(Id, surface.object, "attachedSheet", .{})) |sheet| {
            send(void, surface.object, "endSheet:", .{sheet});
        }
        if (surface.view != null) objc.set_owner(surface.view, null);
        send(void, surface.object, "setDelegate:", .{@as(Id, null)});
        send(void, surface.object, "close", .{});
        objc.release(surface.layer);
        objc.release(surface.view);
        objc.release(surface.object);
        surface.* = undefined;
    }

    pub fn geometry(surface: *const Surface) Geometry {
        const area = send(objc.Rect, surface.view, "bounds", .{});
        const scale = send(f64, surface.object, "backingScaleFactor", .{});
        const style = send(usize, surface.object, "styleMask", .{});
        const is_full_screen = style & style_full_screen != 0;
        const is_zoomed = objc.is_yes(send(objc.Bool, surface.object, "isZoomed", .{}));
        return geometry_from(area.size, scale, .{
            .is_full_screen = is_full_screen,
            // The system says it of every window that has only one size.
            .is_maximized = is_zoomed and !is_full_screen and style & style_resizable != 0,
            .has_title_bar = surface.title_bar == .desktop,
            // What the app did, the system says later.
            .is_hidden = surface.is_away or
                send(usize, surface.object, "occlusionState", .{}) & state_seen == 0,
            .display = MacSurroundings.index_of(surface.object),
            .system_buttons = surface.system_buttons(),
        });
    }

    /// With the same room after the last button as before the first one. In full screen they only
    /// come with the bar of menus, over whatever is there.
    fn system_buttons(surface: *const Surface) stdx.Size {
        const nothing: stdx.Size = .{ .width = 0, .height = 0 };
        if (surface.title_bar == .desktop) return nothing;
        const style = send(usize, surface.object, "styleMask", .{});
        if (style & style_full_screen != 0) return nothing;
        const first = surface.frame_of_button(button_close) orelse return nothing;
        const last = surface.frame_of_button(button_zoom) orelse return nothing;
        const whole = send(objc.Rect, surface.view, "bounds", .{}).size;
        // Below the bar of the system, though all of the window is of the app.
        const free = send(objc.Rect, surface.object, "contentLayoutRect", .{}).size;
        const width = last.origin.x + last.size.width + first.origin.x;
        const height = if (surface.buttons_at != null)
            2 * first.origin.y + first.size.height
        else
            whole.height - free.height;
        return .{
            .width = @intFromFloat(@ceil(std.math.clamp(width, 0, whole.width))),
            .height = @intFromFloat(@ceil(std.math.clamp(height, 0, 1_000))),
        };
    }

    /// In the view.
    pub fn frame_of_button(surface: *const Surface, which: usize) ?objc.Rect {
        const button = send(Id, surface.object, "standardWindowButton:", .{which}) orelse
            return null;
        const inside = send(objc.Rect, button, "bounds", .{});
        return send(objc.Rect, surface.view, "convertRect:fromView:", .{ inside, button });
    }

    /// False when the app already knows it.
    fn tell_geometry(surface: *Surface) bool {
        surface.place_buttons();
        const now = surface.geometry();
        if (surface.told) |told| if (std.meta.eql(told, now)) return false;
        surface.told = now;
        const scale = @as(f64, @floatFromInt(now.scale_120)) / scale_unit;
        send(void, surface.layer, "setContentsScale:", .{scale});
        surface.push(.{ .geometry = now });
        return true;
    }

    /// About the frame that is on its way. The first one shows the window.
    pub fn expect_frame(surface: *Surface) void {
        surface.expects_frame = true;
        send(void, surface.link, "setPaused:", .{objc.bool_of(false)});
        if (surface.is_shown) return;
        surface.show();
        if (surface.index != .main) return;
        // Whoever started the app wants to use it. `activate` waits for the program in front to
        // give way, and a terminal never does, so the window would open behind it.
        const application = surface.owner.application;
        send(void, application, "activateIgnoringOtherApps:", .{objc.bool_of(true)});
    }

    pub fn show(surface: *Surface) void {
        surface.is_shown = true;
        surface.is_away = false;
        const nobody: Id = null;
        if (objc.is_yes(send(objc.Bool, surface.object, "isMiniaturized", .{}))) {
            send(void, surface.object, "deminiaturize:", .{nobody});
        }
        send(void, surface.object, "makeKeyAndOrderFront:", .{nobody});
        for (&surface.owner.surfaces) |*slot| if (slot.*) |*other| {
            if (other == surface or surface.index == .main) other.stay_over_first();
        };
        if (surface.comes_whole) send(void, surface.object, "toggleFullScreen:", .{nobody});
        surface.comes_whole = false;
        _ = surface.tell_geometry();
    }

    /// A child of the first window, as its popups are: the system keeps it in front, and moves and
    /// minimizes both together. Only once both are on the screen, because the system may bring one
    /// with the other.
    fn stay_over_first(surface: *const Surface) void {
        if (!surface.is_dialog or !surface.is_shown or surface.is_away) return;
        const first = &(surface.owner.surfaces[0] orelse return);
        if (!first.is_shown or first.is_away) return;
        surface.leave_first();
        send(void, first.object, "addChildWindow:ordered:", .{ surface.object, in_front });
    }

    /// Before it goes away, or the system would go on with it.
    fn leave_first(surface: *const Surface) void {
        if (!surface.is_dialog or !surface.is_shown) return;
        const first = &(surface.owner.surfaces[0] orelse return);
        send(void, first.object, "removeChildWindow:", .{surface.object});
    }

    /// Off the screen and out of the Dock, and still open. Before its first frame, that one does
    /// not show it.
    pub fn hide(surface: *Surface) void {
        if (surface.is_away) return;
        surface.is_shown = true;
        surface.is_away = true;
        defer _ = surface.tell_geometry();
        const nobody: Id = null;
        if (send(usize, surface.object, "styleMask", .{}) & style_full_screen != 0) {
            // Otherwise its space would stay, black and empty. `left_full_screen` does the rest.
            return send(void, surface.object, "toggleFullScreen:", .{nobody});
        }
        surface.leave_first();
        send(void, surface.object, "orderOut:", .{nobody});
    }

    fn left_full_screen(surface: *Surface) void {
        if (surface.size_later) |size| surface.resize(size);
        surface.size_later = null;
        if (surface.is_away) send(void, surface.object, "orderOut:", .{@as(Id, null)});
    }

    pub fn control(surface: *Surface, command: stdx.WindowCommand) void {
        const object = surface.object;
        const nobody: Id = null;
        const state = surface.geometry().state;
        switch (command) {
            .close => surface.push(.close_requested),
            .title => |title| send(void, object, "setTitle:", .{text_of(title)}),
            .size_min => |size| send(void, object, "setContentMinSize:", .{size_of(size)}),
            .size => |size| if (state.is_full_screen) {
                surface.size_later = size;
            } else surface.resize(size),
            .takes_input => |is_on| surface.take_input(is_on),
            .backdrop => |backdrop| surface.change_backdrop(backdrop),
            .display => |display| if (!state.is_full_screen) surface.move_to(display),
            // There is no such part of the desktop.
            .layer => {},
            .icon => |icon| {
                if (!icon.is_right()) return stdx.log.warn("an icon of a wrong size", .{});
                surface.show_icon(icon);
            },
            // It would come to the Dock.
            .minimize => if (!surface.is_away) send(void, object, "miniaturize:", .{nobody}),
            .maximize => |is_on| if (is_on != state.is_maximized) {
                send(void, object, "zoom:", .{nobody});
            },
            .full_screen => |is_on| if (surface.is_away) {
                surface.comes_whole = is_on;
            } else if (is_on != state.is_full_screen) {
                send(void, object, "toggleFullScreen:", .{nobody});
            },
            .move => {
                const event = surface.press_event orelse return;
                surface.owner.title_bar.move(object, event);
                // The system has the pointer until the button goes up, and tells nobody.
                surface.pointer_taken();
            },
            // The edges are always of the system, and a window has no menu of its own here.
            .pull, .show_menu => {},
            .ask_attention => {
                const once: usize = 10;
                _ = send(isize, surface.owner.application, "requestUserAttention:", .{once});
            },
            .stay_awake => |is_on| surface.stay_awake(is_on),
            .ring_bell => NSBeep(),
            .take_drop => |kind| if (surface.owner.drag) |*drag| drag.accept(surface.index, kind),
            .edited, .system_scheme, .system_buttons, .show_symbols, .tab, .hide => {
                surface.control_mac(command);
            },
        }
    }

    fn take_input(surface: *Surface, is_on: bool) void {
        send(void, surface.object, "setIgnoresMouseEvents:", .{objc.bool_of(!is_on)});
    }

    /// To the middle of what is free in it. A window that is larger starts at its top left.
    fn move_to(surface: *Surface, display: stdx.DisplayIndex) void {
        const free = MacSurroundings.free_area(display) orelse return;
        const size = send(objc.Rect, surface.object, "frame", .{}).size;
        const top = free.origin.y + free.size.height;
        const beside = @max(0, free.size.width - size.width) / 2;
        const above = @max(0, free.size.height - size.height) / 2;
        const corner: objc.Point = .{ .x = free.origin.x + beside, .y = top - above };
        send(void, surface.object, "setFrameTopLeftPoint:", .{corner});
    }

    /// The view of the app is the same one, over another or alone.
    fn change_backdrop(surface: *Surface, backdrop: stdx.Backdrop) void {
        const before = send(Id, surface.object, "contentView", .{});
        const area = send(objc.Rect, before, "bounds", .{});
        if (backdrop == .blurred and before != surface.view) return;
        if (backdrop == .solid) {
            const yes = objc.bool_of(true);
            send(void, surface.layer, "setOpaque:", .{yes});
            send(void, surface.object, "setOpaque:", .{yes});
            const usual = send(Id, objc.class("NSColor"), "windowBackgroundColor", .{});
            send(void, surface.object, "setBackgroundColor:", .{usual});
        } else surface.show_behind(area, backdrop);
        if (backdrop != .blurred and before != surface.view) {
            send(void, surface.object, "setContentView:", .{surface.view});
        }
        // A view that changes its place stops to be the one that hears the keys.
        _ = send(objc.Bool, surface.object, "makeFirstResponder:", .{surface.view});
    }

    /// Its corner at the top left stays where it is, as on other desktops. The system counts from
    /// the one below.
    fn resize(surface: *Surface, wanted: stdx.Size) void {
        const content: objc.Rect = .{ .origin = .{ .x = 0, .y = 0 }, .size = size_of(.{
            .width = std.math.clamp(wanted.width, 1, Geometry.side_max),
            .height = std.math.clamp(wanted.height, 1, Geometry.side_max),
        }) };
        const object = surface.object;
        const before = send(objc.Rect, object, "frame", .{});
        var after = send(objc.Rect, object, "frameRectForContentRect:", .{content});
        after.origin = .{
            .x = before.origin.x,
            .y = before.origin.y + before.size.height - after.size.height,
        };
        send(void, object, "setFrame:display:", .{ after, objc.bool_of(true) });
    }

    /// In the Dock, while the window is minimized. Nothing else here is of one window alone.
    fn show_icon(surface: *Surface, icon: stdx.WindowIcon) void {
        const nobody: Id = null;
        const pixels = switch (icon) {
            .app, .name => return send(void, surface.object, "setMiniwindowImage:", .{nobody}),
            .pixels => |pixels| pixels,
        };
        const image = image_of(pixels, @floatFromInt(pixels.side)) orelse return;
        defer objc.release(image);
        send(void, surface.object, "setMiniwindowImage:", .{image});
    }

    /// What no other desktop has.
    fn control_mac(surface: *Surface, command: stdx.WindowCommand) void {
        const object = surface.object;
        const application = surface.owner.application;
        const nobody: Id = null;
        switch (command) {
            .edited => |is_so| send(void, object, "setDocumentEdited:", .{objc.bool_of(is_so)}),
            .system_scheme => |scheme| {
                const wanted: Id = switch (scheme) {
                    .unknown => null,
                    .light => NSAppearanceNameAqua,
                    .dark => NSAppearanceNameDarkAqua,
                };
                const kind = objc.class("NSAppearance");
                const appearance: Id = if (wanted) |some|
                    send(Id, kind, "appearanceNamed:", .{some})
                else
                    null;
                send(void, object, "setAppearance:", .{appearance});
            },
            .system_buttons => |place| {
                if (surface.title_bar != .app) return;
                surface.buttons_at = .{ @floatFromInt(place[0]), @floatFromInt(place[1]) };
                if (surface.tell_geometry()) surface.owner.arrived();
            },
            .show_symbols => send(void, application, "orderFrontCharacterPalette:", .{nobody}),
            .hide => send(void, application, "hide:", .{nobody}),
            .tab => |tab| switch (tab) {
                inline else => |each| send(void, object, switch (each) {
                    .next => "selectNextTab:",
                    .previous => "selectPreviousTab:",
                    .merge => "mergeAllWindows:",
                    .separate => "moveTabToNewWindow:",
                    .show_all => "toggleTabOverview:",
                    .toggle_bar => "toggleTabBar:",
                }, .{nobody}),
            },
            else => unreachable,
        }
    }

    /// The system puts them back each time that the size changes, in a bar as tall as its own.
    fn place_buttons(surface: *const Surface) void {
        const place = surface.buttons_at orelse return;
        const object = surface.object;
        if (send(usize, object, "styleMask", .{}) & style_full_screen != 0) return;
        const first = send(Id, object, "standardWindowButton:", .{button_close}) orelse return;
        const next = send(Id, object, "standardWindowButton:", .{button_minimize}) orelse return;
        const bar = send(Id, first, "superview", .{});
        const around = send(Id, bar, "superview", .{}) orelse return;
        const size = send(objc.Rect, first, "frame", .{});
        const step = send(objc.Rect, next, "frame", .{}).origin.x - size.origin.x;
        // Otherwise the ones that are under it would be seen and not pressed.
        const whole = send(objc.Rect, object, "frame", .{}).size;
        const height = 2 * place[1] + size.size.height;
        send(void, around, "setFrame:", .{@as(objc.Rect, .{
            .origin = .{ .x = 0, .y = whole.height - height },
            .size = .{ .width = whole.width, .height = height },
        })});
        const inside = send(objc.Rect, bar, "bounds", .{}).size;
        for ([_]usize{ button_close, button_minimize, button_zoom }, 0..) |which, index| {
            const button = send(Id, object, "standardWindowButton:", .{which}) orelse continue;
            send(void, button, "setFrameOrigin:", .{@as(objc.Point, .{
                .x = place[0] + step * @as(f64, @floatFromInt(index)),
                .y = inside.height - place[1] - size.size.height,
            })});
        }
    }

    /// The system knows of apps and not of windows, so a window that is hidden counts too.
    fn stay_awake(surface: *Surface, is_on: bool) void {
        if (is_on == (surface.awake != null)) return;
        if (surface.awake) |awake| end_awake(awake);
        surface.awake = if (is_on) begin_awake() else null;
    }

    /// What the person chose for the title bar of every window.
    pub fn do_double_press(surface: *Surface) void {
        const nobody: Id = null;
        switch (surface.owner.title_bar.double_press()) {
            .zoom => send(void, surface.object, "zoom:", .{nobody}),
            .minimize => send(void, surface.object, "miniaturize:", .{nobody}),
            .nothing => {},
        }
    }

    /// Whether only the system hears a press there, at a point of the view.
    pub fn is_of_system(surface: *const Surface, point: objc.Point) bool {
        if (point.y < 0) return true;
        const taken = surface.system_buttons();
        return point.x < @as(f64, @floatFromInt(taken.width)) and
            point.y < @as(f64, @floatFromInt(taken.height));
    }

    fn push(surface: *Surface, event: Event) void {
        surface.owner.queue.push_in(now_ns(), surface.index, event);
        // After an event of AppKit the wait ends by itself.
        if (!surface.owner.is_sending) surface.owner.wake();
    }

    fn push_input(surface: *Surface, input: Input) void {
        surface.push(.{ .input = input });
    }

    /// The number that the system has for it, which is how a dialog finds it.
    pub fn name(surface: *Surface) []const u8 {
        const number = send(isize, surface.object, "windowNumber", .{});
        return std.fmt.bufPrint(&surface.name_bytes, "{d}", .{number}) catch unreachable;
    }

    /// What the popups are placed against. Each frame asks for it, so not for all of `geometry`:
    /// AppKit works out again each time whether a window is zoomed.
    pub fn popup_parent(surface: *Surface) Parent {
        return .{
            .window = surface.object,
            .view = surface.view,
            .scale = send(f64, surface.object, "backingScaleFactor", .{}),
            .make_view = &make_popup_view,
            .context = surface,
        };
    }

    pub fn show_popups(surface: *Surface, boxes: []const Box) void {
        // What was pressed in one that goes away will not go up in it.
        if (surface.pressed_in) |index| if (index >= boxes.len and surface.buttons_count > 0) {
            surface.pointer_taken();
        };
        surface.popups.show(surface.popup_parent(), boxes);
    }

    /// On the screens. An event made by a program may not say its window, and then it is of the one
    /// that hears it.
    fn screen_point(view: Id, event: Id) objc.Point {
        const place = send(objc.Point, event, "locationInWindow", .{});
        const window = send(Id, event, "window", .{}) orelse send(Id, view, "window", .{});
        return send(objc.Point, window, "convertPointToScreen:", .{place});
    }

    /// In the window, also over a popup. While a button is down, all of it is of where it was
    /// pressed.
    fn point_of(surface: *const Surface, view: Id, event: Id) Point {
        return surface.point_from(screen_point(view, event));
    }

    fn point_from(surface: *const Surface, place: objc.Point) Point {
        const is_held = surface.buttons_count > 0;
        const popup = if (is_held) surface.pressed_in else surface.popups.at(place);
        if (popup) |index| if (surface.popups.point_in(index, place)) |point| return point;
        const in_window = send(objc.Point, surface.object, "convertPointFromScreen:", .{place});
        const inside = send(objc.Point, surface.view, "convertPoint:fromView:", .{
            in_window, @as(Id, null),
        });
        return .{ .x = @floatCast(inside.x), .y = @floatCast(inside.y) };
    }

    /// Whether a point of the screens is in the window or in a popup of it.
    fn holds(surface: *const Surface, place: objc.Point) bool {
        if (surface.popups.at(place) != null) return true;
        const point = surface.point_from(place);
        const size = send(objc.Rect, surface.view, "bounds", .{}).size;
        return point.x >= 0 and point.y >= 0 and point.x < size.width and point.y < size.height;
    }

    /// The queue turns entering twice into moving, so nobody here remembers where it was.
    fn pointer_at(surface: *Surface, point: Point) void {
        surface.push_input(.{ .pointer_entered = point });
    }

    fn press(surface: *Surface, view: Id, event: Id, button: Button) void {
        const place = screen_point(view, event);
        if (surface.buttons_count == 0) surface.pressed_in = surface.popups.at(place);
        surface.pointer_at(surface.point_from(place));
        surface.buttons_count +|= 1;
        if (button == .left) {
            surface.forget_press();
            surface.press_event = objc.retain(event);
            surface.press_view = objc.retain(view);
        }
        surface.push_input(.{ .button_pressed = button });
    }

    /// A button that goes up outside of the window ends what the pointer did in it.
    fn release(surface: *Surface, view: Id, event: Id, button: Button) void {
        const place = screen_point(view, event);
        surface.pointer_at(surface.point_from(place));
        surface.push_input(.{ .button_released = button });
        if (button == .left) surface.forget_press();
        surface.buttons_count -|= 1;
        if (surface.buttons_count > 0) return;
        surface.pressed_in = null;
        if (!surface.holds(place)) surface.push_input(.pointer_left);
    }

    fn forget_press(surface: *Surface) void {
        objc.release(surface.press_event);
        objc.release(surface.press_view);
        surface.press_event = null;
        surface.press_view = null;
    }

    /// The buttons that are down will not go up here: the pointer is of a drag, or what was pressed
    /// is gone.
    pub fn pointer_taken(surface: *Surface) void {
        surface.buttons_count = 0;
        surface.pressed_in = null;
        surface.forget_press();
        surface.push_input(.pointer_left);
    }

    /// Null when the left button is not down.
    pub fn drag_start(surface: *const Surface) ?Start {
        const event = surface.press_event orelse return null;
        const view = surface.press_view;
        const place = send(objc.Point, event, "locationInWindow", .{});
        return .{
            .view = view,
            .event = event,
            .at = send(objc.Point, view, "convertPoint:fromView:", .{ place, @as(Id, null) }),
        };
    }

    /// Where something from another program is, in the window.
    fn point_of_drag(surface: *const Surface, view: Id, info: Id) Point {
        const place = send(objc.Point, info, "draggingLocation", .{});
        const window = send(Id, view, "window", .{});
        return surface.point_from(send(objc.Point, window, "convertPointToScreen:", .{place}));
    }

    /// The pointer went out of the window or of a popup, and is over the window of the system with
    /// this number. Between both of them it has not left.
    pub fn exited(surface: *Surface, place: objc.Point, number: isize) void {
        // With a button held it is still of this window, wherever it goes.
        if (surface.buttons_count > 0) return;
        const own = send(isize, surface.object, "windowNumber", .{});
        const is_ours = number == own or surface.popups.has_number(number);
        if (is_ours and surface.holds(place)) return surface.pointer_at(surface.point_from(place));
        surface.push_input(.pointer_left);
    }

    /// Somebody pressed the title bar, which only the system hears. What floats closes as with a
    /// press anywhere else outside of it.
    pub fn pressed_frame(surface: *Surface) void {
        if (surface.popups.count() == 0) return;
        surface.pointer_at(.{ .x = -1, .y = -1 });
        surface.push_input(.{ .button_pressed = .left });
        surface.push_input(.{ .button_released = .left });
        surface.push_input(.pointer_left);
    }

    fn focus_gained(surface: *Surface) void {
        surface.owner.input_method.enter(surface.view);
        surface.push_input(.focus_gained);
        const flags = send(usize, objc.class("NSEvent"), "modifierFlags", .{});
        const held = @as(Flags, @bitCast(@as(u64, flags))).held();
        surface.tell_held(held);
        const has_caps_lock = @as(Flags, @bitCast(@as(u64, flags))).caps_lock;
        surface.push_input(.{ .caps_lock_changed = has_caps_lock });
    }

    fn key_down(surface: *Surface, event: Id) void {
        const method = &surface.owner.input_method;
        const held = flags_of(event).held();
        // A key that gpuzi does not know may still change what is being composed.
        var pressed = press_of(event) orelse {
            if (method.wants(held)) _ = method.read_key(event, "");
            return;
        };
        if (method.wants(held)) {
            const text = pressed.text;
            switch (method.read_key(event, text.slice())) {
                .whole => {},
                .without_text => pressed.text = .{},
                .none => return,
            }
        } else if (held.super) {
            // A command ends what was being composed, as a click does.
            method.end();
        }
        if (objc.is_yes(send(objc.Bool, event, "isARepeat", .{}))) {
            return surface.push_input(.{ .key_repeated = pressed });
        }
        // It may have gone up where nobody told. The queue drops this when it is not held.
        surface.push_input(.{ .key_released = pressed.key });
        surface.push_input(.{ .key_pressed = pressed });
    }

    fn tell_held(surface: *Surface, held: stdx.Modifiers) void {
        surface.note_held(held);
        surface.push_input(.{ .modifiers_changed = held });
    }

    fn note_held(surface: *Surface, held: stdx.Modifiers) void {
        if (std.meta.eql(held, surface.owner.held)) return;
        surface.owner.held = held;
        surface.owner.ends_inertia = true;
    }

    fn modifier_changed(surface: *Surface, event: Id) void {
        const code = send(c_ushort, event, "keyCode", .{});
        const flags = flags_of(event);
        surface.tell_held(flags.held());
        surface.push_input(.{ .caps_lock_changed = flags.caps_lock });
        const is_down = keys.is_down(code, flags) orelse return;
        const key = keys.key_of(code) orelse return;
        surface.push_input(if (is_down)
            .{ .key_pressed = .{ .key = key } }
        else
            .{ .key_released = key });
    }

    fn scrolled(surface: *Surface, view: Id, event: Id) void {
        // The system goes on after the fingers went away. With other keys held that would be
        // something else, as to make larger what was going down, and nobody asked for it.
        const inertia = send(usize, event, "momentumPhase", .{});
        const slide = keys.slide_of(send(usize, event, "phase", .{}));
        const is_inertia = inertia != 0;
        if (!is_inertia) surface.owner.ends_inertia = false;
        // Another wheel turns, or what went on by itself is over.
        const has_phase = is_inertia or send(usize, event, "phase", .{}) != 0;
        const ends = !has_phase or keys.slide_of(inertia) == .lift;
        if (slide == .begin) surface.slid(view, event, .begin);
        defer if (slide != null and slide != .begin) surface.slid(view, event, slide.?);
        if (ends) surface.slid(view, event, .rest);
        if (surface.owner.ends_inertia) return;
        const is_exact = objc.is_yes(send(objc.Bool, event, "hasPreciseScrollingDeltas", .{}));
        const unit: f64 = if (is_exact) 1 else wheel_line;
        // AppKit says how the content moves, and gpuzi how far the view goes.
        const x = -send(f64, event, "scrollingDeltaX", .{}) * unit;
        const y = -send(f64, event, "scrollingDeltaY", .{}) * unit;
        if (x == 0 and y == 0) return;
        surface.pointer_at(surface.point_of(view, event));
        surface.push_input(.{ .scrolled = .{ .x = @floatCast(x), .y = @floatCast(y) } });
    }

    /// Nobody hears an end of what did not begin.
    fn slid(surface: *Surface, view: Id, event: Id, what: stdx.Slide) void {
        if (what != .begin and !surface.owner.has_slid) return;
        surface.owner.has_slid = what == .begin or what == .lift;
        surface.pointer_at(surface.point_of(view, event));
        surface.push_input(.{ .slid = what });
    }

    fn pinched(surface: *Surface, view: Id, event: Id) void {
        const what = keys.pinch_of(send(usize, event, "phase", .{})) orelse return;
        // Each event says how much larger than the one before it is, so 0 is the same.
        const grown = send(f64, event, "magnification", .{});
        const scale: f32 = if (what == .change) @floatCast(1 + grown) else 1;
        surface.pointer_at(surface.point_of(view, event));
        surface.push_input(.{ .pinched = .{ .what = what, .scale = scale } });
    }

    fn pushed(surface: *Surface, view: Id, event: Id) void {
        const depth = keys.depth_of(send(isize, event, "stage", .{}));
        const amount: f32 = @floatCast(send(f32, event, "pressure", .{}));
        surface.pointer_at(surface.point_of(view, event));
        surface.push_input(.{ .pushed = .{ .depth = depth, .amount = amount } });
    }

    fn ticked(surface: *Surface) void {
        if (!surface.expects_frame) {
            // Nobody draws, so the screen does not wake up the app.
            send(void, surface.link, "setPaused:", .{objc.bool_of(true)});
            return;
        }
        surface.expects_frame = false;
        surface.push(.frame_taken);
        surface.owner.arrived();
    }
};

fn track_pointer(view: Id, area: objc.Rect) void {
    const made = send(Id, objc.class("NSTrackingArea"), "alloc", .{});
    const tracked = send(Id, made, "initWithRect:options:owner:userInfo:", .{
        area, tracking, view, @as(Id, null),
    });
    defer objc.release(tracked);
    send(void, view, "addTrackingArea:", .{tracked});
}

/// It hears the mouse for the window that it belongs to.
fn make_popup_view(context: *anyopaque, area: objc.Rect) Id {
    const made = send(Id, popup_view_class(), "alloc", .{});
    const view = send(Id, made, "initWithFrame:", .{area});
    objc.set_owner(view, context);
    track_pointer(view, area);
    const surface: *Surface = @ptrCast(@alignCast(context));
    if (surface.owner.drag != null) MacDrag.register(view);
    return view;
}

fn size_of(size: stdx.Size) objc.Size {
    return .{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) };
}

/// What the key means without an input method. Null for one that no other keyboard has.
fn press_of(event: Id) ?KeyPress {
    const code = send(c_ushort, event, "keyCode", .{});
    const key = keys.key_of(code) orelse return null;
    const held = flags_of(event).held();
    var text = keys.text_of(objc.bytes_of(send(Id, event, "characters", .{})), held);
    return .{
        .key = key,
        .stroke = written_stroke(event, code, held),
        // No key of a keyboard writes more than what fits.
        .text = KeyText.take(&text),
    };
}

fn flags_of(event: Id) Flags {
    return @bitCast(@as(u64, send(usize, event, "modifierFlags", .{})));
}

/// AppKit gives units and how many pixels one of them has.
fn geometry_from(size: objc.Size, scale: f64, state: stdx.WindowState) Geometry {
    const side_max: f64 = Geometry.side_max;
    const asked: Geometry = .{
        .size = .{
            .width = @intFromFloat(std.math.clamp(@round(size.width * scale), 1, side_max)),
            .height = @intFromFloat(std.math.clamp(@round(size.height * scale), 1, side_max)),
        },
        .scale_120 = @intFromFloat(std.math.clamp(@round(scale * scale_unit), 1, 32 * scale_unit)),
        .state = state,
    };
    return asked.bounded().?;
}

/// Those that a Mac does not have look as the closest one, or as the arrow.
pub fn cursor_of(shape: stdx.PointerShape) Id {
    const cursors = objc.class("NSCursor");
    return switch (shape) {
        .default, .wait, .progress, .help, .move, .zoom_in, .zoom_out => {
            return send(Id, cursors, "arrowCursor", .{});
        },
        .pointer => send(Id, cursors, "pointingHandCursor", .{}),
        .text => send(Id, cursors, "IBeamCursor", .{}),
        .crosshair => send(Id, cursors, "crosshairCursor", .{}),
        .not_allowed => send(Id, cursors, "operationNotAllowedCursor", .{}),
        .grab => send(Id, cursors, "openHandCursor", .{}),
        .grabbing => send(Id, cursors, "closedHandCursor", .{}),
        .ew_resize, .col_resize => send(Id, cursors, "resizeLeftRightCursor", .{}),
        .ns_resize, .row_resize => send(Id, cursors, "resizeUpDownCursor", .{}),
        .nesw_resize => corner_cursor(position_top | position_right),
        .nwse_resize => corner_cursor(position_top | position_left),
        .none => empty_cursor(),
    };
}

/// The system can also hide it, but then it stays so over other programs.
fn empty_cursor() Id {
    const area: objc.Size = .{ .width = 1, .height = 1 };
    const nothing = send(Id, objc.class("NSImage"), "alloc", .{});
    const image = send(Id, nothing, "initWithSize:", .{area});
    defer objc.release(image);
    const cursor = send(Id, objc.class("NSCursor"), "alloc", .{});
    const made = send(Id, cursor, "initWithImage:hotSpot:", .{
        image, @as(objc.Point, .{ .x = 0, .y = 0 }),
    });
    return send(Id, made, "autorelease", .{});
}

/// Public since macOS 15. An older one shows the arrow.
fn corner_cursor(position: usize) Id {
    const cursors = objc.class("NSCursor");
    const name = "frameResizeCursorFromPosition:inDirections:";
    const is_there = send(objc.Bool, cursors, "respondsToSelector:", .{objc.selector(name)});
    if (!objc.is_yes(is_there)) return send(Id, cursors, "arrowCursor", .{});
    const inward_and_outward: usize = 1 | 2;
    return send(Id, cursors, name, .{ position, inward_and_outward });
}

const on_event = "v@:@";
const rect_type = "{CGRect={CGPoint=dd}{CGSize=dd}}";

/// What the view of a window and the one of a popup hear.
const of_pointer = [_]objc.Added{
    .{ .name = "isFlipped", .types = "B@:", .function = @ptrCast(&says_yes) },
    // Otherwise the system would move the window from any place of a title bar of the app.
    .{ .name = "mouseDownCanMoveWindow", .types = "B@:", .function = @ptrCast(&says_no) },
    .{ .name = "mouseDown:", .types = on_event, .function = @ptrCast(&on_left_down) },
    .{ .name = "mouseUp:", .types = on_event, .function = @ptrCast(&on_left_up) },
    .{ .name = "rightMouseDown:", .types = on_event, .function = @ptrCast(&on_right_down) },
    .{ .name = "rightMouseUp:", .types = on_event, .function = @ptrCast(&on_right_up) },
    .{ .name = "otherMouseDown:", .types = on_event, .function = @ptrCast(&on_other_down) },
    .{ .name = "otherMouseUp:", .types = on_event, .function = @ptrCast(&on_other_up) },
    .{ .name = "mouseEntered:", .types = on_event, .function = @ptrCast(&on_moved) },
    .{ .name = "mouseMoved:", .types = on_event, .function = @ptrCast(&on_moved) },
    .{ .name = "mouseDragged:", .types = on_event, .function = @ptrCast(&on_moved) },
    .{ .name = "rightMouseDragged:", .types = on_event, .function = @ptrCast(&on_moved) },
    .{ .name = "otherMouseDragged:", .types = on_event, .function = @ptrCast(&on_moved) },
    .{ .name = "mouseExited:", .types = on_event, .function = @ptrCast(&on_exited) },
    .{ .name = "cursorUpdate:", .types = on_event, .function = @ptrCast(&on_cursor) },
    .{ .name = "scrollWheel:", .types = on_event, .function = @ptrCast(&on_scroll) },
    .{ .name = "magnifyWithEvent:", .types = on_event, .function = @ptrCast(&on_magnify) },
    .{ .name = "pressureChangeWithEvent:", .types = on_event, .function = @ptrCast(&on_push) },
    .{ .name = "draggingEntered:", .types = "Q@:@", .function = @ptrCast(&on_drag_enter) },
    .{ .name = "draggingUpdated:", .types = "Q@:@", .function = @ptrCast(&on_drag_move) },
    .{ .name = "draggingExited:", .types = on_event, .function = @ptrCast(&on_drag_end) },
    .{ .name = "draggingEnded:", .types = on_event, .function = @ptrCast(&on_drag_end) },
    .{ .name = "prepareForDragOperation:", .types = "B@:@", .function = @ptrCast(&says_yes_to) },
    .{ .name = "performDragOperation:", .types = "B@:@", .function = @ptrCast(&on_drop) },
};

fn popup_view_class() objc.Class {
    return objc.define("GpuziPopupView", "NSView", &(of_pointer ++ [_]objc.Added{
        // Its window never has the focus, and a press in it counts all the same.
        .{ .name = "acceptsFirstMouse:", .types = "B@:@", .function = @ptrCast(&says_yes_to) },
        .{
            .name = "accessibilityHitTest:",
            .types = "@@:{CGPoint=dd}",
            .function = @ptrCast(&heard_over),
        },
    }));
}

/// What a screen reader asks the view of a window, and what `voice_over.zig` does.
const of_reader = [_]objc.Added{
    .{ .name = "accessibilityChildren", .types = "@@:", .function = @ptrCast(&heard_inside) },
    .{
        .name = "accessibilityFocusedUIElement",
        .types = "@@:",
        .function = @ptrCast(&heard_focus),
    },
    .{
        .name = "accessibilityHitTest:",
        .types = "@@:{CGPoint=dd}",
        .function = @ptrCast(&heard_at),
    },
    .{
        .name = "gpuziOnScreen:inPopup:",
        .types = rect_type ++ "@:" ++ rect_type ++ "q",
        .function = @ptrCast(&seen_at),
    },
    .{
        .name = "gpuziInWindow:ofPopup:",
        .types = "{CGPoint=dd}@:{CGPoint=dd}q",
        .function = @ptrCast(&place_of),
    },
};

/// The view, which is also who hears about the window.
fn view_class() objc.Class {
    const own = [_]objc.Added{
        .{ .name = "acceptsFirstResponder", .types = "B@:", .function = @ptrCast(&says_yes) },
        .{ .name = "keyDown:", .types = on_event, .function = @ptrCast(&on_key_down) },
        .{ .name = "keyUp:", .types = on_event, .function = @ptrCast(&on_key_up) },
        .{ .name = "flagsChanged:", .types = on_event, .function = @ptrCast(&on_flags) },
        .{ .name = "gpuziPreview:", .types = on_event, .function = @ptrCast(&on_preview) },
        .{
            .name = "acceptsPreviewPanelControl:",
            .types = "B@:@",
            .function = @ptrCast(&wants_preview),
        },
        .{
            .name = "beginPreviewPanelControl:",
            .types = on_event,
            .function = @ptrCast(&on_preview_start),
        },
        .{
            .name = "endPreviewPanelControl:",
            .types = on_event,
            .function = @ptrCast(&on_preview_end),
        },
        .{
            .name = "numberOfPreviewItemsInPreviewPanel:",
            .types = "q@:@",
            .function = @ptrCast(&count_previews),
        },
        .{
            .name = "previewPanel:previewItemAtIndex:",
            .types = "@@:@q",
            .function = @ptrCast(&preview_at),
        },
        .{ .name = "gpuziTick:", .types = on_event, .function = @ptrCast(&on_tick) },
        .{ .name = "windowShouldClose:", .types = "B@:@", .function = @ptrCast(&on_close) },
        .{ .name = "windowDidResize:", .types = on_event, .function = @ptrCast(&on_size) },
        .{ .name = "windowDidMove:", .types = on_event, .function = @ptrCast(&on_place) },
        .{
            .name = "windowDidExitFullScreen:",
            .types = on_event,
            .function = @ptrCast(&on_full_screen_left),
        },
        .{ .name = "windowDidChangeScreen:", .types = on_event, .function = @ptrCast(&on_screen) },
        .{
            .name = "windowDidChangeOcclusionState:",
            .types = on_event,
            .function = @ptrCast(&on_seen),
        },
        .{
            .name = "windowDidChangeBackingProperties:",
            .types = on_event,
            .function = @ptrCast(&on_size),
        },
        .{ .name = "windowDidBecomeKey:", .types = on_event, .function = @ptrCast(&on_focus) },
        .{ .name = "windowDidResignKey:", .types = on_event, .function = @ptrCast(&on_blur) },
    };
    const all = of_pointer ++ of_reader ++ own ++ input_method.MethodsOf(method_of, popups_of).list;
    const made = objc.define("GpuziView", "NSView", &all);
    // Without it there is no input method for the view.
    objc.conform(made, "NSTextInputClient");
    return made;
}

fn surface_of(view: Id) ?*Surface {
    return objc.owner_of(Surface, view);
}

fn method_of(view: Id) ?*InputMethod {
    const surface = surface_of(view) orelse return null;
    return &surface.owner.input_method;
}

fn popups_of(view: Id) ?*const MacPopups {
    const surface = surface_of(view) orelse return null;
    return &surface.popups;
}

fn says_yes(_: Id, _: Selector) callconv(.c) objc.Bool {
    return objc.bool_of(true);
}

fn says_no(_: Id, _: Selector) callconv(.c) objc.Bool {
    return objc.bool_of(false);
}

fn says_yes_to(_: Id, _: Selector, _: Id) callconv(.c) objc.Bool {
    return objc.bool_of(true);
}

fn heard_inside(view: Id, _: Selector) callconv(.c) Id {
    const surface = surface_of(view) orelse return null;
    const hearing = surface.owner.hearing orelse return surface.native_views.heard(null);
    const own = hearing.children(hearing.context, surface.index, view);
    return surface.native_views.heard(own);
}

fn heard_focus(view: Id, _: Selector) callconv(.c) Id {
    const surface = surface_of(view) orelse return null;
    const hearing = surface.owner.hearing orelse return null;
    return hearing.focused(hearing.context, surface.index, view);
}

fn heard_at(view: Id, _: Selector, place: objc.Point) callconv(.c) Id {
    const surface = surface_of(view) orelse return null;
    const hearing = surface.owner.hearing orelse return null;
    const in_window = send(objc.Point, surface.object, "convertPointFromScreen:", .{place});
    const nobody: Id = null;
    const inside = send(objc.Point, view, "convertPoint:fromView:", .{ in_window, nobody });
    return hearing.at(hearing.context, surface.index, view, inside);
}

/// The same over a popup, which shows a part of the window that may be somewhere else.
fn heard_over(view: Id, _: Selector, place: objc.Point) callconv(.c) Id {
    const surface = surface_of(view) orelse return null;
    const hearing = surface.owner.hearing orelse return null;
    const inside = surface.point_from(place);
    const point: objc.Point = .{ .x = inside.x, .y = inside.y };
    return hearing.at(hearing.context, surface.index, surface.view, point);
}

/// For `voice_over.zig`, which knows what is in the window and not where that is seen. What does
/// not float is in the popup -1, and what has no popup is painted in the window.
fn seen_at(view: Id, _: Selector, place: objc.Rect, popup: isize) callconv(.c) objc.Rect {
    if (surface_of(view)) |surface| if (std.math.cast(usize, popup)) |index| {
        if (surface.popups.on_screen(index, place)) |found| return found;
    };
    const nobody: Id = null;
    const placed = send(objc.Rect, view, "convertRect:toView:", .{ place, nobody });
    return send(objc.Rect, send(Id, view, "window", .{}), "convertRectToScreen:", .{placed});
}

/// The way back, for a point of the screens.
fn place_of(view: Id, _: Selector, place: objc.Point, popup: isize) callconv(.c) objc.Point {
    if (surface_of(view)) |surface| if (std.math.cast(u8, popup)) |index| {
        if (index < surface.popups.slots.len) if (surface.popups.point_in(index, place)) |found| {
            return .{ .x = found.x, .y = found.y };
        };
    };
    const window = send(Id, view, "window", .{});
    const nobody: Id = null;
    const placed = send(objc.Point, window, "convertPointFromScreen:", .{place});
    return send(objc.Point, view, "convertPoint:fromView:", .{ placed, nobody });
}

/// From `MacDesktop`, which knows the window and not who has it.
fn on_preview(view: Id, _: Selector, url: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.owner.preview.show(url);
}

fn wants_preview(view: Id, _: Selector, _: Id) callconv(.c) objc.Bool {
    const surface = surface_of(view) orelse return objc.bool_of(false);
    return objc.bool_of(surface.owner.preview.url != null);
}

fn on_preview_start(view: Id, _: Selector, panel: Id) callconv(.c) void {
    send(void, panel, "setDataSource:", .{view});
}

/// Also when the person closes it.
fn on_preview_end(view: Id, _: Selector, panel: Id) callconv(.c) void {
    send(void, panel, "setDataSource:", .{@as(Id, null)});
    if (surface_of(view)) |surface| surface.owner.preview.set(null);
}

fn count_previews(view: Id, _: Selector, _: Id) callconv(.c) isize {
    const surface = surface_of(view) orelse return 0;
    return @intFromBool(surface.owner.preview.url != null);
}

fn preview_at(view: Id, _: Selector, _: Id, _: isize) callconv(.c) Id {
    const surface = surface_of(view) orelse return null;
    return surface.owner.preview.url;
}

fn on_left_down(view: Id, _: Selector, event: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    surface.left_is_right = flags_of(event).ctrl;
    surface.press(view, event, if (surface.left_is_right) .right else .left);
}

fn on_left_up(view: Id, _: Selector, event: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    surface.release(view, event, if (surface.left_is_right) .right else .left);
}

fn on_right_down(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.press(view, event, .right);
}

fn on_right_up(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.release(view, event, .right);
}

fn on_other_down(view: Id, _: Selector, event: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    if (other_button(send(isize, event, "buttonNumber", .{}))) |button| {
        surface.press(view, event, button);
    }
}

fn on_other_up(view: Id, _: Selector, event: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    if (other_button(send(isize, event, "buttonNumber", .{}))) |button| {
        surface.release(view, event, button);
    }
}

/// A Mac counts them from zero and gives no names after the middle one.
fn other_button(number: isize) ?Button {
    return switch (number) {
        2 => .middle,
        3 => .side,
        4 => .extra,
        else => null,
    };
}

fn on_moved(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.pointer_at(surface.point_of(view, event));
}

fn on_exited(view: Id, _: Selector, event: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    const place = Surface.screen_point(view, event);
    const name = "windowNumberAtPoint:belowWindowWithWindowNumber:";
    const below: isize = 0;
    surface.exited(place, send(isize, objc.class("NSWindow"), name, .{ place, below }));
}

fn on_cursor(view: Id, _: Selector, _: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.owner.show_pointer();
}

fn on_scroll(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.scrolled(view, event);
}

fn on_push(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.pushed(view, event);
}

fn on_magnify(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.pinched(view, event);
}

fn on_drag_enter(view: Id, _: Selector, info: Id) callconv(.c) usize {
    const surface = surface_of(view) orelse return 0;
    const owner = surface.owner;
    const drag = if (owner.drag) |*some| some else return 0;
    const at = surface.point_of_drag(view, info);
    drag.enter(surface.index, view, at, info);
    return answer_drag(owner);
}

fn on_drag_move(view: Id, _: Selector, info: Id) callconv(.c) usize {
    const surface = surface_of(view) orelse return 0;
    const owner = surface.owner;
    const drag = if (owner.drag) |*some| some else return 0;
    drag.move(surface.point_of_drag(view, info));
    return answer_drag(owner);
}

/// The system asks what would become of it, and the app knows once it heard where it is. The window
/// may be closed when it returns.
fn answer_drag(owner: *MacWindow) usize {
    if (owner.queue.count > 0) {
        owner.wake();
        owner.turn_now();
    }
    return if (owner.drag) |*drag| drag.operation() else 0;
}

fn on_drag_end(view: Id, _: Selector, _: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    const drag = if (surface.owner.drag) |*some| some else return;
    drag.leave(view);
    surface.owner.wake();
}

fn on_drop(view: Id, _: Selector, info: Id) callconv(.c) objc.Bool {
    const surface = surface_of(view) orelse return objc.bool_of(false);
    const drag = if (surface.owner.drag) |*some| some else return objc.bool_of(false);
    const is_taken = drag.take(info);
    surface.owner.wake();
    return objc.bool_of(is_taken);
}

fn on_key_down(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.key_down(event);
}

fn on_key_up(view: Id, _: Selector, event: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    const key = keys.key_of(send(c_ushort, event, "keyCode", .{})) orelse return;
    surface.push_input(.{ .key_released = key });
}

fn on_flags(view: Id, _: Selector, event: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.modifier_changed(event);
}

fn on_tick(view: Id, _: Selector, _: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.ticked();
}

/// The app closes it, once it knows.
fn on_close(view: Id, _: Selector, _: Id) callconv(.c) objc.Bool {
    if (surface_of(view)) |surface| surface.push(.close_requested);
    return objc.bool_of(false);
}

fn on_size(view: Id, _: Selector, _: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    surface.popups.place_again(surface.popup_parent());
    if (surface.tell_geometry()) surface.owner.arrived();
}

fn on_full_screen_left(view: Id, _: Selector, _: Id) callconv(.c) void {
    if (surface_of(view)) |surface| surface.left_full_screen();
}

/// The system moves the popups with it, and here they are kept on the screen.
fn on_place(view: Id, _: Selector, _: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    surface.popups.place_again(surface.popup_parent());
}

fn on_screen(view: Id, selector: Selector, notice: Id) callconv(.c) void {
    on_place(view, selector, notice);
    on_seen(view, selector, notice);
}

/// It came to another screen, or nobody sees it any more, or somebody does again.
fn on_seen(view: Id, _: Selector, _: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    if (surface.tell_geometry()) surface.owner.arrived();
}

fn on_focus(view: Id, _: Selector, _: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    surface.focus_gained();
    surface.owner.around.read_layout();
}

/// The buttons that go up in another window are not told here.
fn on_blur(view: Id, _: Selector, _: Id) callconv(.c) void {
    const surface = surface_of(view) orelse return;
    surface.owner.input_method.leave(view);
    // For the app no key is held without the focus.
    surface.note_held(.{});
    surface.push_input(.focus_lost);
}

test "surface: pixels are the units by the scale of the screen, and never none" {
    const twice = geometry_from(.{ .width = 300.5, .height = 200 }, 2, .{});
    try std.testing.expectEqual(601, twice.size.width);
    try std.testing.expectEqual(400, twice.size.height);
    try std.testing.expectEqual(240, twice.scale_120);
    const none = geometry_from(.{ .width = 0, .height = 1e9 }, 1, .{});
    try std.testing.expectEqual(1, none.size.width);
    try std.testing.expectEqual(Geometry.side_max, none.size.height);
}

test "surface: each corner has its own pointer, where the system has them" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const name = objc.selector("frameResizeCursorFromPosition:inDirections:");
    const cursors = objc.class("NSCursor");
    if (!objc.is_yes(send(objc.Bool, cursors, "respondsToSelector:", .{name}))) return;
    const arrow = cursor_of(.default);
    const rising = cursor_of(.nesw_resize);
    const falling = cursor_of(.nwse_resize);
    try std.testing.expect(rising != null and falling != null);
    for ([_][2]Id{ .{ arrow, rising }, .{ arrow, falling }, .{ rising, falling } }) |pair| {
        const is_same = send(objc.Bool, picture_of(pair[0]), "isEqual:", .{picture_of(pair[1])});
        try std.testing.expect(!objc.is_yes(is_same));
    }
}

test {
    _ = @import("title_bar_test.zig");
}

fn picture_of(cursor: Id) Id {
    return send(Id, send(Id, cursor, "image", .{}), "TIFFRepresentation", .{});
}

/// The screen and the computer stay awake until `end_awake`. The reason is seen in the monitor of
/// activity of the system.
fn begin_awake() Id {
    const options: u64 = 1 << 40 | 0x00FFFFFF;
    const process = send(Id, objc.class("NSProcessInfo"), "processInfo", .{});
    const reason = objc.string("Something is shown");
    return objc.retain(send(Id, process, "beginActivityWithOptions:reason:", .{ options, reason }));
}

fn end_awake(awake: Id) void {
    const process = send(Id, objc.class("NSProcessInfo"), "processInfo", .{});
    send(void, process, "endActivity:", .{awake});
    objc.release(awake);
}

test "surface: the screen is kept awake, and let go" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const awake = begin_awake();
    try std.testing.expect(awake != null);
    end_awake(awake);
}
