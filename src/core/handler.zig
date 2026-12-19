//! What runs when somebody uses an element (D7): a function, an entity and an argument of 64 bits.
//!
//! The function is named and not pointed at. The tree keeps handlers for as long as its nodes
//! live, and by then the code may have been compiled and loaded again (S4, ADR 0012). The name is
//! looked up in the table of its type each time. The tree stores and compares handlers, nothing
//! else.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Comes from the type, the name and the type of the argument. The same source always gives the
/// same number, so it can be kept, compared and recorded.
pub const Function = enum(u64) {
    _,

    /// With the argument in the name, changing its type makes another function. Otherwise the new
    /// code would read an old argument as something else.
    pub fn of(comptime T: type, comptime name: []const u8) Function {
        const text = @typeName(T) ++ "." ++ name ++ "(" ++ @typeName(ArgumentOf(T, name)) ++ ")";
        return @fromBackingInt(comptime hash(text));
    }
};

pub const Handler = struct {
    function: Function,
    entity: stdx.Handle,
    argument: u64 = 0,
};

/// FNV-1a, whose results no update of the standard library can change.
pub fn hash(comptime text: []const u8) u64 {
    comptime assert(text.len > 0);
    @setEvalBranchQuota(1_000 + 20 * text.len);
    return comptime std.hash.Fnv1a_64.hash(text);
}

/// What the function called `name` of `T` takes besides the entity and its context. `void` means
/// nothing. Anything that cannot be a handler does not compile.
pub fn ArgumentOf(comptime T: type, comptime name: []const u8) type {
    const path = @typeName(T) ++ "." ++ name;
    if (!@hasDecl(T, name)) @compileError(path ++ " is not a public function");
    if (!is_handler(T, name)) @compileError(path ++ " cannot be a handler. It has to be `fn (*" ++
        @typeName(T) ++ ", *Context(" ++ @typeName(T) ++ ")) void`, or have one argument more");
    const parameters = @typeInfo(@TypeOf(@field(T, name))).@"fn".param_types;
    if (parameters.len == 2) return void;
    if (!fits(parameters[2].?)) @compileError(path ++ " takes a " ++ @typeName(parameters[2].?) ++
        ". The argument of a handler is an unsigned integer, a packed struct, a bool, an enum " ++
        "or an Entity");
    return parameters[2].?;
}

/// Whether the shape is right: the entity, its context and perhaps one argument.
pub fn is_handler(comptime T: type, comptime name: []const u8) bool {
    const Context = @import("entity.zig").Context;
    const info = switch (@typeInfo(@TypeOf(@field(T, name)))) {
        .@"fn" => |info| info,
        else => return false,
    };
    if (info.is_generic or info.return_type != void) return false;
    const parameters = info.param_types;
    if (parameters.len < 2 or parameters.len > 3) return false;
    return parameters[0] == *T and parameters[1] == *Context(T);
}

fn fits(comptime Argument: type) bool {
    return switch (@typeInfo(Argument)) {
        .bool => true,
        .int => |info| info.signedness == .unsigned and info.bits <= 64,
        .@"enum" => |info| fits_tag(info.tag_type),
        .@"struct" => |info| is_entity(Argument) or is_number(info),
        else => false,
    };
}

fn fits_tag(comptime Tag: type) bool {
    const info = @typeInfo(Tag).int;
    return info.signedness == .unsigned and info.bits <= 64;
}

/// A packed struct is an integer with names for its parts.
fn is_number(comptime info: std.builtin.Type.Struct) bool {
    const integer = info.backing_integer orelse return false;
    return fits_tag(integer);
}

fn is_entity(comptime T: type) bool {
    return @hasDecl(T, "Target") and T == @import("entity.zig").Entity(T.Target);
}

pub fn encode(argument: anytype) u64 {
    const Argument = @TypeOf(argument);
    if (Argument == void) return 0;
    comptime assert(fits(Argument));
    return switch (@typeInfo(Argument)) {
        .bool => @intFromBool(argument),
        .int => argument,
        .@"enum" => @backingInt(argument),
        .@"struct" => |info| if (comptime is_number(info))
            @as(info.backing_integer.?, @bitCast(argument))
        else
            @as(u64, argument.handle.generation) << 32 | argument.handle.index,
        else => comptime unreachable,
    };
}

/// Null when the number means nothing for this type, such as an option that the new code no longer
/// has.
pub fn decode(comptime Argument: type, number: u64) ?Argument {
    if (Argument == void) return {};
    comptime assert(fits(Argument));
    return switch (@typeInfo(Argument)) {
        .bool => if (number <= 1) number == 1 else null,
        .int => std.math.cast(Argument, number),
        .@"enum" => std.enums.fromInt(Argument, number),
        .@"struct" => |info| if (comptime is_number(info))
            @bitCast(std.math.cast(info.backing_integer.?, number) orelse return null)
        else
            .{ .handle = .{
                .index = @truncate(number),
                .generation = @intCast(number >> 32),
            } },
        else => comptime unreachable,
    };
}

test "handler: a name always gives the same number" {
    // Changing this number makes every recorded handler mean something else.
    try std.testing.expectEqual(0xaf63dc4c8601ec8c, hash("a"));
}

test "handler: an argument survives the trip, and a number without meaning is null" {
    const Option = enum(u8) { first = 3, second = 200 };
    const Pair = packed struct(u16) { left: u4, right: u12 };
    const pair: Pair = .{ .left = 15, .right = 4_000 };
    const greatest: u64 = std.math.maxInt(u64);
    inline for (.{ true, pair, @as(u8, 255), greatest, Option.second }) |value| {
        try std.testing.expectEqual(value, decode(@TypeOf(value), encode(value)).?);
    }
    try std.testing.expectEqual(null, decode(u8, 256));
    try std.testing.expectEqual(null, decode(bool, 2));
    try std.testing.expectEqual(null, decode(Pair, 1 << 16));
    try std.testing.expectEqual(null, decode(Option, 4));
}
