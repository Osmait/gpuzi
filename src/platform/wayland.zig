//! A window in a Wayland compositor. Its callbacks only note what happened: the state changes
//! when the app takes the event from the queue.

const std = @import("std");
const wayland = @import("wayland");
const stdx = @import("stdx");
const Clipboard = @import("clipboard.zig").Clipboard;
const ClipboardMemory = @import("clipboard.zig").ClipboardMemory;
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const Surroundings = @import("surroundings.zig").Surroundings;
const Geometry = @import("event.zig").Geometry;
const Layer = stdx.Layer;
const change_layer = @import("layer.zig").change;
const Outputs = @import("outputs.zig").Outputs;
const Patience = @import("sources.zig").Patience;
const PollList = @import("poll_list.zig").PollList;
const Popups = @import("popups.zig").Popups;
const PopupBox = @import("popups.zig").Box;
const PopupShown = @import("popups.zig").Shown;
const Shows = @import("popups.zig").Shows;
const PopupState = @import("popups.zig").State(*anyopaque);
const Seat = @import("seat.zig").Seat;
const Size = @import("event.zig").Size;
const require_size = @import("event.zig").require_size;
const windows_max = @import("event.zig").windows_max;
const create_layer_surface = @import("layer.zig").create_surface;
const InputMethod = @import("input_method.zig").InputMethod;
const IconManagers = @import("window_icon.zig").Managers;
const KeptIcon = @import("window_icon.zig").KeptIcon;
const LentImage = @import("lent_image.zig").LentImage;
const WaylandClipboard = @import("wayland_clipboard.zig").WaylandClipboard;
const Writing = @import("writing.zig").Writing;
const now_ns = @import("clock.zig").now_ns;
const window_options = @import("window_options.zig");
const WindowIndex = stdx.WindowIndex;
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const ext = wayland.client.ext;
const xdg = wayland.client.xdg;
const zwlr = wayland.client.zwlr;
const zwp = wayland.client.zwp;
const zxdg = wayland.client.zxdg;
const assert = stdx.assert;

const scale_unit = 120;
/// The first answers of the compositor. More than this means that it will never answer.
const start_rounds_max = 64;

