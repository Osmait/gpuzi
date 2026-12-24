//! Copying and pasting through a Wayland compositor. It only introduces two programs to each other;
//! the text goes through a pipe between them, and `wait` moves it when the other side is ready.

const std = @import("std");
const wayland = @import("wayland");
const stdx = @import("stdx");
const Clipboard = @import("clipboard.zig").Clipboard;
const ClipboardAnswer = @import("clipboard.zig").ClipboardAnswer;
const ClipboardMemory = @import("clipboard.zig").ClipboardMemory;
const EventQueue = @import("event.zig").EventQueue;
const Kept = @import("clipboard.zig").Kept;
const Kind = @import("clipboard.zig").Kind;
const PollList = @import("poll_list.zig").PollList;
const Reading = @import("text_transfer.zig").Reading;
const Seat = @import("seat.zig").Seat;
const Selection = @import("clipboard.zig").Selection;
const WaylandDrag = @import("wayland_drag.zig").WaylandDrag;
const Sending = @import("text_transfer.zig").Sending;
const files_name = @import("drop.zig").files_name;
const now_ns = @import("clock.zig").now_ns;
const WindowIndex = stdx.WindowIndex;
const wl = wayland.client.wl;
const zwp = wayland.client.zwp;
const assert = stdx.assert;

/// The names of a text, the best first. The old ones are from X11, and many programs still say
/// only those. One that sends something else than UTF-8 with them is refused when it arrives.
pub const kinds = [_][:0]const u8{
    "text/plain;charset=utf-8",
    "UTF8_STRING",
    "text/plain",
    "TEXT",
    "STRING",
};

/// The only name of a picture. Every program that copies one knows it.
const picture_kind = "image/png";

/// A name as the other program wrote it. We know it in any letters, but what is asked for has to be
/// what was offered: a program may send nothing for a name that is not one of its own.
const Name = struct {
    bytes: [size_max:0]u8 = @splat(0),
    size: u8,

    /// Of the longest one that we know.
    const size_max = longest: {
        var size: usize = @max(picture_kind.len, files_name.len);
        for (kinds) |kind| size = @max(size, kind.len);
        break :longest size;
    };

    /// Of one that is known, so it has room.
    fn of(written: []const u8) Name {
        var name: Name = .{ .size = @intCast(written.len) };
        @memcpy(name.bytes[0..written.len], written);
        return name;
    }

    pub fn slice(name: *const Name) [:0]const u8 {
        return name.bytes[0..name.size :0];
    }
};

/// Programs that ask for a text at the same time, such as the managers of the clipboard. What is
/// above this gets nothing.
const sendings_max = 8;

