//! What a view asks of the clipboard and of the desktop, with others in their place that write down
//! what they are asked.

const std = @import("std");
const stdx = @import("stdx");
const core = @import("core.zig");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_strings = std.testing.expectEqualStrings;

const Files = struct {
    const Context = core.Context(Files);

    state: struct { found: [8]u8 = @splat(0), answers: u32 = 0 } = .{},

    pub fn search(_: *Files, context: *Context) void {
        stdx.assert(!context.keep_search(""));
        if (context.keep_search("needle")) context.ask_search(context.on(.hear));
    }

    pub fn tell(_: *Files, context: *Context) void {
        context.add_recent_file("/a");
        context.preview_file("/b");
        context.preview_file("");
        context.tell_document("/c");
    }

    pub fn hear(files: *Files, context: *Context, answer: core.PasteAnswer) void {
        files.state.answers += 1;
        if (answer != .pasted) return;
        const told = context.told();
        @memcpy(files.state.found[0..told.len], told);
    }

    pub fn describe(_: *const Files, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

/// Everybody else, who writes down each thing on a line of its own.
const Others = struct {
    asked: ?core.PasteKind = null,
    kept: [8]u8 = @splat(0),
    lines: [64]u8 = undefined,
    size: u32 = 0,

    fn keep_search(context: *anyopaque, bytes: []const u8) bool {
        const others: *Others = @ptrCast(@alignCast(context));
        @memcpy(others.kept[0..bytes.len], bytes);
        return true;
    }

    fn ask(context: *anyopaque, kind: core.PasteKind) void {
        const others: *Others = @ptrCast(@alignCast(context));
        others.asked = kind;
    }

    fn tell_file(context: *anyopaque, wish: stdx.FileWish, path: []const u8) void {
        const others: *Others = @ptrCast(@alignCast(context));
        const room = others.lines[others.size..];
        const line = std.fmt.bufPrint(room, "{t} {s}\n", .{ wish, path }) catch unreachable;
        others.size += @intCast(line.len);
    }
};

test "core: what was looked for last goes out, and comes back to who asks for it" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Files, 1)});
    defer store.deinit(std.testing.allocator);
    var others: Others = .{};
    var clipboard: core.ClipboardAccess = undefined;
    clipboard.context = &others;
    clipboard.ask = &Others.ask;
    clipboard.keep_search = &Others.keep_search;
    const files = try store.create(Files, .{});
    // Nobody keeps it when there is no clipboard, and nobody is asked.
    try expect_equal(.ran, store.dispatch(files.on(.search)));
    store.clipboard = clipboard;
    try expect_equal(.ran, store.dispatch(files.on(.search)));
    try expect_strings("needle", std.mem.sliceTo(&others.kept, 0));
    try expect_equal(core.PasteKind.search, others.asked.?);
    // The text that was copied is another thing: it is not the answer.
    store.paste(.text, .pasted, "copied");
    try expect_equal(0, store.read(files).?.state.answers);
    store.paste(.search, .pasted, "other");
    try expect_equal(1, store.read(files).?.state.answers);
    try expect_strings("other", std.mem.sliceTo(&store.read(files).?.state.found, 0));
}

test "core: each thing that is said of a file is told as what it is" {
    var store: core.Store = try .init(std.testing.allocator, &.{.of(Files, 1)});
    defer store.deinit(std.testing.allocator);
    var others: Others = .{};
    var desktop: core.DesktopAccess = undefined;
    desktop.context = &others;
    desktop.tell_file = &Others.tell_file;
    store.desktop = desktop;
    const files = try store.create(Files, .{});
    try expect_equal(.ran, store.dispatch(files.on(.tell)));
    const expected = "recent /a\npreview /b\npreview \ndocument /c\n";
    try expect_strings(expected, others.lines[0..others.size]);
}