/// The app in a Wayland compositor: one connection, with its seat, clipboard and input method,
/// and a surface for each window that is open (ADR 0041).
pub const WaylandWindow = struct {
    display: *wl.Display,
    registry: ?*wl.Registry = null,
    compositor: ?*wl.Compositor = null,
    wm_base: ?*xdg.WmBase = null,
    viewporter: ?*wp.Viewporter = null,
    scale_manager: ?*wp.FractionalScaleManagerV1 = null,
    shapes: ?*wp.CursorShapeManagerV1 = null,
    gestures: ?*zwp.PointerGesturesV1 = null,
    copying: WaylandClipboard.Managers = .{ .copied = null, .selected = null },
    /// Null in a desktop without input methods.
    text_inputs: ?*zwp.TextInputManagerV3 = null,
    /// Only until `person` takes it.
    seat: ?*wl.Seat = null,
    /// Null without a seat, and then nobody clicks or writes.
    person: ?Seat = null,
    /// Null without a person, or when the app did not reserve its memory.
    clipboard: ?WaylandClipboard = null,
    method: ?InputMethod = null,
    layer_shell: ?*zwlr.LayerShellV1 = null,
    /// Null in a desktop that never draws title bars, such as GNOME.
    decorations: ?*zxdg.DecorationManagerV1 = null,
    /// Gives a window a name for other programs, which put their dialogs over it.
    exporter: ?*zxdg.ExporterV2 = null,
    activation: ?*xdg.ActivationV1 = null,
    /// Null in a desktop that cannot be kept awake.
    waking: ?*zwp.IdleInhibitManagerV1 = null,
    outputs: Outputs,
    around: Surroundings = .{},
    /// Null in a desktop that makes no sound.
    bell: ?*xdg.SystemBellV1 = null,
    icons: IconManagers = .{},
    /// Null in a desktop that never blurs what is behind a window.
    effects: ?*ext.BackgroundEffectManagerV1 = null,
    /// One for each window that is open. The first one is the app.
    surfaces: [windows_max]?WindowSurface = @splat(null),
    /// The same and their popups, for the pointer and the keyboard, which find their window by its
    /// surface.
    shows: Shows = .{},
    queue: *EventQueue,
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    pub const Options = window_options.Options;
    pub const WindowOptions = window_options.WindowOptions;
    pub const Handles = window_options.Handles;

    /// In place, because Wayland keeps a pointer to the window. `queue` must outlive it.
    pub fn init(window: *WaylandWindow, queue: *EventQueue, options: Options) !void {
        const display = try wl.Display.connect(null);
        window.* = .{
            .display = display,
            .queue = queue,
            .outputs = .{ .around = &window.around },
        };
        errdefer window.deinit();
        window.registry = try display.getRegistry();
        window.registry.?.setListener(*WaylandWindow, on_registry, window);
        if (display.roundtrip() != .SUCCESS) return error.ConnectionLost;
        try window.check_memory();
        // One for the app, also when its first window is a layer: the others and the popups come
        // from it. An app that does not answer its pings looks as if it hung.
        if (window.wm_base) |wm_base| wm_base.setListener(*WaylandWindow, on_wm_base, window);
        try window.open_surface(.main, options);
        try window.init_person(options.clipboard);
        try window.wait_configured(.main);
    }

    /// Another window, which the app shows once its first configuration arrives.
    pub fn open(window: *WaylandWindow, which: WindowIndex, options: WindowOptions) !void {
        assert(which != .main);
        assert(window.surfaces[which.index()] == null);
        errdefer window.close_window(which);
        try window.open_surface(which, stdx.hand_on(Options, options, .{
            .clipboard = null,
            .mac = @as(stdx.MacOptions, .{}),
        }, &.{"dialog"}));
        if (options.dialog) window.make_dialog(which, options.size);
        try window.wait_configured(which);
    }

    /// The surface of a window that the app closed. Its frames on the GPU ended before.
    pub fn close_window(window: *WaylandWindow, which: WindowIndex) void {
        assert(which != .main);
        if (window.clipboard) |*clipboard| clipboard.drag.forget_window(which);
        if (window.person) |*person| person.forget(which);
        if (window.surfaces[which.index()]) |*surface| surface.deinit();
        window.surfaces[which.index()] = null;
        window.shows.windows[which.index()] = null;
        window.shows.popups[which.index()] = null;
    }

    /// Before its first commit, so that the compositor places it as one.
    fn make_dialog(window: *WaylandWindow, which: WindowIndex, size: Size) void {
        assert(which != .main);
        const toplevel = window.surfaces[which.index()].?.toplevel orelse return;
        window.surfaces[which.index()].?.is_fixed = true;
        const parent = if (window.surfaces[0]) |*first| first.toplevel else null;
        toplevel.setParent(parent);
        const width: i32 = @intCast(size.width);
        const height: i32 = @intCast(size.height);
        toplevel.setMinSize(width, height);
        toplevel.setMaxSize(width, height);
    }

    /// The first window is a new one for the desktop, and its dialogs are over it as before.
    fn adopt_dialogs(window: *WaylandWindow) void {
        const first = window.surfaces[0].?.toplevel;
        for (window.surfaces[1..]) |*slot| if (slot.*) |*surface| {
            if (surface.is_fixed) if (surface.toplevel) |toplevel| toplevel.setParent(first);
        };
    }

    fn open_surface(window: *WaylandWindow, which: WindowIndex, options: Options) !void {
        require_size(options.size, options.layer);
        const compositor = window.compositor orelse return error.CompositorMissing;
        // Made before, because a failure in the middle would leave half a surface in its place.
        const created = try compositor.createSurface();
        window.surfaces[which.index()] = .{
            .owner = window,
            .index = which,
            .surface = created,
            .size = options.size,
            .size_free = options.size,
            .size_min = options.size_min,
            .made = .{
                .title = .of(std.mem.span(options.title)),
                .app_id = options.app_id,
                .title_bar = options.title_bar,
            },
        };
        const surface = &window.surfaces[which.index()].?;
        created.setListener(*WindowSurface, WindowSurface.on_surface, surface);
        window.shows.windows[which.index()] = surface.surface;
        window.shows.popups[which.index()] = &surface.popups;
        try surface.init(options);
    }

    /// The compositor answers a new surface with its first configuration.
    fn wait_configured(window: *WaylandWindow, which: WindowIndex) !void {
        const surface = &window.surfaces[which.index()].?;
        surface.surface.commit();
        for (0..start_rounds_max) |_| {
            if (surface.serial != null) return;
            if (surface.is_closed) return error.SurfaceClosed;
            if (window.display.roundtrip() != .SUCCESS) return error.ConnectionLost;
            try window.check_memory();
        }
        return error.CompositorDoesNotAnswer;
    }

    fn init_person(window: *WaylandWindow, memory: ?*ClipboardMemory) !void {
        const seat = window.seat orelse return;
        window.seat = null;
        window.person = @as(Seat, undefined);
        const person = &window.person.?;
        person.init(window.queue, seat, window.shapes, window.gestures);
        person.pointer.shows = &window.shows;
        person.touch.shows = &window.shows;
        person.keyboard.shows = &window.shows;
        person.keyboard.around = &window.around;
        if (window.text_inputs) |manager| {
            const object = try manager.getTextInput(seat);
            window.method = .{ .queue = window.queue, .object = object };
            window.method.?.listen();
        }
        const reserved = memory orelse return;
        window.clipboard = @as(WaylandClipboard, undefined);
        try window.clipboard.?.init(.{
            .queue = window.queue,
            .seat = person,
            .memory = reserved,
            .managers = window.copying,
        });
    }

    /// To copy and paste. The window must not move afterwards.
    pub fn clipboard_access(window: *WaylandWindow) Clipboard {
        return if (window.clipboard) |*clipboard| clipboard.access() else .none(window.queue);
    }

    /// Also cleans up an `init` that stopped half way. The inside goes before the outside.
    pub fn deinit(window: *WaylandWindow) void {
        var index: usize = windows_max;
        while (index > 1) {
            index -= 1;
            if (window.surfaces[index]) |*surface| surface.deinit();
        }
        // Its popups are where the pointer looks for them, until the pointer goes.
        if (window.clipboard) |*clipboard| clipboard.deinit();
        if (window.method) |*method| method.deinit();
        if (window.person) |*person| person.deinit();
        if (window.seat) |seat| seat.release();
        if (window.surfaces[0]) |*surface| surface.deinit();
        if (window.copying.copied) |manager| manager.destroy();
        if (window.copying.selected) |manager| manager.destroy();
        if (window.text_inputs) |manager| manager.destroy();
        if (window.shapes) |shapes| shapes.destroy();
        if (window.gestures) |gestures| gestures.destroy();
        window.outputs.deinit();
        if (window.bell) |bell| bell.destroy();
        window.icons.deinit();
        if (window.effects) |effects| effects.destroy();
        if (window.scale_manager) |manager| manager.destroy();
        if (window.viewporter) |viewporter| viewporter.destroy();
        if (window.layer_shell) |shell| shell.destroy();
        if (window.decorations) |manager| manager.destroy();
        if (window.exporter) |exporter| exporter.destroy();
        if (window.activation) |activation| activation.destroy();
        if (window.waking) |waking| waking.destroy();
        if (window.wm_base) |wm_base| wm_base.destroy();
        if (window.compositor) |compositor| compositor.destroy();
        if (window.registry) |registry| registry.destroy();
        window.display.disconnect();
        window.* = undefined;
    }

    pub fn handles(window: *const WaylandWindow) Handles {
        return window.handles_of(.main);
    }

    pub fn handles_of(window: *const WaylandWindow, which: WindowIndex) Handles {
        return .{ .display = window.display, .surface = window.surfaces[which.index()].?.surface };
    }

    pub fn geometry(window: *const WaylandWindow) Geometry {
        return window.geometry_of(.main);
    }

    pub fn geometry_of(window: *const WaylandWindow, which: WindowIndex) Geometry {
        return window.surfaces[which.index()].?.geometry();
    }

    /// Whether the compositor can show only a part of an image of this window.
    pub fn crops(window: *const WaylandWindow, which: WindowIndex) bool {
        return window.surfaces[which.index()].?.viewport != null;
    }

    /// Callbacks cannot return an error, so whoever called them asks afterwards.
    fn check_memory(window: *const WaylandWindow) !void {
        if (window.out_of_memory) return error.OutOfMemory;
        const person = &(window.person orelse return);
        if (person.is_out_of_memory()) return error.OutOfMemory;
    }

    /// Returns once something arrives from anywhere, or when the patience ends.
    pub fn wait(window: *WaylandWindow, patience: Patience) !void {
        const display = window.display;
        window.around.deliver(now_ns(), window.queue);
        // Ends because each turn empties what is already here.
        while (!display.prepareRead()) {
            if (display.dispatchPending() != .SUCCESS) return error.ConnectionLost;
            try window.check_memory();
            if (window.queue.count > 0) return;
        }
        var list: PollList = .{};
        const place = list.add(display.getFd(), .read);
        // What does not fit now leaves with the next call, which comes as soon as there is room.
        if (display.flush() == .AGAIN) _ = list.add(display.getFd(), .write);
        window.prepare_wait(&list);
        const timeout_ms = patience.prepare_wait(&list, window.queue);
        // What the surroundings had to tell is in the queue already.
        list.wait(if (window.queue.count > 0) 0 else timeout_ms);
        if (list.is_ready(place)) {
            if (display.readEvents() != .SUCCESS) return error.ConnectionLost;
        } else {
            // Nothing came in time, or a signal interrupted. Either way the caller goes on.
            display.cancelRead();
        }
        if (window.clipboard) |*clipboard| clipboard.after_wait(&list);
        if (display.dispatchPending() != .SUCCESS) return error.ConnectionLost;
        try window.check_memory();
        if (window.person) |*person| person.keyboard.after_wait();
        window.around.deliver(now_ns(), window.queue);
        try patience.after_wait(&list, window.queue);
    }

    /// Whoever waits for something else than the compositor says so here.
    fn prepare_wait(window: *WaylandWindow, list: *PollList) void {
        if (window.person) |*person| person.keyboard.prepare_wait(list);
        if (window.clipboard) |*clipboard| clipboard.prepare_wait(list);
    }

    /// What has to reach the screen together with the next frame of a window. Presenting it
    /// commits.
    pub fn prepare_commit(window: *WaylandWindow, which: WindowIndex, drawn: Size) !void {
        try window.surfaces[which.index()].?.prepare_commit(drawn);
    }

    /// For when the frame was lost after `prepare_commit`. Otherwise its answer would never come.
    pub fn commit(window: *WaylandWindow, which: WindowIndex) void {
        window.surfaces[which.index()].?.commit();
    }

    /// Where the app draws an image of this size by itself, row after row (ADR 0159). `show_image`
    /// or `drop_image` follows. Null when there is no memory for it.
    pub fn lend_image(window: *WaylandWindow, which: WindowIndex, size: Size) ?[]u32 {
        const surface = &window.surfaces[which.index()].?;
        assert(surface.lent == null);
        const memory = window.icons.memory orelse return null;
        surface.lent = LentImage.init(memory, size) orelse return null;
        return surface.lent.?.pixels();
    }

    pub fn show_image(window: *WaylandWindow, which: WindowIndex, size: Size) void {
        const surface = &window.surfaces[which.index()].?;
        const image = &surface.lent.?;
        image.close();
        // Nobody waits to hear of it: the frame of the graphics card asks for its own answer.
        surface.place_image(size);
        image.buffer.setListener(*WindowSurface, WindowSurface.on_image_released, surface);
        surface.surface.attach(image.buffer, 0, 0);
        surface.surface.damageBuffer(0, 0, @intCast(size.width), @intCast(size.height));
        surface.surface.commit();
        // The app may be busy for a while, and nobody else would send it.
        _ = window.display.flush();
    }

    pub fn drop_image(window: *WaylandWindow, which: WindowIndex) void {
        window.surfaces[which.index()].?.drop_image();
    }

    /// One popup in each box, in order, and none after them. A popup the compositor refused or
    /// closed is not ready, and what it would show is drawn in the window.
    pub fn show_popups(window: *WaylandWindow, which: WindowIndex, boxes: []const PopupBox) !void {
        const surface = &window.surfaces[which.index()].?;
        if (boxes.len == 0 and surface.popups.slots[0].role == null) return;
        // A bar may be there without the protocol of the windows. Its floats are drawn inside.
        const wm_base = window.wm_base orelse return;
        try surface.popups.show(.{
            .index = which,
            .compositor = window.compositor.?,
            .wm_base = wm_base,
            // A scale is useless without a way to say the real size, as for the window.
            .viewporter = if (surface.viewport != null) window.viewporter else null,
            .xdg_surface = surface.xdg_surface,
            .layer_surface = surface.layer_surface,
            .window = surface.size,
            .queue = window.queue,
        }, boxes);
    }

    pub fn popup_state(window: *const WaylandWindow, which: WindowIndex, index: u32) PopupState {
        return switch (window.surfaces[which.index()].?.popups.state(index)) {
            .ready => |surface| .{ .ready = surface },
            .waiting => .waiting,
            .none => .none,
        };
    }

    /// What has to reach the screen with the next image of a popup.
    pub fn prepare_popup(
        window: *WaylandWindow,
        which: WindowIndex,
        index: u32,
        shown: PopupShown,
    ) void {
        window.surfaces[which.index()].?.popups.prepare(index, shown);
    }

    /// The image of a popup is on its way to the screen.
    pub fn popup_drawn(window: *WaylandWindow, which: WindowIndex, index: u32) void {
        window.surfaces[which.index()].?.popups.drawn(index);
    }

    /// Where somebody writes, for the input method. Null when nobody does.
    pub fn tell_writing(window: *WaylandWindow, writing: ?Writing) void {
        const method = if (window.method) |*some| some else return;
        var seen = writing orelse return method.tell(null);
        const focused = window.queue.state.focus_window;
        if (window.surfaces[focused.index()]) |*surface| {
            const moved = surface.popups.moved(.{ seen.place.x, seen.place.y });
            seen.place.x +|= moved[0];
            seen.place.y +|= moved[1];
        }
        method.tell(seen);
    }

    /// To the front and with the focus. Compositors believe it only with a word that they gave to
    /// who the person pressed, such as a notice.
    ///
    /// One that was hidden comes back, also when nobody pressed anything.
    pub fn raise(window: *WaylandWindow, which: WindowIndex, word: [:0]const u8) void {
        const surface = if (window.surfaces[which.index()]) |*open_one| open_one else return;
        if (surface.is_away) surface.come_back() catch {
            // There was no memory for its objects, as for those of `on_registry`.
            window.out_of_memory = true;
            return;
        };
        if (surface.toplevel == null) return;
        const activation = window.activation orelse return;
        activation.activate(word, surface.surface);
    }

    /// Off the screen, and still open, until `raise`.
    pub fn hide_window(window: *WaylandWindow, which: WindowIndex) void {
        const surface = if (window.surfaces[which.index()]) |*some| some else return;
        if (window.person) |*person| person.forget(which);
        surface.hide();
    }

    /// Whether an image may be given to it. A desktop ends the connection of who gives one to a
    /// window that it did not place yet.
    pub fn takes_frames(window: *const WaylandWindow, which: WindowIndex) bool {
        const surface = if (window.surfaces[which.index()]) |*some| some else return false;
        return !surface.is_away and (surface.has_committed or surface.serial != null);
    }

    /// What the app asks for one of its windows. A bar of the desktop is not one that moves.
    pub fn control(window: *WaylandWindow, which: WindowIndex, command: stdx.WindowCommand) void {
        const surface = if (window.surfaces[which.index()]) |*open_one| open_one else return;
        surface.note(command);
        if (surface.control_any(command)) return;
        if (command == .icon) return surface.set_icon(command.icon);
        const toplevel = surface.toplevel orelse return;
        switch (command) {
            // The surface did them.
            .close, .take_drop, .stay_awake, .ring_bell => unreachable,
            .takes_input, .size, .layer, .backdrop, .icon => unreachable,
            // Only a Mac has them.
            .edited, .system_scheme, .system_buttons, .show_symbols, .tab => {},
            // An app does not know how to come back from there, but the person does.
            .hide => toplevel.setMinimized(),
            .title => |title| toplevel.setTitle(title),
            .size_min => |size| {
                // A dialog has the size that it opened with.
                if (surface.is_fixed) return;
                toplevel.setMinSize(whole(size.width), whole(size.height));
                surface.commit_at_rest();
            },
            .minimize => toplevel.setMinimized(),
            .maximize => |is_on| if (is_on) toplevel.setMaximized() else toplevel.unsetMaximized(),
            .full_screen => |is_on| if (is_on)
                toplevel.setFullscreen(surface.chosen_output())
            else
                toplevel.unsetFullscreen(),
            .display => |display| {
                surface.display = display;
                if (surface.state.is_full_screen) toplevel.setFullscreen(surface.chosen_output());
            },
            .ask_attention => surface.ask_attention(),
            .move, .pull, .show_menu => {
                const person = if (window.person) |*person| person else return;
                // The desktop only believes who was just pressed.
                const last = person.serial orelse return;
                // It moves with the press that is held, and a key may have come after it.
                const serial = person.held orelse last;
                switch (command) {
                    .move => toplevel.move(person.seat, serial),
                    .pull => |edge| toplevel.resize(person.seat, serial, wayland_edge(edge)),
                    .show_menu => |at| {
                        toplevel.showWindowMenu(person.seat, last, at[0], at[1]);
                    },
                    else => unreachable,
                }
                if (command != .show_menu) person.touch.give(serial);
            },
        }
    }

    /// How another program names this window, to put a dialog over it. Empty when it cannot.
    pub fn name_of(window: *const WaylandWindow, which: WindowIndex) []const u8 {
        const surface = if (window.surfaces[which.index()]) |*some| some else return "";
        return surface.name[0..surface.name_size];
    }

    /// The shape of the pointer over what is under it now.
    pub fn tell_pointer(window: *WaylandWindow, shape: stdx.PointerShape) void {
        if (window.person) |*person| person.pointer.choose(shape);
    }

    fn on_registry(registry: *wl.Registry, event: wl.Registry.Event, window: *WaylandWindow) void {
        const global = switch (event) {
            .global => |global| global,
            .global_remove => |gone| return window.forget_global(gone.name),
        };
        window.bind_global(registry, global, wl.Compositor, 4, &window.compositor);
        window.bind_global(registry, global, wl.Seat, 5, &window.seat);
        // As new as it can be: the second version says which edges are against something, with the
        // third a popup moves while it is open, and the sixth says whether anybody sees the window.
        const shell_version = std.math.clamp(global.version, 1, 6);
        window.bind_global(registry, global, xdg.WmBase, shell_version, &window.wm_base);
        window.bind_global(registry, global, wp.Viewporter, 1, &window.viewporter);
        window.bind_global(registry, global, wp.FractionalScaleManagerV1, 1, &window.scale_manager);
        window.bind_global(registry, global, wp.CursorShapeManagerV1, 1, &window.shapes);
        window.bind_global(registry, global, zwp.PointerGesturesV1, 1, &window.gestures);
        const copying = &window.copying;
        window.bind_global(registry, global, wl.DataDeviceManager, 3, &copying.copied);
        const Selected = zwp.PrimarySelectionDeviceManagerV1;
        window.bind_global(registry, global, Selected, 1, &copying.selected);
        window.bind_global(registry, global, zwp.TextInputManagerV3, 1, &window.text_inputs);
        window.bind_global(registry, global, zwlr.LayerShellV1, 4, &window.layer_shell);
        const Decorations = zxdg.DecorationManagerV1;
        window.bind_global(registry, global, Decorations, 1, &window.decorations);
        window.bind_global(registry, global, zxdg.ExporterV2, 1, &window.exporter);
        window.bind_global(registry, global, xdg.ActivationV1, 1, &window.activation);
        window.bind_global(registry, global, zwp.IdleInhibitManagerV1, 1, &window.waking);
        window.bind_global(registry, global, xdg.SystemBellV1, 1, &window.bell);
        window.bind_global(registry, global, xdg.ToplevelIconManagerV1, 1, &window.icons.icons);
        window.bind_global(registry, global, wl.Shm, 1, &window.icons.memory);
        const Effects = ext.BackgroundEffectManagerV1;
        window.bind_global(registry, global, Effects, 1, &window.effects);
        window.bind_outputs(registry, global) catch {
            window.out_of_memory = true;
        };
    }

    /// A window that was in a screen that is gone is only in the others.
    fn forget_global(window: *WaylandWindow, name: u32) void {
        const index = window.outputs.remove(name) orelse return;
        for (&window.surfaces) |*slot| if (slot.*) |*surface| surface.leave_display(index);
    }

    /// The only globals that there are several of, and that come and go.
    fn bind_outputs(window: *WaylandWindow, registry: *wl.Registry, global: anytype) !void {
        const outputs = &window.outputs;
        const Manager = zxdg.OutputManagerV1;
        // The first two versions say themselves when they are done, which nobody hears here.
        if (outputs.manager == null and global.version >= 3 and
            std.mem.orderZ(u8, global.interface, Manager.interface.name) == .eq)
        {
            return outputs.add_manager(try registry.bind(global.name, Manager, 3));
        }
        if (global.version < 4) return;
        if (std.mem.orderZ(u8, global.interface, wl.Output.interface.name) != .eq) return;
        try outputs.add(registry, global.name);
    }

    fn bind_global(
        window: *WaylandWindow,
        registry: *wl.Registry,
        global: anytype,
        comptime Global: type,
        version: u32,
        target: *?*Global,
    ) void {
        if (target.* != null) return;
        if (global.version < version) return;
        if (std.mem.orderZ(u8, global.interface, Global.interface.name) != .eq) return;
        target.* = registry.bind(global.name, Global, version) catch {
            window.out_of_memory = true;
            return;
        };
    }

    fn on_wm_base(wm_base: *xdg.WmBase, event: xdg.WmBase.Event, _: *WaylandWindow) void {
        switch (event) {
            .ping => |ping| wm_base.pong(ping.serial),
        }
    }
};

