//! Copying and pasting in X11. Nobody keeps what is copied: the program that has it is asked each
//! time, and answers through a property of a window. What does not fit in one message goes in
//! pieces, and each one waits for the last to be taken.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Atom = @import("server.zig").Atom;
const Clipboard = @import("../clipboard.zig").Clipboard;
const ClipboardAnswer = @import("../clipboard.zig").ClipboardAnswer;
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const EventQueue = @import("../event.zig").EventQueue;
const Kept = @import("../clipboard.zig").Kept;
const Kind = @import("../clipboard.zig").Kind;
const PollList = @import("../poll_list.zig").PollList;
const Property = @import("server.zig").Property;
const Selection = @import("../clipboard.zig").Selection;
const Server = @import("server.zig").Server;
const View = wire.View;
const X11Drag = @import("drag.zig").X11Drag;
const X11Pointer = @import("pointer.zig").X11Pointer;
const duration_ns_max = @import("../text_transfer.zig").duration_ns_max;
const known = @import("server.zig").known;
const text_names = @import("../clipboard.zig").text_names;
const now_ns = @import("../clock.zig").now_ns;
const WindowIndex = stdx.WindowIndex;

/// All of them are given as UTF-8.
pub const text_atoms = atoms: {
    var atoms: [text_names.len]Atom = undefined;
    for (text_names, &atoms) |name, *atom| atom.* = @field(Atom, name);
    break :atoms atoms;
};

/// Programs that take something at the same time. What is above this gets nothing.
const sendings_max = 8;
/// What a program offers has fewer names than these.
const names_bytes_max = 4 << 10;

/// What this app has for others, and which program they ask.
pub const Source = enum { clipboard, primary, drag };

/// Something that comes from another program, in one piece or in many.
pub const Reading = struct {
    asked: Asked,
    room: []u8,
    size: u64 = 0,
    /// It comes in pieces, and this is not the first one.
    in_pieces: bool = false,
    due_ns: u64,

    pub const Asked = struct { selection: u32, target: u32, property: u32, time: u32 };

    pub const Result = union(enum) { waiting, failed, too_long, whole: []const u8 };

    pub fn start(
        server: *const Server,
        window: u32,
        asked: Asked,
        room: []u8,
    ) Reading {
        server.delete_property(window, asked.property);
        server.send(&wire.Convert{
            .head = .{ .major = 24 },
            .requestor = window,
            .selection = asked.selection,
            .target = asked.target,
            .property = asked.property,
            .time = asked.time,
        }, "");
        return .{
            .asked = asked,
            .room = room,
            .due_ns = now_ns() + duration_ns_max,
        };
    }

    /// The other program answered: the first piece, or that it does not have it.
    pub fn answered(reading: *Reading, server: *const Server, window: u32, event: View) Result {
        const property = event.read(u32, 20);
        // A program that was too slow answers late, and that is not what was asked for last.
        const asked = reading.asked;
        if (event.read(u32, 12) != asked.selection or event.read(u32, 16) != asked.target or
            event.read(u32, 4) != asked.time) return .waiting;
        if (property != 0 and property != asked.property) return .waiting;
        if (property == 0) return .failed;
        const first = reading.take(server, window) orelse return .failed;
        defer first.deinit();
        if (first.kind() == server.atom(.INCR)) {
            reading.in_pieces = true;
            return .waiting;
        }
        return reading.add(first) orelse reading.end();
    }

    /// Another piece is there.
    pub fn changed(reading: *Reading, server: *const Server, window: u32) Result {
        if (!reading.in_pieces) return .waiting;
        const property = reading.take(server, window) orelse return .failed;
        defer property.deinit();
        // Another program that takes it first cuts nothing off.
        if (property.kind() == 0) return .waiting;
        // An empty one is the end.
        if (property.value().len == 0) return reading.end();
        return reading.add(property) orelse .waiting;
    }

    /// Taking it says that the next one may come.
    fn take(reading: *const Reading, server: *const Server, window: u32) ?Property {
        const size_max: u32 = @intCast(reading.room.len + 4);
        return server.get_property(window, reading.asked.property, size_max, .delete);
    }

    fn add(reading: *Reading, property: Property) ?Result {
        const bytes = property.value();
        if (property.after() > 0 or bytes.len > reading.room.len - reading.size) return .too_long;
        @memcpy(reading.room[reading.size..][0..bytes.len], bytes);
        reading.size += bytes.len;
        reading.due_ns = now_ns() + duration_ns_max;
        return null;
    }

    fn end(reading: *const Reading) Result {
        // The room has one byte that is too much.
        if (reading.size >= reading.room.len) return .too_long;
        return .{ .whole = reading.room[0..reading.size] };
    }
};

