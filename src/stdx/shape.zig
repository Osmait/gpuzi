//! A number for how a type is in memory: what is in it, where, and what its pointers lead to. Two
//! programs that were compiled apart may share memory only when they agree on it (ADR 0065).
//!
//! Zig does not promise that the same struct is the same in two programs. It is, when the compiler
//! and its mode are the same, and this notices when it is not.

const std = @import("std");
const builtin = @import("builtin");

/// Everything that can be reached from `T`. It is worked out while compiling.
pub fn shape_of(comptime T: type) u64 {
    return comptime blk: {
        @setEvalBranchQuota(100_000_000);
        var hash = add_text(start, builtin.zig_version_string);
        hash = add(hash, @backingInt(builtin.mode));
        // A type that was seen is only named by its place here, so one that leads to itself ends.
        var seen: []const type = &.{T};
        var at: usize = 0;
        while (at < seen.len) : (at += 1) {
            hash = add(hash, @backingInt(std.meta.activeTag(@typeInfo(seen[at]))));
            const has_size = has_memory(seen[at]);
            if (has_size) {
                hash = add(hash, @sizeOf(seen[at]));
                hash = add(hash, @alignOf(seen[at]));
            }
            const said = parts_of(seen[at]);
            hash = add(hash, said.number);
            for (said.names) |name| hash = add_text(hash, name);
            for (said.offsets) |offset| hash = add(hash, offset);
            for (said.types) |Part| {
                const place = for (seen, 0..) |Other, index| {
                    if (Other == Part) break index;
                } else new: {
                    seen = seen ++ &[_]type{Part};
                    break :new seen.len - 1;
                };
                hash = add(hash, place);
            }
        }
        break :blk hash;
    };
}

const Parts = struct {
    number: u64 = 0,
    names: []const []const u8 = &.{},
    offsets: []const u64 = &.{},
    types: []const type = &.{},
};

fn has_memory(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .type, .comptime_int, .comptime_float, .@"fn", .@"opaque", .noreturn => false,
        .undefined, .null, .enum_literal => false,
        else => true,
    };
}

fn parts_of(comptime T: type) Parts {
    switch (@typeInfo(T)) {
        .int => |int| {
            const sign: u64 = @backingInt(int.signedness);
            return .{ .number = int.bits + (sign << 32) };
        },
        .float => |float| return .{ .number = float.bits },
        .pointer => |pointer| return .{
            .number = @backingInt(pointer.size),
            .types = &.{pointer.child},
        },
        .array => |array| return .{ .number = array.len, .types = &.{array.child} },
        .vector => |vector| return .{ .number = vector.len, .types = &.{vector.child} },
        .optional => |optional| return .{ .types = &.{optional.child} },
        // The number of an error is of each program, and nothing that is shared keeps one.
        .error_union => |errors| return .{ .types = &.{errors.payload} },
        .@"enum" => |tags| {
            var values: []const u64 = &.{};
            for (tags.field_values) |value| {
                const wide: i128 = value;
                values = values ++ &[_]u64{@truncate(@as(u128, @bitCast(wide)))};
            }
            return .{ .names = tags.field_names, .offsets = values, .types = &.{tags.tag_type} };
        },
        .@"struct" => |of| {
            var offsets: []const u64 = &.{};
            var types: []const type = &.{};
            for (of.field_names, of.field_types, of.field_attrs) |name, Field, attrs| {
                types = types ++ &[_]type{Field};
                if (!attrs.@"comptime") offsets = offsets ++ &[_]u64{@bitOffsetOf(T, name)};
            }
            return .{
                .number = @backingInt(of.layout),
                .names = of.field_names,
                .offsets = offsets,
                .types = types,
            };
        },
        .@"union" => |of| {
            const tag: []const type = if (of.tag_type) |Tag| &.{Tag} else &.{};
            return .{
                .number = @backingInt(of.layout),
                .names = of.field_names,
                .types = tag ++ of.field_types,
            };
        },
        // A function is called through its address, and what it takes is of who calls it.
        else => return .{},
    }
}

const start: u64 = 0xcbf2_9ce4_8422_2325;

fn add(hash: u64, value: u64) u64 {
    const mixed = (hash ^ value) *% 0x9e37_79b9_7f4a_7c15;
    return mixed ^ (mixed >> 29);
}

fn add_text(hash: u64, bytes: []const u8) u64 {
    var result = add(hash, bytes.len);
    for (bytes) |byte| result = add(result, byte);
    return result;
}

test "shape: it changes with what is in a type, and not with what it is called" {
    const One = struct { a: u32, b: []const u8 };
    const Same = struct { a: u32, b: []const u8 };
    const Larger = struct { a: u64, b: []const u8 };
    const Renamed = struct { a: u32, c: []const u8 };
    try std.testing.expectEqual(shape_of(One), shape_of(Same));
    try std.testing.expect(shape_of(One) != shape_of(Larger));
    try std.testing.expect(shape_of(One) != shape_of(Renamed));
    try std.testing.expect(shape_of(enum { a, b }) != shape_of(enum { b, a }));
}

test "shape: what is behind a pointer counts, and a type that leads to itself ends" {
    const Behind = struct { value: u32 };
    const Other = struct { value: i32 };
    try std.testing.expect(shape_of(*Behind) != shape_of(*Other));
    const Node = struct { next: ?*@This(), value: u32 };
    const Longer = struct { next: ?*@This(), value: u32, more: u32 };
    try std.testing.expect(shape_of(Node) != shape_of(Longer));
}
