//! Calls Objective-C from Zig, for the layers that speak with macOS. A message is a call to one
//! function of the runtime, with the type of the method, so nothing here needs a compiler of
//! Objective-C.
//!
//! The types of a message are not checked by anybody: who writes one looks at the documentation.

const std = @import("std");
const builtin = @import("builtin");
const Letters = @import("letters.zig").Letters;
const assert = @import("assert.zig").assert;
const unknown = @import("letters.zig").unknown;

/// Any object. Null is one too, and answers zero to everything.
pub const Id = ?*opaque {};
pub const Class = ?*opaque {};
pub const Selector = *opaque {};
/// `BOOL` is another type in each processor, and one byte in all of them.
pub const Bool = if (builtin.cpu.arch == .aarch64) bool else i8;
const Method = *const fn () callconv(.c) void;
const Variable = ?*opaque {};
const Protocol = ?*opaque {};

pub const Point = extern struct { x: f64, y: f64 };
pub const Size = extern struct { width: f64, height: f64 };
pub const Rect = extern struct { origin: Point, size: Size };

extern fn objc_msgSend() callconv(.c) void;
extern fn objc_msgSend_stret() callconv(.c) void;
extern fn objc_getClass([*:0]const u8) callconv(.c) Class;
extern fn sel_registerName([*:0]const u8) callconv(.c) ?Selector;
extern fn objc_allocateClassPair(Class, [*:0]const u8, usize) callconv(.c) Class;
extern fn objc_registerClassPair(Class) callconv(.c) void;
extern fn class_addMethod(Class, Selector, Method, [*:0]const u8) callconv(.c) Bool;
extern fn class_addIvar(Class, [*:0]const u8, usize, u8, [*:0]const u8) callconv(.c) Bool;
extern fn objc_getProtocol([*:0]const u8) callconv(.c) Protocol;
extern fn class_addProtocol(Class, Protocol) callconv(.c) Bool;
extern fn object_setInstanceVariable(Id, [*:0]const u8, ?*anyopaque) callconv(.c) Variable;
extern fn object_getInstanceVariable(Id, [*:0]const u8, *?*anyopaque) callconv(.c) Variable;
extern fn objc_autoreleasePoolPush() callconv(.c) ?*anyopaque;
extern fn objc_autoreleasePoolPop(?*anyopaque) callconv(.c) void;

/// The name of the variable that ties an object to what it is for in Zig.
const owner_name = "gpuzi_owner";

/// One of the system. A Mac without it is older than what gpuzi asks for.
pub fn class(name: [:0]const u8) Class {
    const found = objc_getClass(name);
    assert(found != null);
    return found;
}

/// One that an older Mac may not have.
pub fn class_or_null(name: [:0]const u8) Class {
    return objc_getClass(name);
}

pub fn selector(comptime name: [:0]const u8) Selector {
    const Cached = struct {
        const said = name;
        var value: std.atomic.Value(?Selector) = .init(null);
    };
    comptime assert(Cached.said.len > 0);
    if (Cached.value.load(.monotonic)) |known| return known;
    // Two threads may do it at once, and both get the same one.
    const found = sel_registerName(name).?;
    Cached.value.store(found, .monotonic);
    return found;
}

/// Sends a message. Each argument has the exact type of the method, because nothing converts it.
pub fn send(
    comptime Result: type,
    target: anytype,
    comptime name: [:0]const u8,
    arguments: anytype,
) Result {
    const fields = @typeInfo(@TypeOf(arguments)).@"struct".field_types;
    comptime assert(std.mem.count(u8, name, ":") == fields.len);
    comptime var types: [2 + fields.len]type = undefined;
    types[0] = Id;
    types[1] = Selector;
    inline for (fields, 0..) |Field, index| {
        if (Field == comptime_int or Field == comptime_float or Field == @TypeOf(null)) {
            @compileError(name ++ ": an argument has no type");
        }
        types[2 + index] = Field;
    }
    const Function = @Fn(&types, &@splat(.{}), Result, .{ .@"callconv" = .c });
    // On Intel what does not fit in two registers comes back through another function.
    const is_large = builtin.cpu.arch == .x86_64 and @sizeOf(Result) > 16;
    const entry = if (is_large) &objc_msgSend_stret else &objc_msgSend;
    const function: *const Function = @ptrCast(entry);
    const object: Id = @ptrCast(target);
    return @call(.auto, function, .{ object, selector(name) } ++ arguments);
}

