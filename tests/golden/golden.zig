//! golden check DIRECTORY [--device software|fastest] [--ledger FILE]
//! golden update DIRECTORY [--device software|fastest]
//!
//! Draws every case and compares it with its reference image. What differs is left in
//! `zig-out/golden` to look at. The validation layer is always on.

const std = @import("std");
const gpu = @import("gpu");
const ledger = @import("ledger");
const runtime = @import("runtime");
const scene = @import("scene");
const cases = @import("cases.zig");
const image_app_case = @import("image_app_case.zig");
const stripes_case = @import("stripes_case.zig");
const flight = @import("flight.zig");
const growing = @import("growing.zig");
const cut_lines = @import("cut_lines.zig");
const taller = @import("taller.zig");
const video_flight = @import("video_flight.zig");
const wide_colors = @import("wide_colors.zig");
const straight_lines = @import("straight_lines.zig");
const posed_pieces = @import("posed_pieces.zig");
const repainted = @import("repainted.zig");
const glyph_cases = @import("glyph_cases.zig");
const png = @import("png.zig");
const control_cases = @import("control_cases.zig");
const gallery_case = @import("gallery_case.zig");
const notes_case = @import("notes_case.zig");
const chat_case = @import("chat_case.zig");
const inspector_case = @import("inspector_case.zig");
const image_cases = @import("image_cases.zig");
const edge_cases = @import("edge_cases.zig");
const path_cases = @import("path_cases.zig");
const photo_cases = @import("photo_cases.zig");
const menu_cases = @import("menu_cases.zig");
const text_cases = @import("text_cases.zig");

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

/// What the ledger gets when all of it passed.
const checks = [_][]const u8{
    "golden.images",
    "golden.controls",
    "golden.menus",
    "golden.title_bar",
    "golden.styles",
    "golden.decoded_images",
    "golden.svg",
    "golden.paths",
    "golden.edges",
    "golden.photos",
    "golden.photos_round_and_larger",
    "golden.gallery",
    "golden.notes",
    "golden.chat",
    "golden.inspector",
    "golden.lines",
    "golden.fills",
    "golden.dashes",
    "golden.inner_shadows",
    "golden.patterns",
    "golden.posed_images",
    "golden.posed_pieces",
    "golden.repainted",
    "golden.videos",
    "golden.image_app",
    "golden.striped_letters",
    "golden.glyphs_in_flight",
    "golden.videos_in_flight",
    "golden.growing_in_flight",
    "golden.taller_in_flight",
    "golden.cut_lines_in_flight",
    "golden.wide_colors",
    "golden.tolerance",
    "gpu.no_leaks",
    "gpu.validation_clean",
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try parse(try init.minimal.args.toSlice(arena));
    const options: gpu.Device.Options = .{
        .loader = @ptrCast(&vkGetInstanceProcAddr),
        .validation = true,
        .prefer = arguments.device,
        // Not only one that is fast at it, so that every computer checks them.
        .lines = .any,
    };
    try check_validation_listens(arena, options);
    try check_tolerance();
    var device: gpu.Device = undefined;
    try device.init(options);
    std.debug.print("golden: {s}\n", .{std.mem.sliceTo(&device.name, 0)});
    const passed = draw_all(arena, init.io, &device, arguments);
    const flown = flight.check(arena, &device);
    const played = play(arena, &device);
    const widened = wide_colors.check(arena, &device);
    const straight = straight_lines.check(arena, &device);
    const joined = posed_pieces.check(arena, &device);
    const changed = repainted.check(arena, &device);
    device.deinit();
    const failures = try passed;
    try flown;
    try played;
    try widened;
    try straight;
    try joined;
    try changed;
    if (failures > 0) return error.ImagesDiffer;
    // Asked after the end, because forgotten objects are reported while closing.
    if (device.message_count.load(.monotonic) > 0) return error.ValidationComplained;
    if (arguments.ledger) |path| {
        try ledger.write(init.io, path, &checks);
    }
}

fn play(arena: std.mem.Allocator, device: *gpu.Device) !void {
    try video_flight.check(arena, device);
    try growing.check(arena, device);
    try taller.check(arena, device);
    try cut_lines.check(arena, device);
}

/// Silence proves something only if the layer speaks when an object is forgotten.
fn check_validation_listens(arena: std.mem.Allocator, options: gpu.Device.Options) !void {
    var quiet = options;
    quiet.prints_messages = false;
    var device: gpu.Device = undefined;
    try device.init(quiet);
    _ = try device.handle.createFence(&.{}, null);
    device.deinit();
    if (device.message_count.load(.monotonic) == 0) return error.ValidationDoesNotListen;
    try flight.check_hazards_are_heard(arena, quiet);
}

