//! What handlers tell each other. It runs after the handler that told it has returned, in the order
//! in which it was told.

const std = @import("std");
const stdx = @import("stdx");
const Handler = @import("handler.zig").Handler;
const assert = stdx.assert;

pub const Telling = struct {
    handlers: []Handler,
    /// How many handlers there are between each one and the event that started all of it.
    depths: []u8,
    count: u32 = 0,
    /// The one of the handler that runs now, or null when none does.
    depth: ?u8 = null,

    /// Handlers that tell each other in turn. More is a circle.
    pub const depth_max = 32;
    /// Also for an app with few entities, whose handlers may tell each of them several things.
    const count_least = 1_024;

    pub const Error = error{ NobodyRuns, WithoutEnd, Full };

    /// With room for telling something to every entity that there may be.
    pub fn init(allocator: std.mem.Allocator, entities_max: u32) std.mem.Allocator.Error!Telling {
        const room = @max(count_least, entities_max);
        const handlers = try stdx.reserve(allocator, Handler, room);
        errdefer stdx.release(allocator, handlers);
        return .{ .handlers = handlers, .depths = try stdx.reserve(allocator, u8, room) };
    }

    pub fn deinit(telling: *Telling, allocator: std.mem.Allocator) void {
        stdx.release(allocator, telling.handlers);
        stdx.release(allocator, telling.depths);
        telling.* = undefined;
    }

    pub fn add(telling: *Telling, handler: Handler) Error!void {
        const depth = telling.depth orelse return error.NobodyRuns;
        if (depth == depth_max) return error.WithoutEnd;
        if (telling.count == telling.handlers.len) return error.Full;
        telling.handlers[telling.count] = handler;
        telling.depths[telling.count] = depth + 1;
        telling.count += 1;
    }

    /// The one in this place runs now, and what it tells is one deeper.
    pub fn start(telling: *Telling, place: u32) Handler {
        assert(place < telling.count);
        telling.depth = telling.depths[place];
        return telling.handlers[place];
    }
};

test "telling: a handler may tell many things, and only a circle has no end" {
    const allocator = std.testing.allocator;
    var telling: Telling = try .init(allocator, 1);
    defer telling.deinit(allocator);
    const handler: Handler = .{
        .entity = .{ .index = 0, .generation = 1 },
        .function = @fromBackingInt(1),
    };
    try std.testing.expectError(error.NobodyRuns, telling.add(handler));
    // Each one tells the next.
    telling.depth = 0;
    for (0..Telling.depth_max) |place| {
        try telling.add(handler);
        _ = telling.start(@intCast(place));
    }
    try std.testing.expectError(error.WithoutEnd, telling.add(handler));
    // One of them tells all the others.
    telling.depth = 0;
    while (telling.count < telling.handlers.len) try telling.add(handler);
    try std.testing.expectError(error.Full, telling.add(handler));
}

test "telling: there is room for every entity" {
    const allocator = std.testing.allocator;
    var telling: Telling = try .init(allocator, 5_000);
    defer telling.deinit(allocator);
    try std.testing.expectEqual(5_000, telling.handlers.len);
}
