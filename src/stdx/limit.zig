//! What a limit that an app gives may be. A wrong one ends the program at its start, and says which
//! one it was and what it takes.

const std = @import("std");

pub const LimitRule = struct {
    least: u64 = 1,
    /// Without one, as many as there is memory for.
    most: ?u64 = null,
    /// It is a multiple of this.
    step: u64 = 1,

    /// Zero is right too, for an app that has none.
    pub const any: LimitRule = .{ .least = 0 };

    pub fn takes(rule: LimitRule, value: u64) bool {
        if (value < rule.least or value % rule.step != 0) return false;
        return if (rule.most) |most| value <= most else true;
    }
};

pub const WrongLimit = struct {
    /// Where the app wrote it, such as `Ui.Options.limits`.
    of: []const u8,
    name: []const u8,
    value: u64,
    rule: LimitRule,

    pub fn format(wrong: WrongLimit, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const rule = &wrong.rule;
        try writer.print("`{s}.{s}` cannot be {d}: it takes ", .{
            wrong.of, wrong.name, wrong.value,
        });
        if (rule.most) |most| {
            try writer.print("from {d} to {d}", .{ rule.least, most });
        } else try writer.print("{d} or more", .{rule.least});
        if (rule.step > 1) try writer.print(", in multiples of {d}", .{rule.step});
    }
};

/// The first field of `limits` that is not what its rule says. `rules` has a rule for each number,
/// with the same name: a new limit without one does not compile. Limits inside of these limits are
/// looked at apart.
pub fn wrong_limit(
    comptime of: []const u8,
    limits: anytype,
    rules: anytype,
) ?WrongLimit {
    inline for (comptime std.meta.fieldNames(@TypeOf(limits))) |name| {
        const value = @field(limits, name);
        if (@typeInfo(@TypeOf(value)) != .int) continue;
        const rule: LimitRule = @field(rules, name);
        if (!rule.takes(value)) return .{ .of = of, .name = name, .value = value, .rule = rule };
    }
    return null;
}

pub fn check_limits(comptime of: []const u8, limits: anytype, rules: anytype) void {
    const wrong = wrong_limit(of, limits, rules) orelse return;
    std.debug.panic("{f}", .{wrong});
}

test "limit: the first one that is wrong is said, with what it takes" {
    const Limits = struct {
        glyphs: u32 = 32,
        side: u16 = 8,
        scrolls: u8 = 0,
        inner: struct { deep: u32 = 0 } = .{},
    };
    const rules = .{
        .glyphs = LimitRule{ .least = 16, .step = 16 },
        .side = LimitRule{ .least = 8, .most = 4_096, .step = 8 },
        .scrolls = LimitRule.any,
    };
    const Case = struct { limits: Limits, said: ?[]const u8 };
    for ([_]Case{
        .{ .limits = .{}, .said = null },
        .{ .limits = .{ .glyphs = 0 }, .said = "`limits.glyphs` cannot be 0: it takes 16 or " ++
            "more, in multiples of 16" },
        .{ .limits = .{ .glyphs = 1_000, .side = 9 }, .said = "`limits.glyphs` cannot be 1000: " ++
            "it takes 16 or more, in multiples of 16" },
        .{ .limits = .{ .side = 4_104 }, .said = "`limits.side` cannot be 4104: it takes from 8 " ++
            "to 4096, in multiples of 8" },
        .{ .limits = .{ .side = 4_096, .scrolls = 255 }, .said = null },
    }) |case| {
        const wrong = wrong_limit("limits", case.limits, rules);
        try std.testing.expectEqual(case.said == null, wrong == null);
        var room: [128]u8 = undefined;
        const some = wrong orelse continue;
        const said = try std.fmt.bufPrint(&room, "{f}", .{some});
        try std.testing.expectEqualStrings(case.said.?, said);
    }
}
