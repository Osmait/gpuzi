//! An app that sees the screen of another program (W11). The portal is the one of this check, and
//! so is PipeWire: it gives the pictures that it is told to, from a loop that is always ready.

const std = @import("std");
const gpuzi = @import("gpuzi");
const platform = @import("platform");
const Desk = @import("desk.zig").Desk;
const Stage = @import("stage").Stage(Viewer);
const pipewire = platform.pipewire;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const has_books = @import("builtin").os.tag == .macos;
const session = "/session/1";
const Wish = enum(u8) { see, see_windows, stop };

const Viewer = struct {
    state: State = .{},

    const Context = gpuzi.Context(Viewer);
    const State = struct { news: [64]gpuzi.ScreenNews = undefined, count: u32 = 0 };

    pub fn describe(_: *const Viewer, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column } });
        for (std.enums.values(Wish)) |wish| try builder.leaf(.{
            .key = @backingInt(wish) + 1,
            .style = .{ .width = .{ .points = 40 }, .height = .{ .points = 10 } },
            .on_click = context.on_with(.ask, wish),
        });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 40 }, .height = .{ .points = 40 } },
            .image = .video(1),
        });
        builder.close();
    }

    pub fn ask(_: *Viewer, context: *Context, wish: Wish) void {
        switch (wish) {
            .see => context.show_screen(.{ .video = 1 }, context.on(.hear)),
            .see_windows => context.show_screen(.{
                .video = 1,
                .kinds = .windows,
                .shows_pointer = false,
            }, context.on(.hear)),
            .stop => context.stop_screen(1),
        }
    }

    pub fn hear(viewer: *Viewer, _: *Context, news: gpuzi.ScreenNews) void {
        viewer.state.news[viewer.state.count] = news;
        viewer.state.count += 1;
    }
};

