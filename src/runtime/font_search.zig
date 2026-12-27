//! Looks for the fonts of the computer. An app that brought its own can start without them, so for
//! it a thread looks for them meanwhile, and only the first character that the app lacks waits.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const FontSearch = struct {
    finder: platform.FontFinder,
    /// Copies, because the thread may read them after whoever gave them is gone.
    families: []const platform.FontFamily,
    names: std.heap.ArenaAllocator.State,
    state: State = .pending,
    /// What the thread left. Only for whoever joined it.
    is_filled: bool = false,

    pub const Error = platform.FontError;
    const State = union(enum) {
        pending,
        /// Until it ends nobody else touches `finder` nor `is_filled`.
        running: std.Thread,
        found,
        missing,
    };

    /// In place, because the thread keeps a pointer to it. Nothing is asked of the system yet.
    pub fn init(
        search: *FontSearch,
        allocator: std.mem.Allocator,
        options: platform.FontFinder.Options,
    ) Error!void {
        var names: std.heap.ArenaAllocator = .init(allocator);
        errdefer names.deinit();
        const families = try copy(names.allocator(), options.families);
        search.* = .{
            .finder = try .prepare(allocator, options),
            .families = families,
            .names = names.state,
        };
    }

    pub fn deinit(search: *FontSearch, allocator: std.mem.Allocator) void {
        _ = search.wait();
        search.finder.deinit(allocator);
        search.names.promote(allocator).deinit();
        search.* = undefined;
    }

    /// Looks for them now.
    pub fn run(search: *FontSearch) Error!void {
        assert(search.state == .pending);
        search.state = .missing;
        try search.finder.fill(search.families);
        search.state = .found;
    }

    /// Looks for them in a thread. Without one it is done when somebody asks.
    pub fn start(search: *FontSearch) void {
        assert(search.state == .pending);
        // Then `wait` does it.
        const thread = std.Thread.spawn(.{}, work, .{search}) catch return;
        search.state = .{ .running = thread };
    }

    fn work(search: *FontSearch) void {
        search.is_filled = if (search.finder.fill(search.families)) true else |_| false;
    }

    /// Null when the computer has none, or they cannot be read. Waits for the thread.
    pub fn wait(search: *FontSearch) ?*platform.FontFinder {
        switch (search.state) {
            .found => {},
            .missing => return null,
            // Nobody was told of a failure when it was a thread either.
            .pending => search.run() catch return null,
            .running => |thread| {
                thread.join();
                search.state = if (search.is_filled) .found else .missing;
                if (!search.is_filled) return null;
            },
        }
        return &search.finder;
    }
};

fn copy(
    names: std.mem.Allocator,
    families: []const platform.FontFamily,
) error{OutOfMemory}![]const platform.FontFamily {
    const all = try stdx.reserve(names, platform.FontFamily, families.len);
    for (families, all) |family, *own| {
        own.* = family;
        own.name = try names.dupeSentinel(u8, family.name, 0);
        const fallbacks = try stdx.reserve(names, [:0]const u8, family.fallbacks.len);
        for (family.fallbacks, fallbacks) |name, *fallback| {
            fallback.* = try names.dupeSentinel(u8, name, 0);
        }
        own.fallbacks = fallbacks;
    }
    return all;
}

test "font search: a thread finds the same, also when the names that it was given are gone" {
    const allocator = std.testing.allocator;
    var name = "sans".*;
    var fallback = "serif".*;
    const families = [_]platform.FontFamily{
        .{ .name = &name, .fallbacks = &.{&fallback}, .is_brought = true },
    };
    const options: platform.FontFinder.Options = .{ .families = &families, .files_max = 1 };
    var now: FontSearch = undefined;
    try now.init(allocator, options);
    defer now.deinit(allocator);
    // A machine without fonts has none, and then neither does the thread.
    const has_fonts = if (now.run()) true else |_| false;
    var later: FontSearch = undefined;
    try later.init(allocator, options);
    defer later.deinit(allocator);
    name = "gone".*;
    fallback = "gone.".*;
    later.start();
    const found = later.wait();
    try std.testing.expectEqual(has_fonts, found != null);
    if (!has_fonts) return;
    try std.testing.expectEqual(found, later.wait());
    for ([_]u21{ 'a', 'ñ', 'Ж' }) |code| {
        try std.testing.expectEqual(now.finder.find(0, code, null), found.?.find(0, code, null));
    }
}

test "font search: one that nobody asked is ended too" {
    const families = [_]platform.FontFamily{.{ .name = "sans", .is_brought = true }};
    var search: FontSearch = undefined;
    try search.init(std.testing.allocator, .{ .families = &families, .files_max = 1 });
    search.start();
    search.deinit(std.testing.allocator);
}