/// Exactly the tolerance passes, and one more in a single channel of a single pixel does not.
pub fn check_tolerance() !void {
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

pub fn parse(words: []const [:0]const u8) !Arguments {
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
pub fn draw_all(
    arena: std.mem.Allocator,
    io: std.Io,
    device: *const gpu.Device,
    arguments: Arguments,
) !u32 {
    const size: gpu.Size = .{ .width = cases.width, .height = cases.height };
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = cases.primitives_max,
    });
    defer offscreen.deinit(arena);
    var content: scene.Scene = try .init(arena, cases.primitives_max);
    var directory = try std.Io.Dir.cwd().openDir(io, arguments.directory, .{});
    defer directory.close(io);
    const album: Album = .{ .arena = arena, .io = io, .directory = directory };
    var failures: u32 = 0;
    for (cases.all) |case| {
        content.clear();
        try case.build(&content);
        const painted = try paint(arena, &offscreen, cases.background, content.items());
        const pixels = try offscreen.draw(cases.background, content.items());
        failures += @intFromBool(!is_painted_alike(case.name, painted, pixels, size));
        failures += @intFromBool(!try album.take(arguments.command, case.name, pixels));
    }
    const written = glyph_cases.all ++ text_cases.all ++ control_cases.all ++ menu_cases.all;
    const drawn = image_cases.all ++ edge_cases.all ++ path_cases.all ++ photo_cases.all;
    for (written ++ drawn) |case| {
        content.clear();
        _ = offscreen.start();
        // Each case uses the same keys for its own glyphs.
        offscreen.glyphs.atlas_of(.letter).forget_all();
        offscreen.glyphs.atlas_of(.picture).forget_all();
        try case.build(&content, &offscreen.glyphs);
        try offscreen.glyphs.check_drawn(content.items());
        const painted = try paint(arena, &offscreen, cases.background, content.items());
        const pixels = try offscreen.draw(cases.background, content.items());
        failures += @intFromBool(!is_painted_alike(case.name, painted, pixels, size));
        failures += @intFromBool(!try album.take(arguments.command, case.name, pixels));
    }
    inline for (.{ gallery_case, notes_case, chat_case, inspector_case }) |case| {
        failures += @intFromBool(!try draw_window(case, arena, device, album, arguments.command));
    }
    const is_software = arguments.device == .software;
    // Metal has no letters with stripes, and no device that needs to be told how it mixes.
    const both = if (gpu.has_vulkan) .{ image_app_case, stripes_case } else .{image_app_case};
    inline for (both) |case| {
        const painted = try case.build(arena, runtime.system_loader, is_software);
        const side: gpu.Size = .{ .width = painted.width, .height = painted.height };
        const is_same = try album.take_sized(arguments.command, case.name, painted.pixels, side);
        failures += @intFromBool(!is_same);
    }
    return failures;
}

/// A whole example, at the size of its own window, with a target of its own.
fn draw_window(
    comptime case: type,
    arena: std.mem.Allocator,
    device: *const gpu.Device,
    album: Album,
    command: @FieldType(Arguments, "command"),
) !bool {
    const size: gpu.Size = .{ .width = case.width, .height = case.height };
    var maker: gpu.PipelineMaker = .{};
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = cases.primitives_max,
        .maker = &maker,
        .glyphs = if (@hasDecl(case, "glyph_limits")) case.glyph_limits else .{},
    });
    defer offscreen.deinit(arena);
    var content: scene.Scene = try .init(arena, cases.primitives_max);
    _ = offscreen.start();
    try case.build(&content, &offscreen.glyphs);
    try offscreen.glyphs.check_drawn(content.items());
    const painted = try paint(arena, &offscreen, case.background, content.items());
    const pixels = try offscreen.draw(case.background, content.items());
    if (!is_painted_alike(case.name, painted, pixels, size)) return false;
    return album.take_sized(command, case.name, pixels, size);
}

/// The same without the graphics card (ADR 0159). Null for what only the card can do.
fn paint(
    arena: std.mem.Allocator,
    offscreen: *const gpu.Offscreen,
    background: scene.Color,
    content: []const scene.Primitive,
) !?[]const u8 {
    const size = offscreen.size;
    const pixels = try arena.alloc(u32, size.width * size.height);
    var painter: gpu.Painter = .{
        .pixels = pixels,
        .size = size,
        .order = .rgba,
        .uploads = offscreen.glyphs.uploads(),
        .staging = offscreen.glyphs.staging,
    };
    return if (painter.paint(background, content)) std.mem.sliceAsBytes(pixels) else null;
}

fn is_painted_alike(
    name: []const u8,
    painted: ?[]const u8,
    drawn: []const u8,
    size: gpu.Size,
) bool {
    const some = painted orelse {
        std.debug.print("{s}: only the card draws it\n", .{name});
        return true;
    };
    const comparison = compare(
        .{ .width = size.width, .height = size.height, .pixels = drawn },
        .{ .width = size.width, .height = size.height, .pixels = some },
    ) catch unreachable;
    if (comparison.pixels_wrong == 0) return true;
    std.debug.print("{s}: without the card {d} pixels differ, by up to {d}\n", .{
        name, comparison.pixels_wrong, comparison.channel_difference,
    });
    return false;
}

const Album = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    directory: std.Io.Dir,

    /// Returns false if the picture is not the one of the album.
    fn take(
        album: Album,
        command: @FieldType(Arguments, "command"),
        case: []const u8,
        pixels: []const u8,
    ) !bool {
        const size: gpu.Size = .{ .width = cases.width, .height = cases.height };
        return album.take_sized(command, case, pixels, size);
    }

    fn take_sized(
        album: Album,
        command: @FieldType(Arguments, "command"),
        case: []const u8,
        pixels: []const u8,
        size: gpu.Size,
    ) !bool {
        const arena = album.arena;
        const io = album.io;
        const directory = album.directory;
        const image: png.Image = .{
            .width = size.width,
            .height = size.height,
            .pixels = pixels,
        };
        const name = try std.fmt.allocPrint(arena, "{s}.png", .{case});
        if (command == .update) {
            const bytes = try png.encode(arena, image);
            try directory.writeFile(io, .{ .sub_path = name, .data = bytes });
            return true;
        }
        const bytes = try directory.readFileAlloc(io, name, arena, .limited(file_size_max));
        const comparison = try compare(try png.decode(arena, bytes), image);
        if (comparison.pixels_wrong == 0) return true;
        std.debug.print("{s}: {d} pixels differ, by up to {d}\n", .{
            case,
            comparison.pixels_wrong,
            comparison.channel_difference,
        });
        try keep(arena, io, name, image);
        return false;
    }
};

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
