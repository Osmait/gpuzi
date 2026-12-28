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

/// It has all that its function takes, so it can run at any time.
pub const Handler = HandlerOf(void);

/// The same with another type, from inside of the first one. The compiler makes each type once, so
/// nothing calls itself when the app runs.
fn Named(comptime T: type) type {
    return HandlerOf(T);
}

/// Who hears something that goes on, and what it was told last. Whoever hears it begin hears it
/// end, also when its element is gone by then and cannot be asked for its handler (issue 481).
pub fn Heard(comptime T: type) type {
    return struct {
        handler: HandlerOf(T),
        given: T,

        pub fn ready(heard: *const @This()) Handler {
            return heard.handler.with(heard.given);
        }
    };
}

/// Names a function that is given a `T` when it runs, such as what was written. Each field says
/// what it gives, so a function that takes something else does not compile there.
pub fn HandlerOf(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const Given = T;

        function: Function,
        entity: stdx.Handle,
        argument: u64 = 0,
        /// The function had its argument before `ignoring`, and what is given does not change it.
        /// A `Handler` always has it, and is not larger for saying so.
        is_said: if (T == void) void else bool = if (T == void) {} else false,

        /// Ready to run, with what its function takes.
        pub fn with(handler: Self, given: T) Handler {
            if (T == void) @compileError("this handler already has all that it needs");
            return handler.with_number(encode(given));
        }

        /// For a function that only wants to know that something happened, where a value is given:
        /// `form.on(.changed).ignoring(bool)`. So one function can hear several controls. One that
        /// was given its argument with `on_with` runs with that one.
        pub fn ignoring(handler: Self, comptime Other: type) Named(Other) {
            if (T != void) @compileError("this function takes a " ++ @typeName(T));
            return .{
                .function = handler.function,
                .entity = handler.entity,
                .argument = handler.argument,
                .is_said = if (Other == void) {} else true,
            };
        }

        /// For a menu or another control that keeps a choice as a number, when the function takes
        /// an enum: `page.on(.choose).by_number()`. A number that the enum does not have is
        /// dropped, as what is told to somebody who is gone.
        pub fn by_number(handler: Self) Named(u32) {
            if (@typeInfo(T) != .@"enum") @compileError("only the values of an enum are numbers");
            comptime assert(@typeInfo(@typeInfo(T).@"enum".tag_type).int.bits <= 32);
            return .{
                .function = handler.function,
                .entity = handler.entity,
                .argument = handler.argument,
                .is_said = handler.is_said,
            };
        }

        /// The same with the number that stands for it, as it is kept and recorded.
        pub fn with_number(handler: Self, number: u64) Handler {
            const is_said = T != void and handler.is_said;
            return .{
                .function = handler.function,
                .entity = handler.entity,
                .argument = if (is_said) handler.argument else number,
            };
        }
    };
}

pub const hash = stdx.hash_of_name;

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
        ". The argument of a handler is an integer of up to 64 bits, a float, a packed " ++
        "struct, a bool, an enum or an Entity");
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

/// Whether a handler can stand for it. The others with that shape are called as any function, and
/// only who names one in `on` is told that it cannot be.
pub fn can_be_told(comptime T: type, comptime name: []const u8) bool {
    if (!is_handler(T, name)) return false;
    const parameters = @typeInfo(@TypeOf(@field(T, name))).@"fn".param_types;
    return parameters.len == 2 or fits(parameters[2].?);
}

fn fits(comptime Argument: type) bool {
    return switch (@typeInfo(Argument)) {
        .bool => true,
        .int => |info| info.bits <= 64,
        .float => |info| info.bits <= 64,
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

/// A negative number keeps its bits, and nothing else of the 64.
fn Bits(comptime Number: type) type {
    return @Int(.unsigned, @bitSizeOf(Number));
}

pub fn encode(argument: anytype) u64 {
    const Argument = @TypeOf(argument);
    if (Argument == void) return 0;
    comptime assert(fits(Argument));
    return switch (@typeInfo(Argument)) {
        .bool => @intFromBool(argument),
        .int, .float => @as(Bits(Argument), @bitCast(argument)),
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
        .int, .float => @bitCast(std.math.cast(Bits(Argument), number) orelse return null),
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
    const least: i64 = std.math.minInt(i64);
    inline for (.{ true, pair, @as(u8, 255), greatest, Option.second, @as(f32, -0.5) }) |value| {
        try std.testing.expectEqual(value, decode(@TypeOf(value), encode(value)).?);
    }
    inline for (.{ least, @as(i64, -1), @as(i8, -128), @as(i8, 127) }) |value| {
        try std.testing.expectEqual(value, decode(@TypeOf(value), encode(value)).?);
    }
    try std.testing.expectEqual(null, decode(i8, 256));
    try std.testing.expectEqual(null, decode(u8, 256));
    try std.testing.expectEqual(null, decode(bool, 2));
    try std.testing.expectEqual(null, decode(f32, 1 << 32));
    try std.testing.expectEqual(null, decode(Pair, 1 << 16));
    try std.testing.expectEqual(null, decode(Option, 4));
}
