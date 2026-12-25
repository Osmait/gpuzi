//! The screens, as Wayland tells them. Each one is said in pieces, and it counts when the piece
//! that says "done" arrives.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Surroundings = @import("surroundings.zig").Surroundings;
const wl = wayland.client.wl;
const zxdg = wayland.client.zxdg;
const assert = stdx.assert;

pub const Outputs = struct {
    /// More screens than these are not looked at.
    list: [stdx.displays_max]?Output = @splat(null),
    /// Null in a desktop that does not say it, and then a screen is as large as its pixels and its
    /// scale, which has no fractions, say.
    manager: ?*zxdg.OutputManagerV1 = null,
    around: *Surroundings,

    const Output = struct {
        outputs: *Outputs,
        index: stdx.DisplayIndex,
        /// In the registry, which says it when the screen goes.
        global: u32,
        proxy: *wl.Output,
        logical: ?*zxdg.OutputV1 = null,
        name: stdx.ShortName = .{},
        place: [2]i32 = .{ 0, 0 },
        pixels: [2]i32 = .{ 0, 0 },
        size: ?[2]i32 = null,
        is_turned: bool = false,
        scale: i32 = 1,
        rate_millihertz: i32 = 0,

        /// Half of what a compositor says may be nonsense, and then there is no screen to tell.
        fn display(output: *const Output) ?stdx.Display {
            var pixels = output.pixels;
            if (output.is_turned) std.mem.swap(i32, &pixels[0], &pixels[1]);
            const size = output.size orelse .{
                @divFloor(pixels[0], @max(1, output.scale)),
                @divFloor(pixels[1], @max(1, output.scale)),
            };
            for (pixels ++ size) |side| if (side <= 0 or side > side_max) return null;
            return .{
                .name = output.name,
                .place = output.place,
                .size = .{ .width = @intCast(size[0]), .height = @intCast(size[1]) },
                .scale = @as(f32, @floatFromInt(pixels[0])) / @as(f32, @floatFromInt(size[0])),
                .rate_millihertz = @intCast(@max(0, output.rate_millihertz)),
            };
        }
    };

    const side_max = 1 << 16;

    pub fn deinit(outputs: *Outputs) void {
        for (&outputs.list) |*slot| if (slot.*) |*output| {
            close(output);
            slot.* = null;
        };
        if (outputs.manager) |manager| manager.destroy();
        outputs.manager = null;
    }

    /// In place: Wayland keeps a pointer to each one.
    pub fn add(outputs: *Outputs, registry: *wl.Registry, global: u32) !void {
        const index = for (outputs.list, 0..) |slot, index| {
            if (slot == null) break index;
        } else return;
        const proxy = try registry.bind(global, wl.Output, 4);
        outputs.list[index] = .{
            .outputs = outputs,
            .index = @intCast(index),
            .global = global,
            .proxy = proxy,
        };
        const output = &outputs.list[index].?;
        proxy.setListener(*Output, on_output, output);
        try outputs.measure(output);
    }

    /// The manager may be announced after some of the screens.
    pub fn add_manager(outputs: *Outputs, manager: *zxdg.OutputManagerV1) !void {
        assert(outputs.manager == null);
        outputs.manager = manager;
        for (&outputs.list) |*slot| if (slot.*) |*output| try outputs.measure(output);
    }

    fn measure(outputs: *Outputs, output: *Output) !void {
        const manager = outputs.manager orelse return;
        output.logical = try manager.getXdgOutput(output.proxy);
        output.logical.?.setListener(*Output, on_logical, output);
    }

    /// Which one it was. Null for what is no screen.
    pub fn remove(outputs: *Outputs, global: u32) ?stdx.DisplayIndex {
        for (&outputs.list, 0..) |*slot, index| {
            const output = if (slot.*) |*some| some else continue;
            if (output.global != global) continue;
            close(output);
            slot.* = null;
            outputs.around.set_display(index, null);
            return @intCast(index);
        }
        return null;
    }

    pub fn find(outputs: *const Outputs, name: []const u8) ?*wl.Output {
        for (&outputs.list) |*slot| {
            const output = if (slot.*) |*some| some else continue;
            if (std.mem.eql(u8, output.name.slice(), name)) return output.proxy;
        }
        return null;
    }

    /// Null when it is gone.
    pub fn at(outputs: *const Outputs, index: stdx.DisplayIndex) ?*wl.Output {
        if (index >= outputs.list.len) return null;
        return if (outputs.list[index]) |*output| output.proxy else null;
    }

    pub fn index_of(outputs: *const Outputs, proxy: ?*wl.Output) ?stdx.DisplayIndex {
        for (outputs.list, 0..) |slot, index| {
            if (slot) |output| if (output.proxy == proxy) return @intCast(index);
        }
        return null;
    }

    fn close(output: *Output) void {
        if (output.logical) |logical| logical.destroy();
        output.proxy.release();
    }

    fn on_output(_: *wl.Output, event: wl.Output.Event, output: *Output) void {
        switch (event) {
            .geometry => |geometry| {
                // The place also comes from the other one, which knows of scales with fractions.
                if (output.logical == null) output.place = .{ geometry.x, geometry.y };
                output.is_turned = switch (geometry.transform) {
                    .@"90", .@"270", .flipped_90, .flipped_270 => true,
                    else => false,
                };
            },
            .mode => |mode| if (mode.flags.current) {
                output.pixels = .{ mode.width, mode.height };
                output.rate_millihertz = mode.refresh;
            },
            .scale => |scale| output.scale = scale.factor,
            .name => |value| output.name = .of(std.mem.span(value.name)),
            .description => {},
            .done => output.outputs.around.set_display(output.index, output.display()),
        }
    }

    /// What it says also counts from the "done" of the screen, since its version 3.
    fn on_logical(_: *zxdg.OutputV1, event: zxdg.OutputV1.Event, output: *Output) void {
        switch (event) {
            .logical_position => |place| output.place = .{ place.x, place.y },
            .logical_size => |size| output.size = .{ size.width, size.height },
            .done, .name, .description => {},
        }
    }
};

test "outputs: a screen that is turned is as tall as it was wide, and nonsense is no screen" {
    var outputs: Outputs = .{ .around = undefined };
    var output: Outputs.Output = .{
        .outputs = &outputs,
        .index = 0,
        .global = 1,
        .proxy = undefined,
        .pixels = .{ 1920, 1080 },
        .scale = 2,
        .rate_millihertz = 60_000,
    };
    const flat = output.display().?;
    try std.testing.expectEqual(stdx.Size{ .width = 960, .height = 540 }, flat.size);
    try std.testing.expectEqual(2, flat.scale);
    output.is_turned = true;
    const turned = output.display().?;
    try std.testing.expectEqual(stdx.Size{ .width = 540, .height = 960 }, turned.size);
    try std.testing.expectEqual(2, turned.scale);
    // Its size with fractions is already the one that is seen.
    output.size = .{ 720, 1280 };
    try std.testing.expectEqual(1.5, output.display().?.scale);
    output.pixels = .{ 0, 1080 };
    try std.testing.expectEqual(null, output.display());
}
