//! An AppImage: one file that a person of any Linux downloads and opens, without installing it. It
//! starts with a small program that is not of gpuzi, the runtime of the project AppImage, and after
//! it comes a disk with the app. The runtime shows that disk as a folder and starts what is in it.

const std = @import("std");
const bundle = @import("bundle.zig");
const squashfs = @import("squashfs.zig");
const About = bundle.About;
const Piece = bundle.Piece;
const refuse = bundle.refuse;

/// Marks a program as the start of an AppImage of the second kind.
const mark = "AI\x02";
const header_size = 64;

/// What is wrong with a runtime ends in a file that does not open, and nobody would know why.
pub fn check(runtime: []const u8, program: []const u8) !void {
    const size = program_size(runtime) orelse
        return refuse("the runtime of the AppImage is not a program for Linux of 64 bits", .{});
    if (!std.mem.eql(u8, runtime[8..][0..mark.len], mark))
        return refuse("the runtime does not have the mark of an AppImage", .{});
    // It looks for the disk where it says itself that it ends.
    if (size != runtime.len)
        return refuse("the runtime says that it has {d} bytes and has {d}", .{ size, runtime.len });
    if (program_size(program) == null)
        return refuse("the program is not one for Linux of 64 bits", .{});
    if (!std.mem.eql(u8, runtime[18..20], program[18..20]))
        return refuse("the runtime and the program are for different processors", .{});
}

/// Where the last of its tables ends, as its first bytes say. Null for what is not a program.
fn program_size(program: []const u8) ?u64 {
    if (program.len < header_size) return null;
    if (!std.mem.startsWith(u8, program, "\x7fELF\x02\x01")) return null;
    const start = std.mem.readInt(u64, program[40..48], .little);
    const each: u64 = std.mem.readInt(u16, program[58..60], .little);
    const count = std.mem.readInt(u16, program[60..62], .little);
    return std.math.add(u64, start, each * count) catch null;
}

/// `runtime` is checked already.
pub fn write(
    arena: std.mem.Allocator,
    about: *const About,
    runtime: []const u8,
    program: []const u8,
    pieces: []const Piece,
) ![]const u8 {
    var entries: std.ArrayList(squashfs.Entry) = .empty;
    const desktop = try std.fmt.allocPrint(arena, "{s}.desktop", .{about.id});
    const icon = try std.fmt.allocPrint(arena, "{s}.png", .{about.id});
    for (pieces) |piece| {
        const file: @FieldType(squashfs.Entry, "what") = .{
            .file = .{ .bytes = piece.bytes, .runs = piece.runs },
        };
        const path = try std.fmt.allocPrint(arena, "usr/{s}", .{piece.path});
        try entries.append(arena, .{ .path = path, .what = file });
        // Whoever adds it to the menu of a desktop looks for these two at the root.
        const name = std.fs.path.basenamePosix(piece.path);
        const is_shown = std.mem.eql(u8, name, desktop) or std.mem.eql(u8, name, icon);
        if (is_shown) try entries.append(arena, .{ .path = name, .what = file });
    }
    const start = try std.fmt.allocPrint(arena, "usr/bin/{s}", .{program});
    try entries.append(arena, .{ .path = "AppRun", .what = .{ .link = start } });
    try entries.append(arena, .{ .path = ".DirIcon", .what = .{ .link = icon } });
    const disk = try squashfs.write(arena, entries.items);
    return std.mem.concat(arena, u8, &.{ runtime, disk });
}

const refused = std.testing.expectError;

/// The least that says of itself that it is a program: its first bytes, with no table after them.
fn blank_program(comptime has_mark: bool, processor: u16) [header_size]u8 {
    var bytes: [header_size]u8 = @splat(0);
    @memcpy(bytes[0..6], "\x7fELF\x02\x01");
    if (has_mark) @memcpy(bytes[8..][0..mark.len], mark);
    std.mem.writeInt(u16, bytes[18..20], processor, .little);
    std.mem.writeInt(u64, bytes[40..48], header_size, .little);
    return bytes;
}

test "image: a runtime that would not open the disk is refused" {
    const program = blank_program(false, 62);
    const good = blank_program(true, 62);
    try check(&good, &program);
    try refused(error.Refused, check("", &program));
    try refused(error.Refused, check(good[0..63], &program));
    // A program, but not a runtime.
    try refused(error.Refused, check(&program, &program));
    // With something after it, it would look for the disk too early.
    try refused(error.Refused, check(&good ++ "x", &program));
    try refused(error.Refused, check(&blank_program(true, 183), &program));
    try refused(error.Refused, check(&good, "#!/bin/sh"));
    var short = good;
    short[40] = 65;
    try refused(error.Refused, check(&short, &program));
}

test "image: the disk is after the runtime, and has what the desktop looks for at its root" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const runtime = blank_program(true, 62);
    const about: About = .{ .id = "a.b", .name = "A", .version = "1" };
    const pieces = [_]Piece{
        .{ .path = "bin/a", .bytes = "program", .runs = true },
        .{ .path = "share/applications/a.b.desktop", .bytes = "entry" },
        .{ .path = "share/icons/hicolor/128x128/apps/a.b.png", .bytes = "picture" },
    };
    const bytes = try write(allocator, &about, &runtime, "a", &pieces);
    try std.testing.expectEqualSlices(u8, &runtime, bytes[0..header_size]);
    const disk = bytes[header_size..];
    for ([_]struct { []const u8, []const u8 }{
        .{ "AppRun", "usr/bin/a" },
        .{ ".DirIcon", "a.b.png" },
        .{ "a.b.desktop", "entry" },
        .{ "a.b.png", "picture" },
        .{ "usr/bin/a", "program" },
        .{ "usr/share/applications/a.b.desktop", "entry" },
    }) |each| {
        const found = try squashfs.read(allocator, disk, each[0]);
        try std.testing.expectEqualStrings(each[1], found.bytes);
    }
}
