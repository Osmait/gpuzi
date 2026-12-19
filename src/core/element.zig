//! What a view says about its content. The description lives for one frame: the retained tree
//! compares it with what it had, and keeps only the differences.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Handler = @import("handler.zig").Handler;
const assert = stdx.assert;

/// Deeper nesting than this inside one view is a mistake in the app.
pub const depth_max = 64;

pub const none = layout.none;

pub const Element = struct {
    /// Tells an element from its siblings when they move. Zero means that its position does.
    key: u64 = 0,
    style: layout.Style = .{},
    fill: scene.Color = .transparent,
    radius: f32 = 0,
    border_width: f32 = 0,
    border_color: scene.Color = .transparent,
    shadow: ?Shadow = null,
    /// What leaves its box is not painted, and cannot be clicked.
    clips: bool = false,
    on_click: ?Handler = null,
    /// The content is another view, which is described and marked by itself.
    view: ?stdx.Handle = null,
};

pub const Shadow = struct { x: f32 = 0, y: f32 = 0, blur: f32, color: scene.Color };

pub const Described = struct {
    element: Element,
    /// Index in the same description, or `none` for the first one.
    parent: u32,
};

/// Whoever owns the views. The tree asks it for the content of the marked ones.
pub const Source = struct {
    context: *anyopaque,
    describe: *const fn (
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void,
};

pub const Builder = struct {
    described: []Described,
    count: u32 = 0,
    /// Where the description of the current view starts.
    first: u32 = 0,
    stack: [depth_max]u32 = undefined,
    depth: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Builder {
        assert(capacity > 0);
        return .{ .described = try allocator.alloc(Described, capacity) };
    }

    pub fn deinit(builder: *Builder, allocator: std.mem.Allocator) void {
        allocator.free(builder.described);
        builder.* = undefined;
    }

    pub fn clear(builder: *Builder) void {
        builder.count = 0;
        builder.first = 0;
        builder.depth = 0;
    }

    /// What is opened until `close` goes inside it.
    pub fn open(builder: *Builder, element: Element) error{DescriptionFull}!void {
        assert(builder.depth < depth_max);
        const is_root = builder.depth == 0;
        // A view has one root: without it nobody would know how to place its parts.
        if (is_root) assert(builder.count == builder.first);
        if (builder.count == builder.described.len) return error.DescriptionFull;
        builder.described[builder.count] = .{
            .element = element,
            .parent = if (is_root) none else builder.stack[builder.depth - 1],
        };
        builder.stack[builder.depth] = builder.count;
        builder.depth += 1;
        builder.count += 1;
    }

    pub fn close(builder: *Builder) void {
        assert(builder.depth > 0);
        builder.depth -= 1;
    }

    /// An element with nothing inside.
    pub fn leaf(builder: *Builder, element: Element) error{DescriptionFull}!void {
        try builder.open(element);
        builder.close();
    }
};

test "element: a description keeps its parents" {
    var builder: Builder = try .init(std.testing.allocator, 4);
    defer builder.deinit(std.testing.allocator);
    try builder.open(.{});
    try builder.leaf(.{ .key = 7 });
    try builder.open(.{});
    try builder.leaf(.{});
    try std.testing.expectError(error.DescriptionFull, builder.leaf(.{}));
    builder.close();
    builder.close();
    const parents = [_]u32{ none, 0, 0, 2 };
    for (builder.described, parents) |described, parent| {
        try std.testing.expectEqual(parent, described.parent);
    }
}