/// Of PipeWire, with one stream.
const fake = struct {
    var ends: [2]std.c.fd_t = undefined;
    var opened: u32 = 0;
    var closed: u32 = 0;
    var node: u32 = 0;
    var events: *const pipewire.Events = undefined;
    var data: ?*anyopaque = null;
    var width: u32 = 0;
    var height: u32 = 0;
    /// What happens in the next turn of its loop.
    var next: enum { nothing, picture, end } = .nothing;
    /// How many the app has and did not give back.
    var lent: u32 = 0;
    var waits: bool = false;
    var texels: [16 * 16 * 4]u8 = @splat(0);
    var chunk: pipewire.Chunk = undefined;
    var memory: pipewire.Memory = undefined;
    var held: pipewire.Held = undefined;
    var buffer: pipewire.Buffer = .{ .held = &held };
    var thing: u8 = 0;

    const control: pipewire.LoopControl = .{
        .version = 1,
        .descriptor = &descriptor,
        .add_hook = null,
        .enter = &enter,
        .leave = &leave,
        .iterate = &iterate,
    };
    const interface: pipewire.Interface = .{
        .name = "loop",
        .version = 1,
        .functions = &control,
        .owner = null,
    };
    const loop: pipewire.Loop = .{ .system = null, .loop = null, .control = &interface };

    fn library() ?pipewire.Library {
        return .{
            .pw_init = &start,
            .pw_main_loop_new = &new_loop,
            .pw_main_loop_get_loop = &loop_of,
            .pw_main_loop_destroy = &forget,
            .pw_context_new = &new_context,
            .pw_context_connect_fd = &connect_file,
            .pw_context_destroy = &forget,
            .pw_core_disconnect = &disconnect,
            .pw_properties_new_dict = &new_properties,
            .pw_stream_new = &new_stream,
            .pw_stream_add_listener = &listen,
            .pw_stream_connect = &connect,
            .pw_stream_update_params = &update,
            .pw_stream_dequeue_buffer = &take,
            .pw_stream_queue_buffer = &give_back,
            .pw_stream_destroy = &forget,
        };
    }

    fn descriptor(_: ?*anyopaque) callconv(.c) c_int {
        return ends[0];
    }
    fn enter(_: ?*anyopaque) callconv(.c) void {}
    fn leave(_: ?*anyopaque) callconv(.c) void {}
    fn start(_: ?*c_int, _: ?*anyopaque) callconv(.c) void {}
    fn forget(_: *anyopaque) callconv(.c) void {}
    fn new_loop(_: ?*const pipewire.Pairs) callconv(.c) ?*anyopaque {
        return &thing;
    }
    fn loop_of(_: *anyopaque) callconv(.c) *const pipewire.Loop {
        return &loop;
    }
    fn new_context(_: *const pipewire.Loop, _: ?*anyopaque, _: usize) callconv(.c) ?*anyopaque {
        return &thing;
    }
    fn connect_file(
        _: *anyopaque,
        file: c_int,
        _: ?*anyopaque,
        _: usize,
    ) callconv(.c) ?*anyopaque {
        opened += 1;
        _ = std.c.close(file);
        return &thing;
    }
    fn disconnect(_: *anyopaque) callconv(.c) c_int {
        closed += 1;
        return 0;
    }
    fn new_properties(_: *const pipewire.Pairs) callconv(.c) ?*anyopaque {
        return &thing;
    }
    fn new_stream(_: *anyopaque, _: [*:0]const u8, _: ?*anyopaque) callconv(.c) ?*anyopaque {
        return &thing;
    }
    fn listen(
        _: *anyopaque,
        _: *pipewire.Hook,
        given: *const pipewire.Events,
        owner: ?*anyopaque,
    ) callconv(.c) void {
        events = given;
        data = owner;
    }
    fn connect(
        _: *anyopaque,
        _: c_int,
        wanted: u32,
        _: c_int,
        _: [*]const *const anyopaque,
        _: u32,
    ) callconv(.c) c_int {
        node = wanted;
        width = 0;
        return 0;
    }
    fn update(_: *anyopaque, _: [*]const *const anyopaque, _: u32) callconv(.c) c_int {
        return 0;
    }
    fn take(_: *anyopaque) callconv(.c) ?*pipewire.Buffer {
        if (!waits) return null;
        waits = false;
        lent += 1;
        return &buffer;
    }
    fn give_back(_: *anyopaque, _: *pipewire.Buffer) callconv(.c) c_int {
        lent -= 1;
        return 0;
    }

    fn iterate(_: ?*anyopaque, _: c_int) callconv(.c) c_int {
        const now = next;
        next = .nothing;
        switch (now) {
            .nothing => {},
            .picture => events.process.?(data),
            .end => events.state_changed.?(data, .streaming, .unconnected, null),
        }
        return 1;
    }

    /// It is seen in the next turn.
    fn show(new_width: u32, new_height: u32, shade: u8) void {
        if (new_width != width or new_height != height) {
            width = new_width;
            height = new_height;
            // An object that is a format, with its pixels and its size.
            const pod = [_]u32{
                8 + 24 + 24, 15, 0x40003, 4,
                0x20001,     0,  4,       3,
                8,           0,  0x20003, 0,
                8,           10, width,   height,
            };
            events.param_changed.?(data, 4, @ptrCast(&pod));
        }
        @memset(&texels, shade);
        chunk = .{
            .offset = 0,
            .size = width * height * 4,
            .stride = @intCast(width * 4),
            .flags = 0,
        };
        memory = .{ .kind = 2, .size_max = texels.len, .bytes = &texels, .chunk = &chunk };
        held = .{
            .metas_count = 0,
            .memories_count = 1,
            .metas = undefined,
            .memories = @ptrCast(&memory),
        };
        waits = true;
        next = .picture;
    }
};

