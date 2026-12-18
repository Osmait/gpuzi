//! One program per way to break a rule of ours. The build checks that each one ends in a panic, in
//! every mode where that matters.

const std = @import("std");
const stdx = @import("stdx");

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    const Case = enum { assert, allocation_after_init };
    switch (std.meta.stringToEnum(Case, arguments[1]).?) {
        .assert => stdx.assert(arguments.len == 0),
        .allocation_after_init => {
            var phased: stdx.PhasedAllocator = .{ .parent = init.gpa };
            phased.start_running();
            _ = try phased.allocator().alloc(u8, 1);
        },
    }
}
