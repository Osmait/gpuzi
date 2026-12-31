//! golden_macos check DIRECTORY
//!
//! The same cases and the same reference images, which Vulkan drew on Linux, against Metal. The
//! tolerance is the same too. What differs is left in `zig-out/golden`.
//!
//! It leaves out what only Vulkan has: the validation layer, and the glyphs in flight, which
//! `flight.zig` looks at with commands of Vulkan.

const std = @import("std");
const gpu = @import("gpu");
const golden = @import("golden.zig");
const posed_pieces = @import("posed_pieces.zig");
const growing = @import("growing.zig");
const video_flight = @import("video_flight.zig");
const wide_colors = @import("wide_colors.zig");
const straight_lines = @import("straight_lines.zig");
const taller = @import("taller.zig");
const repainted = @import("repainted.zig");
const window_images = @import("window_images.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try golden.parse(try init.minimal.args.toSlice(arena));
    // The reference images are of Linux, and only Linux draws them again.
    if (arguments.command != .check) return error.OnlyChecks;
    try golden.check_tolerance();
    var device: gpu.Device = undefined;
    try device.init(.{ .loader = &nobody });
    defer device.deinit();
    std.debug.print("golden: {s}\n", .{std.mem.sliceTo(&device.name, 0)});
    const straight = straight_lines.check(arena, &device);
    const failures = try golden.draw_all(arena, init.io, &device, arguments);
    try video_flight.check(arena, &device);
    try growing.check(arena, &device);
    try taller.check(arena, &device);
    try wide_colors.check(arena, &device);
    try straight;
    try posed_pieces.check(arena, &device);
    try repainted.check(arena, &device);
    device.windows_count = 0;
    try window_images.check(arena, &device);
    std.debug.print("golden: {d} images differ\n", .{failures});
    if (failures > 0) return error.ImagesDiffer;
}

fn nobody() callconv(.c) void {}

test {
    _ = @import("png.zig");
}