pub const WaylandClipboard = struct {
    queue: *EventQueue,
    seat: *const Seat,
    memory: *ClipboardMemory,
    copied: ?Exchange(CopiedProtocol) = null,
    selected: ?Exchange(SelectedProtocol) = null,
    reading: ?struct { from: Selection, text: Reading, place: PollList.Place = undefined } = null,
    sendings: [sendings_max]?ActiveSending = @splat(null),
    drag: WaylandDrag,
    /// What the app looked for last, which no other program hears.
    searched: Kept = .{},

    /// Why something leaves. When it changes, the last one stops.
    const Reason = enum { clipboard, primary, drag };

    const ActiveSending = struct {
        of: Reason,
        text: Sending,
        place: PollList.Place = undefined,
    };

    pub const Managers = struct {
        copied: ?*wl.DataDeviceManager,
        /// Null in a desktop where the middle button pastes nothing.
        selected: ?*zwp.PrimarySelectionDeviceManagerV1,
    };

    pub const Options = struct {
        queue: *EventQueue,
        seat: *const Seat,
        memory: *ClipboardMemory,
        /// Not its own: whoever found them destroys them.
        managers: Managers,
    };

    /// In place, because Wayland keeps a pointer to each part. `deinit` also cleans up after one
    /// that failed half way.
    pub fn init(clipboard: *WaylandClipboard, options: Options) !void {
        clipboard.* = .{
            .queue = options.queue,
            .seat = options.seat,
            .memory = options.memory,
            .drag = .{ .clipboard = clipboard },
        };
        const seat = options.seat.seat;
        if (options.managers.copied) |manager| {
            const device = try manager.getDataDevice(seat);
            clipboard.copied = .{ .clipboard = clipboard, .manager = manager, .device = device };
            clipboard.copied.?.listen();
        }
        if (options.managers.selected) |manager| {
            const device = try manager.getDevice(seat);
            clipboard.selected = .{ .clipboard = clipboard, .manager = manager, .device = device };
            clipboard.selected.?.listen();
        }
    }

    pub fn deinit(clipboard: *WaylandClipboard) void {
        if (clipboard.reading) |*reading| reading.text.close();
        clipboard.drag.deinit();
        for (&clipboard.sendings) |*slot| {
            if (slot.*) |*sending| sending.text.close();
        }
        if (clipboard.copied) |*exchange| exchange.deinit();
        if (clipboard.selected) |*exchange| exchange.deinit();
        clipboard.* = undefined;
    }

    pub fn access(clipboard: *WaylandClipboard) Clipboard {
        const functions: *const Clipboard.Functions = &.{
            .write = &write,
            .read = &read,
            .drag = &start_drag,
        };
        return .{ .context = clipboard, .functions = functions };
    }

    fn start_drag(
        context: *anyopaque,
        window: WindowIndex,
        what: stdx.Dragging,
    ) Clipboard.WriteError!void {
        const clipboard: *WaylandClipboard = @ptrCast(@alignCast(context));
        const exchange = if (clipboard.copied) |*some| some else return error.NotAvailable;
        return clipboard.drag.start(exchange.manager, exchange.device, window, what);
    }

    fn write(
        context: *anyopaque,
        to: Selection,
        kind: Kind,
        bytes: []const u8,
    ) Clipboard.WriteError!void {
        const clipboard: *WaylandClipboard = @ptrCast(@alignCast(context));
        if (to == .search) {
            clipboard.searched = try clipboard.memory.keep(to, kind, bytes);
            return;
        }
        const serial = clipboard.seat.serial orelse return error.NotAvailable;
        switch (to) {
            .search => unreachable,
            inline else => |which| {
                const exchange = clipboard.exchange_of(which) orelse return error.NotAvailable;
                if (bytes.len > clipboard.memory.limits.of(kind)) return error.TooLong;
                const source = try exchange.create_source();
                // A program that has not finished with the last text gets no more of it. Most of
                // them have all of it already, because the pipe is made as large as the text.
                clipboard.stop_sending(reason_of(to));
                const kept = clipboard.memory.keep(to, kind, bytes) catch unreachable;
                exchange.offer(source, kept, serial);
            },
        }
    }

    fn read(context: *anyopaque, from: Selection, kind: Kind) bool {
        const clipboard: *WaylandClipboard = @ptrCast(@alignCast(context));
        // Its text is in the memory that another one would need.
        if (clipboard.reading != null or clipboard.queue.has_answer()) return false;
        const result = switch (from) {
            .search => clipboard.memory.arrive(clipboard.searched, kind),
            inline else => |which| clipboard.ask(which, kind),
        };
        if (result) |known| clipboard.answer(from, kind, known);
        return true;
    }

    /// Null when the answer comes later.
    fn ask(
        clipboard: *WaylandClipboard,
        comptime from: Selection,
        kind: Kind,
    ) ?ClipboardAnswer.Result {
        const exchange = clipboard.exchange_of(from) orelse return .nothing;
        if (exchange.own_now()) |kept| return clipboard.memory.arrive(kept, kind);
        const offer = if (exchange.offered) |*some| some else return .nothing;
        const name = offer.name_of(kind) orelse return .nothing;
        var ends: [2]std.c.fd_t = undefined;
        if (std.c.pipe2(&ends, .{ .CLOEXEC = true }) != 0) return .failed;
        // The request takes a copy. With this one open, the end of the text would never come.
        defer _ = std.c.close(ends[1]);
        const room = clipboard.memory.room_for(kind);
        var reading = Reading.start(ends[0], room, now_ns()) orelse return .failed;
        reading.kind = kind;
        offer.object.receive(name, ends[1]);
        clipboard.reading = .{ .from = from, .text = reading };
        return null;
    }

    fn answer(
        clipboard: *WaylandClipboard,
        from: Selection,
        kind: Kind,
        result: ClipboardAnswer.Result,
    ) void {
        const known: ClipboardAnswer = .{ .from = from, .kind = kind, .result = result };
        clipboard.queue.push(now_ns(), .{ .clipboard = known });
    }

    fn exchange_of(
        clipboard: *WaylandClipboard,
        comptime which: Selection,
    ) ?*Exchange(if (which == .clipboard) CopiedProtocol else SelectedProtocol) {
        return switch (which) {
            .clipboard => if (clipboard.copied) |*exchange| exchange else null,
            .primary => if (clipboard.selected) |*exchange| exchange else null,
            .search => comptime unreachable,
        };
    }

    fn reason_of(selection: Selection) Reason {
        return switch (selection) {
            .clipboard => .clipboard,
            .primary => .primary,
            .search => unreachable,
        };
    }

    /// Adds the pipes that are open. Most of the time there are none.
    pub fn prepare_wait(clipboard: *WaylandClipboard, list: *PollList) void {
        clipboard.drag.prepare_wait(list);
        if (clipboard.reading) |*reading| {
            reading.place = list.add(reading.text.descriptor, .read);
            list.wake_by(reading.text.due_ns);
        }
        for (&clipboard.sendings) |*slot| {
            const sending = &(slot.* orelse continue);
            sending.place = list.add(sending.text.descriptor, .write);
            list.wake_by(sending.text.due_ns);
        }
    }

    /// Before hearing the compositor, which may open and close pipes that are not in the list.
    pub fn after_wait(clipboard: *WaylandClipboard, list: *const PollList) void {
        clipboard.drag.after_wait(list);
        if (clipboard.reading) |*reading| {
            const is_ready = list.is_ready(reading.place);
            if (reading.text.advance(is_ready, now_ns())) |result| {
                const from = reading.from;
                const kind = reading.text.kind;
                reading.text.close();
                clipboard.reading = null;
                clipboard.answer(from, kind, result);
            }
        }
        for (&clipboard.sendings) |*slot| {
            const sending = &(slot.* orelse continue);
            if (!sending.text.advance(list.is_ready(sending.place), now_ns())) continue;
            sending.text.close();
            slot.* = null;
        }
    }

    /// Another program wants the text. Takes the descriptor.
    pub fn send(clipboard: *WaylandClipboard, of: Reason, text: []const u8, descriptor: i32) void {
        const slot = for (&clipboard.sendings) |*slot| {
            if (slot.* == null) break slot;
        } else {
            _ = std.c.close(descriptor);
            return;
        };
        const now = now_ns();
        var sending = Sending.start(descriptor, text, now) orelse return;
        // Nearly always this is all.
        if (sending.advance(true, now)) return sending.close();
        slot.* = .{ .of = of, .text = sending };
    }

    pub fn stop_sending(clipboard: *WaylandClipboard, of: Reason) void {
        for (&clipboard.sendings) |*slot| {
            const sending = &(slot.* orelse continue);
            if (sending.of != of) continue;
            sending.text.close();
            slot.* = null;
        }
    }
};

