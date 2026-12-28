//! What is dragged over the windows of the app, and out of them, through a Wayland compositor (ADR
//! 0057). It is offered as what is copied is, and arrives through a pipe too.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Clipboard = @import("clipboard.zig").Clipboard;
const DropNews = @import("drop.zig").DropNews;
const Said = @import("drop.zig").Said;
const Point = @import("input.zig").Point;
const PollList = @import("poll_list.zig").PollList;
const Over = @import("popups.zig").Over;
const Reading = @import("text_transfer.zig").Reading;
const WaylandClipboard = @import("wayland_clipboard.zig").WaylandClipboard;
const files_name = @import("drop.zig").files_name;
const kind_of = @import("wayland_clipboard.zig").kind_of;
const now_ns = @import("clock.zig").now_ns;
const pack = @import("drop.zig").pack;
const paths_of_list = @import("drop.zig").paths_of_list;
const text_names = @import("clipboard.zig").text_names;
const wl = wayland.client.wl;

const Exchange = @import("wayland_clipboard.zig").Exchange;
const WindowIndex = stdx.WindowIndex;
const Offered = Exchange(@import("wayland_clipboard.zig").CopiedProtocol).Offered;

/// Since this version who gives and who takes agree on whether it is copied or moved.
const actions_since = 3;

