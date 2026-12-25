//! Seeing the screen or a window of another program, with the portal of the desktop (ADR 0133). It
//! asks the person which one, and then says where PipeWire has its pictures.
//!
//! Each question to the portal has two answers: how it calls the question, and later what became
//! of it. The next one waits for both.

const std = @import("std");
const stdx = @import("stdx");
const sockets = @import("system.zig").sockets;
const Bus = @import("bus/bus.zig").Bus;
const KeptPath = @import("bus/kept_path.zig").KeptPath;
const Library = @import("pipewire/library.zig").Library;
const Message = @import("bus/envelope.zig").Message;
const Serial = @import("bus/envelope.zig").Serial;
const PollList = @import("poll_list.zig").PollList;
const Reader = @import("bus/reader.zig").Reader;
const Stream = @import("pipewire/stream.zig").Stream;
const assert = stdx.assert;

const portal = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";
const interface = "org.freedesktop.portal.ScreenCast";
const request = "org.freedesktop.portal.Request";
const session_interface = "org.freedesktop.portal.Session";
const kind_screen = 1;
const kind_window = 2;
const pointer_hidden = 1;
const pointer_in_picture = 2;

pub const ScreenCast = struct {
    step: Step = .idle,
    asked: stdx.ScreenAsked = .{},
    /// Of the call that waits for its first answer. Null when it came.
    serial: ?Serial = null,
    /// How the portal calls the question that waits for the second one.
    question: KeptPath = .{},
    session: KeptPath = .{},
    /// How the portal calls the window that asked.
    parent: [128]u8 = undefined,
    parent_size: u8 = 0,
    /// What the desktop can show, and after the choice how PipeWire calls it.
    node: u32 = 0,
    /// Of what is shown elsewhere.
    picture: ?stdx.VideoFrame = null,
    stream: Stream = undefined,
    /// It ended, and the app was not told yet.
    news: ?stdx.ScreenNews.What = null,
    has_frame: bool = false,
    /// A test has its own.
    open_library: *const fn () ?Library = &Library.open,

    /// What waits for an answer. The dialog is there in `starts`.
    const Step = enum {
        idle,
        asks_kinds,
        creates,
        selects,
        starts,
        opens,
        streams,
        /// The app does not want it any more, and nobody said yet how to call it.
        leaves,
        /// A script says what is seen.
        elsewhere,
    };

    /// One that is about to be left counts, because nobody hears of it any more.
    pub fn is_idle(cast: *const ScreenCast) bool {
        return cast.step == .idle or cast.step == .leaves;
    }

    /// For a script, which says itself what happens.
    pub fn pretend(cast: *ScreenCast) void {
        assert(cast.step == .idle);
        cast.reset();
        cast.step = .elsewhere;
    }

    /// There is a new picture of what is shown elsewhere. It is valid until the next one.
    pub fn show_elsewhere(cast: *ScreenCast, picture: stdx.VideoFrame) void {
        if (cast.step != .elsewhere) return;
        cast.picture = picture;
        cast.has_frame = true;
    }

    pub fn end_elsewhere(cast: *ScreenCast, why: stdx.ScreenNews.What) void {
        if (cast.step != .elsewhere) return;
        cast.reset();
        cast.news = why;
    }

    /// Only when it is idle. What becomes of it is news.
    pub fn ask(cast: *ScreenCast, bus: *Bus, parent: []const u8, asked: stdx.ScreenAsked) void {
        assert(cast.is_idle());
        // The session that was about to be left is as good as a new one.
        if (cast.step == .leaves) cast.step = .creates else cast.reset();
        cast.asked = asked;
        cast.parent_size = 0;
        if (parent.len <= cast.parent.len) {
            @memcpy(cast.parent[0..parent.len], parent);
            cast.parent_size = @intCast(parent.len);
        }
        if (cast.step == .idle) cast.ask_kinds(bus) catch cast.end(bus, .failed);
    }

    fn reset(cast: *ScreenCast) void {
        cast.* = .{ .open_library = cast.open_library };
    }

    /// The portal refuses to show what it does not have, so it is asked first.
    fn ask_kinds(cast: *ScreenCast, bus: *Bus) error{NotSent}!void {
        const properties = "org.freedesktop.DBus.Properties";
        var draft = call(bus, portal_path, properties, "Get", "ss");
        draft.values.string(interface);
        draft.values.string("AvailableSourceTypes");
        try cast.wait(.asks_kinds, &draft);
    }

    fn create(cast: *ScreenCast, bus: *Bus) error{NotSent}!void {
        var draft = call(bus, portal_path, interface, "CreateSession", "a{sv}");
        const options = draft.values.open_array("{sv}");
        put_name(&draft, "session_handle_token");
        put_name(&draft, "handle_token");
        draft.values.close_array(options);
        try cast.wait(.creates, &draft);
    }

    fn wanted_kinds(cast: *const ScreenCast) error{NoneOfThem}!u32 {
        const wanted: u32 = switch (cast.asked.kinds) {
            .any => kind_screen | kind_window,
            .screens => kind_screen,
            .windows => kind_window,
        };
        return if (cast.node & wanted == 0) error.NoneOfThem else cast.node & wanted;
    }

    fn select(cast: *ScreenCast, bus: *Bus) error{ NotSent, NoneOfThem }!void {
        const kinds = try cast.wanted_kinds();
        var draft = call(bus, portal_path, interface, "SelectSources", "oa{sv}");
        const values = &draft.values;
        values.path(cast.session.slice());
        const options = values.open_array("{sv}");
        put_name(&draft, "handle_token");
        put_number(values, "types", kinds);
        const pointer: u32 = if (cast.asked.shows_pointer) pointer_in_picture else pointer_hidden;
        put_number(values, "cursor_mode", pointer);
        values.close_array(options);
        try cast.wait(.selects, &draft);
    }

    fn start(cast: *ScreenCast, bus: *Bus) error{NotSent}!void {
        var draft = call(bus, portal_path, interface, "Start", "osa{sv}");
        draft.values.path(cast.session.slice());
        draft.values.string(cast.parent[0..cast.parent_size]);
        const options = draft.values.open_array("{sv}");
        put_name(&draft, "handle_token");
        draft.values.close_array(options);
        try cast.wait(.starts, &draft);
    }

    fn open_remote(cast: *ScreenCast, bus: *Bus) error{NotSent}!void {
        var draft = call(bus, portal_path, interface, "OpenPipeWireRemote", "oa{sv}");
        draft.values.path(cast.session.slice());
        draft.values.close_array(draft.values.open_array("{sv}"));
        try cast.wait(.opens, &draft);
    }

    /// Another one for each question. Without it all of them have the same name, and the portal of
    /// Hyprland refuses the second one. They are of this connection, so nobody else has them.
    fn put_name(draft: *Bus.Draft, option: []const u8) void {
        var room: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&room, "gpuzi{d}", .{draft.serial}) catch unreachable;
        draft.values.option(option, .{ .string = name });
    }

    fn put_number(values: anytype, name: []const u8, number: u32) void {
        values.structure();
        values.string(name);
        values.variant("u");
        values.number(u32, number);
    }

    fn call(
        bus: *Bus,
        path: []const u8,
        of: []const u8,
        member: []const u8,
        signature: []const u8,
    ) Bus.Draft {
        return bus.start(.{
            .kind = .call,
            .destination = portal,
            .path = path,
            .interface = of,
            .member = member,
            .signature = signature,
        });
    }

    fn wait(cast: *ScreenCast, step: Step, draft: *Bus.Draft) error{NotSent}!void {
        cast.serial = try draft.send();
        cast.question.size = 0;
        cast.step = step;
    }

    /// The app does not want to see it any more. Nothing else is heard of it.
    pub fn stop(cast: *ScreenCast, bus: *Bus) void {
        cast.close(bus);
        cast.news = null;
        cast.has_frame = false;
    }

    /// The bus or the portal is gone.
    pub fn give_up(cast: *ScreenCast) void {
        switch (cast.step) {
            .idle, .elsewhere => return,
            .leaves => cast.reset(),
            // PipeWire goes on without them.
            .streams => {},
            else => {
                cast.reset();
                cast.news = .failed;
            },
        }
    }

    fn end(cast: *ScreenCast, bus: *Bus, why: stdx.ScreenNews.What) void {
        cast.close(bus);
        cast.has_frame = false;
        cast.news = why;
    }

    fn close(cast: *ScreenCast, bus: *Bus) void {
        const step = cast.step;
        if (step == .streams) cast.stream.close();
        cast.step = .idle;
        // The session exists or is about to, and its name comes with the answer.
        if (step == .creates or step == .leaves) {
            cast.step = .leaves;
            return;
        }
        const is_open = cast.question.size > 0;
        if (is_open) hang_up(bus, cast.question.slice(), request);
        if (cast.session.size > 0) hang_up(bus, cast.session.slice(), session_interface);
        cast.question.size = 0;
        cast.session.size = 0;
        cast.serial = null;
        cast.picture = null;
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

    /// The first answer. False when it is of something else.
    pub fn hear_answer(cast: *ScreenCast, bus: *Bus, message: *const Message) bool {
        if (!message.head.answers(cast.serial)) return false;
        cast.serial = null;
        const is_good = message.head.kind == .reply and !message.is_cut;
        if (is_good) {
            // Whatever the reason, there is nothing to see.
            if (cast.go_on(bus, message)) return true else |_| {}
        } else if (cast.step == .asks_kinds) {
            stdx.log.warn("this desktop does not show its screens to apps", .{});
        }
        // Without an answer there is no session to close.
        if (cast.step == .creates or cast.step == .leaves) {
            const was_wanted = cast.step == .creates;
            cast.reset();
            cast.news = if (was_wanted) .failed else null;
        } else cast.end(bus, .failed);
        return true;
    }

    fn go_on(cast: *ScreenCast, bus: *Bus, message: *const Message) !void {
        var body = message.body;
        switch (cast.step) {
            .asks_kinds => {
                var held = try body.open(.variant);
                cast.node = try held.number(u32);
                _ = try cast.wanted_kinds();
                try cast.create(bus);
            },
            .creates, .leaves, .selects, .starts => try cast.question.keep(try body.string()),
            .opens => {
                const file = bus.take_file() orelse return error.NoFile;
                const library = cast.open_library() orelse {
                    sockets.close_file(file);
                    stdx.log.warn("there is no PipeWire to see a screen with", .{});
                    return error.NoPipeWire;
                };
                try cast.stream.open(library, file, cast.node);
                cast.step = .streams;
            },
            .idle, .streams, .elsewhere => return error.NotAsked,
        }
    }

    /// The second answer, or the end. Whoever calls knows that it is of the portal.
    pub fn hear_signal(cast: *ScreenCast, bus: *Bus, message: *const Message) void {
        const path = message.head.path;
        if (message.is_signal(session_interface, "Closed")) {
            if (cast.session.size == 0) return;
            if (!std.mem.eql(u8, path, cast.session.slice())) return;
            cast.session.size = 0;
            const was_seen = cast.step == .streams;
            return cast.end(bus, if (was_seen) .ended else .cancelled);
        }
        if (!message.is_signal(request, "Response")) return;
        if (cast.question.size == 0 or !std.mem.eql(u8, path, cast.question.slice())) return;
        cast.question.size = 0;
        cast.hear_response(bus, message) catch |failure| {
            const was_wanted = cast.step != .leaves;
            // It said no, so there is no session.
            if (cast.step == .creates or !was_wanted) cast.step = .idle;
            cast.end(bus, if (failure == error.Cancelled) .cancelled else .failed);
            if (!was_wanted) cast.news = null;
        };
    }

    fn hear_response(cast: *ScreenCast, bus: *Bus, message: *const Message) !void {
        if (message.is_cut) return error.TooLong;
        var body = message.body;
        switch (try body.number(u32)) {
            0 => {},
            1 => return error.Cancelled,
            else => return error.Refused,
        }
        var results = try body.open(.array);
        switch (cast.step) {
            .creates, .leaves => {
                var held = try find(&results, "session_handle");
                try cast.session.keep(try held.string());
                if (cast.step == .creates) return cast.select(bus);
                cast.step = .idle;
                hang_up(bus, cast.session.slice(), session_interface);
                cast.session.size = 0;
            },
            .selects => try cast.start(bus),
            .starts => {
                var held = try find(&results, "streams");
                var streams = try held.open(.array);
                if (!streams.has_more()) return error.NothingChosen;
                var first = try streams.open(.structure);
                cast.node = try first.number(u32);
                try cast.open_remote(bus);
            },
            .idle, .asks_kinds, .opens, .streams, .elsewhere => return error.NotAsked,
        }
    }

    fn find(results: *Reader, name: []const u8) !Reader {
        while (results.has_more()) {
            var pair = try results.open(.entry);
            if (std.mem.eql(u8, try pair.string(), name)) return pair.open(.variant);
        }
        return error.NotThere;
    }

    // The loop of the app.

    pub fn prepare_wait(cast: *ScreenCast, list: *PollList) void {
        if (cast.step == .streams) cast.stream.prepare_wait(list);
    }

    pub fn after_wait(cast: *ScreenCast, bus: *Bus, list: *const PollList) void {
        if (cast.step != .streams) return;
        cast.stream.after_wait(list);
        if (cast.stream.is_over) return cast.end(bus, .ended);
        if (cast.stream.take_news()) cast.has_frame = true;
    }

    /// The newest picture, until the next wait.
    pub fn frame(cast: *const ScreenCast) ?stdx.VideoFrame {
        return if (cast.step == .streams) cast.stream.frame() else cast.picture;
    }

    pub fn deinit(cast: *ScreenCast) void {
        // The portal ends the session with the connection.
        if (cast.step == .streams) cast.stream.close();
        cast.* = undefined;
    }
};
