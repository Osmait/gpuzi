//! An app made of entities: joins the store, the retained tree and the loop.
//!
//! A click is resolved against the frame that the user is looking at, which is the last one that
//! the compositor took (A3). What its handler changes is described again in the next frame, and
//! when nothing changed there is no frame (A4).

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const platform = @import("platform");
const elements = @import("elements");
const AppFonts = @import("app_fonts.zig").AppFonts;
const FontOptions = @import("app_fonts.zig").Options;
const ink = @import("ink.zig");
const loop_zig = @import("loop.zig");
const Images = @import("images.zig").Images;
const InputEvent = loop_zig.InputEvent;
const Reaction = loop_zig.Reaction;
const View = loop_zig.View;
const Wish = loop_zig.Wish;
const assert = stdx.assert;

pub const Ui = struct {
    store: core.Store,
    frame: core.Frame,
    /// Null in an app that writes nothing.
    fonts: ?*AppFonts,
    images: Images,
    shortcuts: []const core.Shortcut,
    on_refusal: *const fn (core.FrameRefusal) void,
    /// Given to the compositor, which has not taken it yet.
    on_its_way: ?core.FrameNumber = null,
    /// What the app hears besides its window. Its functions open and close the channels here.
    sources: platform.Sources,
    /// Who hears each channel and the time of day.
    listeners: [platform.channels_max]?core.Handler = @splat(null),
    time_listener: ?core.Handler = null,
    /// What the button went down on. Letting it go somewhere else is not a click.
    pressed: ?core.Handler = null,
    /// The text where the button went down, while it is held.
    pointing: ?core.ElementId = null,
    /// What hears the pointer while the button is held, such as a slider.
    dragging: ?core.ElementId = null,
    /// Where the floats of the last scene are in what it drew, for the popups (ADR 0038).
    float_ranges: [platform.popups_max]loop_zig.Float = undefined,
    float_count: u32 = 0,
    last_press: LastPress = .{},
    clipboard: ?platform.Clipboard = null,

    pub const Options = struct {
        /// Every type of entity with how many may live at the same time.
        entities: []const core.Kind,
        /// How many entities there may be comes from the list above.
        limits: core.FrameLimits = .{},
        /// Null for an app without texts, which then starts faster.
        fonts: ?FontOptions = .{},
        /// How many images, and how large, `load_image` may keep. None by default.
        images: Images.Limits = .{},
        /// The time of day and other programs, for an app that asks for them.
        sources: platform.Sources.Options = .{},
        /// From `core.shortcuts`. When several have the same keys, the first one that somebody
        /// answers.
        shortcuts: []const core.Shortcut = &.{},
        /// Called when a change does not fit. The window stays as it was.
        on_refusal: *const fn (core.FrameRefusal) void = &complain,
    };

    pub const Error = AppFonts.Error || platform.Sources.Error;

    /// To tell two presses that are one gesture.
    const LastPress = struct {
        time_ns: u64 = 0,
        x: f32 = 0,
        y: f32 = 0,
        count: u32 = 0,
    };

    /// Reserves everything. Nothing is reserved later.
    pub fn init(allocator: std.mem.Allocator, options: Options) Error!Ui {
        var store: core.Store = try .init(allocator, options.entities);
        errdefer store.deinit(allocator);
        var limits = options.limits;
        limits.entities = 0;
        for (options.entities) |kind| limits.entities += kind.entities_max;
        // The window says its size before the first frame.
        var frame: core.Frame = try .init(allocator, limits, .{ .width = 0, .height = 0 });
        errdefer frame.deinit(allocator);
        var sources: platform.Sources = try .init(allocator, options.sources);
        errdefer sources.deinit(allocator);
        var images: Images = try .init(allocator, options.images);
        errdefer images.deinit(allocator);
        const fonts = if (options.fonts) |wanted| try create_fonts(allocator, wanted) else null;
        if (fonts) |some| frame.text_maker = some.text_maker();
        return .{
            .store = store,
            .frame = frame,
            .fonts = fonts,
            .images = images,
            .sources = sources,
            .shortcuts = options.shortcuts,
            .on_refusal = options.on_refusal,
        };
    }

    fn create_fonts(allocator: std.mem.Allocator, options: FontOptions) Error!*AppFonts {
        const fonts = try allocator.create(AppFonts);
        errdefer allocator.destroy(fonts);
        try fonts.init(allocator, options);
        return fonts;
    }

    pub fn deinit(ui: *Ui, allocator: std.mem.Allocator) void {
        ui.frame.deinit(allocator);
        ui.images.deinit(allocator);
        if (ui.fonts) |fonts| {
            fonts.deinit(allocator);
            allocator.destroy(fonts);
        }
        ui.store.deinit(allocator);
        // Last, because the data of an entity may know it.
        ui.sources.deinit(allocator);
        ui.* = undefined;
    }

    /// Keeps the image of a PNG file, for `Element.image`, until the app ends. The file may come
    /// from anywhere: a wrong one is an error.
    pub fn load_image(ui: *Ui, png_bytes: []const u8) Images.Error!core.Image {
        return ui.images.load_png(png_bytes);
    }

    /// Fills the window with this entity.
    pub fn show(ui: *Ui, root: anytype) void {
        ui.frame.set_root(root.view());
    }

    /// The public function `name` of `entity` hears what arrives from this channel, as
    /// `fn (*T, *Context(T), Arrival) void`. The line is in `context.told()`.
    pub fn listen(
        ui: *Ui,
        channel: u8,
        entity: anytype,
        comptime name: @EnumLiteral(),
    ) void {
        assert(channel < ui.sources.channels.count);
        ui.listeners[channel] = entity.on_with(name, platform.Arrival.line);
    }

    /// The public function `name` of `entity` is told when the minute changes, and once at the
    /// start, as `fn (*T, *Context(T), u64) void`. The number is the seconds since 1970 where the
    /// user is.
    pub fn tell_time(ui: *Ui, entity: anytype, comptime name: @EnumLiteral()) void {
        assert(ui.sources.tells_time);
        ui.time_listener = entity.on_with(name, @as(u64, 0));
    }

    /// For `App.run`. The interface must not move meanwhile.
    pub fn view(ui: *Ui) View {
        return .{
            .context = ui,
            .draw = &draw,
            .input = &receive,
            .sources = &ui.sources,
            .message = &hear_message,
            .time_of_day = &hear_time,
            .timers = .{ .deadline = &deadline, .pass = &pass_time },
            .clipboard = &hear_clipboard,
            .start = &start,
            .outcome = &hear,
            .is_private = &is_private,
            .composed = &hear_composed,
            .writing = &writing,
            .pointer_shape = &pointer_shape,
            .floats = &floats,
        };
    }

    fn floats(context: *anyopaque, written: *[platform.popups_max]loop_zig.Float) u32 {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        for (ui.float_ranges[0..ui.float_count], written[0..ui.float_count]) |range, *float| {
            float.* = range;
        }
        return ui.float_count;
    }

    fn pointer_shape(context: *anyopaque) stdx.PointerShape {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.frame.pointer_shape();
    }

    fn is_private(context: *anyopaque) bool {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        return ui.frame.is_focus_private();
    }

    fn hear_composed(context: *anyopaque, composed: stdx.Composed) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.frame.show_composition(composed);
        return ui.look();
    }

    fn writing(context: *anyopaque) ?platform.Writing {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const place = ui.frame.writing_place() orelse return null;
        return .{
            .session = ui.frame.composition.session,
            .is_private = ui.frame.is_focus_private(),
            .place = .{
                .x = whole(@floor(place.x)),
                .y = whole(@floor(place.y)),
                .width = whole(@ceil(place.width)),
                .height = whole(@ceil(place.height)),
            },
        };
    }

    fn draw(
        context: *anyopaque,
        drawn: loop_zig.Frame,
        target: *scene.Scene,
    ) error{SceneFull}!Wish {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const scale = scale_of(drawn.geometry);
        ui.frame.pixels_per_unit = scale;
        ui.frame.resize(.{
            .width = @as(f32, @floatFromInt(drawn.geometry.size.width)) / scale,
            .height = @as(f32, @floatFromInt(drawn.geometry.size.height)) / scale,
        });
        ui.store.wake_moving();
        ui.take_marks();
        var result = ui.frame.build(ui.store.source());
        if (result == .refused) {
            ui.on_refusal(result.refused);
            // A frame that was lost before may still be owed.
            result = ui.frame.build(ui.store.source());
        }
        switch (result) {
            .prepared => |number| {
                assert(ui.on_its_way == null);
                ui.frame.submit(number);
                ui.on_its_way = number;
            },
            // The window needs its content again, for example after losing the graphics device.
            .nothing => {},
            .refused => unreachable,
        }
        const items = ui.frame.scene.items();
        // In pieces, because letters that are not there yet are left out: each float starts where
        // the target is when its piece starts.
        const floats_in_scene = ui.frame.floats_in_scene();
        ui.float_count = @intCast(floats_in_scene.len);
        var is_late = false;
        // The first piece is the window, and each one after it a float.
        var piece_start: u32 = 0;
        for (0..floats_in_scene.len + 1) |index| {
            const end: u32 = if (index < floats_in_scene.len)
                floats_in_scene[index].first
            else
                @intCast(items.len);
            assert(piece_start <= end);
            const first = target.count;
            is_late = try ui.paint(drawn, items[piece_start..end], scale, target) or is_late;
            piece_start = end;
            if (index == 0) continue;
            const box = floats_in_scene[index - 1].box;
            ui.float_ranges[index - 1] = .{
                .box = .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height },
                .first = first,
                .count = target.count - first,
            };
        }
        // Soon, the letters that did not arrive will be there. What moves wants the next frame.
        const wants_more = is_late or ui.frame.has_changed or ui.store.moving_count > 0;
        return if (wants_more) .animate else .rest;
    }

    /// Returns whether letters or images are missing.
    fn paint(
        ui: *Ui,
        drawn: loop_zig.Frame,
        items: []const scene.Primitive,
        scale: f32,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        if (ui.fonts == null and ui.images.count == 0) {
            try target.add_scaled(items, scale);
            return false;
        }
        return ink.paint(.{
            .fonts = if (ui.fonts) |fonts| &fonts.composer.fonts else null,
            .images = &ui.images,
        }, drawn.glyphs, items, scale, target);
    }

    fn take_marks(ui: *Ui) void {
        var views = ui.store.dirty_views();
        while (views.next()) |marked| {
            ui.frame.mark(marked);
            // Also when it is not open: whoever opens it will ask for its content anyway.
            const was_marked = ui.store.take_dirty(marked);
            assert(was_marked);
        }
    }

    /// The interface stays in its place from here on, so others may point to it.
    fn start(context: *anyopaque, clipboard: platform.Clipboard) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.clipboard = clipboard;
        ui.store.clipboard = .{ .context = ui, .copy = &copy, .ask = &ask };
    }

    fn copy(context: *anyopaque, bytes: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // It may be a password, so the message says nothing of it.
        ui.clipboard.?.write(.clipboard, bytes) catch |failure| {
            std.log.warn("nothing was copied: {t}", .{failure});
        };
    }

    fn ask(context: *anyopaque) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // If another answer is on its way, it is the one that will be pasted.
        _ = ui.clipboard.?.read(.clipboard);
    }

    fn hear_clipboard(context: *anyopaque, answer: platform.ClipboardAnswer) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        switch (answer.result) {
            .text => |bytes| ui.store.paste(bytes),
            // There is nothing to paste, whatever the reason.
            else => ui.store.paste_listener = null,
        }
        return ui.look();
    }

    fn hear(context: *anyopaque, outcome: loop_zig.Outcome) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        // Drawn with nothing new, so what it shows has a number already.
        const number = ui.on_its_way orelse return .same;
        ui.on_its_way = null;
        const is_known = switch (outcome) {
            .taken => ui.frame.present(number),
            .lost, .replaced => ui.frame.discard(number),
        };
        assert(is_known);
        // The focus may be somewhere else now.
        return ui.look();
    }

    /// After something ran. Whether the window has to change.
    fn look(ui: *Ui) Reaction {
        if (ui.store.take_focus_wish()) |id| ui.frame.ask_focus(id);
        if (ui.store.take_reveal_wish()) |wish| ui.frame.reveal_row(wish);
        if (ui.store.take_row_move()) |wish| ui.move_rows(wish);
        ui.take_marks();
        return if (ui.frame.has_changed) .changed else .same;
    }

    /// Keys may come faster than frames. Then what the app has now is laid out first, in a frame
    /// that nobody sees, and the next one shows it.
    fn move_rows(ui: *Ui, wish: core.RowMove) void {
        const handler = ui.frame.move_rows(wish) catch laid_out: {
            ui.take_marks();
            switch (ui.frame.build(ui.store.source())) {
                .prepared => |number| assert(ui.frame.discard(number)),
                .nothing => {},
                .refused => |refusal| return ui.on_refusal(refusal),
            }
            // Not even now: it shows something else, such as what an input method composes.
            break :laid_out ui.frame.move_rows(wish) catch null;
        };
        if (handler) |found| _ = ui.store.dispatch(found);
    }

    fn deadline(context: *anyopaque) ?u64 {
        const ui: *const Ui = @ptrCast(@alignCast(context));
        return ui.store.timers.deadline();
    }

    fn pass_time(context: *anyopaque, time_ns: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return if (ui.store.pass_time(time_ns)) ui.look() else .same;
    }

    fn hear_message(context: *anyopaque, message: platform.Message) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.sources.channels.hear(message)) return .same;
        var listener = ui.listeners[message.channel] orelse return .same;
        listener.argument = @backingInt(message.what);
        // What cannot run is counted there.
        _ = ui.store.dispatch_told(listener, message.bytes);
        return ui.look();
    }

    fn hear_time(context: *anyopaque, seconds: u64) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        var listener = ui.time_listener orelse return .same;
        listener.argument = seconds;
        _ = ui.store.dispatch(listener);
        return ui.look();
    }

    fn receive(context: *anyopaque, event: InputEvent) Reaction {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.frame.hover(if (event.state.pointer) |at| .{ .x = at.x, .y = at.y } else null);
        switch (event.input) {
            // A press outside of what floats only closes it, with any button.
            .button_pressed => |button| if (!ui.close_floats(event.state) and button == .left) {
                ui.pressed = ui.handler_at(event.state);
                if (event.state.pointer) |point| {
                    ui.frame.press_focus(point.x, point.y);
                    ui.press_text(point, event);
                    // Text that is pointed at is not dragged as well.
                    ui.dragging = null;
                    if (ui.pointing == null) ui.dragging = ui.frame.dragged_at(point.x, point.y);
                    ui.drag(point, .press);
                }
            },
            .button_released => |button| if (button == .left) {
                ui.pointing = null;
                if (event.state.pointer) |point| ui.drag(point, .release);
                ui.dragging = null;
                ui.release(event.state);
            },
            .pointer_moved => |point| {
                if (ui.pointing) |id| {
                    ui.point_text(id, point, .{ .offset = 0, .what = .drag, .extends = true });
                }
                ui.drag(point, .drag);
            },
            // What was held is cancelled, not finished.
            .pointer_left, .reset => {
                ui.pressed = null;
                ui.pointing = null;
                ui.dragging = null;
                if (event.input == .reset) ui.frame.end_composition();
            },
            .focus_lost => {
                ui.frame.end_composition();
                // As a press in another app: what floats closes.
                const every = ui.frame.every_float();
                for (every.handlers[0..every.count]) |handler| _ = ui.store.dispatch(handler);
            },
            .text_written => |text| _ = ui.write(text.slice()),
            .key_pressed, .key_repeated => |press| ui.press_key(press),
            .scrolled => |distance| if (event.state.pointer) |point| {
                ui.frame.scroll(point.x, point.y, distance.y);
            },
            else => {},
        }
        return ui.look();
    }

    /// Shortcuts go first, then what every window does, and what is left is writing (ADR 0020).
    fn press_key(ui: *Ui, press: platform.KeyPress) void {
        if (press.stroke) |stroke| {
            // The app may give other keys to the fields, or use theirs for something else.
            const lists = [_][]const core.Shortcut{
                ui.shortcuts,
                elements.text_shortcuts,
                elements.area_shortcuts,
                elements.control_shortcuts,
            };
            for (lists) |list| {
                if (ui.try_shortcuts(list, stroke)) return;
            }
            if (stroke.symbol == .tab) {
                const modifiers = stroke.modifiers;
                if (std.meta.eql(modifiers, .{})) return ui.frame.move_focus(.forward);
                if (std.meta.eql(modifiers, .{ .shift = true })) {
                    return ui.frame.move_focus(.backward);
                }
            }
        }
        if (ui.write(press.text.slice())) return;
        const stroke = press.stroke orelse return;
        // As a click on what has the focus. If it writes, these are letters like any other.
        const space: stdx.Symbol = .of(' ');
        const is_press = stroke.symbol == .enter or stroke.symbol == space;
        if (!is_press or !std.meta.eql(stroke.modifiers, .{})) return;
        if (ui.frame.click_focus()) |handler| _ = ui.store.dispatch(handler);
    }

    /// False when nobody answers.
    fn try_shortcuts(ui: *Ui, list: []const core.Shortcut, stroke: stdx.Stroke) bool {
        for (list) |shortcut| {
            if (!std.meta.eql(shortcut.stroke, stroke)) continue;
            const handler = ui.frame.answer(shortcut.action) orelse continue;
            _ = ui.store.dispatch(handler);
            return true;
        }
        return false;
    }

    /// False when nobody writes.
    fn write(ui: *Ui, text: []const u8) bool {
        var rest = text;
        while (rest.len > 0) {
            const size = core.Typed.fitting(rest);
            const handler = ui.frame.write(.of(rest[0..size])) orelse return false;
            _ = ui.store.dispatch(handler);
            rest = rest[size..];
        }
        return text.len > 0;
    }

    /// Two presses in the same place are a double one, and a third one a triple one.
    fn press_text(ui: *Ui, point: platform.Point, event: InputEvent) void {
        const between_ns = 400 * std.time.ns_per_ms;
        const last = &ui.last_press;
        const is_same = event.time_ns - last.time_ns <= between_ns and
            @abs(point.x - last.x) <= 4 and @abs(point.y - last.y) <= 4;
        const count = if (is_same) last.count % 3 + 1 else 1;
        last.* = .{ .time_ns = event.time_ns, .x = point.x, .y = point.y, .count = count };
        ui.pointing = ui.frame.pointed_at(point.x, point.y);
        const id = ui.pointing orelse return;
        // The caret goes somewhere else.
        ui.frame.end_composition();
        ui.point_text(id, point, .{
            .offset = 0,
            .what = switch (count) {
                1 => .press,
                2 => .double_press,
                else => .triple_press,
            },
            .extends = event.state.holds_shift(),
        });
    }

    fn point_text(
        ui: *Ui,
        id: core.ElementId,
        point: platform.Point,
        given: core.Pointed,
    ) void {
        const found = ui.frame.point(id, point.x, point.y) orelse return;
        var pointed = given;
        pointed.offset = found.offset;
        var handler = found.handler;
        handler.argument = @bitCast(pointed);
        _ = ui.store.dispatch(handler);
    }

    /// Whether the press was outside of the views that float, which were told.
    fn close_floats(ui: *Ui, state: *const platform.InputState) bool {
        const point = state.pointer orelse return false;
        const outside = ui.frame.outside_floats(point.x, point.y);
        for (outside.handlers[0..outside.count]) |handler| _ = ui.store.dispatch(handler);
        return outside.count > 0;
    }

    fn drag(ui: *Ui, point: platform.Point, what: core.Dragged.What) void {
        const id = ui.dragging orelse return;
        const handler = ui.frame.drag(id, point.x, point.y, what) orelse return;
        _ = ui.store.dispatch(handler);
    }

    fn release(ui: *Ui, state: *const platform.InputState) void {
        const pressed = ui.pressed orelse return;
        ui.pressed = null;
        const under = ui.handler_at(state) orelse return;
        if (!std.meta.eql(pressed, under)) return;
        // What cannot run is counted there, and the window will show why soon.
        _ = ui.store.dispatch(pressed);
    }

    fn handler_at(ui: *const Ui, state: *const platform.InputState) ?core.Handler {
        const point = state.pointer orelse return null;
        return ui.frame.resolve(point.x, point.y);
    }
};

/// Far away is as good as outside of the window.
fn whole(length: f32) i32 {
    return @intFromFloat(std.math.clamp(length, -platform.coordinate_max, platform.coordinate_max));
}

/// Units of the app to pixels of the screen.
fn scale_of(geometry: platform.Geometry) f32 {
    assert(geometry.scale_120 > 0);
    return @as(f32, @floatFromInt(geometry.scale_120)) / 120;
}

/// Says what is wrong. While developing it also stops, because a limit or the app has to change.
fn complain(refusal: core.FrameRefusal) void {
    const view = refusal.view.index;
    switch (refusal.cause) {
        .full => |full| report(
            "view {d} does not fit: it needs {d} {t} and there are {d}",
            .{ view, full.requested, full.pool, full.capacity },
        ),
        .wrong_number => report("view {d} has a size or a place that makes no sense", .{view}),
    }
}

fn report(comptime format: []const u8, values: anytype) void {
    if (builtin.mode == .debug) std.debug.panic(format, values);
    std.log.warn(format ++ ". The window stays as it was", values);
}
