//! The shortcuts that the app hears in any app of a Linux desktop, with the portal
//! `org.freedesktop.portal.GlobalShortcuts`. What the app wants is in `ShortcutBooks`. The person
//! says which ones there are and with which keys, today or another day.
//!
//! A session binds a whole list, once. For another list there is another session.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const KeptPath = @import("bus/kept_path.zig").KeptPath;
const Message = @import("bus/envelope.zig").Message;
const Serial = @import("bus/envelope.zig").Serial;
const Reader = @import("bus/reader.zig").Reader;
const ShortcutBooks = @import("global_shortcuts.zig").ShortcutBooks;
const assert = stdx.assert;

const portal = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";
pub const interface = "org.freedesktop.portal.GlobalShortcuts";
const request = "org.freedesktop.portal.Request";
const session_interface = "org.freedesktop.portal.Session";

/// What the bus has to hear at the start.
pub const rule = "type='signal',sender='" ++ portal ++ "',interface='" ++ interface ++ "'";

/// Says which app this is, before anything else is asked. The portal knows it by itself only of
/// those in a sandbox, and some desktops give their shortcuts to no other.
pub fn introduce(bus: *Bus, id: []const u8) void {
    var draft = bus.start(.{
        .kind = .call,
        .wants_no_reply = true,
        .destination = portal,
        .path = portal_path,
        .interface = "org.freedesktop.host.portal.Registry",
        .member = "Register",
        .signature = "sa{sv}",
    });
    draft.values.text(id);
    draft.values.close_array(draft.values.open_array("{sv}"));
    // The portals of before do not have it, and ask the system.
    _ = draft.send() catch return;
}

