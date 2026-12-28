//! What is dragged over the windows of the app and out of them in X11, where the two programs talk
//! to each other with messages of their own (the XDND protocol, version 5). ADR 0057 has what the
//! app hears.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Atom = @import("server.zig").Atom;
const Clipboard = @import("../clipboard.zig").Clipboard;
const DropNews = @import("../drop.zig").DropNews;
const Places = @import("places.zig").Places;
const Point = @import("../input.zig").Point;
const Reading = @import("clipboard.zig").Reading;
const Turns = @import("clipboard.zig").Turns;
const Said = @import("../drop.zig").Said;
const Server = @import("server.zig").Server;
const View = wire.View;
const X11Clipboard = @import("clipboard.zig").X11Clipboard;
const known = @import("server.zig").known;
const now_ns = @import("../clock.zig").now_ns;
const pack = @import("../drop.zig").pack;
const paths_of_list = @import("../drop.zig").paths_of_list;
const text_atoms = @import("clipboard.zig").text_atoms;
const assert = stdx.assert;
const WindowIndex = stdx.WindowIndex;

const version = 5;
/// The other program has this long to say what it does with what was let go.
const answer_ns_max = 5 * std.time.ns_per_s;
/// The windows of a desktop are some levels inside of each other.
const depth_max = 16;
const names_max = 64;

