//! Every change a person could make to the view between two reloads, and what should happen next to a
//! handler stored before it.

pub const State = [4]u32;
pub const before: State = .{ 100, 5, 0, 0 };

pub const Edit = struct { find: []const u8, replace: []const u8 };

pub const Expected = enum {
    /// The stored handler runs the new code.
    new_code,
    /// Nothing runs, and the host knows.
    dropped,
    /// The new library is refused, so the old code is the right one.
    refused,
};

pub const Change = struct {
    name: []const u8,
    /// The function that the stored handler names.
    function: []const u8,
    argument: u64 = 0,
    edits: []const Edit,
    expected: Expected,
    /// The state after the new code, when it can run.
    after_new: ?State = null,
    after_old: State,
    /// No way to store handlers can notice. It is shown, and it does not count in the verdict.
    undetectable: bool = false,
};

const body: Edit = .{ .find = "state.count += 1;", .replace = "state.count += 10;" };

pub const changes = [_]Change{
    .{
        .name = "new body",
        .function = "increment",
        .edits = &.{body},
        .expected = .new_code,
        .after_new = .{ 110, 5, 0, 0 },
        .after_old = .{ 101, 5, 0, 0 },
    },
    .{
        .name = "function added before",
        .function = "increment",
        .edits = &.{
            body,
            .{
                .find = "    pub fn increment(",
                .replace =
                \\    pub fn erase(state: *State, _: u64) void {
                \\        state.* = .{ .count = 0, .step = 0, .unused = .{ 0, 0 } };
                \\    }
                \\
                \\    pub fn increment(
                ,
            },
        },
        .expected = .new_code,
        .after_new = .{ 110, 5, 0, 0 },
        .after_old = .{ 101, 5, 0, 0 },
    },
    .{
        .name = "function removed",
        .function = "increment",
        .edits = &.{.{
            .find =
            \\    pub fn increment(state: *State, _: u64) void {
            \\        state.count += 1;
            \\    }
            \\
            \\
            ,
            .replace = "",
        }},
        .expected = .dropped,
        .after_old = .{ 101, 5, 0, 0 },
    },
    .{
        .name = "argument of another type",
        .function = "set",
        .argument = 70_000,
        .edits = &.{.{ .find = "value: u32", .replace = "value: u8" }},
        .expected = .dropped,
        .after_old = .{ 70_000, 5, 0, 0 },
    },
    .{
        .name = "same type, another meaning",
        .function = "set",
        .argument = 7,
        .edits = &.{.{ .find = "state.count = value;", .replace = "state.count = value * 12;" }},
        .expected = .dropped,
        .after_new = .{ 84, 5, 0, 0 },
        .after_old = .{ 7, 5, 0, 0 },
        .undetectable = true,
    },
    .{
        .name = "state with another layout",
        .function = "increment",
        .edits = &.{ body, .{
            .find = "        count: u32,\n",
            .replace = "        version: u32,\n        count: u32,\n",
        } },
        .expected = .refused,
        .after_old = .{ 101, 5, 0, 0 },
    },
    .{
        .name = "code that does not compile",
        .function = "increment",
        .edits = &.{.{ .find = "state.count += 1;", .replace = "state.count += ;" }},
        .expected = .refused,
        .after_old = .{ 101, 5, 0, 0 },
    },
};
