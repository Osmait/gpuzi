//! A counter in a few versions, which `build.zig` compiles apart: the program of the check has the
//! first one, and each of the others is a library that it loads.

const gpuzi = @import("gpuzi");
const version = @import("version").version;

pub const key = 5;

/// Only the last version has it.
const Extra = struct {
    pub const Context = gpuzi.Context(Extra);

    state: struct {} = .{},

    pub fn describe(_: *const Extra, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.leaf(.{});
    }
};

pub const Counted = struct {
    pub const Context = gpuzi.Context(Counted);

    state: struct {
        count: u32 = 0,
        more: if (version == .other_state) u64 else void = if (version == .other_state) 0 else {},
    } = .{},
    data: struct { behind: *Behind },

    /// Only reached through a pointer, and what the entity keeps all the same.
    pub const Behind = if (version == .other_behind)
        struct { added: u32 = 0, total: u32 = 0 }
    else
        struct { total: u32 = 0 };

    /// It belongs to the check.
    pub fn deinit(counted: *Counted) void {
        counted.* = undefined;
    }

    pub fn press(counted: *Counted, context: *Context) void {
        const step = if (version == .first) 1 else 10;
        counted.state.count += step;
        counted.data.behind.total += step;
        context.notify();
    }

    /// The second version has another function in its place.
    pub const gone = if (version == .first) struct {
        fn gone(counted: *Counted, context: *Context) void {
            counted.state.count += 1_000;
            context.notify();
        }
    }.gone else 0;

    pub fn describe(
        counted: *const Counted,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{});
        try builder.leaf(.{
            .key = key,
            .style = .{
                .width = .{ .points = if (version == .first) 40 else 80 },
                .height = .{ .points = 20 },
            },
            .on_click = context.on(.press),
        });
        for (0..counted.state.count) |_| try builder.leaf(.{});
        builder.close();
    }
};

pub const entities: []const gpuzi.Kind = if (version == .new_type)
    &.{ .of(Counted, 1), .of(Extra, 1) }
else
    &.{.of(Counted, 1)};