const Case = struct {
    stage: Stage,
    desk: Desk,

    fn init(case: *Case, gpa: std.mem.Allocator) !void {
        case.desk = try .init(gpa);
        errdefer case.desk.deinit(gpa);
        const room: gpuzi.VideoRoom = .{ .width_max = 12, .height_max = 12, .kind = .pixels };
        var ui: gpuzi.Ui = try .init(gpa, .{
            .entities = &.{.of(Viewer, 1)},
            .limits = .{ .nodes = 16, .descriptions = 16 },
            .fonts = null,
            .videos = .{ null, room, null, null },
            .sources = .{
                .desktop = .{ .name = "Viewer", .id = "org.example.Viewer" },
                .voice = null,
                .linux = .{ .session_bus = case.desk.address() },
            },
        });
        errdefer ui.deinit(gpa);
        const root = try ui.create(Viewer, .{});
        ui.show(root);
        const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
            .size = .{ .width = 100, .height = 100 },
        });
        case.stage = .{ .ui = ui, .app = app, .root = root };
        const desktop = case.books();
        for (&desktop.screens) |*screen| screen.open_library = &fake.library;
        try case.desk.greet(desktop);
        try case.hear();
    }

    fn deinit(case: *Case, gpa: std.mem.Allocator) void {
        case.stage.deinit(gpa);
        case.desk.deinit(gpa);
    }

    fn books(case: *Case) *platform.Desktop {
        const desktop = &case.stage.ui.inner.sources.desktop.?;
        return if (has_books) &desktop.books else desktop;
    }

    fn click(case: *Case, wish: Wish) !void {
        try case.stage.click(case.stage.root.view(), @backingInt(wish) + 1);
        try case.stage.run(&.{});
        try case.desk.listen();
    }

    fn hear(case: *Case) !void {
        case.desk.speak();
        try case.stage.run(&.{});
        try case.desk.listen();
    }

    /// Until the dialog is on the screen, as `/request/3`.
    fn open_dialog(case: *Case, wish: Wish) !void {
        const desk = &case.desk;
        try case.click(wish);
        desk.say_kinds(7);
        try case.hear();
        try expect_text("CreateSession", desk.asked());
        try case.answer("/request/1", .{ .session = session });
        const kinds = if (wish == .see) "types=3 cursor_mode=2" else "types=2 cursor_mode=1";
        var room: [128]u8 = undefined;
        const selected = try std.fmt.bufPrint(&room, "SelectSources {s} {s}", .{ session, kinds });
        try expect_text(selected, desk.asked());
        try case.answer("/request/2", .nothing);
        try expect_text("Start " ++ session ++ " ", desk.asked());
        desk.name_question("/request/3");
        try case.hear();
    }

    fn answer(case: *Case, handle: []const u8, told: Desk.Told) !void {
        case.desk.name_question(handle);
        case.desk.answer_question(handle, 0, told);
        try case.hear();
    }

    fn choose(case: *Case, node: u32) !void {
        const desk = &case.desk;
        desk.answer_question("/request/3", 0, .{ .node = node });
        try case.hear();
        try expect_text("OpenPipeWireRemote " ++ session, desk.asked());
        const before = fake.opened;
        desk.give_pipewire(std.c.dup(fake.ends[0]));
        try case.hear();
        try expect_equal(before + 1, fake.opened);
        try expect_equal(node, fake.node);
    }

    fn expect_news(
        case: *const Case,
        count: u32,
        what: gpuzi.ScreenNews.What,
        size: [2]u16,
    ) !void {
        const state = case.stage.state();
        try expect_equal(count, state.count);
        const wanted: gpuzi.ScreenNews = .{
            .what = what,
            .video = 1,
            .width = size[0],
            .height = size[1],
        };
        try expect_equal(wanted, state.news[count - 1]);
    }

    /// Of the first byte that the video shows.
    fn expect_shade(case: *const Case, shade: u8) !void {
        try expect_equal(shade, case.stage.ui.inner.videos.all[1].bytes[0]);
    }

    fn expect_nothing_shown(case: *const Case) !void {
        try expect_equal(0, case.stage.ui.inner.videos.all[1].width);
    }
};

