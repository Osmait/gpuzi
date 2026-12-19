//! golden check DIRECTORY [--device software|fastest] [--ledger FILE]
//! golden update DIRECTORY [--device software|fastest]
//!
//! Draws every case and compares it with its reference image. What differs is left in
//! `zig-out/golden` to look at. The validation layer is always on.

const std = @import("std");
const gpu = @import("gpu");
const ledger = @import("ledger");
const scene = @import("scene");
const cases = @import("cases.zig");
const png = @import("png.zig");

extern fn vkGetInstanceProcAddr() callconv(.c) void;

/// Two GPUs may round a channel differently. Anything beyond this is a different picture.
const channel_difference_max = 2;
const file_size_max = 1 << 20;

const Arguments = struct {
    command: enum { check, update },
    directory: []const u8,
    device: @FieldType(gpu.Device.Options, "prefer") = .software,
    ledger: ?[]const u8 = null,
};

const Comparison = struct {
    /// How many pixels differ more than the tolerance.
    pixels_wrong: u32 = 0,
    channel_difference: u8 = 0,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try parse(try init.minimal.args.toSlice(arena));
    const options: gpu.Device.Options = .{
        .loader = @ptrCast(&vkGetInstanceProcAddr),
        .validation = true,
        .prefer = arguments.device,
    };
    try check_validation_listens(options);
    try check_tolerance();
    var device: gpu.Device = undefined;
    try device.init(options);
    std.debug.print("golden: {s}\n", .{std.mem.sliceTo(&device.name, 0)});
    const passed = draw_all(arena, init.io, &device, arguments);
    device.deinit();
    const failures = try passed;
    if (failures > 0) return error.ImagesDiffer;
    // Asked after the end, because forgotten objects are reported while closing.
    if (device.message_count.load(.monotonic) > 0) return error.ValidationComplained;
    if (arguments.ledger) |path| {
        const checks = [_][]const u8{
            "golden.images",
            "golden.tolerance",
            "gpu.no_leaks",
            "gpu.validation_clean",
        };
        try ledger.write(init.io, path, &checks);
    }
}

/// Silence proves something only if the layer speaks when an object is forgotten.
fn check_validation_listens(options: gpu.Device.Options) !void {
    var quiet = options;
    quiet.prints_messages = false;
    var device: gpu.Device = undefined;
    try device.init(quiet);
    _ = try device.handle.createFence(&.{}, null);
    device.deinit();
    if (device.message_count.load(.monotonic) == 0) return error.ValidationDoesNotListen;
}

/// Exactly the tolerance passes, and one more in a single channel of a single pixel does not.
fn check_tolerance() !void {
    const expected: [8]u8 = @splat(100);
    var actual = expected;
    actual[5] += channel_difference_max;
    if ((try compare(tiny(&expected), tiny(&actual))).pixels_wrong != 0) return error.TooStrict;
    actual[5] += 1;
    if ((try compare(tiny(&expected), tiny(&actual))).pixels_wrong != 1) return error.TooLoose;
}

fn tiny(pixels: []const u8) png.Image {
    return .{ .width = 2, .height = 1, .pixels = pixels };
}

fn parse(words: []const [:0]const u8) !Arguments {
    if (words.len < 3) return error.WrongArguments;
    const Command = @FieldType(Arguments, "command");
    var arguments: Arguments = .{
        .command = std.meta.stringToEnum(Command, words[1]) orelse return error.UnknownCommand,
        .directory = words[2],
    };
    var index: u32 = 3;
    while (index < words.len) : (index += 2) {
        if (index + 1 == words.len) return error.MissingValue;
        const value = words[index + 1];
        if (std.mem.eql(u8, words[index], "--device")) {
            const Choice = @FieldType(Arguments, "device");
            const choice = std.meta.stringToEnum(Choice, value);
            arguments.device = choice orelse return error.UnknownDevice;
        } else if (std.mem.eql(u8, words[index], "--ledger")) {
            arguments.ledger = value;
        } else return error.UnknownFlag;
    }
    return arguments;
}

/// Returns how many images differ.
fn draw_all(
    arena: std.mem.Allocator,
    io: std.Io,
    device: *const gpu.Device,
    arguments: Arguments,
) !u32 {
    const size: gpu.Size = .{ .width = cases.width, .height = cases.height };
    var offscreen: gpu.Offscreen = try .init(device, size, cases.primitives_max);
    defer offscreen.deinit();
    var content: scene.Scene = try .init(arena, cases.primitives_max);
    var directory = try std.Io.Dir.cwd().openDir(io, arguments.directory, .{});
    defer directory.close(io);
    var failures: u32 = 0;
    for (cases.all) |case| {
        content.clear();
        try case.build(&content);
        const image: png.Image = .{
            .width = cases.width,
            .height = cases.height,
            .pixels = try offscreen.draw(cases.background, content.items()),
        };
        const name = try std.fmt.allocPrint(arena, "{s}.png", .{case.name});
        if (arguments.command == .update) {
            const bytes = try png.encode(arena, image);
            try directory.writeFile(io, .{ .sub_path = name, .data = bytes });
            continue;
        }
        const bytes = try directory.readFileAlloc(io, name, arena, .limited(file_size_max));
        const comparison = try compare(try png.decode(arena, bytes), image);
        if (comparison.pixels_wrong == 0) continue;
        failures += 1;
        std.debug.print("{s}: {d} pixels differ, by up to {d}\n", .{
            case.name,
            comparison.pixels_wrong,
            comparison.channel_difference,
        });
        try keep(arena, io, name, image);
    }
    return failures;
}

fn keep(arena: std.mem.Allocator, io: std.Io, name: []const u8, image: png.Image) !void {
    var directory = try std.Io.Dir.cwd().createDirPathOpen(io, "zig-out/golden", .{});
    defer directory.close(io);
    try directory.writeFile(io, .{ .sub_path = name, .data = try png.encode(arena, image) });
}

fn compare(expected: png.Image, actual: png.Image) !Comparison {
    if (expected.width != actual.width) return error.SizeDiffers;
    if (expected.height != actual.height) return error.SizeDiffers;
    var comparison: Comparison = .{};
    var offset: u32 = 0;
    while (offset < expected.pixels.len) : (offset += 4) {
        var worst: u8 = 0;
        for (expected.pixels[offset..][0..4], actual.pixels[offset..][0..4]) |left, right| {
            worst = @max(worst, @max(left, right) - @min(left, right));
        }
        comparison.channel_difference = @max(comparison.channel_difference, worst);
        comparison.pixels_wrong += @intFromBool(worst > channel_difference_max);
    }
    return comparison;
}

test {
    _ = png;
}
