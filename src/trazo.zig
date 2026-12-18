//! The public interface: what an application sees. It grows with each phase of PLAN.md.

const std = @import("std");
const options = @import("options");

pub const version: std.SemanticVersion = std.SemanticVersion.parse(options.version) catch
    @compileError("build.zig.zon has a bad version");

test "trazo: the version is the one of the package" {
    try std.testing.expectEqual(0, version.major);
}
