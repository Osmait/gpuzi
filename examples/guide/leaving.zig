//! What goes away little by little: the row of a file closes, and a notice fades.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const row_height = 32;
const leaving_ns = 200 * std.time.ns_per_ms;
const names = [_][]const u8{ "notes.txt", "report.pdf", "photo.png" };

const File = struct {
    where: enum { here, leaving, gone } = .here,
    height: gpuzi.Transition(f32) = .at_rest(row_height),
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        files: [names.len]File = @splat(.{}),
        /// The file that the notice tells about, which stays while the notice fades.
        deleted: ?u32 = null,
        opacity: gpuzi.Transition(f32) = .at_rest(0),
        is_told: bool = false,
    } = .{},

    pub fn delete(page: *Page, context: *Context, index: u32) void {
        const state = &page.state;
        const now = context.now_ns();
        state.files[index].where = .leaving;
        state.files[index].height.go(0, now, page.time_to_leave(context));
        state.deleted = index;
        state.is_told = true;
        state.opacity.go(1, now, page.time_to_leave(context));
        page.finish(context);
    }

    /// It may be halfway: it comes back from where it is.
    pub fn undo(page: *Page, context: *Context) void {
        const state = &page.state;
        const now = context.now_ns();
        const file = &state.files[state.deleted orelse return];
        file.where = .here;
        file.height.go(row_height, now, page.time_to_leave(context));
        state.is_told = false;
        state.opacity.go(0, now, page.time_to_leave(context));
        page.finish(context);
    }

    /// Takes out what is done leaving, and comes back for the rest.
    pub fn finish(page: *Page, context: *Context) void {
        const state = &page.state;
        const now = context.now_ns();
        var is_waiting = false;
        for (&state.files) |*file| {
            if (file.where != .leaving) continue;
            if (file.height.is_moving(now)) is_waiting = true else file.where = .gone;
        }
        if (!state.is_told and state.deleted != null) {
            if (state.opacity.is_moving(now)) is_waiting = true else state.deleted = null;
        }
        context.notify();
        if (!is_waiting) return;
        // Without room for a timer they stay closed and transparent until the next change.
        _ = context.timers().after(context.on(.finish), leaving_ns) catch {};
    }

    /// Who asked for less motion sees it gone at once.
    fn time_to_leave(_: *const Page, context: *const Context) u64 {
        return if (context.reduces_motion()) 0 else leaving_ns;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const now = context.now_ns();
        const state = &page.state;
        var is_moving = state.opacity.is_moving(now);
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(24) } });
        for (&state.files, names, 0..) |*file, name, index| {
            if (file.where == .gone) continue;
            is_moving = is_moving or file.height.is_moving(now);
            try add_file(context, builder, file, name, @intCast(index), now);
        }
        if (state.deleted != null) {
            try builder.open(.{
                .key = 100,
                .style = .{ .direction = .row, .gap = 16, .margin = .{ .top = 16 } },
                .opacity = state.opacity.value(now),
                .keys = &.{ .is_leaving = !state.is_told },
            });
            try builder.say(.{ .role = .status, .name = "The file was deleted" });
            try builder.leaf(.{ .text = .{ .bytes = "Deleted", .style = theme.text } });
            try add_button(builder, "Undo", context.on(.undo));
            builder.close();
        }
        builder.close();
        if (is_moving) context.next_frame();
    }

    fn add_file(
        context: *const Context,
        builder: *gpuzi.Builder,
        file: *const File,
        name: []const u8,
        index: u32,
        now_ns: u64,
    ) !void {
        try builder.open(.{
            // Of the file and not of its place, so each row keeps its own when another one closes.
            .key = 1 + index,
            .style = .{
                .direction = .row,
                .gap = 16,
                .height = .{ .points = file.height.value(now_ns) },
                .shrink = 0,
            },
            .clips = true,
            // From here on it is only a picture: no clicks, no focus and no screen reader.
            .keys = &.{ .is_leaving = file.where == .leaving },
        });
        try builder.leaf(.{ .text = .{ .bytes = name, .style = theme.text } });
        var room: [32]u8 = undefined;
        const label = std.fmt.bufPrint(&room, "Delete {s}", .{name}) catch unreachable;
        try add_button(builder, label, context.on_with(.delete, index));
        builder.close();
    }
};

fn add_button(builder: *gpuzi.Builder, label: []const u8, handler: gpuzi.Handler) !void {
    try builder.leaf(.{
        .on_click = handler,
        .text = .{ .bytes = label, .style = theme.text },
        .paint = &.{ .hovered_color = theme.accent },
    });
    try builder.say(.{ .role = .button, .name = label });
}

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)} };

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Files", .app_id = "org.example.leaving" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = gpuzi.testing.Person;
const expect = std.testing.expect;

test "leaving: a row that closes is not there for anybody, and then nothing is drawn" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    const before = person.find("photo.png").?.y;
    // What a window at rest draws, which is once for each time that it is looked at.
    const at_rest = try frames_in(&person);

    try person.clicks("Delete report.pdf");
    // Its row is still closing, and a screen reader does not find it any more.
    const halfway = person.find("photo.png").?.y;
    try expect(halfway < before and halfway > before - row_height);
    try expect(!person.sees("report.pdf"));
    try expect(!person.sees("Delete report.pdf"));
    try expect(try frames_in(&person) > at_rest);
    try std.testing.expectEqual(before - row_height, person.find("photo.png").?.y);
    try std.testing.expectEqual(at_rest, try frames_in(&person));
}

/// How many frames are drawn in more time than anything here takes to leave.
fn frames_in(person: *Person) !u32 {
    const before = person.app.frame_count;
    for (0..30) |_| try person.waits(10);
    return person.app.frame_count - before;
}

test "leaving: a file comes back from where it is, and the notice fades" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    const before = person.find("photo.png").?.y;

    try person.clicks("Delete report.pdf");
    try person.clicks("Undo");
    try expect(person.sees("report.pdf"));
    try expect(!person.sees("Undo"));
    try expect(person.find("photo.png").?.y < before);
    for (0..30) |_| try person.waits(10);
    try std.testing.expectEqual(before, person.find("photo.png").?.y);
}