pub fn is_yes(value: Bool) bool {
    return if (Bool == bool) value else value != 0;
}

pub fn bool_of(value: bool) Bool {
    return if (Bool == bool) value else @intFromBool(value);
}

/// `alloc` and `init`. Whoever asks for it releases it.
pub fn new(name: [:0]const u8) Id {
    return send(Id, send(Id, class(name), "alloc", .{}), "init", .{});
}

pub fn retain(object: Id) Id {
    return send(Id, object, "retain", .{});
}

pub fn release(object: Id) void {
    send(void, object, "release", .{});
}

/// One that is written in the program. What is only known while it runs goes through `text_of`.
/// Until the pool of the moment ends.
pub fn string(comptime text: [:0]const u8) Id {
    return send(Id, class("NSString"), "stringWithUTF8String:", .{@as([*:0]const u8, text)});
}

/// Of bytes that may be anything, such as the name of a file: what is no letter becomes the sign
/// for that. Never null, which many places of the system end the app for. Until the pool of the
/// moment ends.
pub fn text_of(bytes: []const u8) Id {
    if (std.unicode.utf8ValidateSlice(bytes)) return good_text(bytes);
    const whole = send(Id, class("NSMutableString"), "string", .{});
    var letters: Letters = .{ .bytes = bytes };
    var good_start: u32 = 0;
    while (letters.next()) |letter| {
        if (!std.mem.eql(u8, letter.bytes, unknown)) continue;
        const good = bytes[good_start..letter.offset];
        if (good.len > 0) send(void, whole, "appendString:", .{good_text(good)});
        send(void, whole, "appendString:", .{string(unknown)});
        good_start = letters.at;
    }
    send(void, whole, "appendString:", .{good_text(bytes[good_start..])});
    return whole;
}

/// With its size, because a zero may be in the middle.
fn good_text(bytes: []const u8) Id {
    const encoding_utf8: usize = 4;
    const text = send(Id, class("NSString"), "alloc", .{});
    const made = send(Id, text, "initWithBytes:length:encoding:", .{
        bytes.ptr, bytes.len, encoding_utf8,
    }) orelse return string("");
    return send(Id, made, "autorelease", .{});
}

/// Until the pool of the moment ends. Empty for an object that is not there.
pub fn bytes_of(text: Id) [:0]const u8 {
    const found = send(?[*:0]const u8, text, "UTF8String", .{}) orelse return "";
    return std.mem.span(found);
}

/// What the system makes for a moment ends here. Without one it would stay until the app ends.
pub const Pool = struct {
    token: ?*anyopaque,

    pub fn start() Pool {
        return .{ .token = objc_autoreleasePoolPush() };
    }

    pub fn end(pool: Pool) void {
        objc_autoreleasePoolPop(pool.token);
    }
};

/// One method of a class of ours. `types` is how the runtime writes its types: the result, the
/// object, the selector and the arguments.
pub const Added = struct { name: [:0]const u8, types: [:0]const u8, function: Method };

/// Makes a class once, however many times it is asked for. Only from the main thread.
pub fn define(name: [:0]const u8, parent: [:0]const u8, comptime methods: []const Added) Class {
    if (objc_getClass(name)) |known| return known;
    const made = objc_allocateClassPair(class(parent), name, 0);
    assert(made != null);
    const alignment = std.math.log2_int(usize, @alignOf(*anyopaque));
    assert(is_yes(class_addIvar(made, owner_name, @sizeOf(*anyopaque), alignment, "^v")));
    inline for (methods) |method| {
        const name_of = selector(method.name);
        assert(is_yes(class_addMethod(made, name_of, method.function, method.types)));
    }
    objc_registerClassPair(made);
    return made;
}

