//! Uses a select, a slider and a menu at random, with the keys, the mouse and what the app changes
//! by itself, and compares each one with a model that says in a few lines what it has to do
//! (ADR 0146).
//!
//! controls [--only NAME] [--seed N] [--seeds M] [--ledger FILE]

const std = @import("std");
const ledger = @import("ledger");

pub const std_options: std.Options = .{ .log_level = .err };

const controls = .{
    @import("select.zig"),
    @import("slider.zig"),
    @import("menu.zig"),
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var only: []const u8 = "";
    var ledger_path: ?[]const u8 = null;
    var seed: u64 = 1;
    var seeds: u64 = 100;
    if (words.len % 2 == 0) return error.WrongArguments;
    var index: usize = 1;
    while (index < words.len) : (index += 2) {
        const value = words[index + 1];
        const Name = enum { @"--only", @"--seed", @"--seeds", @"--ledger" };
        const name = std.meta.stringToEnum(Name, words[index]) orelse return error.WrongArguments;
        switch (name) {
            .@"--only" => only = value,
            .@"--seed" => seed = try std.fmt.parseInt(u64, value, 10),
            .@"--seeds" => seeds = try std.fmt.parseInt(u64, value, 10),
            .@"--ledger" => ledger_path = value,
        }
    }
    var debug: std.heap.DebugAllocator(.{}) = .init;
    var checks: std.ArrayList([]const u8) = .empty;
    inline for (controls) |control| {
        if (only.len == 0 or std.mem.eql(u8, only, control.name)) {
            for (seed..seed + seeds) |each| {
                var source: std.Random.DefaultPrng = .init(each);
                errdefer std.debug.print("controls: again: --only {s} --seed {d} --seeds 1\n", .{
                    control.name, each,
                });
                try control.run(debug.allocator(), source.random());
            }
            std.debug.print("controls: a {s} does as its model, {d} seeds\n", .{
                control.name, seeds,
            });
            try checks.append(arena, "controls." ++ control.name);
        }
    }
    if (checks.items.len == 0) return error.NoSuchControl;
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    if (ledger_path) |path| try ledger.write(init.io, path, checks.items);
}
