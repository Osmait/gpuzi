//! same FILE FILE --check NAME --ledger FILE. Passes when both files are equal and not empty.

const std = @import("std");
const ledger = @import("ledger.zig");

const file_size_max = 1 << 20;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 7) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[3], "--check")) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[5], "--ledger")) return error.WrongArguments;
    const cwd = std.Io.Dir.cwd();
    const left = try cwd.readFileAlloc(init.io, arguments[1], arena, .limited(file_size_max));
    const right = try cwd.readFileAlloc(init.io, arguments[2], arena, .limited(file_size_max));
    if (left.len == 0) return error.NothingToCompare;
    if (!std.mem.eql(u8, left, right)) {
        std.debug.print("{s}:\n{s}differs from\n{s}", .{ arguments[4], left, right });
        return error.Different;
    }
    try ledger.write(init.io, arguments[6], &.{arguments[4]});
}