/// Says that a class of ours answers to all of a protocol. AppKit looks at it before it asks.
pub fn conform(made: Class, name: [:0]const u8) void {
    const protocol = objc_getProtocol(name);
    assert(protocol != null);
    // False when it was said before, which is as good.
    _ = class_addProtocol(made, protocol);
}

/// Of an object of a class of ours. Null once what it is for is gone.
pub fn set_owner(object: Id, owner: ?*anyopaque) void {
    assert(object_setInstanceVariable(object, owner_name, owner) != null);
}

pub fn owner_of(comptime Owner: type, object: Id) ?*Owner {
    var owner: ?*anyopaque = null;
    assert(object_getInstanceVariable(object, owner_name, &owner) != null);
    return @ptrCast(@alignCast(owner));
}

const Told = struct {
    count: u32 = 0,

    fn hear(object: Id, _: Selector, more: u32) callconv(.c) void {
        const told = owner_of(Told, object) orelse return;
        told.count += more;
    }
};

test "objc: a text goes to an object of the system and comes back" {
    // The runtime is only in the systems of Apple.
    if (comptime !builtin.os.tag.isDarwin()) return;
    const pool: Pool = .start();
    defer pool.end();
    const text = string("año");
    try std.testing.expectEqualStrings("año", bytes_of(text));
    try std.testing.expectEqual(3, send(usize, text, "length", .{}));
    try std.testing.expectEqualStrings("", bytes_of(null));
}

test "objc: any bytes are a text, whole, with the sign for what is no letter" {
    if (comptime !builtin.os.tag.isDarwin()) return;
    const pool: Pool = .start();
    defer pool.end();
    for ([_][2][]const u8{
        .{ "", "" },
        .{ "año 👍", "año 👍" },
        .{ "\xff", "\u{FFFD}" },
        .{ "a\xf1o\x00 \xe3\x81", "a\u{FFFD}o\u{FFFD} \u{FFFD}\u{FFFD}" },
        .{ "\u{FFFD}ñ\xc3b", "\u{FFFD}ñ\u{FFFD}b" },
    }) |pair| try std.testing.expectEqualStrings(pair[1], bytes_of(text_of(pair[0])));
    // Nothing is cut, however long it is.
    var long: [5_000]u8 = @splat('a');
    long[2_500] = 0xff;
    const said = bytes_of(text_of(&long));
    try std.testing.expectEqual(long.len - 1 + unknown.len, said.len);
    try std.testing.expectEqual(2_500, std.mem.find(u8, said, unknown));
    // A zero in what is text stays.
    try std.testing.expectEqual(3, send(usize, text_of("a\x00b"), "length", .{}));
}

test "objc: a class of ours hears what it is told, until its owner goes" {
    if (comptime !builtin.os.tag.isDarwin()) return;
    const methods = [_]Added{
        .{ .name = "gpuziMore:", .types = "v@:I", .function = @ptrCast(&Told.hear) },
    };
    const made = define("GpuziTold", "NSObject", &methods);
    try std.testing.expectEqual(made, define("GpuziTold", "NSObject", &methods));
    const object = send(Id, send(Id, made, "alloc", .{}), "init", .{});
    defer release(object);
    var told: Told = .{};
    send(void, object, "gpuziMore:", .{@as(u32, 1)});
    set_owner(object, &told);
    send(void, object, "gpuziMore:", .{@as(u32, 2)});
    set_owner(object, null);
    send(void, object, "gpuziMore:", .{@as(u32, 4)});
    try std.testing.expectEqual(2, told.count);
}