pub const X11Drag = struct {
    clipboard: *X11Clipboard,
    /// Written by the window, and read here.
    places: *const Places = undefined,
    coming: ?Coming = null,
    said: Said = .{},
    /// It was let go, and the other program is giving it.
    reading: ?Arriving = null,
    turns: Turns = .{},
    going: ?Going = null,

    const Coming = struct {
        /// Of the other program.
        source: u32,
        window: WindowIndex,
        id: u32,
        text: ?Atom = null,
        files: bool = false,
        at: Point = .{ .x = 0, .y = 0 },
        accepted: ?stdx.DropKind = null,
    };

    const Arriving = struct {
        source: u32,
        id: u32,
        window: WindowIndex,
        at: Point,
        kind: stdx.DropKind,
        part: Reading,
    };

    /// Out of a window of this app.
    const Going = struct {
        from: u32,
        kind: stdx.DropKind,
        /// The window that is under the pointer and knows of this. Zero for none.
        over: u32 = 0,
        /// It was told where the pointer is, and has not answered.
        is_waiting: bool = false,
        is_accepted: bool = false,
        at: [2]i16,
        /// Where it was the last time that somebody was told.
        told: ?[2]i16 = null,
        time: u32,
        /// It was let go, and this is how long the other one is waited for.
        due_ns: ?u64 = null,
        is_dropped: bool = false,
    };

    fn server_of(drag: *const X11Drag) *const Server {
        return drag.clipboard.server;
    }

    /// `ClientMessage` with one of the names of the protocol. False when it is not one.
    pub fn hear(drag: *X11Drag, event: View) bool {
        const server = drag.server_of();
        const kind = event.read(u32, 8);
        if (kind == server.atom(.XdndEnter)) {
            drag.enter(event);
        } else if (kind == server.atom(.XdndPosition)) {
            drag.move(event);
        } else if (kind == server.atom(.XdndLeave)) {
            const coming = drag.coming orelse return true;
            drag.end_coming();
            drag.push(coming.window, .left);
        } else if (kind == server.atom(.XdndDrop)) {
            drag.take(event.read(u32, 20));
        } else if (kind == server.atom(.XdndStatus)) {
            drag.answered(event);
        } else if (kind == server.atom(.XdndFinished)) {
            if (drag.going) |going| if (going.is_dropped) {
                drag.going = null;
            };
        } else return false;
        return true;
    }

    fn enter(drag: *X11Drag, event: View) void {
        const id = event.read(u32, 4);
        const window = drag.places.index_of(id) orelse return;
        const source = event.read(u32, 12);
        const flags = event.read(u32, 16);
        drag.end_coming();
        drag.coming = .{ .source = source, .window = window, .id = id };
        const server = drag.server_of();
        // It may end without a word. The windows of this app are heard already.
        if (drag.places.index_of(source) == null) server.watch(source, true);
        const has_list = flags & 1 != 0;
        if (has_list) {
            const list = server.atom(.XdndTypeList);
            const property = server.get_property(source, list, names_max * 4, .keep) orelse return;
            defer property.deinit();
            return drag.learn_names(property.value());
        }
        const three = event.read([12]u8, 20);
        drag.learn_names(&three);
    }

    fn end_coming(drag: *X11Drag) void {
        const coming = drag.coming orelse return;
        drag.coming = null;
        if (drag.places.index_of(coming.source) != null) return;
        if (drag.clipboard.is_sending_to(coming.source)) return;
        drag.server_of().watch(coming.source, false);
    }

    /// A window of another program is gone.
    pub fn source_closed(drag: *X11Drag, id: u32) void {
        const coming = drag.coming orelse return;
        if (coming.source != id) return;
        drag.coming = null;
        drag.push(coming.window, .left);
    }

    fn learn_names(drag: *X11Drag, names: []const u8) void {
        const coming = &drag.coming.?;
        coming.text = drag.clipboard.best_text(names);
        coming.files = drag.clipboard.is_among(.@"text/uri-list", names);
        coming.accepted = drag.said.of(coming.window);
    }

    fn move(drag: *X11Drag, event: View) void {
        const coming = &(drag.coming orelse return);
        if (coming.source != event.read(u32, 12)) return;
        const both = event.read(u32, 20);
        const x: u16 = @truncate(both >> 16);
        const y: u16 = @truncate(both);
        const at = [2]i16{ @bitCast(x), @bitCast(y) };
        const found = drag.places.point_in(drag.server_of(), coming.id, at);
        if (found) |point| coming.at = point;
        const kinds: stdx.DropKinds = .{ .files = coming.files, .text = coming.text != null };
        drag.push(coming.window, .{ .over = .{ .at = coming.at, .kinds = kinds } });
        drag.tell_status();
    }

    /// The other program waits for this after each step.
    fn tell_status(drag: *X11Drag) void {
        const coming = &(drag.coming orelse return);
        const server = drag.server_of();
        const is_taken = if (coming.accepted) |kind| name_of(coming, kind) != null else false;
        // The second bit asks to hear of every step.
        const flags: u32 = if (is_taken) 3 else 2;
        const action = if (is_taken) server.atom(.XdndActionCopy) else 0;
        server.tell(coming.source, coming.source, .XdndStatus, .{ coming.id, flags, 0, 0, action });
    }

    /// What the app takes where it is now. The other program shows it.
    pub fn accept(drag: *X11Drag, window: WindowIndex, kind: ?stdx.DropKind) void {
        drag.said = .{ .window = window, .kind = kind };
        const coming = &(drag.coming orelse return);
        if (coming.window != window) return;
        coming.accepted = kind;
        drag.tell_status();
    }

    /// It was let go. What it is comes later.
    fn take(drag: *X11Drag, time: u32) void {
        const coming = drag.coming orelse return;
        drag.end_coming();
        if (drag.start_reading(&coming, time)) return;
        drag.tell_finished(coming.source, coming.id, false);
        drag.push(coming.window, .left);
    }

    fn start_reading(drag: *X11Drag, coming: *const Coming, time: u32) bool {
        const kind = coming.accepted orelse return false;
        const name = name_of(coming, kind) orelse return false;
        // The last one still has the memory.
        if (drag.reading != null or drag.clipboard.queue.has_dropped()) return false;
        const server = drag.server_of();
        const room = drag.clipboard.memory.dropped;
        var arriving: Arriving = .{
            .source = coming.source,
            .id = coming.id,
            .window = coming.window,
            .at = coming.at,
            .kind = kind,
            .part = undefined,
        };
        if (drag.places.index_of(coming.source) != null) {
            // From this same app, which needs nobody in the middle.
            const own = drag.clipboard.own.get(.drag) orelse return false;
            if (own.bytes.len > room.len) return false;
            @memcpy(room[0..own.bytes.len], own.bytes);
            drag.finish(&arriving, room[0..own.bytes.len]);
            return true;
        }
        arriving.part = .start(server, drag.clipboard.window, .{
            .selection = server.atom(.XdndSelection),
            .target = server.atom(name),
            .property = server.atom(drag.turns.choose(.{ .GPUZI_DROP, .GPUZI_DROP_2 })),
            .time = time,
        }, room);
        drag.reading = arriving;
        return true;
    }

    pub fn arrived(drag: *X11Drag, event: View) void {
        const reading = &(drag.reading orelse return);
        const window = drag.clipboard.window;
        drag.go_on(reading.part.answered(drag.server_of(), window, event));
    }

    pub fn property_changed(drag: *X11Drag, property: u32) void {
        const reading = &(drag.reading orelse return);
        if (reading.part.asked.property != property or !reading.part.in_pieces) return;
        drag.go_on(reading.part.changed(drag.server_of(), drag.clipboard.window));
    }

    fn go_on(drag: *X11Drag, result: Reading.Result) void {
        const bytes = switch (result) {
            .waiting => return,
            .failed, .too_long => "",
            .whole => |bytes| bytes,
        };
        const reading = drag.reading.?;
        drag.reading = null;
        if (result != .whole) drag.turns.change();
        drag.finish(&reading, bytes);
    }

    fn finish(drag: *X11Drag, reading: *const Arriving, got: []const u8) void {
        const bytes = switch (reading.kind) {
            .text => if (std.unicode.utf8ValidateSlice(got)) got else "",
            .files => paths_of_list(drag.clipboard.memory.dropped[0..got.len]),
        };
        drag.tell_finished(reading.source, reading.id, bytes.len > 0);
        drag.push(reading.window, if (bytes.len == 0) .left else .{ .dropped = .{
            .at = reading.at,
            .kind = reading.kind,
            .bytes = bytes,
        } });
    }

    fn tell_finished(drag: *X11Drag, source: u32, id: u32, is_taken: bool) void {
        const server = drag.server_of();
        const action = if (is_taken) server.atom(.XdndActionCopy) else 0;
        const numbers = [5]u32{ id, @intFromBool(is_taken), action, 0, 0 };
        server.tell(source, source, .XdndFinished, numbers);
    }

    fn push(drag: *X11Drag, window: WindowIndex, news: DropNews) void {
        drag.clipboard.queue.push_in(now_ns(), window, .{ .drop = news });
    }

    pub fn start(
        drag: *X11Drag,
        window: WindowIndex,
        what: stdx.Dragging,
    ) Clipboard.WriteError!void {
        const clipboard = drag.clipboard;
        if (clipboard.pointer.held == null or drag.going != null) return error.NotAvailable;
        const from = drag.places.ids[window.index()] orelse return error.NotAvailable;
        const time = clipboard.pointer.time orelse return error.NotAvailable;
        clipboard.stop_sending(.drag);
        clipboard.own.set(.drag, null);
        const bytes = try pack(what, clipboard.memory.dragged);
        const is_ours = clipboard.offer(.drag, .{
            .bytes = bytes,
            .is = if (what == .files) .files else .text,
            .time = time,
        });
        if (!is_ours) return error.NotAvailable;
        const server = drag.server_of();
        var names: [text_atoms.len]u32 = undefined;
        for (text_atoms, &names) |name, *to| to.* = server.atom(name);
        const files = [1]u32{server.atom(.@"text/uri-list")};
        const offered: []const u32 = if (what == .files) &files else &names;
        server.set_numbers(from, server.atom(.XdndTypeList), known.atom, offered);
        const at = clipboard.pointer.at_root;
        drag.going = .{
            .from = from,
            .kind = what,
            .at = .{ whole(at[0]), whole(at[1]) },
            .time = time,
        };
        clipboard.pointer.push(clipboard.queue.state.pointer_window, .pointer_left);
        drag.go_over();
    }

    /// While something goes out, the pointer is of it and not of the app. Once it was let go, it is
    /// of the app again, however long the other program takes.
    pub fn has_pointer(drag: *const X11Drag) bool {
        const going = drag.going orelse return false;
        return going.due_ns == null;
    }

    pub fn pointer_moved(drag: *X11Drag, at: [2]f32, time: u32) void {
        const going = &drag.going.?;
        assert(going.due_ns == null);
        going.at = .{ whole(at[0]), whole(at[1]) };
        going.time = time;
        drag.go_over();
    }

    /// Tells who is under the pointer where it is.
    fn go_over(drag: *X11Drag) void {
        const going = &drag.going.?;
        const server = drag.server_of();
        const found = find_target(server, going.at);
        if (found != going.over) {
            drag.leave();
            going.over = found;
            if (found == 0) return;
            const has_list = 1;
            const names: [3]u32 = switch (going.kind) {
                .files => .{ server.atom(.@"text/uri-list"), 0, 0 },
                .text => .{
                    server.atom(text_atoms[0]), server.atom(text_atoms[1]),
                    server.atom(text_atoms[2]),
                },
            };
            const flags: u32 = version << 24 | has_list;
            server.tell(found, found, .XdndEnter, .{ going.from, flags } ++ names);
        } else if (found == 0 or std.meta.eql(going.told, going.at)) return;
        // It answers first, so a slow program is told of the last place alone. Another one does not
        // wait for it: it may never answer.
        if (going.is_waiting) return;
        going.told = going.at;
        going.is_waiting = true;
        const x: u16 = @bitCast(going.at[0]);
        const y: u16 = @bitCast(going.at[1]);
        server.tell(found, found, .XdndPosition, .{
            going.from, 0, @as(u32, x) << 16 | y, going.time, server.atom(.XdndActionCopy),
        });
    }

    /// It closed. What comes for it is not of the next one with its number.
    pub fn forget_window(drag: *X11Drag, window: WindowIndex) void {
        drag.said.forget(window);
        if (drag.coming) |coming| if (coming.window == window) drag.end_coming();
        const reading = drag.reading orelse return;
        if (reading.window != window) return;
        drag.reading = null;
        // What the other program still sends is of nobody.
        drag.turns.change();
        drag.tell_finished(reading.source, reading.id, false);
    }

    /// The window that it goes out of is gone, and nobody hears any more that the button goes up.
    pub fn forget(drag: *X11Drag, from: u32) void {
        const going = drag.going orelse return;
        if (going.from == from) drag.give_up();
    }

    pub fn give_up(drag: *X11Drag) void {
        const going = drag.going orelse return;
        if (!going.is_dropped) drag.leave();
        if (drag.has_pointer()) drag.clipboard.pointer.let_go();
        drag.going = null;
    }

    fn leave(drag: *X11Drag) void {
        const going = &drag.going.?;
        const numbers = [5]u32{ going.from, 0, 0, 0, 0 };
        if (going.over != 0) drag.server_of().tell(going.over, going.over, .XdndLeave, numbers);
        going.over = 0;
        going.told = null;
        going.is_waiting = false;
        going.is_accepted = false;
    }

    /// `XdndStatus`: the other one says whether it takes it there.
    fn answered(drag: *X11Drag, event: View) void {
        const going = &(drag.going orelse return);
        if (going.is_dropped or event.read(u32, 12) != going.over) return;
        going.is_accepted = event.read(u32, 16) & 1 != 0;
        going.is_waiting = false;
        if (going.due_ns == null or !std.meta.eql(going.told, going.at)) drag.go_over();
        // What it says of the last place decides.
        if (going.due_ns != null and !going.is_waiting) drag.drop();
    }

    /// The button went up.
    pub fn let_go(drag: *X11Drag, time: u32) void {
        const going = &drag.going.?;
        assert(going.due_ns == null);
        going.time = time;
        going.due_ns = now_ns() + answer_ns_max;
        if (!going.is_waiting) drag.drop();
    }

    fn drop(drag: *X11Drag) void {
        const going = &drag.going.?;
        if (!going.is_accepted or going.over == 0) {
            drag.leave();
            drag.going = null;
            return;
        }
        going.is_dropped = true;
        const numbers = [5]u32{ going.from, 0, going.time, 0, 0 };
        drag.server_of().tell(going.over, going.over, .XdndDrop, numbers);
    }

    pub fn after_wait(drag: *X11Drag, now: u64) void {
        if (drag.reading) |*reading| if (now >= reading.part.due_ns) drag.go_on(.failed);
        const due_ns = (drag.going orelse return).due_ns orelse return;
        if (now < due_ns) return;
        if (!drag.going.?.is_dropped) drag.leave();
        drag.going = null;
    }
};

fn name_of(coming: *const X11Drag.Coming, kind: stdx.DropKind) ?Atom {
    return switch (kind) {
        .files => if (coming.files) .@"text/uri-list" else null,
        .text => coming.text,
    };
}

/// The window at a point of the screen that knows this protocol. It is inside of the frame that
/// the desktop puts around it. Zero for none.
fn find_target(server: *const Server, at: [2]i16) u32 {
    var window = server.screen.root;
    for (0..depth_max) |_| {
        const found = Places.translate(server, server.screen.root, window, at) orelse return 0;
        window = found.child;
        if (window == 0) return 0;
        const aware = server.atom(.XdndAware);
        const property = server.get_property(window, aware, 4, .keep) orelse return 0;
        defer property.deinit();
        const spoken = property.number(0) orelse continue;
        return if (spoken >= 3) window else 0;
    }
    return 0;
}

fn whole(length: f32) i16 {
    const far = std.math.maxInt(i16);
    return @intFromFloat(std.math.clamp(length, -far, far));
}