pub fn check(gpa: std.mem.Allocator) !void {
    if (std.c.pipe(&fake.ends) != 0) return error.NoPipe;
    defer for (fake.ends) |end| {
        _ = std.c.close(end);
    };
    // Its loop has something to do in every turn.
    if (std.c.write(fake.ends[1], "x", 1) != 1) return error.NoPipe;
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    try seen(&case);
    try refused(&case);
    try left(&case);
    try misnamed(&case);
    try exchanged(&case, gpa);
    // It is closed as many times as it was opened, and has all its memory.
    try expect_equal(fake.opened, fake.closed);
    try expect_equal(0, fake.lent);
}

/// Chosen, seen, larger, too large, and ended by each side.
fn seen(case: *Case) !void {
    try case.open_dialog(.see);
    // Another program says that the person chose.
    case.desk.sender = ":1.666";
    case.desk.answer_question("/request/3", 0, .{ .node = 66 });
    try case.hear();
    try expect_text("Start " ++ session ++ " ", case.desk.asked());
    case.desk.sender = Desk.portal_sender;
    try case.choose(42);
    try expect_equal(0, case.stage.state().count);
    var heard: [2]u32 = @splat(0);
    case.stage.ui.hear_screens(.{ .context = &heard, .hear = &count_picture });
    fake.show(8, 4, 77);
    try case.hear();
    try case.expect_news(1, .shown, .{ 8, 4 });
    try case.expect_shade(77);
    try expect_equal(1, fake.lent);
    // The same size is no news, but it is seen.
    fake.show(8, 4, 78);
    try case.hear();
    try expect_equal(1, case.stage.state().count);
    try case.expect_shade(78);
    try expect_equal([2]u32{ 2, 78 }, heard);
    fake.show(12, 12, 79);
    try case.hear();
    try case.expect_news(2, .shown, .{ 12, 12 });
    fake.show(13, 2, 80);
    try case.hear();
    try case.expect_news(3, .too_large, .{ 0, 0 });
    try case.expect_nothing_shown();
    try expect_text("Close " ++ session, case.desk.asked());

    try case.open_dialog(.see_windows);
    try case.choose(43);
    fake.show(3, 3, 1);
    try case.hear();
    case.desk.end_session(session);
    try case.hear();
    try case.expect_news(5, .ended, .{ 0, 0 });
    // Who gave the pictures is gone.
    try case.open_dialog(.see);
    try case.choose(44);
    fake.next = .end;
    try case.hear();
    try case.expect_news(6, .ended, .{ 0, 0 });
    try case.open_dialog(.see);
    try case.choose(45);
    try case.click(.stop);
    try expect_text("Close " ++ session, case.desk.asked());
    try expect_equal(6, case.stage.state().count);
}

fn count_picture(
    context: *anyopaque,
    _: gpuzi.VideoIndex,
    frame: *const gpuzi.VideoFrame,
) void {
    const heard: *[2]u32 = @ptrCast(@alignCast(context));
    heard[0] += 1;
    heard[1] = frame.what.bgra.bytes[0];
}

/// By the person, by a desktop that has none, and by one that breaks half way.
fn refused(case: *Case) !void {
    const desk = &case.desk;
    try case.open_dialog(.see);
    desk.answer_question("/request/3", 1, .nothing);
    try case.hear();
    try case.expect_news(7, .cancelled, .{ 0, 0 });
    try case.click(.see);
    desk.refuse_screen();
    try case.hear();
    try case.expect_news(8, .failed, .{ 0, 0 });
    // It only has screens.
    try case.click(.see_windows);
    desk.say_kinds(1);
    try case.hear();
    try case.expect_news(9, .failed, .{ 0, 0 });
    try case.click(.see);
    desk.say_kinds(1);
    try case.hear();
    desk.refuse_screen();
    try case.hear();
    try case.expect_news(10, .failed, .{ 0, 0 });
    // Nothing was chosen, and it says that something was.
    try case.open_dialog(.see);
    desk.answer_question("/request/3", 0, .nothing);
    try case.hear();
    try case.expect_news(11, .failed, .{ 0, 0 });
}

