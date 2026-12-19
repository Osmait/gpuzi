//! What a view says about its content. The description lives for one frame: the retained tree
//! compares it with what it had, and keeps only the differences.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Handler = @import("handler.zig").Handler;
const Pool = @import("limits.zig").Pool;
const Text = @import("texts.zig").Text;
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
    /// What it writes inside its padding. Then it has nothing else inside.
    text: ?Text = null,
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
    /// The bytes of the texts, because those of the app may be gone when they are read.
    bytes: []u8,
    bytes_count: u32 = 0,
    /// What ended when `open` failed.
    full: Pool = .descriptions,
    /// Where the description of the current view starts.
    first: u32 = 0,
    stack: [depth_max]u32 = undefined,
    depth: u32 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        capacity: u32,
        text_size_max: u32,
    ) std.mem.Allocator.Error!Builder {
        assert(capacity > 0);
        const described = try allocator.alloc(Described, capacity);
        errdefer allocator.free(described);
        return .{ .described = described, .bytes = try allocator.alloc(u8, text_size_max) };
    }

    pub fn deinit(builder: *Builder, allocator: std.mem.Allocator) void {
        allocator.free(builder.described);
        allocator.free(builder.bytes);
        builder.* = undefined;
    }

    pub fn clear(builder: *Builder) void {
        builder.count = 0;
        builder.bytes_count = 0;
        builder.first = 0;
        builder.depth = 0;
    }

    /// What is opened until `close` goes inside it.
    pub fn open(builder: *Builder, element: Element) error{DescriptionFull}!void {
        assert(builder.depth < depth_max);
        const is_root = builder.depth == 0;
        // A view has one root: without it nobody would know how to place its parts.
        if (is_root) assert(builder.count == builder.first);
        if (builder.count == builder.described.len) {
            builder.full = .descriptions;
            return error.DescriptionFull;
        }
        const kept = if (element.text) |text| try builder.keep(text) else null;
        builder.described[builder.count] = .{
            .element = element,
            .parent = if (is_root) none else builder.stack[builder.depth - 1],
        };
        builder.described[builder.count].element.text = kept;
        builder.stack[builder.depth] = builder.count;
        builder.depth += 1;
        builder.count += 1;
    }

    fn keep(builder: *Builder, text: Text) error{DescriptionFull}!Text {
        if (text.bytes.len > builder.bytes.len - builder.bytes_count) {
            builder.full = .text_size;
            return error.DescriptionFull;
        }
        const copy = builder.bytes[builder.bytes_count..][0..text.bytes.len];
        @memcpy(copy, text.bytes);
        builder.bytes_count += @intCast(text.bytes.len);
        return .{ .bytes = copy, .style = text.style };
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
    var builder: Builder = try .init(std.testing.allocator, 4, 8);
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

test "element: the bytes of a text are copied, up to the last one" {
    var builder: Builder = try .init(std.testing.allocator, 8, 5);
    defer builder.deinit(std.testing.allocator);
    var bytes = "abc".*;
    try builder.open(.{});
    try builder.leaf(.{ .text = .{ .bytes = &bytes } });
    bytes = "xyz".*;
    try std.testing.expectEqualStrings("abc", builder.described[1].element.text.?.bytes);
    try builder.leaf(.{ .text = .{ .bytes = "de" } });
    const result = builder.leaf(.{ .text = .{ .bytes = "f" } });
    try std.testing.expectError(error.DescriptionFull, result);
    try std.testing.expectEqual(.text_size, builder.full);
    builder.close();
}
