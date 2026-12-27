//! What a thing costs with eight times the content (ADR 0146). It counts instructions, so it says
//! the same however busy the computer is, and nobody has to guess how long something may take.
//!
//! Most of what a person does in a window touches what is seen of it, and may not cost more because
//! there is more of the rest. What has to go through all of it, such as reading a file, may grow as
//! it does and no faster.
//!
//! growth [--only TEXT] [--ledger FILE]

const std = @import("std");
const ledger = @import("ledger");
const Instructions = @import("instructions").Instructions;
const drawings = @import("drawings.zig");
const lists = @import("lists.zig");
const reading = @import("reading.zig");
const writing = @import("writing.zig");

pub const std_options: std.Options = .{ .log_level = .err };

/// How many times more content the second time.
pub const times = 8;

pub const Grows = enum {
    /// Only what is close to it matters. Passing over the rest in large steps is allowed.
    not,
    /// As the content does.
    as_content,
};

/// Of each piece of content that is far away.
const passed_max = 40;
/// Instead of `times`. What does not grow makes it less, and what grows faster makes it far more.
const times_max = times + times / 2;

pub const Report = struct {
    counter: Instructions,
    only: []const u8,
    checked: u32 = 0,
    failed: u32 = 0,

    pub fn wants(report: *const Report, name: []const u8) bool {
        return std.mem.indexOf(u8, name, report.only) != null;
    }

    pub fn read(report: *const Report) u64 {
        return report.counter.read() orelse unreachable;
    }

    /// `more` is how many pieces of content the second time had that the first one did not.
    pub fn compare(
        report: *Report,
        comptime name: []const u8,
        values: anytype,
        grows: Grows,
        costs: [2]u64,
        more: u64,
    ) void {
        report.checked += 1;
        if (costs[1] <= most_of(grows, costs[0], more)) return;
        report.failed += 1;
        const said = "growth: " ++ name ++ ": {d} instructions, and {d} with {d} times more\n";
        std.debug.print(said, values ++ .{ costs[0], costs[1], times });
    }

    /// Of something that goes through all of the content. If it looks as if it did not, nothing
    /// that is wrong would be noticed.
    pub fn expect_growth(costs: [2]u64, more: u64) error{NoticesNothing}!void {
        if (costs[1] <= most_of(.not, costs[0], more)) return error.NoticesNothing;
    }

    fn most_of(grows: Grows, cost: u64, more: u64) u64 {
        return switch (grows) {
            .not => cost + more * passed_max,
            .as_content => cost * times_max,
        };
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var only: []const u8 = "";
    var ledger_path: ?[]const u8 = null;
    if (words.len % 2 == 0) return error.WrongArguments;
    var index: usize = 1;
    while (index < words.len) : (index += 2) {
        if (std.mem.eql(u8, words[index], "--only")) {
            only = words[index + 1];
        } else if (std.mem.eql(u8, words[index], "--ledger")) {
            ledger_path = words[index + 1];
        } else return error.WrongArguments;
    }
    const counter = Instructions.init() orelse {
        std.debug.print("growth: nobody counts instructions here, so nothing was compared\n", .{});
        const parts: []const []const u8 = &.{
            ledger.away ++ writing.name,  ledger.away ++ reading.name, ledger.away ++ lists.name,
            ledger.away ++ drawings.name,
        };
        return if (ledger_path) |path| ledger.write(init.io, path, parts);
    };
    defer counter.deinit();
    var report: Report = .{ .counter = counter, .only = only };
    var checks: std.ArrayList([]const u8) = .empty;
    inline for (.{ writing, reading, lists, drawings }) |part| {
        const before = report.checked;
        try part.check(init.gpa, &report);
        if (report.checked > before) {
            try checks.append(init.arena.allocator(), part.name);
            std.debug.print("{s}: {d} things\n", .{ part.name, report.checked - before });
        }
    }
    if (report.checked == 0) return error.NothingHasThatName;
    if (report.failed > 0) return error.CostsMoreWithMoreContent;
    if (ledger_path) |path| try ledger.write(init.io, path, checks.items);
}