/// One window: its surface and what the compositor says of it. Its callbacks push what happened
/// with its number.
const WindowSurface = struct {
    const name_max = 128;

    owner: *WaylandWindow,
    index: WindowIndex,
    surface: *wl.Surface,
    viewport: ?*wp.Viewport = null,
    scale: ?*wp.FractionalScaleV1 = null,
    xdg_surface: ?*xdg.Surface = null,
    toplevel: ?*xdg.Toplevel = null,
    decoration: ?*zxdg.ToplevelDecorationV1 = null,
    exported: ?*zxdg.ExportedV2 = null,
    /// The word asked for to say that something waits for the person. Null when none is on its way.
    attention: ?*xdg.ActivationTokenV1 = null,
    /// While the desktop may not go to sleep.
    awake: ?*zwp.IdleInhibitorV1 = null,
    /// The blur of what is behind it.
    effect: ?*ext.BackgroundEffectSurfaceV1 = null,
    /// For the portals, which want to hear the kind of desktop before the name itself.
    name: [name_max]u8 = undefined,
    name_size: u8 = 0,
    /// Instead of the two of a window.
    layer_surface: ?*zwlr.LayerSurfaceV1 = null,
    /// What the app asked for last of it, but its screen, which never changes.
    layer: ?Layer = null,
    frame: ?*wl.Callback = null,
    /// What floats, in surfaces of its own (ADR 0038).
    popups: Popups = .{},
    /// In units of the app.
    size: Size,
    /// The one that it had before it was maximized or took the whole screen.
    size_free: Size = .{ .width = 0, .height = 0 },
    /// What the app said last. Zero is no limit.
    size_min: Size = .{ .width = 0, .height = 0 },
    state: stdx.WindowState = .{},
    /// The screens that some of it is in.
    displays: std.bit_set.IntegerBitSet(stdx.displays_max) = .empty,
    /// A dialog, which has one size.
    is_fixed: bool = false,
    /// Every edge is against something, so none is pulled.
    is_tiled: bool = false,
    /// What the app asked for last.
    wants_maximized: bool = false,
    /// The screen that the app asked for, for when the window takes all of it.
    display: ?stdx.DisplayIndex = null,
    /// What it has to be told again after it was hidden.
    made: Made,
    icon: KeptIcon = .{},
    /// The app hid it.
    is_away: bool = false,
    /// The part of its image that the last frame uses, in pixels.
    part: ?Size = null,
    /// The same for the one before, which is what is seen if the last one gets lost.
    part_before: ?Size = null,
    /// What the app draws by itself, until the compositor is done with it.
    lent: ?LentImage = null,
    /// What the viewport was told last. The compositor keeps it until it hears something else.
    viewport_told: struct { size: ?Size = null, part: ?Size = null } = .{},
    scale_120: u32 = scale_unit,
    /// A configuration that the next commit has to acknowledge.
    serial: ?u32 = null,
    /// What the app knows about its size.
    told: ?Geometry = null,
    /// There was a first frame. Until then the window is not on the screen.
    has_committed: bool = false,
    /// The compositor took the surface away, or the user closed it.
    is_closed: bool = false,

    const Made = struct {
        title: stdx.WindowTitle,
        app_id: [*:0]const u8,
        title_bar: stdx.TitleBarBy,
        /// Of a layer that asked for one screen, which one it was.
        output: ?u8 = null,
    };

    /// In place, because Wayland keeps a pointer to it.
    fn init(surface: *WindowSurface, options: WaylandWindow.Options) !void {
        const owner = surface.owner;
        // Both or none: a scale is useless without a way to say the real size.
        if (owner.viewporter) |viewporter| {
            if (owner.scale_manager) |manager| {
                surface.viewport = try viewporter.getViewport(surface.surface);
                surface.scale = try manager.getFractionalScale(surface.surface);
                surface.scale.?.setListener(*WindowSurface, on_scale, surface);
            }
        }
        surface.display = options.display;
        if (options.layer) |layer| {
            // What reaches from edge to edge is told by the compositor before anything is drawn.
            surface.size = .{
                .width = @max(1, layer.size.width),
                .height = @max(1, layer.size.height),
            };
            var output: ?*wl.Output = null;
            if (layer.output) |wanted| {
                // Their names arrive after being asked for.
                if (owner.display.roundtrip() != .SUCCESS) return error.ConnectionLost;
                output = owner.outputs.find(wanted) orelse return error.OutputMissing;
                surface.made.output = owner.outputs.index_of(output);
            }
            try surface.init_layer(layer, output);
        } else {
            try surface.init_toplevel();
        }
        if (options.backdrop == .blurred) try surface.blur_behind(true);
        if (!options.takes_input) try surface.take_input(false);
    }

    /// What a bar of the desktop does as well as a window. False for the rest.
    fn control_any(surface: *WindowSurface, command: stdx.WindowCommand) bool {
        const owner = surface.owner;
        switch (command) {
            .close => surface.push(.close_requested),
            .take_drop => |kind| {
                if (owner.clipboard) |*clipboard| clipboard.drag.accept(surface.index, kind);
            },
            .stay_awake => |is_on| surface.stay_awake(is_on),
            .takes_input => |is_on| {
                surface.take_input(is_on) catch return true;
                surface.commit_at_rest();
            },
            .size => |size| surface.resize(size),
            // It is seen with the next frame, which has other images. Without the blur, clear.
            .backdrop => |backdrop| surface.blur_behind(backdrop == .blurred) catch {},
            .layer => |change| surface.place_layer(change),
            .ring_bell => if (owner.bell) |bell| bell.ring(surface.surface),
            else => return false,
        }
        return true;
    }

    fn set_icon(surface: *WindowSurface, icon: stdx.WindowIcon) void {
        if (surface.layer != null) return;
        if (!icon.is_right()) return stdx.log.warn("an icon of a wrong size", .{});
        surface.owner.icons.give(surface.toplevel, icon, &surface.icon) catch |failure| {
            return stdx.log.warn("a window stays without its icon: {t}", .{failure});
        };
        surface.commit_at_rest();
    }

    /// The screen that the app chose. Null for the one that the desktop chooses.
    fn chosen_output(surface: *const WindowSurface) ?*wl.Output {
        return surface.owner.outputs.at(surface.display orelse return null);
    }

    /// What was asked for counts from the next commit, and a window at rest has none.
    fn commit_at_rest(surface: *WindowSurface) void {
        if (surface.has_committed) surface.surface.commit();
    }

    fn take_input(surface: *WindowSurface, takes_input: bool) !void {
        if (takes_input) return surface.surface.setInputRegion(null);
        const compositor = surface.owner.compositor orelse return;
        // Nothing is added to it, so nothing is inside.
        const region = try compositor.createRegion();
        defer region.destroy();
        surface.surface.setInputRegion(region);
    }

    /// The compositor learns it from the next frame, which the app draws because its size changed.
    fn resize(surface: *WindowSurface, wanted: Size) void {
        const size: Size = .{
            .width = std.math.clamp(wanted.width, 1, Geometry.side_max),
            .height = std.math.clamp(wanted.height, 1, Geometry.side_max),
        };
        if (surface.layer) |now| {
            // Its edges depend on its size, and a side of zero is from edge to edge.
            var layer = now;
            layer.size = .{
                .width = @min(wanted.width, Geometry.side_max),
                .height = @min(wanted.height, Geometry.side_max),
            };
            return surface.place_layer(layer);
        }
        surface.size_free = size;
        const state = surface.state_now();
        if (state.is_maximized or state.is_full_screen) return;
        if (surface.toplevel == null) {
            // Hidden. It comes back with this one.
            surface.size = size;
            return;
        }
        if (surface.is_fixed or surface.is_tiled) surface.limit(size, size);
        // Hyprland says of all its windows that they are tiled, so nobody here knows which one
        // may change. With both limits alike it changes only that one, and answers with its size.
        if (surface.is_tiled) {
            surface.commit_at_rest();
            if (surface.is_fixed) return;
            surface.limit(surface.size_min, .{ .width = 0, .height = 0 });
            return surface.commit_at_rest();
        }
        surface.size = size;
        _ = surface.tell_geometry();
    }

    fn place_layer(surface: *WindowSurface, layer: Layer) void {
        if (surface.layer == null) return;
        surface.keep_layer(layer);
        change_layer(surface.layer_surface orelse return, layer);
        surface.commit_at_rest();
    }

    /// Nobody keeps the name of the screen once the app returns.
    fn keep_layer(surface: *WindowSurface, layer: Layer) void {
        surface.layer = layer;
        surface.layer.?.output = null;
    }

    /// A length of zero is no limit.
    fn limit(surface: *WindowSurface, least: Size, most: Size) void {
        surface.toplevel.?.setMinSize(whole(least.width), whole(least.height));
        surface.toplevel.?.setMaxSize(whole(most.width), whole(most.height));
    }

    /// Shown with the first frame. A desktop that cannot blur now does it when it can.
    fn blur_behind(surface: *WindowSurface, is_blurred: bool) !void {
        if (!is_blurred) {
            if (surface.effect) |effect| effect.setBlurRegion(null);
            return;
        }
        const effects = surface.owner.effects orelse return;
        const compositor = surface.owner.compositor orelse return;
        // A surface has one at most.
        if (surface.effect == null) {
            surface.effect = try effects.getBackgroundEffect(surface.surface);
        }
        const region = try compositor.createRegion();
        defer region.destroy();
        // The compositor cuts it to the size of the window, which changes.
        const everywhere = std.math.maxInt(i32);
        region.add(0, 0, everywhere, everywhere);
        surface.effect.?.setBlurRegion(region);
    }

    fn init_toplevel(surface: *WindowSurface) !void {
        const wm_base = surface.owner.wm_base orelse return error.XdgShellMissing;
        surface.xdg_surface = try wm_base.getXdgSurface(surface.surface);
        surface.xdg_surface.?.setListener(*WindowSurface, on_xdg_surface, surface);
        surface.toplevel = try surface.xdg_surface.?.getToplevel();
        surface.toplevel.?.setListener(*WindowSurface, on_toplevel, surface);
        surface.toplevel.?.setTitle(surface.made.title.slice());
        surface.toplevel.?.setAppId(surface.made.app_id);
        if (surface.owner.exporter) |exporter| {
            surface.exported = try exporter.exportToplevel(surface.surface);
            surface.exported.?.setListener(*WindowSurface, on_exported, surface);
        }
        const least = surface.size_min;
        if (least.width > 0 or least.height > 0) {
            surface.toplevel.?.setMinSize(whole(least.width), whole(least.height));
        }
        // Without somebody to ask, nobody else draws it.
        surface.state.has_title_bar = false;
        // Some desktops answer that they draw it to whoever asks, also for the one of the app. The
        // protocol leaves it to the app when it does not ask.
        if (surface.made.title_bar == .app) return;
        const manager = surface.owner.decorations orelse return;
        surface.decoration = try manager.getToplevelDecoration(surface.toplevel.?);
        surface.decoration.?.setListener(*WindowSurface, on_decoration, surface);
        surface.decoration.?.setMode(.server_side);
    }

    fn init_layer(surface: *WindowSurface, layer: Layer, output: ?*wl.Output) !void {
        const owner = surface.owner;
        // GNOME does not have it, for example.
        const shell = owner.layer_shell orelse return error.LayerShellMissing;
        surface.layer_surface = try create_layer_surface(shell, surface.surface, output, .{
            .layer = layer,
            .name = surface.made.app_id,
        });
        surface.keep_layer(layer);
        surface.layer_surface.?.setListener(*WindowSurface, on_layer_surface, surface);
    }

    /// What the app says of it, for when it comes back.
    fn note(surface: *WindowSurface, command: stdx.WindowCommand) void {
        switch (command) {
            .title => |title| surface.made.title = .of(title),
            .size_min => |size| if (!surface.is_fixed) {
                surface.size_min = size;
            },
            // How it is, the desktop says, but not of one that is hidden.
            .maximize => |is_on| {
                surface.wants_maximized = is_on;
                if (surface.is_away) surface.state.is_maximized = is_on;
            },
            .full_screen => |is_on| if (surface.is_away) {
                surface.state.is_full_screen = is_on;
            },
            else => {},
        }
    }

    /// Every desktop hides a surface that is not of a window. To minimize it some do nothing.
    fn hide(surface: *WindowSurface) void {
        if (surface.is_away) return;
        surface.is_away = true;
        surface.state.is_hidden = true;
        if (surface.frame) |frame| {
            frame.destroy();
            surface.frame = null;
            // Nobody else would say that the screen is done with it.
            surface.push(.frame_taken);
        }
        // Before its first frame it is not seen, and that one waits.
        if (!surface.has_committed) return;
        surface.popups.close_from(0);
        surface.surface.attach(null, 0, 0);
        surface.surface.commit();
        surface.leave_role();
        surface.has_committed = false;
        surface.serial = null;
        surface.part = null;
        surface.part_before = null;
    }

    fn come_back(surface: *WindowSurface) !void {
        assert(surface.is_away);
        surface.is_away = false;
        surface.state.is_hidden = false;
        // With what it hears next the app draws it, also when it has the size of before.
        surface.told = null;
        if (surface.toplevel != null or surface.layer_surface != null) {
            _ = surface.tell_geometry();
            return;
        }
        if (surface.layer) |layer| {
            const index = surface.made.output;
            const output = if (index) |some| surface.owner.outputs.at(some) else null;
            try surface.init_layer(layer, output);
        } else {
            const was = surface.state_now();
            try surface.init_toplevel();
            if (surface.is_fixed) surface.owner.make_dialog(surface.index, surface.size);
            if (surface.index == .main) surface.owner.adopt_dialogs();
            const toplevel = surface.toplevel.?;
            surface.owner.icons.repeat(toplevel, &surface.icon);
            if (was.is_maximized) toplevel.setMaximized();
            if (was.is_full_screen) toplevel.setFullscreen(surface.chosen_output());
        }
        // The desktop answers with its place, and then it has an image.
        surface.surface.commit();
    }

    /// The surface itself stays, with its size and what the graphics card knows of it.
    fn leave_role(surface: *WindowSurface) void {
        if (surface.layer_surface) |layer_surface| layer_surface.destroy();
        surface.layer_surface = null;
        if (surface.decoration) |decoration| decoration.destroy();
        surface.decoration = null;
        if (surface.exported) |exported| exported.destroy();
        surface.exported = null;
        surface.name_size = 0;
        if (surface.toplevel) |toplevel| toplevel.destroy();
        surface.toplevel = null;
        if (surface.xdg_surface) |xdg_surface| xdg_surface.destroy();
        surface.xdg_surface = null;
    }

    /// The inside goes before the outside.
    fn deinit(surface: *WindowSurface) void {
        if (surface.frame) |frame| frame.destroy();
        surface.popups.deinit();
        if (surface.attention) |token| token.destroy();
        if (surface.awake) |awake| awake.destroy();
        if (surface.effect) |effect| effect.destroy();
        surface.leave_role();
        surface.drop_image();
        surface.icon.deinit();
        if (surface.scale) |scale| scale.destroy();
        if (surface.viewport) |viewport| viewport.destroy();
        surface.surface.destroy();
        surface.* = undefined;
    }

    fn geometry(surface: *const WindowSurface) Geometry {
        const asked: Geometry = .{
            .size = .{
                .width = Geometry.pixels_of(surface.size.width, surface.scale_120),
                .height = Geometry.pixels_of(surface.size.height, surface.scale_120),
            },
            .scale_120 = surface.scale_120,
            .state = surface.state_now(),
        };
        return asked.bounded().?;
    }

    fn state_now(surface: *const WindowSurface) stdx.WindowState {
        var state = surface.state;
        // Hyprland says of all its windows that they are tiled and maximized. There only what was
        // asked for tells them apart, or the app could never ask to maximize one.
        if (surface.is_tiled) state.is_maximized = state.is_maximized and surface.wants_maximized;
        const is_held = state.is_maximized or state.is_full_screen or
            surface.is_tiled or surface.is_fixed;
        state.has_own_edges = surface.toplevel != null and !state.has_title_bar and !is_held;
        return state;
    }

    /// It tells the newest size, which the app may not have taken from the queue yet. Then the
    /// compositor stretches that one frame, and the next one is right.
    ///
    /// The image may be larger than `drawn`, which is what is shown of it, from the first corner.
    fn prepare_commit(surface: *WindowSurface, drawn: Size) !void {
        // About a frame that is replaced the answer would come with the one of the new frame.
        if (surface.frame) |replaced| replaced.destroy();
        surface.frame = null;
        surface.frame = try surface.surface.frame();
        surface.frame.?.setListener(*WindowSurface, on_frame, surface);
        surface.place_image(drawn);
    }

    fn place_image(surface: *WindowSurface, drawn: Size) void {
        surface.has_committed = true;
        if (surface.serial) |serial| surface.acknowledge(serial);
        if (surface.viewport) |viewport| {
            const size = surface.size;
            if (!std.meta.eql(surface.viewport_told.size, size)) {
                viewport.setDestination(@intCast(size.width), @intCast(size.height));
                surface.viewport_told.size = size;
            }
            surface.show_part(viewport, drawn);
        }
        surface.part_before = surface.part;
        surface.part = drawn;
    }

    fn drop_image(surface: *WindowSurface) void {
        if (surface.lent) |*image| image.deinit();
        surface.lent = null;
    }

    fn on_image_released(_: *wl.Buffer, event: wl.Buffer.Event, surface: *WindowSurface) void {
        switch (event) {
            .release => surface.drop_image(),
        }
    }

    fn show_part(surface: *WindowSurface, viewport: *wp.Viewport, part: Size) void {
        if (std.meta.eql(surface.viewport_told.part, part)) return;
        const width: wl.Fixed = .fromInt(@intCast(part.width));
        const height: wl.Fixed = .fromInt(@intCast(part.height));
        viewport.setSource(.fromInt(0), .fromInt(0), width, height);
        surface.viewport_told.part = part;
    }

    fn commit(surface: *WindowSurface) void {
        // Nobody knows which of the two images the compositor has now, and to ask for more than
        // there is would end the connection. This much is in both.
        if (surface.viewport) |viewport| if (surface.part_before) |before| {
            const part = &surface.part.?;
            part.width = @min(part.width, before.width);
            part.height = @min(part.height, before.height);
            surface.show_part(viewport, part.*);
        };
        surface.surface.commit();
    }

    fn push(surface: *WindowSurface, event: Event) void {
        surface.owner.queue.push_in(now_ns(), surface.index, event);
    }

    fn on_scale(
        _: *wp.FractionalScaleV1,
        event: wp.FractionalScaleV1.Event,
        surface: *WindowSurface,
    ) void {
        switch (event) {
            .preferred_scale => |preferred| {
                // The last good one stays.
                if (preferred.scale == 0) return;
                surface.scale_120 = preferred.scale;
                _ = surface.tell_geometry();
            },
        }
    }

    /// It may be in several screens at the same time. The one that it came to last counts, and when
    /// it leaves that one, another that it is still in.
    fn on_surface(_: *wl.Surface, event: wl.Surface.Event, surface: *WindowSurface) void {
        const outputs = &surface.owner.outputs;
        switch (event) {
            .enter => |entered| {
                const index = outputs.index_of(entered.output) orelse return;
                surface.displays.set(index);
                surface.state.display = index;
            },
            // One that is gone has no number any more, and was left when it went.
            .leave => |left| {
                return surface.leave_display(outputs.index_of(left.output) orelse return);
            },
        }
        // Before the first configuration there is no size to tell.
        if (surface.told != null) _ = surface.tell_geometry();
    }

    fn leave_display(surface: *WindowSurface, index: stdx.DisplayIndex) void {
        surface.displays.unset(index);
        if (surface.state.display != index) return;
        surface.state.display = if (surface.displays.findFirstSet()) |other|
            @intCast(other)
        else
            null;
        if (surface.told != null) _ = surface.tell_geometry();
    }

    fn on_xdg_surface(_: *xdg.Surface, event: xdg.Surface.Event, surface: *WindowSurface) void {
        switch (event) {
            .configure => |configure| surface.configured(configure.serial),
        }
    }

    /// Compositors also send a configuration when the window loses the focus or is hidden. Then
    /// there is nothing to draw, so the answer cannot wait for a commit.
    fn configured(surface: *WindowSurface, serial: u32) void {
        const needs_frame = surface.serial != null or !surface.has_committed;
        surface.serial = serial;
        const is_news = surface.tell_geometry();
        if (is_news or needs_frame) return;
        surface.acknowledge(serial);
        surface.commit_at_rest();
    }

    /// Everything up to this configuration is known.
    fn acknowledge(surface: *WindowSurface, serial: u32) void {
        if (surface.layer_surface) |layer_surface| {
            layer_surface.ackConfigure(serial);
        } else {
            surface.xdg_surface.?.ackConfigure(serial);
        }
        surface.serial = null;
    }

    /// False when the app already knows it.
    fn tell_geometry(surface: *WindowSurface) bool {
        const now = surface.geometry();
        if (surface.told) |told| if (std.meta.eql(told, now)) return false;
        surface.told = now;
        surface.push(.{ .geometry = now });
        return true;
    }

    /// Takes effect with the `configure` of the surface, which always follows.
    fn on_toplevel(_: *xdg.Toplevel, event: xdg.Toplevel.Event, surface: *WindowSurface) void {
        switch (event) {
            .configure => |configure| {
                const state = &surface.state;
                const was_large = state.is_maximized or state.is_full_screen;
                state.is_maximized = false;
                state.is_full_screen = false;
                state.is_hidden = false;
                var tiled_edges: u32 = 0;
                for (configure.states.slice(xdg.Toplevel.State)) |each| switch (each) {
                    .maximized => state.is_maximized = true,
                    .fullscreen => state.is_full_screen = true,
                    .suspended => state.is_hidden = true,
                    .tiled_left, .tiled_right, .tiled_top, .tiled_bottom => tiled_edges += 1,
                    else => {},
                };
                surface.is_tiled = tiled_edges == 4;
                const is_large = state.is_maximized or state.is_full_screen;
                // Zero means that the app chooses: the size of before, if it was larger than that.
                if (was_large and !is_large) surface.size = surface.size_free;
                if (configure.width > 0) surface.size.width = @intCast(configure.width);
                if (configure.height > 0) surface.size.height = @intCast(configure.height);
                if (!is_large) surface.size_free = surface.size;
            },
            .close => surface.mark_closed(),
            // The app chooses its own size, and shows what it wants of a title bar.
            .configure_bounds, .wm_capabilities => {},
        }
    }

    fn on_exported(
        _: *zxdg.ExportedV2,
        event: zxdg.ExportedV2.Event,
        surface: *WindowSurface,
    ) void {
        const handle = std.mem.span(event.handle.handle);
        const written = std.fmt.bufPrint(&surface.name, "wayland:{s}", .{handle}) catch return;
        surface.name_size = @intCast(written.len);
    }

    fn stay_awake(surface: *WindowSurface, is_on: bool) void {
        if (is_on == (surface.awake != null)) return;
        if (surface.awake) |awake| {
            awake.destroy();
            surface.awake = null;
            return;
        }
        const waking = surface.owner.waking orelse return;
        // Without room for the object the desktop sleeps when it wants, and the app goes on.
        surface.awake = waking.createInhibitor(surface.surface) catch return;
    }

    /// A word that nobody pressed for does not raise the window, and a compositor marks it instead.
    fn ask_attention(surface: *WindowSurface) void {
        const activation = surface.owner.activation orelse return;
        if (surface.attention != null) return;
        // Without room for the object nothing is marked, and the app goes on.
        const token = activation.getActivationToken() catch return;
        surface.attention = token;
        token.setListener(*WindowSurface, on_attention, surface);
        token.setSurface(surface.surface);
        token.commit();
    }

    fn on_attention(
        token: *xdg.ActivationTokenV1,
        event: xdg.ActivationTokenV1.Event,
        surface: *WindowSurface,
    ) void {
        if (surface.owner.activation) |activation| {
            activation.activate(event.done.token, surface.surface);
        }
        token.destroy();
        surface.attention = null;
    }

    /// Takes effect with the `configure` of the surface too.
    fn on_decoration(
        _: *zxdg.ToplevelDecorationV1,
        event: zxdg.ToplevelDecorationV1.Event,
        surface: *WindowSurface,
    ) void {
        switch (event) {
            .configure => |configure| {
                surface.state.has_title_bar = configure.mode == .server_side;
            },
        }
    }

    fn on_layer_surface(
        _: *zwlr.LayerSurfaceV1,
        event: zwlr.LayerSurfaceV1.Event,
        surface: *WindowSurface,
    ) void {
        switch (event) {
            .configure => |configure| {
                // Zero means that the app chooses, and the last size is as good as any.
                const size = &surface.size;
                if (configure.width > 0) size.width = @min(configure.width, Geometry.side_max);
                if (configure.height > 0) size.height = @min(configure.height, Geometry.side_max);
                surface.configured(configure.serial);
            },
            // Its screen is gone, or the compositor wants the place back.
            .closed => surface.mark_closed(),
        }
    }

    fn mark_closed(surface: *WindowSurface) void {
        surface.is_closed = true;
        surface.push(.close_requested);
    }

    fn on_frame(callback: *wl.Callback, event: wl.Callback.Event, surface: *WindowSurface) void {
        switch (event) {
            .done => {},
        }
        assert(surface.frame == callback);
        callback.destroy();
        surface.frame = null;
        surface.push(.frame_taken);
    }
};

fn wayland_edge(edge: stdx.WindowEdge) xdg.Toplevel.ResizeEdge {
    return switch (edge) {
        inline else => |each| @field(xdg.Toplevel.ResizeEdge, @tagName(each)),
    };
}

/// An app may ask for more than any screen has.
fn whole(length: u32) i32 {
    return @intCast(@min(length, Geometry.side_max));
}