pub const ShortcutPortal = struct {
    step: Step = .idle,
    /// Of the call that waits for its first answer. Null when it came.
    serial: ?Serial = null,
    /// How the portal calls the question that waits for the second one.
    question: KeptPath = .{},
    session: KeptPath = .{},
    /// The portal went away with what it had, and another one may come.
    is_lost: bool = false,

    const Step = enum { idle, creates, binds, bound };

    /// The books have another list.
    pub fn ask(shortcuts: *ShortcutPortal, bus: *Bus, books: *ShortcutBooks) void {
        shortcuts.is_lost = false;
        // The list is read once the session is there.
        if (shortcuts.step == .creates) return;
        shortcuts.close(bus);
        if (books.asked().len == 0) return;
        shortcuts.create(bus) catch shortcuts.end(bus, books, .missing);
    }

    fn create(shortcuts: *ShortcutPortal, bus: *Bus) error{NotSent}!void {
        var draft = call(bus, "CreateSession", "a{sv}");
        const options = draft.values.open_array("{sv}");
        put_name(&draft, "session_handle_token");
        put_name(&draft, "handle_token");
        draft.values.close_array(options);
        try shortcuts.wait(.creates, &draft);
    }

    fn bind(shortcuts: *ShortcutPortal, bus: *Bus, books: *const ShortcutBooks) !void {
        var draft = call(bus, "BindShortcuts", "oa(sa{sv})sa{sv}");
        const values = &draft.values;
        values.path(shortcuts.session.slice());
        const all = values.open_array("(sa{sv})");
        for (books.asked()) |*one| {
            values.structure();
            values.text(one.name);
            const options = values.open_array("{sv}");
            values.structure();
            values.string("description");
            values.variant("s");
            values.text(one.description);
            var room: [trigger_max]u8 = undefined;
            if (trigger_of(one.stroke, &room)) |trigger| {
                values.option("preferred_trigger", .{ .string = trigger });
            }
            values.close_array(options);
        }
        values.close_array(all);
        // Of no window: the app may have none.
        values.string("");
        const options = values.open_array("{sv}");
        put_name(&draft, "handle_token");
        values.close_array(options);
        try shortcuts.wait(.binds, &draft);
    }

    fn call(bus: *Bus, member: []const u8, signature: []const u8) Bus.Draft {
        return bus.start(.{
            .kind = .call,
            .destination = portal,
            .path = portal_path,
            .interface = interface,
            .member = member,
            .signature = signature,
        });
    }

    /// Another one for each question, as the ones about the screen.
    fn put_name(draft: *Bus.Draft, option: []const u8) void {
        var room: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&room, "gpuzi{d}", .{draft.serial}) catch unreachable;
        draft.values.option(option, .{ .string = name });
    }

    fn wait(shortcuts: *ShortcutPortal, step: Step, draft: *Bus.Draft) error{NotSent}!void {
        shortcuts.serial = try draft.send();
        shortcuts.question.size = 0;
        shortcuts.step = step;
    }

    fn end(
        shortcuts: *ShortcutPortal,
        bus: *Bus,
        books: *ShortcutBooks,
        why: stdx.GlobalShortcutNews.What,
    ) void {
        shortcuts.close(bus);
        books.answer_all(why);
    }

    fn close(shortcuts: *ShortcutPortal, bus: *Bus) void {
        if (shortcuts.question.size > 0) hang_up(bus, shortcuts.question.slice(), request);
        if (shortcuts.session.size > 0) hang_up(bus, shortcuts.session.slice(), session_interface);
        shortcuts.* = .{ .is_lost = shortcuts.is_lost };
    }

    fn hang_up(bus: *Bus, path: []const u8, of: []const u8) void {
        var draft = bus.start(.{
            .kind = .call,
            .wants_no_reply = true,
            .destination = portal,
            .path = path,
            .interface = of,
            .member = "Close",
        });
        // The desktop closes it when the app ends.
        _ = draft.send() catch return;
    }

    /// The bus or the portal is gone.
    pub fn give_up(shortcuts: *ShortcutPortal, books: *ShortcutBooks) void {
        if (books.asked().len == 0) return;
        shortcuts.* = .{ .is_lost = true };
        books.answer_all(.missing);
    }

    /// There is a portal. If the last one had shortcuts of the app, this one hears of them.
    pub fn hear_owner(shortcuts: *ShortcutPortal, bus: *Bus, books: *ShortcutBooks) void {
        if (shortcuts.is_lost) shortcuts.ask(bus, books);
    }

    /// The first answer. False when it is of something else.
    pub fn hear_answer(
        shortcuts: *ShortcutPortal,
        bus: *Bus,
        books: *ShortcutBooks,
        message: *const Message,
    ) bool {
        if (!message.head.answers(shortcuts.serial)) return false;
        shortcuts.serial = null;
        var body = message.body;
        const is_good = message.head.kind == .reply and !message.is_cut;
        const path = if (is_good) body.string() catch "" else "";
        shortcuts.question.keep(path) catch {
            shortcuts.question.size = 0;
        };
        if (shortcuts.question.size > 0) return true;
        // Who refuses to start does not have them, and who refuses the list does not want it.
        shortcuts.end(bus, books, if (shortcuts.step == .creates) .missing else .refused);
        return true;
    }

    /// Whoever calls knows that it is of the portal. Returns the word for a window to come to the
    /// front, when one came with a press.
    pub fn hear_signal(
        shortcuts: *ShortcutPortal,
        bus: *Bus,
        books: *ShortcutBooks,
        message: *const Message,
    ) Reader.Error!?[]const u8 {
        const path = message.head.path;
        if (message.is_signal(request, "Response")) {
            const question = &shortcuts.question;
            if (question.size == 0 or !std.mem.eql(u8, path, question.slice())) return null;
            question.size = 0;
            shortcuts.hear_response(bus, books, message) catch {
                const has_session = shortcuts.step == .binds;
                shortcuts.end(bus, books, if (has_session) .refused else .missing);
            };
            return null;
        }
        if (shortcuts.session.size == 0) return null;
        if (message.is_signal(session_interface, "Closed")) {
            if (!std.mem.eql(u8, path, shortcuts.session.slice())) return null;
            shortcuts.session.size = 0;
            shortcuts.end(bus, books, .refused);
            return null;
        }
        if (shortcuts.step != .bound or message.is_cut) return null;
        const has_press = message.is_signal(interface, "Activated");
        if (!has_press and !message.is_signal(interface, "ShortcutsChanged")) return null;
        var body = message.body;
        if (!std.mem.eql(u8, try body.string(), shortcuts.session.slice())) return null;
        if (!has_press) {
            try hear_list(books, &body);
            return null;
        }
        return hear_press(books, &body);
    }

    fn hear_press(books: *ShortcutBooks, body: *Reader) Reader.Error!?[]const u8 {
        const index = find(books, try body.string()) orelse return null;
        // One that the person took from the app is not heard, whatever is on its way.
        if (!books.is_ready(index)) return null;
        books.press(index);
        _ = try body.number(u64);
        var options = try body.open(.array);
        while (options.has_more()) {
            var pair = try options.open(.entry);
            if (!std.mem.eql(u8, try pair.string(), "activation_token")) continue;
            var held = try pair.open(.variant);
            return try held.string();
        }
        return null;
    }

    fn hear_response(
        shortcuts: *ShortcutPortal,
        bus: *Bus,
        books: *ShortcutBooks,
        message: *const Message,
    ) !void {
        if (message.is_cut) return error.TooLong;
        var body = message.body;
        if (try body.number(u32) != 0) return error.Refused;
        const wanted = if (shortcuts.step == .creates) "session_handle" else "shortcuts";
        var results = try body.open(.array);
        while (results.has_more()) {
            var pair = try results.open(.entry);
            if (!std.mem.eql(u8, try pair.string(), wanted)) continue;
            var held = try pair.open(.variant);
            if (shortcuts.step == .creates) {
                try shortcuts.session.keep(try held.string());
                // The app may have changed its mind.
                if (books.asked().len == 0) return shortcuts.close(bus);
                return shortcuts.bind(bus, books) catch shortcuts.end(bus, books, .refused);
            }
            try hear_list(books, &held);
            shortcuts.step = .bound;
            return;
        }
        return error.NotSaid;
    }

    /// The ones that there are now. Of the rest the person said no.
    fn hear_list(books: *ShortcutBooks, body: *Reader) Reader.Error!void {
        var is_there: [stdx.GlobalShortcut.count_max]bool = @splat(false);
        var all = try body.open(.array);
        while (all.has_more()) {
            var one = try all.open(.structure);
            const index = find(books, try one.string()) orelse continue;
            var keys: []const u8 = "";
            var options = try one.open(.array);
            while (options.has_more()) {
                var pair = try options.open(.entry);
                if (!std.mem.eql(u8, try pair.string(), "trigger_description")) continue;
                var held = try pair.open(.variant);
                keys = try held.string();
            }
            is_there[index] = true;
            books.answer(index, .ready, keys);
        }
        for (is_there[0..books.asked().len], 0..) |has_it, index| {
            if (!has_it) books.answer(index, .refused, "");
        }
    }

    fn find(books: *const ShortcutBooks, name: []const u8) ?usize {
        for (books.asked(), 0..) |*one, index| if (std.mem.eql(u8, one.name, name)) return index;
        return null;
    }
};