/// The two protocols say the same with other names.
pub const CopiedProtocol = struct {
    const selection: Selection = .clipboard;
    const Manager = wl.DataDeviceManager;
    const Device = wl.DataDevice;
    const Offer = wl.DataOffer;
    const Source = wl.DataSource;

    fn create_source(manager: *Manager) !*Source {
        return manager.createDataSource();
    }

    fn give_back(device: *Device) void {
        device.release();
    }

    fn introduced(event: Device.Event) *Offer {
        return event.data_offer.id;
    }
};

const SelectedProtocol = struct {
    const selection: Selection = .primary;
    const Manager = zwp.PrimarySelectionDeviceManagerV1;
    const Device = zwp.PrimarySelectionDeviceV1;
    const Offer = zwp.PrimarySelectionOfferV1;
    const Source = zwp.PrimarySelectionSourceV1;

    fn create_source(manager: *Manager) !*Source {
        return manager.createSource();
    }

    fn give_back(device: *Device) void {
        device.destroy();
    }

    fn introduced(event: Device.Event) *Offer {
        return event.data_offer.offer;
    }
};

/// One of the two texts of the desktop: what others offer, and what we do.
pub fn Exchange(comptime Protocol: type) type {
    return struct {
        const Self = @This();

        clipboard: *WaylandClipboard,
        manager: *Protocol.Manager,
        device: *Protocol.Device,
        /// Being introduced. What it is for comes after what it has.
        arriving: ?Offered = null,
        /// What pasting would give. Of any program, also this one.
        offered: ?Offered = null,
        /// Null when another program copied something after us.
        source: ?*Protocol.Source = null,
        own: Kept = .{},
        /// How many times the keyboard had left when the own text was copied.
        own_visit: u32 = 0,

        /// What it has, each with its name. Null for what it has not.
        pub const Offered = struct {
            object: *Protocol.Offer,
            text: ?Name = null,
            /// The place of that name in `kinds`. Another one only counts when it is better.
            text_place: u32 = kinds.len,
            picture: ?Name = null,
            files: ?Name = null,

            fn name_of(offered: *const Offered, kind: Kind) ?[:0]const u8 {
                const name = switch (kind) {
                    .text => &offered.text,
                    .picture => &offered.picture,
                };
                return if (name.*) |*some| some.slice() else null;
            }

            fn add(offered: *Offered, name: []const u8) void {
                if (std.ascii.eqlIgnoreCase(name, picture_kind)) offered.picture = .of(name);
                if (std.ascii.eqlIgnoreCase(name, files_name)) offered.files = .of(name);
                const place = kind_of(name) orelse return;
                if (place >= offered.text_place) return;
                offered.text_place = place;
                offered.text = .of(name);
            }
        };

        fn listen(exchange: *Self) void {
            exchange.device.setListener(*Self, on_device, exchange);
        }

        fn deinit(exchange: *Self) void {
            forget(&exchange.arriving);
            forget(&exchange.offered);
            if (exchange.source) |source| source.destroy();
            Protocol.give_back(exchange.device);
            exchange.* = undefined;
        }

        fn forget(slot: *?Offered) void {
            if (slot.*) |offered| offered.object.destroy();
            slot.* = null;
        }

        /// What was copied here and nobody replaced. The compositor takes a moment to offer it
        /// back, and pasting right after copying has to give the new text. Once the user has been
        /// in another window, the compositor knows better.
        fn own_now(exchange: *const Self) ?Kept {
            if (exchange.source == null) return null;
            const visit = exchange.clipboard.seat.keyboard.leave_count;
            return if (visit == exchange.own_visit) exchange.own else null;
        }

        fn create_source(exchange: *Self) !*Protocol.Source {
            return Protocol.create_source(exchange.manager);
        }

        fn offer(exchange: *Self, source: *Protocol.Source, kept: Kept, serial: u32) void {
            source.setListener(*Self, on_source, exchange);
            switch (kept.kind) {
                .text => for (kinds) |kind| source.offer(kind),
                .picture => source.offer(picture_kind),
            }
            exchange.device.setSelection(source, serial);
            // After the new one, so that there is no moment without any.
            if (exchange.source) |old| old.destroy();
            exchange.source = source;
            exchange.own = kept;
            exchange.own_visit = exchange.clipboard.seat.keyboard.leave_count;
        }

        /// Without a `switch`, because one of the protocols has events that the other one lacks.
        fn on_device(_: *Protocol.Device, event: Protocol.Device.Event, exchange: *Self) void {
            if (event == .data_offer) exchange.introduce(Protocol.introduced(event));
            if (event == .selection) exchange.select(event.selection.id);
            if (Protocol == CopiedProtocol) exchange.clipboard.drag.hear(event, &exchange.arriving);
        }

        fn introduce(exchange: *Self, object: *Protocol.Offer) void {
            // Nobody said what the last one was for.
            forget(&exchange.arriving);
            exchange.arriving = .{ .object = object };
            object.setListener(*Self, on_offer, exchange);
        }

        fn select(exchange: *Self, object: ?*Protocol.Offer) void {
            if (exchange.offered) |offered| {
                // The same one again, as some compositors do with each window.
                if (offered.object == object) return;
            }
            forget(&exchange.offered);
            const arriving = exchange.arriving orelse return;
            if (arriving.object != object) return;
            exchange.offered = arriving;
            exchange.arriving = null;
        }

        fn on_offer(object: *Protocol.Offer, event: Protocol.Offer.Event, exchange: *Self) void {
            if (event != .offer) return;
            const name = std.mem.span(event.offer.mime_type);
            for ([_]*?Offered{ &exchange.arriving, &exchange.offered }) |slot| {
                const offered = &(slot.* orelse continue);
                if (offered.object == object) offered.add(name);
            }
        }

        fn on_source(
            source: *Protocol.Source,
            event: Protocol.Source.Event,
            exchange: *Self,
        ) void {
            assert(exchange.source == source);
            if (event == .send) {
                const wanted = event.send;
                if (is_name_of(std.mem.span(wanted.mime_type), exchange.own.kind)) {
                    const reason = WaylandClipboard.reason_of(Protocol.selection);
                    exchange.clipboard.send(reason, exchange.own.bytes, wanted.fd);
                } else {
                    _ = std.c.close(wanted.fd);
                }
            }
            // Whoever is still reading keeps its text until something else is copied here.
            if (event == .cancelled) {
                source.destroy();
                exchange.source = null;
            }
        }
    };
}

fn is_name_of(name: []const u8, kind: Kind) bool {
    return switch (kind) {
        .text => kind_of(name) != null,
        .picture => std.ascii.eqlIgnoreCase(name, picture_kind),
    };
}

pub fn kind_of(name: []const u8) ?u32 {
    for (kinds, 0..) |kind, index| {
        if (std.ascii.eqlIgnoreCase(name, kind)) return @intCast(index);
    }
    return null;
}

test "wayland clipboard: the names of a text, in any letters, and nothing else" {
    try std.testing.expectEqual(0, kind_of("text/plain;charset=UTF-8"));
    try std.testing.expectEqual(1, kind_of("UTF8_STRING"));
    for ([_][]const u8{ "", "text/html", "image/png", "text/plain;charset=latin1" }) |name| {
        try std.testing.expectEqual(null, kind_of(name));
    }
}
