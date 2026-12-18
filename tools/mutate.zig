//! Writes a copy of a source file with one fault in it.
//!
//! Usage: mutate INPUT OUTPUT FIND REPLACE. `FIND` must appear exactly once, so a fault that no
//! longer matches the code breaks the build instead of testing nothing.

const std = @import("std");

const file_size_max = 1 << 20;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 5) return error.WrongArguments;
    const cwd = std.Io.Dir.cwd();
    const text = try cwd.readFileAlloc(init.io, arguments[1], arena, .limited(file_size_max));
    const mutated = try mutate(arena, text, arguments[3], arguments[4]);
    try cwd.writeFile(init.io, .{ .sub_path = arguments[2], .data = mutated });
}

fn mutate(
    arena: std.mem.Allocator,
    text: []const u8,
    find: []const u8,
    replace: []const u8,
) ![]const u8 {
    if (find.len == 0) return error.NothingToFind;
    if (std.mem.eql(u8, find, replace)) return error.ChangesNothing;
    const first = std.mem.indexOf(u8, text, find) orelse return error.NotFound;
    const last = std.mem.lastIndexOf(u8, text, find).?;
    if (first != last) return error.FoundTwice;
    return std.mem.concat(arena, u8, &.{ text[0..first], replace, text[first + find.len ..] });
}

test "mutate: replaces one place and refuses anything else" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try std.testing.expectEqualStrings("a + c", try mutate(allocator, "a + b", "b", "c"));
    try std.testing.expectError(error.NotFound, mutate(allocator, "a + b", "x", "c"));
    try std.testing.expectError(error.FoundTwice, mutate(allocator, "b + b", "b", "c"));
    try std.testing.expectError(error.ChangesNothing, mutate(allocator, "a + b", "b", "b"));
}