const trigger_max = "CTRL+ALT+SHIFT+LOGO+".len + 16;

/// The keys as the desktops of Linux agreed to write them: the modifiers, and the name that X11
/// has for the key. Null for one that has none.
fn trigger_of(stroke: stdx.Stroke, room: *[trigger_max]u8) ?[]const u8 {
    var text: std.Io.Writer = .fixed(room);
    const held = stroke.modifiers;
    for ([_]bool{ held.ctrl, held.alt, held.shift, held.super }, [_][]const u8{
        "CTRL+",
        "ALT+",
        "SHIFT+",
        "LOGO+",
    }) |is_held, name| {
        if (is_held) text.writeAll(name) catch unreachable;
    }
    const number = @backingInt(stroke.symbol);
    const known: ?[]const u8 = switch (stroke.symbol) {
        .backspace => "BackSpace",
        .tab => "Tab",
        .enter => "Return",
        .escape => "Escape",
        .home => "Home",
        .left => "Left",
        .up => "Up",
        .right => "Right",
        .down => "Down",
        .page_up => "Page_Up",
        .page_down => "Page_Down",
        .end => "End",
        .insert => "Insert",
        .menu => "Menu",
        .delete => "Delete",
        else => null,
    };
    const first = @backingInt(stdx.Symbol.f1);
    if (known) |name| {
        text.writeAll(name) catch unreachable;
    } else if (number >= first and number <= @backingInt(stdx.Symbol.f12)) {
        text.print("F{d}", .{number - first + 1}) catch unreachable;
    } else {
        const code = if (number < 0x100) number else number ^ 1 << 24;
        if (code < ' ' or code > std.math.maxInt(u21)) return null;
        // The rest of them have words that nobody has to know: any may be said by its number.
        if (code < 0x80 and std.ascii.isAlphanumeric(@intCast(code))) {
            text.writeByte(@intCast(code)) catch unreachable;
        } else text.print("U{X:0>4}", .{code}) catch unreachable;
    }
    return text.buffered();
}

test "shortcut portal: the keys as the desktops write them" {
    var room: [trigger_max]u8 = undefined;
    for ([_][2][]const u8{
        .{ "ctrl+alt+k", "CTRL+ALT+k" },
        .{ "super+shift+f12", "SHIFT+LOGO+F12" },
        .{ "enter", "Return" },
        .{ "ctrl+space", "CTRL+U0020" },
        .{ "ctrl+ñ", "CTRL+U00F1" },
        .{ "alt+7", "ALT+7" },
        .{ "ctrl+shift+alt+super+page_down", "CTRL+ALT+SHIFT+LOGO+Page_Down" },
    }) |case| {
        const stroke: stdx.Stroke = try .parse(case[0]);
        try std.testing.expectEqualStrings(case[1], trigger_of(stroke, &room).?);
    }
    const music: stdx.Stroke = .{ .symbol = @fromBackingInt(0x1008ff14) };
    try std.testing.expectEqual(null, trigger_of(music, &room));
}