/// Where the other programs write what they are asked for. One that did not end may still write
/// there, a piece each time that something is deleted, so the next one writes in the other.
pub const Turns = struct {
    is_second: bool = false,

    pub fn choose(turns: Turns, places: [2]Atom) Atom {
        return places[@intFromBool(turns.is_second)];
    }

    pub fn change(turns: *Turns) void {
        turns.is_second = !turns.is_second;
    }
};

/// Something large that another program is taking.
const Sending = struct {
    of: Source,
    window: u32,
    property: u32,
    target: u32,
    rest: []const u8,
    is_last: bool = false,
    due_ns: u64,
};

pub const X11Clipboard = struct {
    server: *const Server,
    queue: *EventQueue,
    pointer: *X11Pointer,
    memory: *ClipboardMemory,
    /// The first window of the app, which asks for all of them.
    window: u32,
    /// What the app copied and nobody replaced.
    own: std.EnumArray(Source, ?Own) = .initFill(null),
    reading: ?struct { from: Selection, kind: Kind, step: Step, part: Reading } = null,
    turns: Turns = .{},
    /// What the other program offers. The app says how long a text may be, and not how many names.
    names: [names_bytes_max]u8 align(4) = undefined,
    sendings: [sendings_max]?Sending = @splat(null),
    drag: X11Drag,
    /// What the app looked for last, which no other program hears.
    searched: Kept = .{},

    const Step = enum { names, bytes };

    const Own = struct {
        bytes: []const u8,
        is: enum { text, picture, files },
        time: u32,
    };

    /// In place, because its parts point to it.
    pub fn init(
        clipboard: *X11Clipboard,
        server: *const Server,
        queue: *EventQueue,
        pointer: *X11Pointer,
        memory: *ClipboardMemory,
        window: u32,
    ) void {
        clipboard.* = .{
            .server = server,
            .queue = queue,
            .pointer = pointer,
            .memory = memory,
            .window = window,
            .drag = .{ .clipboard = clipboard },
        };
    }

    pub fn access(clipboard: *X11Clipboard) Clipboard {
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
        const clipboard: *X11Clipboard = @ptrCast(@alignCast(context));
        return clipboard.drag.start(window, what);
    }

    fn write(
        context: *anyopaque,
        to: Selection,
        kind: Kind,
        bytes: []const u8,
    ) Clipboard.WriteError!void {
        const clipboard: *X11Clipboard = @ptrCast(@alignCast(context));
        if (to == .search) {
            clipboard.searched = try clipboard.memory.keep(to, kind, bytes);
            return;
        }
        const time = clipboard.pointer.time orelse return error.NotAvailable;
        if (bytes.len > clipboard.memory.limits.of(kind)) return error.TooLong;
        const source: Source = if (to == .primary) .primary else .clipboard;
        clipboard.stop_sending(source);
        const kept = try clipboard.memory.keep(to, kind, bytes);
        const is_ours = clipboard.offer(source, .{
            .bytes = kept.bytes,
            .is = if (kind == .text) .text else .picture,
            .time = time,
        });
        if (!is_ours) return error.NotAvailable;
    }

    /// From here on the other programs ask this one. Returns false when another one copied
    /// something after `own.time`, which stays.
    pub fn offer(clipboard: *X11Clipboard, source: Source, own: Own) bool {
        const selection = clipboard.selection_of(source);
        clipboard.server.send(&wire.SetOwner{
            .head = .{ .major = 22 },
            .window = clipboard.window,
            .selection = selection,
            .time = own.time,
        }, "");
        const is_ours = clipboard.server.owner_of(selection) == clipboard.window;
        clipboard.own.set(source, if (is_ours) own else null);
        return is_ours;
    }

    pub fn selection_of(clipboard: *const X11Clipboard, source: Source) u32 {
        return switch (source) {
            .clipboard => clipboard.server.atom(.CLIPBOARD),
            .primary => known.primary,
            .drag => clipboard.server.atom(.XdndSelection),
        };
    }

    fn source_of(clipboard: *const X11Clipboard, selection: u32) ?Source {
        return for (std.enums.values(Source)) |source| {
            if (clipboard.selection_of(source) == selection) break source;
        } else null;
    }

    fn read(context: *anyopaque, from: Selection, kind: Kind) bool {
        const clipboard: *X11Clipboard = @ptrCast(@alignCast(context));
        // Its text is in the memory that another one would need.
        if (clipboard.reading != null or clipboard.queue.has_answer()) return false;
        const source: Source = switch (from) {
            .search => {
                clipboard.answer(from, kind, clipboard.memory.arrive(clipboard.searched, kind));
                return true;
            },
            .clipboard => .clipboard,
            .primary => .primary,
        };
        if (clipboard.own.get(source)) |own| {
            const kept: Kept = .{
                .kind = if (own.is == .picture) .picture else .text,
                .bytes = own.bytes,
            };
            clipboard.answer(from, kind, clipboard.memory.arrive(kept, kind));
            return true;
        }
        clipboard.reading = .{
            .from = from,
            .kind = kind,
            .step = .names,
            .part = clipboard.ask(source, .TARGETS, &clipboard.names),
        };
        return true;
    }

    fn ask(clipboard: *X11Clipboard, source: Source, target: Atom, room: []u8) Reading {
        const property = clipboard.turns.choose(.{ .GPUZI_TRANSFER, .GPUZI_TRANSFER_2 });
        return .start(clipboard.server, clipboard.window, .{
            .selection = clipboard.selection_of(source),
            .target = clipboard.server.atom(target),
            .property = clipboard.server.atom(property),
            .time = clipboard.pointer.time orelse 0,
        }, room);
    }

    fn answer(
        clipboard: *X11Clipboard,
        from: Selection,
        kind: Kind,
        result: ClipboardAnswer.Result,
    ) void {
        const news: ClipboardAnswer = .{ .from = from, .kind = kind, .result = result };
        clipboard.queue.push(now_ns(), .{ .clipboard = news });
    }

    /// `SelectionNotify`: what this app asked for is there, or is not.
    pub fn arrived(clipboard: *X11Clipboard, event: View) void {
        const selection = event.read(u32, 12);
        const dragged = clipboard.server.atom(.XdndSelection);
        if (selection == dragged) return clipboard.drag.arrived(event);
        const reading = &(clipboard.reading orelse return);
        const result = reading.part.answered(clipboard.server, clipboard.window, event);
        clipboard.go_on(result);
    }

    /// `PropertyNotify` of any window: a piece came, or one was taken.
    pub fn property_changed(clipboard: *X11Clipboard, event: View) void {
        const window = event.read(u32, 4);
        const property = event.read(u32, 8);
        const is_new = event.read(u8, 16) == 0;
        if (is_new) {
            if (window != clipboard.window) return;
            clipboard.drag.property_changed(property);
            const reading = &(clipboard.reading orelse return);
            if (reading.part.asked.property != property or !reading.part.in_pieces) return;
            return clipboard.go_on(reading.part.changed(clipboard.server, window));
        }
        for (&clipboard.sendings) |*slot| {
            const sending = &(slot.* orelse continue);
            if (sending.window != window or sending.property != property) continue;
            if (sending.is_last) slot.* = null else clipboard.send_piece(sending);
        }
    }

    fn go_on(clipboard: *X11Clipboard, result: Reading.Result) void {
        const reading = &clipboard.reading.?;
        const bytes = switch (result) {
            .waiting => return,
            .failed => return clipboard.finish(if (reading.step == .names) .nothing else .failed),
            .too_long => return clipboard.finish(.too_long),
            .whole => |bytes| bytes,
        };
        if (reading.step == .names) {
            const target = clipboard.best_name(reading.kind, bytes) orelse {
                return clipboard.finish(.nothing);
            };
            const source: Source = if (reading.from == .primary) .primary else .clipboard;
            reading.step = .bytes;
            reading.part = clipboard.ask(source, target, clipboard.memory.room_for(reading.kind));
            return;
        }
        if (bytes.len == 0) return clipboard.finish(.nothing);
        clipboard.finish(switch (reading.kind) {
            .text => if (std.unicode.utf8ValidateSlice(bytes))
                .{ .text = bytes }
            else
                .not_text,
            .picture => .{ .picture = bytes },
        });
    }

    fn finish(clipboard: *X11Clipboard, result: ClipboardAnswer.Result) void {
        const reading = clipboard.reading.?;
        clipboard.reading = null;
        switch (result) {
            .too_slow, .too_long, .failed => clipboard.turns.change(),
            else => {},
        }
        clipboard.answer(reading.from, reading.kind, result);
    }

    fn best_name(clipboard: *const X11Clipboard, kind: Kind, names: []const u8) ?Atom {
        if (kind == .picture) {
            return if (clipboard.is_among(.@"image/png", names)) .@"image/png" else null;
        }
        return clipboard.best_text(names);
    }

    pub fn best_text(clipboard: *const X11Clipboard, names: []const u8) ?Atom {
        return for (text_atoms) |name| {
            if (clipboard.is_among(name, names)) break name;
        } else null;
    }

    pub fn is_among(clipboard: *const X11Clipboard, wanted: Atom, names: []const u8) bool {
        var at: usize = 0;
        while (wire.value(u32, names, at)) |name| : (at += 4) {
            if (name == clipboard.server.atom(wanted)) return true;
        }
        return false;
    }

    /// `SelectionClear`: another program copied something.
    pub fn lost(clipboard: *X11Clipboard, event: View) void {
        const source = clipboard.source_of(event.read(u32, 12)) orelse return;
        const own = clipboard.own.get(source) orelse return;
        // It may come after this app copied again, and then it is of the copy before. The clock of
        // the server starts again after 49 days.
        const since: i32 = @bitCast(own.time -% event.read(u32, 4));
        if (since > 0) return;
        clipboard.own.set(source, null);
    }

    /// `SelectionRequest`: another program wants what this one has.
    pub fn asked(clipboard: *X11Clipboard, event: View) void {
        const requestor = event.read(u32, 12);
        const target = event.read(u32, 20);
        // Very old programs name no property.
        const named = event.read(u32, 24);
        const property = if (named != 0) named else target;
        // Who asks again in the same place gave up on what was on its way there.
        for (&clipboard.sendings) |*slot| if (slot.*) |sending| {
            if (sending.window == requestor and sending.property == property) slot.* = null;
        };
        const source = clipboard.source_of(event.read(u32, 16));
        const is_given = if (source) |some|
            clipboard.give(some, requestor, target, property)
        else
            false;
        var notify: [32]u8 = @splat(0);
        const selection_notify = 31;
        notify[0] = selection_notify;
        for ([_]u32{
            event.read(u32, 4),            requestor, event.read(u32, 16), target,
            if (is_given) property else 0,
        }, 1..) |number, index| notify[index * 4 ..][0..4].* = @bitCast(number);
        clipboard.server.send_event(requestor, 0, notify);
    }

    fn give(
        clipboard: *X11Clipboard,
        source: Source,
        window: u32,
        target: u32,
        property: u32,
    ) bool {
        const server = clipboard.server;
        const own = clipboard.own.get(source) orelse return false;
        var names: [text_atoms.len + 2]u32 = undefined;
        names[0] = server.atom(.TARGETS);
        names[1] = server.atom(.TIMESTAMP);
        const count: usize = switch (own.is) {
            .text => all: {
                for (text_atoms, names[2..]) |name, *to| to.* = server.atom(name);
                break :all names.len;
            },
            .picture, .files => one: {
                names[2] = server.atom(if (own.is == .files) .@"text/uri-list" else .@"image/png");
                break :one 3;
            },
        };
        if (target == names[0]) {
            server.set_numbers(window, property, known.atom, names[0..count]);
            return true;
        }
        const integer = 19;
        if (target == names[1]) {
            server.set_numbers(window, property, integer, &.{own.time});
            return true;
        }
        if (std.mem.findScalar(u32, names[2..count], target) == null) return false;
        if (own.bytes.len <= clipboard.piece_max()) {
            server.set_text(window, property, target, own.bytes);
            return true;
        }
        return clipboard.start_sending(source, window, target, property, own.bytes);
    }

    /// A quarter of what a request may be, as the documents of X11 say, or less.
    fn piece_max(clipboard: *const X11Clipboard) usize {
        return @min(clipboard.server.screen.request_max / 4, 256 << 10);
    }

    fn start_sending(
        clipboard: *X11Clipboard,
        of: Source,
        window: u32,
        target: u32,
        property: u32,
        bytes: []const u8,
    ) bool {
        const slot = for (&clipboard.sendings) |*slot| {
            if (slot.* == null) break slot;
        } else return false;
        const server = clipboard.server;
        // To hear when each piece is taken. Any program may name the window of this one, which
        // hears that and much more already.
        if (window != clipboard.window) server.watch(window, true);
        server.set_numbers(window, property, server.atom(.INCR), &.{@intCast(bytes.len)});
        slot.* = .{
            .of = of,
            .window = window,
            .property = property,
            .target = target,
            .rest = bytes,
            .due_ns = now_ns() + duration_ns_max,
        };
        return true;
    }

    pub fn is_sending_to(clipboard: *const X11Clipboard, window: u32) bool {
        for (clipboard.sendings) |slot| if (slot) |sending| {
            if (sending.window == window) return true;
        };
        return false;
    }

    fn send_piece(clipboard: *X11Clipboard, sending: *Sending) void {
        const size = @min(sending.rest.len, clipboard.piece_max());
        // An empty one says that it was the last.
        sending.is_last = size == 0;
        sending.due_ns = now_ns() + duration_ns_max;
        const piece = sending.rest[0..size];
        clipboard.server.set_text(sending.window, sending.property, sending.target, piece);
        sending.rest = sending.rest[size..];
    }

    /// Its bytes are about to change.
    pub fn stop_sending(clipboard: *X11Clipboard, of: Source) void {
        for (&clipboard.sendings) |*slot| {
            if (slot.*) |sending| if (sending.of == of) {
                slot.* = null;
            };
        }
    }

    /// A program that stopped answering is not waited for.
    pub fn prepare_wait(clipboard: *const X11Clipboard, list: *PollList) void {
        if (clipboard.reading) |*reading| list.wake_by(reading.part.due_ns);
        if (clipboard.drag.reading) |*reading| list.wake_by(reading.part.due_ns);
        if (clipboard.drag.going) |going| if (going.due_ns) |due_ns| list.wake_by(due_ns);
        for (clipboard.sendings) |slot| if (slot) |sending| list.wake_by(sending.due_ns);
    }

    pub fn after_wait(clipboard: *X11Clipboard) void {
        const now = now_ns();
        if (clipboard.reading) |*reading| {
            if (now >= reading.part.due_ns) clipboard.finish(.too_slow);
        }
        clipboard.drag.after_wait(now);
        for (&clipboard.sendings) |*slot| if (slot.*) |sending| {
            if (now >= sending.due_ns) slot.* = null;
        };
    }
};