pub const WaylandDrag = struct {
    clipboard: *WaylandClipboard,
    /// Over a window of the app.
    coming: ?Coming = null,
    said: Said = .{},
    /// It was let go, and the other program is giving it.
    reading: ?Arriving = null,
    /// What others may take of the last thing that was dragged out of here.
    source: ?*wl.DataSource = null,
    own: struct { kind: stdx.DropKind, bytes: []const u8 } = .{ .kind = .text, .bytes = "" },

    const Coming = struct {
        offer: Offered,
        serial: u32,
        window: WindowIndex,
        over: Over,
        at: Point,
        /// What the app takes where it is now.
        accepted: ?stdx.DropKind = null,
    };

    const Arriving = struct {
        offer: *wl.DataOffer,
        window: WindowIndex,
        at: Point,
        kind: stdx.DropKind,
        text: Reading,
        place: PollList.Place = undefined,
    };

    pub fn deinit(drag: *WaylandDrag) void {
        if (drag.coming) |coming| coming.offer.object.destroy();
        if (drag.reading) |*reading| {
            reading.text.close();
            reading.offer.destroy();
        }
        if (drag.source) |source| source.destroy();
        drag.* = undefined;
    }

    /// `arriving` is what was just introduced, and it is taken when it is for this.
    pub fn hear(drag: *WaylandDrag, event: wl.DataDevice.Event, arriving: *?Offered) void {
        switch (event) {
            .enter => |enter| {
                drag.forget();
                const offer = arriving.* orelse return;
                if (offer.object != enter.id) return;
                arriving.* = null;
                const over: Over = .of(drag.clipboard.seat.pointer.shows, enter.surface);
                drag.coming = .{
                    .offer = offer,
                    .serial = enter.serial,
                    .window = over.window,
                    .over = over,
                    .at = undefined,
                };
                // When it left and came back in one turn, the app hears nothing of it, and each
                // offer has to be accepted.
                if (drag.said.kind) |kind| drag.accept(drag.said.window, kind);
                drag.move(enter.x, enter.y);
            },
            .motion => |motion| drag.move(motion.x, motion.y),
            .leave => if (drag.coming) |coming| {
                drag.forget();
                drag.push(coming.window, .left);
            },
            .drop => drag.take(),
            .data_offer, .selection => {},
        }
    }

    /// It closed. What comes for it is not of the next one with its number.
    pub fn forget_window(drag: *WaylandDrag, window: WindowIndex) void {
        drag.said.forget(window);
        if (drag.coming) |coming| if (coming.window == window) drag.forget();
        const reading = &(drag.reading orelse return);
        if (reading.window != window) return;
        reading.text.close();
        reading.offer.destroy();
        drag.reading = null;
    }

    fn forget(drag: *WaylandDrag) void {
        if (drag.coming) |coming| coming.offer.object.destroy();
        drag.coming = null;
    }

    fn move(drag: *WaylandDrag, x: wl.Fixed, y: wl.Fixed) void {
        const coming = &(drag.coming orelse return);
        coming.over.follow(drag.clipboard.seat.pointer.shows);
        coming.at = .{
            .x = coming.over.start.x + @as(f32, @floatCast(x.toDouble())),
            .y = coming.over.start.y + @as(f32, @floatCast(y.toDouble())),
        };
        const kinds: stdx.DropKinds = .{
            .files = coming.offer.files != null,
            .text = coming.offer.text != null,
        };
        drag.push(coming.window, .{ .over = .{ .at = coming.at, .kinds = kinds } });
    }

    /// What the app takes where it is now. The other program shows it.
    pub fn accept(drag: *WaylandDrag, window: WindowIndex, kind: ?stdx.DropKind) void {
        drag.said = .{ .window = window, .kind = kind };
        const coming = &(drag.coming orelse return);
        if (coming.window != window) return;
        coming.accepted = kind;
        const object = coming.offer.object;
        const name = if (kind) |some| name_of(&coming.offer, some) else null;
        object.accept(coming.serial, if (name) |some| some.ptr else null);
        if (object.getVersion() < actions_since) return;
        const actions: wl.DataDeviceManager.DndAction = .{ .copy = name != null };
        object.setActions(actions, actions);
    }

    /// It was let go. What it is comes later.
    fn take(drag: *WaylandDrag) void {
        const coming = drag.coming orelse return;
        drag.coming = null;
        if (drag.start_reading(&coming)) return;
        coming.offer.object.destroy();
        drag.push(coming.window, .left);
    }

    fn start_reading(drag: *WaylandDrag, coming: *const Coming) bool {
        const kind = coming.accepted orelse return false;
        const name = name_of(&coming.offer, kind) orelse return false;
        // The last one still has the memory.
        if (drag.reading != null or drag.clipboard.queue.has_dropped()) return false;
        var ends: [2]std.c.fd_t = undefined;
        if (std.c.pipe2(&ends, .{ .CLOEXEC = true }) != 0) return false;
        // The request takes a copy. With this one open, the end would never come.
        defer _ = std.c.close(ends[1]);
        const room = drag.clipboard.memory.dropped;
        const reading = Reading.start(ends[0], room, now_ns()) orelse return false;
        const object = coming.offer.object;
        object.receive(name, ends[1]);
        drag.reading = .{
            .offer = object,
            .window = coming.window,
            .at = coming.at,
            .kind = kind,
            .text = reading,
        };
        return true;
    }

    pub fn prepare_wait(drag: *WaylandDrag, list: *PollList) void {
        const reading = &(drag.reading orelse return);
        reading.place = list.add(reading.text.descriptor, .read);
        list.wake_by(reading.text.due_ns);
    }

    pub fn after_wait(drag: *WaylandDrag, list: *const PollList) void {
        const reading = &(drag.reading orelse return);
        const is_ready = list.is_ready(reading.place);
        const result = reading.text.advance(is_ready, now_ns()) orelse return;
        const news = drag.news_of(reading, result);
        reading.text.close();
        // Without it the other program would think that it went wrong.
        if (news == .dropped and reading.offer.getVersion() >= actions_since) {
            reading.offer.finish();
        }
        reading.offer.destroy();
        const window = reading.window;
        drag.reading = null;
        drag.push(window, news);
    }

    fn news_of(drag: *WaylandDrag, reading: *const Arriving, result: anytype) DropNews {
        const text = switch (result) {
            .text => |text| text,
            else => return .left,
        };
        const bytes = switch (reading.kind) {
            .text => text,
            .files => paths_of_list(drag.clipboard.memory.dropped[0..text.len]),
        };
        if (bytes.len == 0) return .left;
        return .{ .dropped = .{ .at = reading.at, .kind = reading.kind, .bytes = bytes } };
    }

    fn push(drag: *WaylandDrag, window: WindowIndex, news: DropNews) void {
        drag.clipboard.queue.push_in(now_ns(), window, .{ .drop = news });
    }

    pub fn start(
        drag: *WaylandDrag,
        manager: *wl.DataDeviceManager,
        device: *wl.DataDevice,
        window: WindowIndex,
        what: stdx.Dragging,
    ) Clipboard.WriteError!void {
        const seat = drag.clipboard.seat;
        const serial = seat.held orelse return error.NotAvailable;
        const shows = seat.pointer.shows orelse return error.NotAvailable;
        const surface = shows.windows[window.index()] orelse return error.NotAvailable;
        const source = try manager.createDataSource();
        errdefer source.destroy();
        // Its bytes are about to change.
        drag.clipboard.stop_sending(.drag);
        if (drag.source) |old| old.destroy();
        drag.source = null;
        drag.own = .{ .kind = what, .bytes = try pack(what, drag.clipboard.memory.dragged) };
        source.setListener(*WaylandDrag, on_source, drag);
        switch (what) {
            .files => source.offer(files_name),
            .text => for (text_names) |name| source.offer(name),
        }
        if (source.getVersion() >= actions_since) source.setActions(.{ .copy = true });
        // The pointer shows it. A picture of what is dragged would need a surface of its own.
        device.startDrag(source, surface, null, serial);
        drag.source = source;
        seat.touch.give(serial);
    }

    fn on_source(source: *wl.DataSource, event: wl.DataSource.Event, drag: *WaylandDrag) void {
        switch (event) {
            .send => |wanted| {
                const name = std.mem.span(wanted.mime_type);
                const is_ours = switch (drag.own.kind) {
                    .files => std.ascii.eqlIgnoreCase(name, files_name),
                    .text => kind_of(name) != null,
                };
                if (is_ours) {
                    drag.clipboard.send(.drag, drag.own.bytes, wanted.fd);
                } else {
                    _ = std.c.close(wanted.fd);
                }
            },
            // Whoever is still reading keeps its bytes until something else is dragged.
            .cancelled, .dnd_finished => {
                source.destroy();
                if (drag.source == source) drag.source = null;
            },
            .target, .dnd_drop_performed, .action => {},
        }
    }
};

fn name_of(offer: *const Offered, kind: stdx.DropKind) ?[:0]const u8 {
    const name = switch (kind) {
        .files => &offer.files,
        .text => &offer.text,
    };
    return if (name.*) |*some| some.slice() else null;
}
