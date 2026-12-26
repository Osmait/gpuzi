//! What `tools/test_runner.zig` must not take for right: a test that passes, and a block without a
//! name that fails.

const std = @import("std");

test "one that passes" {}

test {
    try std.testing.expect(false);
}