/// The portal gives names that are no paths, and the app goes on.
fn misnamed(case: *Case) !void {
    const desk = &case.desk;
    for ([_][]const u8{ "", "not a path", "/a//b", "/a/" }) |name| {
        // Of the session.
        const count = case.stage.state().count;
        try case.click(.see);
        desk.say_kinds(3);
        try case.hear();
        try case.answer("/request/1", .{ .session = name });
        try case.expect_news(count + 1, .failed, .{ 0, 0 });
        // Of the question.
        try case.click(.see);
        desk.say_kinds(3);
        try case.hear();
        desk.name_question(name);
        try case.hear();
        try case.expect_news(count + 2, .failed, .{ 0, 0 });
        // Of a session that nobody wants any more.
        try case.click(.see);
        desk.say_kinds(3);
        try case.hear();
        try case.click(.stop);
        try case.answer("/request/1", .{ .session = name });
        try expect_equal(count + 2, case.stage.state().count);
    }
}

/// The app leaves a screen and asks for another one while news of the first wait in the queue of
/// the window, behind the click that did it. A real window hears the desktop before it answers a
/// click, and the one of the tests after it, so here the desktop is asked without a window.
fn exchanged(case: *Case, gpa: std.mem.Allocator) !void {
    const desk = &case.desk;
    const desktop = case.books();
    var queue: platform.EventQueue = try .init(gpa, platform.EventQueue.events_min + 1);
    defer queue.deinit(gpa);
    queue.want(.{ .desktop = true });
    const Next = @TypeOf(fake.next);
    for ([_]Next{ .picture, .end }) |waiting| {
        try case.open_dialog(.see);
        try case.choose(50);
        const count = case.stage.state().count;
        fake.show(8, 4, 7);
        fake.next = waiting;
        desktop.pump(case.stage.now_ns, &queue);
        const news = (queue.pop() orelse return error.NothingSaid).event.desktop;
        const said: gpuzi.ScreenNews.What = if (waiting == .picture) .shown else .ended;
        try expect_equal(said, news.screen.what);
        desktop.stop_screen(1);
        const is_asked = desktop.show_screen("", .{ .video = 1 });
        try expect_equal(true, is_asked);
        try expect_equal(false, desktop.hears(news));
        // The second one goes on as any other, once the portal was asked.
        try case.hear();
        desk.say_kinds(7);
        try case.hear();
        try case.answer("/request/1", .{ .session = session });
        try case.answer("/request/2", .nothing);
        desk.name_question("/request/3");
        try case.hear();
        try case.choose(51);
        fake.show(8, 4, 9);
        try case.hear();
        try case.expect_news(count + 1, .shown, .{ 8, 4 });
        try case.expect_shade(9);
        try case.click(.stop);
        try expect_equal(fake.opened, fake.closed);
    }
}

/// The app leaves before the session has a name, and then it is closed once it has one.
fn left(case: *Case) !void {
    const desk = &case.desk;
    try case.click(.see);
    desk.say_kinds(3);
    try case.hear();
    try case.click(.stop);
    try case.answer("/request/1", .{ .session = "/session/9" });
    try expect_text("Close /session/9", desk.asked());
    try expect_equal(11, case.stage.state().count);
    // It wants it again at once, and then the session that was coming is used.
    try case.click(.see);
    desk.say_kinds(3);
    try case.hear();
    try case.click(.stop);
    try case.click(.see_windows);
    try case.answer("/request/1", .{ .session = session });
    try expect_text("SelectSources " ++ session ++ " types=2 cursor_mode=1", desk.asked());
    try case.click(.stop);
    // With the dialog open both are closed, and the next one is as any other.
    try case.open_dialog(.see);
    try case.click(.stop);
    try expect_text("/request/3", desk.closed());
    try expect_text("Close " ++ session, desk.asked());
    try case.open_dialog(.see);
    desk.change_owner("org.freedesktop.portal.Desktop", "");
    try case.hear();
    try case.expect_news(12, .failed, .{ 0, 0 });
}
