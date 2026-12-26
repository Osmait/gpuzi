//! Runs the unit tests of one module and writes the name of each one that passed.
//!
//! Usage: test --module NAME --ledger FILE. Leaks, logged errors and skipped tests are failures.
//! With `--only TEXT` at the end, only the tests that have it in their name. A `test` block without
//! a name usually only pulls in other files: it runs too, and is in the list only when it fails.

const std = @import("std");
const builtin = @import("builtin");

pub const std_options: std.Options = .{ .logFn = log };

var error_count: u32 = 0;

fn log(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    arguments: anytype,
) void {
    if (level == .err) error_count += 1;
    std.debug.print("{t}({t}): " ++ format ++ "\n", .{ level, scope } ++ arguments);
}

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    if (arguments.len != 5 and arguments.len != 7) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[1], "--module")) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[3], "--ledger")) return error.WrongArguments;
    const wanted = if (arguments.len == 7) arguments[6] else "";
    if (wanted.len > 0 and !std.mem.eql(u8, arguments[5], "--only")) return error.WrongArguments;
    const file = try std.Io.Dir.cwd().createFile(init.io, arguments[4], .{});
    defer file.close(init.io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(init.io, &buffer);

    var passed: u32 = 0;
    var failed: u32 = 0;
    for (builtin.test_functions) |function| {
        const name = named(function.name);
        if (std.mem.indexOf(u8, name orelse "", wanted) == null) continue;
        run(init, function) catch |failure| {
            failed += 1;
            const shown = name orelse function.name;
            std.debug.print("FAIL {s}.{s}: {t}\n", .{ arguments[2], shown, failure });
            continue;
        };
        const line = .{ arguments[2], name orelse continue, builtin.mode };
        try writer.interface.print("test.{s}.{s}@{t}\n", line);
        passed += 1;
    }
    try writer.interface.flush();
    if (failed > 0) std.process.exit(1);
    if (passed == 0) return error.NoTests;
}

fn named(name: []const u8) ?[]const u8 {
    const separator = ".test.";
    const at = std.mem.indexOf(u8, name, separator) orelse return null;
    return name[at + separator.len ..];
}

fn run(init: std.process.Init, function: std.builtin.TestFn) !void {
    std.testing.allocator_instance = .init(std.heap.page_allocator, .{
        .canary = 0xc3a701ba,
        .check_write_after_free = true,
    });
    std.testing.io_instance = .init(std.testing.allocator, .{
        .argv0 = .init(init.minimal.args),
        .environ = init.minimal.environ,
    });
    error_count = 0;
    const result = function.func();
    std.testing.io_instance.deinit();
    const leaked = std.testing.allocator_instance.deinit();
    try result;
    if (leaked != 0) return error.MemoryLeaked;
    if (error_count > 0) return error.ErrorLogged;
}
